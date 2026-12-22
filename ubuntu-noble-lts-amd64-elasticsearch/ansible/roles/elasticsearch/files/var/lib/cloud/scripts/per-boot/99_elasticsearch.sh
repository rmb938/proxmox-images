#!/bin/bash
# Starts Elasticsearch once the custom per-boot scripts (data disk, keystore) succeeded,
# like the openbao image's 99_openbao.sh. elasticsearch.service pulls in
# elasticsearch-step-certs.service; elasticsearch-setup.service runs after it.

set -exuo pipefail

if [[ ! -f "/run/custom-per-boot-success" ]]; then
  echo "Custom Per Boot scripts where not successful, not starting elasticsearch"
  exit 1
fi

# --no-block: Elasticsearch is Type=notify with a long start timeout, and it waits for
# its step cert; don't hold up cloud-init for that.
systemctl start --no-block elasticsearch.service elasticsearch-setup.service
