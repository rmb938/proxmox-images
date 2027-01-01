#!/bin/bash
# The Elasticsearch user opnsense-syslog (role opnsense-syslog, from elasticsearch-setup),
# used only by fluent-bit-opnsense on this VM. In the file realm like fluent-bit (its password
# can't be changed through the API), with a random password made here on first boot, so it
# never leaves the VM. /etc/elasticsearch/users and the password file are both on the root
# disk: a new root disk gets a new password. Runs before 99_elasticsearch.sh starts
# Elasticsearch, which reads the file realm at start (and reloads it when it changes).
# No `set -x`: it would print the password.

set -euo pipefail

user=opnsense-syslog
env_file=/etc/fluent-bit-opnsense/es.env
users=/etc/elasticsearch/users

export ES_PATH_CONF=/etc/elasticsearch

if [[ ! -s "${env_file}" ]] || ! grep -q "^${user}:" "${users}"; then
  echo "Creating the file realm user ${user} with a new password"
  password=$(openssl rand -hex 32)
  # Left by an earlier run that failed before writing the password file.
  /usr/share/elasticsearch/bin/elasticsearch-users userdel "${user}" >/dev/null 2>&1 || true
  # The password on stdin (asked twice), not argv. It warns that the role isn't in roles.yml:
  # expected, it's a native role.
  printf '%s\n%s\n' "${password}" "${password}" |
    /usr/share/elasticsearch/bin/elasticsearch-users useradd "${user}" -r opnsense-syslog >/dev/null
  tmp=$(mktemp "${env_file}.XXXXXX")
  printf 'ES_PASSWORD=%s\n' "${password}" >"${tmp}"
  chmod 0600 "${tmp}"
  mv "${tmp}" "${env_file}"
fi

# elasticsearch-users rewrites these as root; Elasticsearch must read them.
chown root:elasticsearch /etc/elasticsearch/users /etc/elasticsearch/users_roles
chmod 0640 /etc/elasticsearch/users /etc/elasticsearch/users_roles

echo "${user} ready"
