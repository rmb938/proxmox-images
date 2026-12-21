#!/usr/bin/env bash
# OpenBao static seal keys: kept in 1Password (one item per key), pushed to the nodes over ssh.
# Run on the desktop, signed in to the op CLI. See README.md ("Static seal key").
#
#   ./seal-key.sh list                      key ids in 1Password, oldest first
#   ./seal-key.sh new                       create the next key (at most two may exist)
#   ./seal-key.sh push [--restart] [NODE..] make the nodes match 1Password (default: all nodes)
#
# Items are titled "OpenBao seal key <id>" and tagged openbao-seal-key; ids are YYYYMMDD[-N].
# The newest id is the current key. While two exist (a rotation), the older is the previous key.
# A key only passes through pipes: never in argv, a file or shell history.

set -euo pipefail

VAULT=${OPENBAO_SEAL_KEY_VAULT:-Private}
TAG=openbao-seal-key
TITLE_PREFIX="OpenBao seal key "
NODES=(openbao-1 openbao-2 openbao-3)
DOMAIN=us-homelab1.hl.rmb938.me

usage() {
  sed -n '5,7s/^# //p' "$0" >&2
  exit 2
}

# Key ids in 1Password, oldest first.
key_ids() {
  op item list --vault "$VAULT" --tags "$TAG" --format json |
    jq -r --arg p "$TITLE_PREFIX" '.[].title | select(startswith($p)) | ltrimstr($p)' |
    sort -V
}

cmd_new() {
  local ids id n=1
  mapfile -t ids < <(key_ids)
  if ((${#ids[@]} >= 2)); then
    echo "Already two keys (${ids[*]}): finish the rotation and archive the old one first." >&2
    exit 1
  fi

  id=$(date +%Y%m%d)
  while printf '%s\n' "${ids[@]}" | grep -qx -- "$id"; do
    n=$((n + 1))
    id="$(date +%Y%m%d)-$n"
  done

  # The key is the built-in password field: 1Password keeps its label "password" whatever is set.
  openssl rand 32 | base64 -w0 | jq -R --arg title "${TITLE_PREFIX}${id}" --arg id "$id" '{
    title: $title,
    category: "PASSWORD",
    fields: [
      {id: "password", type: "CONCEALED", purpose: "PASSWORD", label: "password", value: .},
      {id: "key_id", type: "STRING", label: "key id", value: $id},
      {id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain",
       value: "OpenBao static seal key (32 random bytes, base64) for openbao-{1,2,3}. The real backup: recovery shares cannot decrypt storage. Managed by proxmox-images ubuntu-noble-lts-amd64-openbao/seal-key.sh."}
    ]
  }' | op item create --vault "$VAULT" --tags "$TAG" - >/dev/null

  echo "Created \"${TITLE_PREFIX}${id}\" in vault $VAULT."
}

# Runs a command as root on a node: ssh as the image's ubuntu user, sudo -n (fails instead of
# prompting, so a password prompt can never read a key piped on stdin).
on_node() { # host command
  ssh "ubuntu@$1" "sudo -n sh -c '$2'"
}

# Reads a key from 1Password (no trailing newline) and encrypts it on the node with its host key.
# The node checks the length first, so a failed `op read` can't overwrite a credential with nothing.
push_key() { # host id credential-name target
  op read -n "op://${VAULT}/${TITLE_PREFIX}$2/password" |
    on_node "$1" 'k=$(cat); [ ${#k} -eq 44 ] || { echo "seal key must be 44 base64 characters" >&2; exit 1; }; printf %s "$k" | systemd-creds encrypt --with-key=host --name='"$3"' - '"$4"
}

cmd_push() {
  local restart=false ids current previous="" node h
  if [[ "${1:-}" == "--restart" ]]; then
    restart=true
    shift
  fi
  local nodes=("$@")
  ((${#nodes[@]})) || nodes=("${NODES[@]}")

  mapfile -t ids < <(key_ids)
  case ${#ids[@]} in
    1) current=${ids[0]} ;;
    2) previous=${ids[0]} current=${ids[1]} ;;
    0) echo "No keys in vault $VAULT (tag $TAG): run '$0 new' first." >&2; exit 1 ;;
    *) echo "More than two keys (${ids[*]}): archive the old ones first." >&2; exit 1 ;;
  esac
  for id in "$current" $previous; do
    if [[ ! "$id" =~ ^[0-9]{8}(-[0-9]+)?$ ]]; then
      echo "Unexpected key id '$id'." >&2
      exit 1
    fi
  done

  for node in "${nodes[@]}"; do
    h="$node.$DOMAIN"
    echo "== $h: current $current${previous:+, previous $previous}"
    # Host key prompt (and a sudo check) while nothing is piped in.
    on_node "$h" true

    push_key "$h" "$current" seal-key /etc/credstore.encrypted/openbao-seal-key
    if [[ -n "$previous" ]]; then
      push_key "$h" "$previous" openbao-seal-key-previous /etc/credstore.encrypted/openbao-seal-key-previous
      on_node "$h" "echo $current > /etc/openbao/seal-key-id && echo $previous > /etc/openbao/seal-key-previous-id"
    else
      on_node "$h" "echo $current > /etc/openbao/seal-key-id && rm -f /etc/credstore.encrypted/openbao-seal-key-previous /etc/openbao/seal-key-previous-id"
    fi

    if $restart; then
      on_node "$h" "systemctl restart openbao"
    fi
  done

  $restart || echo "Pushed; nothing restarted (the new config applies on the next openbao start)."
}

case "${1:-}" in
  list) key_ids ;;
  new) cmd_new ;;
  push) shift; cmd_push "$@" ;;
  *) usage ;;
esac
