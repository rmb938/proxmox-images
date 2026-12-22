#!/bin/bash
# Creates this VM's Elasticsearch keystore (and so its keystore.seed) on first boot.
# The image ships without one: the package's install-time keystore holds secrets every
# clone would share (see the role's "Remove the package's security auto-configuration").

set -exuo pipefail

keystore=/etc/elasticsearch/elasticsearch.keystore

if [[ ! -f "${keystore}" ]]; then
  ES_PATH_CONF=/etc/elasticsearch /usr/share/elasticsearch/bin/elasticsearch-keystore create
fi

chown root:elasticsearch "${keystore}"
chmod 0660 "${keystore}"
