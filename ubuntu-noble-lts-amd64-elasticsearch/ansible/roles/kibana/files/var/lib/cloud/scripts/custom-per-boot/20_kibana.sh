#!/bin/bash
# Builds Kibana's keystore on every boot (Kibana reads it only at start; 99_kibana.sh starts
# it after this):
# - elasticsearch.serviceAccountToken: a file-based elastic/kibana token. Elasticsearch keeps it
#   in /etc/elasticsearch/service_tokens and reloads that file when it changes; the value is
#   kept in /etc/kibana/service_account_token. Both on the root disk: a new root disk gets a
#   new token.
# - The encryption keys from kibana-encryption-keys, kept on the data disk
#   (/var/lib/kibana/encryption-keys), so encrypted saved objects survive an image rebuild.
# No `set -x`: it would print the token and the keys.

set -euo pipefail

token_file=/etc/kibana/service_account_token
keys_file=/var/lib/kibana/encryption-keys
keystore=/etc/kibana/kibana.keystore

export ES_PATH_CONF=/etc/elasticsearch
export KBN_PATH_CONF=/etc/kibana

if [[ ! -s "${token_file}" ]]; then
  echo "No ${token_file}: creating the elastic/kibana service account token"
  # A token left by an earlier run that failed before writing the file.
  /usr/share/elasticsearch/bin/elasticsearch-service-tokens delete elastic/kibana kibana >/dev/null 2>&1 || true
  # Prints "SERVICE_TOKEN elastic/kibana/kibana = <token>".
  out=$(/usr/share/elasticsearch/bin/elasticsearch-service-tokens create elastic/kibana kibana)
  token=${out##* = }
  if [[ -z "${token}" || "${token}" == *[[:space:]]* ]]; then
    echo "elasticsearch-service-tokens printed something that isn't a token" >&2
    exit 1
  fi
  tmp=$(mktemp "${token_file}.XXXXXX")
  printf '%s' "${token}" >"${tmp}"
  chmod 0600 "${tmp}"
  mv "${tmp}" "${token_file}"
fi
# Run as root, the command leaves the file unreadable for Elasticsearch.
chown root:elasticsearch /etc/elasticsearch/service_tokens
chmod 0640 /etc/elasticsearch/service_tokens

if [[ ! -s "${keys_file}" ]]; then
  echo "No ${keys_file}: generating Kibana encryption keys"
  # -q: only the "setting: value" lines; -f: all keys, whatever kibana.yml has.
  keys=$(runuser -u kibana -- /usr/share/kibana/bin/kibana-encryption-keys generate -q -f)
  tmp=$(mktemp "${keys_file}.XXXXXX")
  printf '%s\n' "${keys}" | grep -E '^xpack\.[A-Za-z.]+\.encryptionKey: [^[:space:]]+$' >"${tmp}" || true
  for required in xpack.encryptedSavedObjects.encryptionKey xpack.security.encryptionKey; do
    if ! grep -q "^${required}: " "${tmp}"; then
      echo "kibana-encryption-keys printed no ${required}" >&2
      rm -f "${tmp}"
      exit 1
    fi
  done
  chmod 0600 "${tmp}"
  mv "${tmp}" "${keys_file}"
fi

rm -f "${keystore}"
/usr/share/kibana/bin/kibana-keystore create
/usr/share/kibana/bin/kibana-keystore add elasticsearch.serviceAccountToken --stdin <"${token_file}"
while IFS= read -r line; do
  # printf, not <<<: no trailing newline in the value.
  printf '%s' "${line#*: }" | /usr/share/kibana/bin/kibana-keystore add "${line%%: *}" --stdin
done <"${keys_file}"
chown root:kibana "${keystore}"
chmod 0640 "${keystore}"

echo "Kibana keystore ready"
