#!/bin/bash
# Starts Kibana once the custom per-boot scripts (data disk, keystore) succeeded, like
# 99_elasticsearch.sh. kibana.service pulls in kibana-step-certs.service.

set -exuo pipefail

if [[ ! -f "/run/custom-per-boot-success" ]]; then
  echo "Custom Per Boot scripts where not successful, not starting kibana"
  exit 1
fi

# --no-block: Kibana waits for its step cert; don't hold up cloud-init for that.
systemctl start --no-block kibana.service
