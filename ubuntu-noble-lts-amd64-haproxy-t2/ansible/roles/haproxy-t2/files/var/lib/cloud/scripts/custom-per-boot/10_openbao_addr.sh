#!/bin/bash
# haproxy-t2-N's OpenBao proxy talks to openbao-N directly: the default BAO_ADDR
# (openbao.haproxy…) goes through the t1 VIP and t2, so it can't come up until these
# hosts are already running. Same pattern as hashi-consul's 10_openbao_addr.sh.
# Runs before 99_consul_template.sh starts consul-template (which wants openbao.service).

set -exuo pipefail

short_hostname="$(hostname -s)"

if [[ ! "${short_hostname}" =~ ^haproxy-t2-([0-9]+)$ ]]; then
  echo "Hostname ${short_hostname} is not haproxy-t2-<N>, can't pick its OpenBao node"
  exit 1
fi

echo "BAO_ADDR=https://openbao-${BASH_REMATCH[1]}.us-homelab1.hl.rmb938.me:8200" > /etc/openbao/openbao.env
