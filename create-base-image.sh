#!/bin/bash

# Creates the root base VM Template (family ubuntu-noble-lts-amd64) from the
# latest Ubuntu cloud image. Run this ON a Proxmox node as root.
#
# Requires: qm, pvesh, jq, wget, sha256sum, virt-customize (apt install libguestfs-tools)
#
# Re-running it builds a fresh base from the current cloud image, moves the
# `latest` tag to it and keeps the 5 newest templates in the family, the same
# way build-image.sh does for the other families.

set -euo pipefail

FAMILY="${FAMILY:-ubuntu-noble-lts-amd64}"
IMAGE_BASE_URL="${IMAGE_BASE_URL:-https://cloud-images.ubuntu.com/noble/current}"
IMAGE_FILE="${IMAGE_FILE:-noble-server-cloudimg-amd64.img}"
STORAGE="${STORAGE:-freenas-nfs}"
BRIDGE="${BRIDGE:-vmbr0v52}"
# CI may only clone templates in this pool.
POOL="${POOL:-images}"
# The cloud image disk is ~3.5G, too small for the image builds. cloud-init
# grows the root filesystem to fill the disk on first boot. Empty keeps the
# cloud image size. Every image and every VM clone keeps this size (tf_proxmox doesn't
# resize the root disk), so it must fit the largest image's build (packages + Trivy DB)
# and its logs at runtime. 10G ran out on the elasticsearch image (ES + Kibana).
DISK_SIZE="${DISK_SIZE-20G}"
EFIDISK_OPTS="${EFIDISK_OPTS:-efitype=4m,pre-enrolled-keys=1}"
KEEP="${KEEP:-5}"

for cmd in qm pvesh jq wget sha256sum virt-customize; do
  if ! command -v "$cmd" >/dev/null; then
    echo "$cmd is required but not installed"
    exit 1
  fi
done

build_timestamp=$(date --iso-8601='seconds')
build_unix=$(date -d "${build_timestamp}" +"%s")
node=$(hostname)

work_dir=$(mktemp -d)
trap 'rm -rf "${work_dir}"' EXIT

# Download and verify the cloud image
echo "Downloading ${IMAGE_BASE_URL}/${IMAGE_FILE}"
wget -q --show-progress -O "${work_dir}/${IMAGE_FILE}" "${IMAGE_BASE_URL}/${IMAGE_FILE}"
wget -q -O "${work_dir}/SHA256SUMS" "${IMAGE_BASE_URL}/SHA256SUMS"
(cd "${work_dir}" && grep " \*\?${IMAGE_FILE}\$" SHA256SUMS | sha256sum -c -)

# Install the guest agent and reset cloud-init / machine-id so clones get fresh
# identities and DHCP leases.
echo "Customizing image"
virt-customize -a "${work_dir}/${IMAGE_FILE}" \
  --run-command 'apt-get update -y' \
  --run-command 'apt-get install -y qemu-guest-agent' \
  --run-command 'apt-get clean' \
  --run-command 'cloud-init clean --logs --configs all' \
  --run-command 'truncate -s 0 /etc/machine-id'

# Create the VM
vmid=$(pvesh get /cluster/nextid)
name="${FAMILY}-${build_unix}"
echo "Creating VM ${vmid} (${name}) on ${node}"

qm create "${vmid}" --name "${name}" --pool "${POOL}" --ostype l26 \
  --machine q35 --bios ovmf --cpu host --cores 1 --memory 2048 \
  --rng0 source=/dev/urandom \
  --scsihw virtio-scsi-single --net0 "virtio,bridge=${BRIDGE}" \
  --agent enabled=1 --serial0 socket --vga serial0 \
  --tags "image;family-${FAMILY};build-date-${build_timestamp//:/-}"

qm set "${vmid}" --efidisk0 "${STORAGE}:1,${EFIDISK_OPTS}"
qm set "${vmid}" --scsi0 "${STORAGE}:0,import-from=${work_dir}/${IMAGE_FILE},format=qcow2"
qm set "${vmid}" --ide2 "${STORAGE}:cloudinit" --boot order=scsi0

if [[ -n "${DISK_SIZE}" ]]; then
  qm disk resize "${vmid}" scsi0 "${DISK_SIZE}"
fi

# Template base disks become read-only (and NFS can't override that), so any
# pending EFI disk change (e.g. Microsoft UEFI CA 2023 enrollment) must be
# applied now, before converting to a template.
echo "EFI disk config:"
qm config "${vmid}" | grep '^efidisk0:'
# `qm pending` lists every option prefixed with cur/new/del; only new/del are pending.
if qm pending "${vmid}" | grep -Eq '^(new|del) efidisk0'; then
  echo "VM ${vmid} has a pending efidisk0 change; refusing to template it."
  echo "Fix the EFI disk (see EFIDISK_OPTS) and re-run. VM ${vmid} was left for inspection."
  exit 1
fi

qm template "${vmid}"

# Move the latest tag to the new template
family_templates=$(pvesh get /cluster/resources --type vm --output-format json |
  jq -c '.[] | select(.template == 1 and ((.tags // "") | split(";") | any(. == "image") and any(. == "family-'"${FAMILY}"'")))')

echo "Removing latest tag from previous ${FAMILY} templates"
echo "${family_templates}" | jq -c 'select(.vmid != '"${vmid}"' and (.tags | split(";") | any(. == "latest")))' |
  while read -r resource; do
    old_vmid=$(echo "${resource}" | jq -r '.vmid')
    old_node=$(echo "${resource}" | jq -r '.node')
    tags=$(echo "${resource}" | jq -r '.tags | split(";") | map(select(. != "latest")) | join(";")')
    pvesh set "/nodes/${old_node}/qemu/${old_vmid}/config" --tags "${tags}"
  done

qm set "${vmid}" --tags "image;family-${FAMILY};build-date-${build_timestamp//:/-};latest"

# Keep only the newest $KEEP templates in the family
echo "${family_templates}" | jq -s -c '
    map(select(.name | test("-[0-9]+$")) | .unix = (.name | capture("-(?<u>[0-9]+)$").u | tonumber))
    | sort_by(.unix) | reverse | .['"${KEEP}"':] | .[]' |
  while read -r resource; do
    old_vmid=$(echo "${resource}" | jq -r '.vmid')
    old_node=$(echo "${resource}" | jq -r '.node')
    echo "Cleaning old image $(echo "${resource}" | jq -r '.name') - ${old_vmid}"
    pvesh delete "/nodes/${old_node}/qemu/${old_vmid}" --purge 1 --destroy-unreferenced-disks 1
  done

echo "Created base template ${name} (${vmid}) tagged latest in family ${FAMILY}"
