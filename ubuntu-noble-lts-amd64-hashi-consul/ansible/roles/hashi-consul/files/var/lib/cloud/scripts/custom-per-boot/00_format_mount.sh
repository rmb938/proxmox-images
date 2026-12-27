#!/bin/bash

set -exuo pipefail

export BLOCK_DEVICE="/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1"
export MOUNT_LOCATION="/opt/consul/data"
export MOUNT_OWNER="consul"
/var/lib/cloud/scripts/custom/format_mount.sh

chmod 0700 /opt/consul/data
