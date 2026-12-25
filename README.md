# proxmox-images

Packer automation to build VM Templates for Proxmox.

All image assume you start with a Ubuntu based system with cloud-init installed.

## Setup

The root base image (family `ubuntu-noble-lts-amd64`) is created from the latest
Ubuntu cloud image by `create-base-image.sh`. Copy it to a Proxmox node and run it as root:

```bash
apt install -y libguestfs-tools jq   # once, for virt-customize and jq
./create-base-image.sh
```

It downloads and verifies the cloud image, installs qemu-guest-agent, resets
cloud-init and machine-id (to prevent DHCP issues), creates an OVMF/q35 VM (CPU type
`host`, VirtIO RNG) with an EFI disk, cloud-init drive and imported disk, converts it to a template, and tags it
`latest` in the family. Re-run it to update the base to the current cloud image; the
5 newest templates are kept.

Settings can be overridden with environment variables: `STORAGE` (default
`freenas-nfs`), `BRIDGE` (`vmbr0v52`), `POOL` (`images`), `DISK_SIZE` (default `20G`, which
every image and VM clone inherits; set it empty to keep the cloud image's ~3.5G),
`EFIDISK_OPTS`, `FAMILY`, `IMAGE_BASE_URL`, `KEEP`.

The script refuses to template a VM with a pending `efidisk0` change (for example
Microsoft UEFI CA 2023 enrollment), since template disks are read-only and the change
could never be applied afterwards.

## Image Families

This system uses a concept called Image Families. It allows building multiple images
within the same family. See [GCP Image Families](https://cloud.google.com/compute/docs/images/image-management-best-practices#image_families) for details.

Anything deployed or downstream images can automatically use and find the latest 
image in the family.

Once a image is built it will get the `latest` label.

Up to 5 images total will be kept in the image family for easy rollback.

## Tags and Naming

VM Tempaltes will be named `${family}-${unix_timestamp}`. Do not change the name
or remove labels as it will cause the automation to get confused.

VM Templates will have the following tags

* `build-date-${date}` - This label automatically gets added to all images built
* `family-${family}` - Contains the name of the image family
* `image` - Label stating that this Template is an image
* `latest` - Dictates that this is the latest image

## Folder Structure and Configuration

All images should follow this structure

```
.
└── image_name/
    ├── base-image-family
    └── main.pkr.hcl
```

`image_name` - Is the name of the image family for this new image.

`base-image-family` - contains the name of the image family this image should build off of.

`main.pkr.hcl` - your packer configuration, must be named this.

### Packer Configuration

Your packer configuration should contain the following variables

```hcl
variable "proxmox_hostname" {
  type = string
}

variable "proxmox_username" {
  type = string
}

variable "proxmox_token" {
  type = string
}

variable "clone_vm_id" {
  type = number
}
```

And in your source

```hcl
source "proxmox-clone" "image_name" {
  username    = "${var.proxmox_username}"
  token       = "${var.proxmox_token}"
  proxmox_url = "https://${var.proxmox_hostname}:8006/api2/json"
  node        = "freenas-pm"
  pool        = "images"

  clone_vm_id = "${var.clone_vm_id}"
}
```

All templates go in the `images` pool: CI may only clone templates from that pool.

#### Scripts

The first provsioner for your build should be the following so things know they are
in a packer build. See script for details

```hcl
provisioner "shell" {
  script = "../scripts/provisioner-shell-image-packer.sh"
}
```

The last provisioner for your build should be the following to make sure all images
are in a clean state after building. See script for details

```hcl
provisioner "shell" {
  script = "../scripts/provisioner-shell-image-cleanup.sh"
}
```

## Run

Export the following environment variables, or put them in a `.env` file at the
repo root (`build-image.sh` loads it if present; `export` is optional there)

```bash
export PKR_VAR_proxmox_hostname=""
export PKR_VAR_proxmox_username=""
export PKR_VAR_proxmox_token=""
```

TODO: add env about not saving image if in a pr

Run the following replacing `${path_to_image}` with the folder your `main.pkr.hcl` is in.

```bash
./build-image.sh ${path_to_image}
```

Once your image is built you will see something similar to this in the Proxmox UI

![Proxmox Datacenter View showing built VM Templates with Tags](./assets/proxmox-ui-tags.png)
