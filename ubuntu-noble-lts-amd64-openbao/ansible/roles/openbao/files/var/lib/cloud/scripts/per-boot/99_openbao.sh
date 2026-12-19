#!/bin/bash
# Starts OpenBao once the custom per-boot scripts (data disk, config) succeeded, like
# ansible-application-role's 99_consul_template.sh. openbao.service pulls in
# openbao-step-certs.service.

set -exuo pipefail

if [[ ! -f "/run/custom-per-boot-success" ]]; then
  echo "Custom Per Boot scripts where not successful, not starting openbao"
  exit 1
fi

systemctl start openbao.service
