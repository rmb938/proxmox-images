# ubuntu-noble-lts-amd64-elasticsearch

Single-node Elasticsearch 9.x for `elasticsearch.us-homelab1.hl.rmb938.me`, the log store
every host's fluent-bit writes to. Replaces `ansible_elasticsearch`. The VM is created by the
desktop-applied `sensitive/` root in `tf_proxmox` (pool `sensitive`, data disk for
`/var/lib/elasticsearch`).

## Boot

Nothing VM-specific is baked in. On every boot (cloud-init per-boot):

1. `00_hostname_env.sh`: `HOSTNAME` = `hostname -f` in the systemd environment.
2. `98_custom_per_boot.sh` runs `custom-per-boot/`:
   - `00_format_mount.sh`: LVM + XFS on the second disk (`scsi1`), created on first boot,
     mounted at `/var/lib/elasticsearch`.
   - `10_keystore.sh`: creates `/etc/elasticsearch/elasticsearch.keystore` on first boot.
3. `99_elasticsearch.sh`: starts `elasticsearch.service`, which pulls in
   `elasticsearch-step-certs.service` (first boot only: step cert for `${HOSTNAME}` via the
   RA's ACME http-01, into `/etc/elasticsearch/certs/`). An hourly cron rekeys it against
   step-ca; Elasticsearch reloads the files by itself.

   It also starts `elasticsearch-setup.service` (below).

All three units restart forever until their dependencies are reachable.

## Setup (every boot)

`elasticsearch-setup.service` runs `/usr/local/sbin/elasticsearch-setup` after Elasticsearch
is up; it fails and retries every 30 s until Elasticsearch answers. Every step is idempotent:

1. If `/etc/elasticsearch/elastic_password` (root:elasticsearch 0640) is missing,
   `elasticsearch-reset-password` sets a new `elastic` password and writes it there. That covers
   first boot and a new root disk on an old data disk. If the cluster rejects the password
   (HTTP 401), the file is removed and the next try resets it.
2. PUTs the bodies in `/usr/local/share/elasticsearch-setup/`:
   - ILM policy `fluent-bit-logs`: rollover at 30 days or 50 GB per primary shard, delete after
     365 days.
   - Index template `fluent-bit-logs` (data stream): logsdb, `best_compression`, 1 shard,
     0 replicas, 2000 fields, `ignore_malformed: true` (logsdb's default, set explicitly: a
     field of the wrong type is skipped and listed in `_ignored` rather than the doc being
     rejected; object-vs-value clashes are still rejected).
   - Role `fluent-bit` (`auto_configure` + `create_doc` on `fluent-bit-logs`) and user
     `fluent-bit`, password `fluent-bit`. The writer credential is public on purpose: logging
     must not depend on OpenBao, and the role can only add docs.

Use the `elastic` password from the file on the node; don't copy it elsewhere.

## Config

- `discovery.type: single-node`; transport on `127.0.0.1` only (no transport TLS).
- HTTP on `0.0.0.0:9200`, TLS with the step cert. Who may connect is the Proxmox firewall's job
  (`tf_proxmox`).
- Heap: Elasticsearch's default automatic sizing from the VM's RAM.
- The package's install-time security auto-configuration (CA, keystores, elastic password hash)
  is removed in the image, since every clone would share it.
- Logs: the JSON (Elastic Common Schema) logs in `/var/log/elasticsearch/` (server,
  deprecation, indexing/search slow logs, ES|QL query log) go to fluent-bit with
  `service.name: elasticsearch.service`.

## Upgrades

The package is pinned (`elasticsearch_version` in `ansible/site.yaml`) and held. Upgrade by
bumping it and rebuilding the image. Elastic's signing key is checked by its sha256 in the role;
if that ever changes, re-check the fingerprint against Elastic's docs first.
