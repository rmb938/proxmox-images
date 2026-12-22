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

Both units restart forever until their dependencies are reachable.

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
