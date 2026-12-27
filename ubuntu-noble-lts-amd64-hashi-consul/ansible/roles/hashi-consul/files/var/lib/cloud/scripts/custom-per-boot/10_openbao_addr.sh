#!/bin/bash
# hashi-consul-N's OpenBao proxy talks to openbao-N directly, not through HAProxy t2:
# t2 finds its backends through Consul, which these servers are. With one OpenBao node
# per Consul server, an OpenBao node that is down takes down only its own Consul server.
# Runs before 99_consul_template.sh starts consul-template-consul (which wants openbao.service).

set -exuo pipefail

short_hostname="$(hostname -s)"

if [[ ! "${short_hostname}" =~ ^hashi-consul-([0-9]+)$ ]]; then
  echo "Hostname ${short_hostname} is not hashi-consul-<N>, can't pick its OpenBao node"
  exit 1
fi

echo "BAO_ADDR=https://openbao-${BASH_REMATCH[1]}.us-homelab1.hl.rmb938.me:8200" > /etc/openbao/openbao.env
