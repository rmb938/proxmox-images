#!/bin/bash
# Renders /etc/openbao/openbao.hcl from the template, filling in this node's FQDN.

set -exuo pipefail

fqdn=$(hostname -f)

sed -e "s|@FQDN@|${fqdn}|g" /etc/openbao/openbao.hcl.tmpl > /etc/openbao/openbao.hcl
chown root:openbao /etc/openbao/openbao.hcl
chmod 0640 /etc/openbao/openbao.hcl
