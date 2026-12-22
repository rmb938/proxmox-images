#!/bin/bash

set -exuo pipefail

export BLOCK_DEVICE="/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1"

# Kibana's LV first: on a new disk the Elasticsearch LV takes all the space left.
# 256 extents of 4 MiB = 1 GiB. Kibana's data dir: its UUID and the encryption keys
# (20_kibana.sh), which must outlive the root disk like the saved objects they encrypt.
LV_NAME="lv_kibana" LV_SIZE="256" MOUNT_LOCATION="/var/lib/kibana" MOUNT_OWNER="kibana" \
  /var/lib/cloud/scripts/custom/format_mount.sh
chmod 0750 /var/lib/kibana

MOUNT_LOCATION="/var/lib/elasticsearch" MOUNT_OWNER="elasticsearch" \
  /var/lib/cloud/scripts/custom/format_mount.sh

# The package's mode for this directory.
chmod 2750 /var/lib/elasticsearch
