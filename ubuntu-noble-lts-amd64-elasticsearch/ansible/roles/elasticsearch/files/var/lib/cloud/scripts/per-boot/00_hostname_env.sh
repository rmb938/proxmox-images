#!/bin/bash
# Copy of ansible-application-role's 00_hostname_env.sh, without CONSUL_HOSTNAME (no Consul here).

set -exuo pipefail

systemctl set-environment HOSTNAME=$(hostname -f)
