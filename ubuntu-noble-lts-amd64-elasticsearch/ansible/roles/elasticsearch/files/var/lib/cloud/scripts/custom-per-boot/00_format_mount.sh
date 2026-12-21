#!/bin/bash

set -exuo pipefail

export BLOCK_DEVICE="/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1"
export MOUNT_LOCATION="/var/lib/elasticsearch"
export MOUNT_OWNER="elasticsearch"
/var/lib/cloud/scripts/custom/format_mount.sh

# The package's mode for this directory.
chmod 2750 /var/lib/elasticsearch
