#!/bin/bash

set -exuo pipefail

export BLOCK_DEVICE="/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1"
export MOUNT_LOCATION="/var/lib/postgresql"
export MOUNT_OWNER="postgres"
/var/lib/cloud/scripts/custom/format_mount.sh

mkdir -p /var/lib/postgresql/{{ postgresql_major }}/patroni
chown postgres:postgres /var/lib/postgresql/{{ postgresql_major }}
chown postgres:postgres /var/lib/postgresql/{{ postgresql_major }}/patroni
chmod 0700 /var/lib/postgresql/{{ postgresql_major }}
chmod 0700 /var/lib/postgresql/{{ postgresql_major }}/patroni