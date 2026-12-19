#!/bin/bash

set -exuo pipefail

# Cleaning apt since we no longer need it's caches.
sudo apt clean

# Drop the Packer VM's cloud-init cache (instance data, semaphores, logs) so the
# template carries none: clones must run cloud-init as a new instance, which
# matters because manual_cache_clean (hardened image) trusts any cache it finds.
sudo cloud-init clean --logs

# And truncate machine-id since cloud-init does it weirdly.
sudo truncate -s 0 /etc/machine-id /var/lib/dbus/machine-id

# No longer packer.
sudo rm /var/tmp/packer