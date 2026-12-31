#!/bin/bash

set -exuo pipefail

# Cleaning apt since we no longer need it's caches.
sudo apt clean

# Drop the Packer VM's cloud-init cache (instance data, semaphores, logs) so the
# template carries none: clones must run cloud-init as a new instance, which
# matters because manual_cache_clean (hardened image) trusts any cache it finds.
# cloud-init clean deletes everything under /var/lib/cloud except seed/, including
# the families' per-boot scripts in /var/lib/cloud/scripts, so keep those aside.
# Not a hand-rolled rm: cloud-init clean also runs /etc/cloud/clean.d hooks, takes
# the log paths from its config and keeps up with new cloud-init state.
if [ -d /var/lib/cloud/scripts ]; then
  sudo mv /var/lib/cloud/scripts /var/tmp/cloud-scripts
fi
sudo cloud-init clean --logs
if [ -d /var/tmp/cloud-scripts ]; then
  sudo mv /var/tmp/cloud-scripts /var/lib/cloud/scripts
fi

# And truncate machine-id since cloud-init does it weirdly.
sudo truncate -s 0 /etc/machine-id /var/lib/dbus/machine-id

# The systemd-creds host key must be unique per VM (it protects --with-key=host
# credentials such as the OpenBao seal key); each clone makes its own on first use.
sudo rm -f /var/lib/systemd/credential.secret

# Empty the build VM's audit log, or each clone ships it under its own name on
# first boot. Stop auditd first: otherwise the build VM's shutdown (after this
# script) is written to the log again. Until the build VM powers off, the kernel
# logs audit events to its journal instead.
sudo systemctl stop auditd
sudo rm -f /var/log/audit/audit.log.*
sudo truncate -s 0 /var/log/audit/audit.log

# No longer packer.
sudo rm /var/tmp/packer