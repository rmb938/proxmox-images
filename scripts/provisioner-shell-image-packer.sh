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
sudo cloud-init status --wait >/dev/null || [ $? -eq 2 ] # 2 = done with recoverable errors
sudo systemd-run --property="After=apt-daily.service apt-daily-upgrade.service" --wait /bin/true