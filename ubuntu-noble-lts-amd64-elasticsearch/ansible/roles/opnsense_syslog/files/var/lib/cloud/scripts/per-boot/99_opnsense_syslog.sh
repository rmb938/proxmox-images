#!/bin/bash
# Starts fluent-bit-opnsense once the custom per-boot scripts (incl. 30_opnsense_syslog.sh:
# user + password) succeeded, like 99_kibana.sh. It pulls in
# fluent-bit-opnsense-step-certs.service, which waits for Kibana's cert job: so this must run
# after 99_kibana.sh (it does: scripts run in name order).

set -exuo pipefail

if [[ ! -f "/run/custom-per-boot-success" ]]; then
  echo "Custom Per Boot scripts where not successful, not starting fluent-bit-opnsense"
  exit 1
fi

# --no-block: it waits for its step cert; don't hold up cloud-init for that.
systemctl start --no-block fluent-bit-opnsense.service
