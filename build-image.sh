#!/bin/bash

set -euo pipefail

# API calls use `curl -sS --fail-with-body`: no progress bar, but connection/TLS
# errors and HTTP errors (with the response body) are printed, and set -e stops
# the script instead of exiting silently.

image_path=$1

build_timestamp=$(date --iso-8601='seconds')
build_unix=$(date -d ${build_timestamp} +"%s")

output_family=$(basename ${image_path})

# Set these as envs before running, or put them in a .env file next to this
# script (KEY=value lines, `export` optional):
# export PKR_VAR_proxmox_hostname=""
# export PKR_VAR_proxmox_username=""
# export PKR_VAR_proxmox_token=""

# set -a exports every variable the file assigns, so plain KEY=value lines
# (such as a 1Password environment mount writes) reach packer too.
# -r, not -f: the 1Password mount is a named pipe, not a regular file.
env_file="$(dirname "$0")/.env"
if [[ -r "$env_file" ]]; then
  set -a
  source "$env_file"
  set +a
fi

if [[ -z "${PKR_VAR_proxmox_hostname:-}" ]]; then
  echo "PKR_VAR_proxmox_hostname isn't set"
  exit 1
fi

if [[ -z "${PKR_VAR_proxmox_username:-}" ]]; then
  echo "PKR_VAR_proxmox_username isn't set"
  exit 1
fi

if [[ -z "${PKR_VAR_proxmox_token:-}" ]]; then
  echo "PKR_VAR_proxmox_token isn't set"
  exit 1
fi

# Find the base images
image_family=$(head -n 1 ${image_path}/base-image-family)

if [[ -z "$image_family" ]]; then
  echo "${image_path}/base-image-family does not have a family on the first line"
  exit 1
fi

echo "Looking for VM Template Image with family ${image_family}"
raw_resources=$(curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/cluster/resources?type=vm -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}")
qemu_templates=$(echo ${raw_resources} | jq '.data[] | select(.type == "qemu" and .template == 1)')
image_family_templates=$(echo ${qemu_templates} | jq '. | select(.tags // "" | split(";") | any(. == "image") and any(. == "family-'${image_family}'"))')
image_family_templates_length=$(echo "${image_family_templates}" | jq -s '. | length')

if [[ "$image_family_templates_length" -eq 0 ]]; then
  echo "Did not find any VM Template images with family ${image_family}"
  exit 1
fi

echo "Found the following VM Templates for family ${image_family}:"

echo ${image_family_templates} | jq -s -r '(["NAME","TAGS","ID"] | (., map(length*"-"))), (.[] | [.name, .tags, .id]) | @tsv' | column -ts $'\t'
echo ""

# Find the lasted image in the base images
echo "Finding Latest Image in Family ${image_family}"
latest_image_raw=$(echo ${image_family_templates} | jq -s -r '.[] | select(.tags | split(";") | any(contains("latest")))')
latest_image_length=$(echo "${latest_image_raw}" | jq -s '. | length')

if [[ "$latest_image_length" -eq 0 ]]; then
  echo "Did not find any latest images, printing images in family"
  echo ${image_family_templates} | jq
  exit 1
elif [[ "$latest_image_length" -gt 1 ]]; then
  echo "Found multiple latest images, we are in a bad state, printing latest images"
  echo ${latest_image_raw} | jq
  exit 1
fi

echo "Found latest Image in Family ${image_family}: $(echo ${latest_image_raw} | jq '"\(.name) - \(.id)"')"

export PKR_VAR_clone_vm_id=$(echo ${latest_image_raw} | jq -r '.id | sub("^qemu/"; "")')

# Build the new image
if [ -f "${image_path}/ansible/requirements.yml" ]; then
  ansible-galaxy install -r ${image_path}/ansible/requirements.yml --force --keep-scm-meta
fi
(cd ${image_path} && packer init main.pkr.hcl && packer build -force -timestamp-ui main.pkr.hcl)

# TODO: during PRs we need the option to not continue and delete the created vm
#   since we don't want PRs to tag the VM as latest or add it to the family

# Remove latest tag from previously built images
echo "Removing latest tag from previously built images"
raw_resources=$(curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/cluster/resources?type=vm -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}")
qemu_templates=$(echo ${raw_resources} | jq '.data[] | select(.type == "qemu" and .template == 1)')
image_family_templates=$(echo ${qemu_templates} | jq '. | select(.tags // "" | split(";") | any(. == "image") and any(. == "family-'${output_family}'"))')
echo "${image_family_templates}" | jq -c '.' | while read resource; do
  vm_id=$(echo ${resource} | jq -r '.id | sub("^qemu/"; "")')
  proxmox_node=$(echo ${resource} | jq -r '.node')
  tags=$(echo ${resource} | jq -r '.tags | split(";") | del(.[] | select(. == "latest")) | join(";")')

  # TODO: only show curl output if not http 200
  curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${vm_id}/config -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" -H 'Content-Type: application/json' -X PUT -d '{"node": "'${proxmox_node}'", "vmid": '${vm_id}', "tags": "'${tags}'"}'
done
echo ""

# Name the new image and tag it with metadata
echo "Tagging and naming newest built image"
new_vm_id=$(jq -r '.builds[0].artifact_id' ${image_path}/packer-manifest.json)
resource=$(echo ${raw_resources} | jq '.data[] | select(.id == "qemu/'${new_vm_id}'")')

if [[ -z "$resource" ]]; then
  echo "Could not find newly built VM image"
  exit 1
fi

proxmox_node=$(echo ${resource} | jq -r '.node')
tags=$(echo ${resource} | jq -r '.tags | split(";") + ["image", "family-'${output_family}'", "latest", "build-date-'${build_timestamp//:/-}'"] | del(.[] | select(. == "packer")) | join(";")')

# TODO: only show curl output if not http 200
curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${new_vm_id}/config -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" -H 'Content-Type: application/json' -X PUT -d '{"node": "'${proxmox_node}'", "vmid": '${new_vm_id}', "tags": "'${tags}';latest", "name": "'${output_family}'-'${build_unix}'"}'
echo ""

# Fail-closed firewall on the template. Proxmox copies a VM's firewall config
# on clone, so a clone boots with ipfilter on and an empty ipset (only its
# MAC-derived link-local passes) until Terraform adds the VM's own ipset and
# options. Packer can only set the NIC `firewall` flag, so it's done here.
# Packer build VMs that clone this template stay unfiltered: their
# network_adapters don't set `firewall`, which overrides net0 to firewall=0.
echo "Enabling fail-closed firewall on the new image"
curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${new_vm_id}/firewall/options -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" -H 'Content-Type: application/json' -X PUT -d '{"enable": 1, "ipfilter": 1, "macfilter": 1}'
echo ""

net0=$(curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${new_vm_id}/config -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" | jq -r '.data.net0 // empty')
if [[ -z "$net0" ]]; then
  echo "New image ${new_vm_id} has no net0"
  exit 1
fi
net0_body=$(jq -n --arg net0 "$net0" '{net0: ($net0 | split(",") | map(select(startswith("firewall=") | not)) + ["firewall=1"] | join(","))}')
curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${new_vm_id}/config -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" -H 'Content-Type: application/json' -X PUT -d "${net0_body}"
echo ""

echo "Firewall options on the new image:"
curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${new_vm_id}/firewall/options -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" | jq -c '.data'

# Cleanup old previously built images, we only want to keep 5 including the one we just built
image_family_templates_with_unix_build=$(echo ${image_family_templates} | jq '.unix = (.name | capture(".*-(?<unix>[0-9]+$)") | .unix | tonumber)')
image_family_templates_to_clean=$(echo ${image_family_templates_with_unix_build} | jq -s '. | sort_by(.unix) | reverse | if length > 4 then .[4:] else empty end')
echo "${image_family_templates_to_clean}" | jq -c '.[]' | while read resource; do
  vm_name=$(echo ${resource} | jq -r '.name')
  vm_id=$(echo ${resource} | jq -r '.id | sub("^qemu/"; "")')
  proxmox_node=$(echo ${resource} | jq -r '.node')
  echo "Cleaning Old Image ${vm_name} - ${vm_id}"
  # TODO: only show curl output if not http 200
  curl -sS --fail-with-body https://${PKR_VAR_proxmox_hostname}:8006/api2/json/nodes/${proxmox_node}/qemu/${vm_id} -H "Authorization: PVEAPIToken=${PKR_VAR_proxmox_username}=${PKR_VAR_proxmox_token}" -H 'Content-Type: application/json' -X DELETE
done
