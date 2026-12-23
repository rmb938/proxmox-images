#!/bin/bash

set -exuo pipefail

# Placing a packer file that systemd can condition off of.
# If this file exists applications shouldn't start.
#   For example in a systemd unit
#   ConditionPathExists=!/var/tmp/packer
# Using /var/tmp/ because it's persistent if we reboot during packer.
sudo touch /var/tmp/packer

# A fresh clone runs cloud-init and the apt-daily timers (Persistent=true, so they fire
# right away) while Ansible starts: wait for them, or apt tasks fail on the apt lock.
# Same wait as ansible-bootstrap-role, which only runs it on the hardened build.
# 2 = done with recoverable errors. On anything else, print why before failing.
rc=0
sudo cloud-init status --wait >/dev/null || rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
  sudo cloud-init status --long || true
  exit "$rc"
fi
sudo systemd-run --property="After=apt-daily.service apt-daily-upgrade.service" --wait /bin/true