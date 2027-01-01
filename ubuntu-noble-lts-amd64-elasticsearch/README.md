# ubuntu-noble-lts-amd64-elasticsearch

Single-node Elasticsearch 9.x and Kibana for `elasticsearch.us-homelab1.hl.rmb938.me`, the
log store every host's fluent-bit writes to. Replaces `ansible_elasticsearch`. The VM is
created by the desktop-applied `sensitive/` root in `tf_proxmox` (pool `sensitive`, data disk
for `/var/lib/kibana` and `/var/lib/elasticsearch`).

## Boot

Nothing VM-specific is baked in. On every boot (cloud-init per-boot):

1. `00_hostname_env.sh`: `HOSTNAME` = `hostname -f` in the systemd environment.
2. `98_custom_per_boot.sh` runs `custom-per-boot/`:
   - `00_format_mount.sh`: LVM + XFS on the second disk (`scsi1`), created on first boot:
     a 1 GiB LV at `/var/lib/kibana`, then the rest at `/var/lib/elasticsearch`.
   - `10_keystore.sh`: creates `/etc/elasticsearch/elasticsearch.keystore` on first boot.
   - `20_kibana.sh`: builds Kibana's keystore (below).
   - `30_opnsense_syslog.sh`: the file realm user `opnsense-syslog` and its password (see
     "OPNsense syslog input").
3. `99_elasticsearch.sh`: starts `elasticsearch.service`, which pulls in
   `elasticsearch-step-certs.service` (first boot only: step cert for `${HOSTNAME}` via the
   RA's ACME http-01, into `/etc/elasticsearch/certs/`). An hourly cron rekeys it against
   step-ca; Elasticsearch reloads the files by itself.

   It also starts `elasticsearch-setup.service` (below).
4. `99_kibana.sh`: starts `kibana.service`, which pulls in `kibana-step-certs.service` (its
   own step cert for the same name, after Elasticsearch's since both use :80 for http-01). An
   hourly cron (`kibana-cert-rekey`) rekeys it and restarts Kibana when it changed.
5. `99_opnsense_syslog.sh`: starts `fluent-bit-opnsense.service`, which pulls in
   `fluent-bit-opnsense-step-certs.service` (its own step cert for the same name, after
   Kibana's). An hourly cron (`fluent-bit-opnsense-cert-rekey`) rekeys it and restarts the
   service when it changed.

All these units restart forever until their dependencies are reachable.

## Kibana

`https://elasticsearch.us-homelab1.hl.rmb938.me:5601`; log in as `elastic`. `kibana.yml` is
static (`${HOSTNAME}` from the systemd environment); the secrets are in
`/etc/kibana/kibana.keystore`, which `20_kibana.sh` builds anew on every boot from:

- `/etc/kibana/service_account_token` (root disk): a file-based `elastic/kibana` service
  account token, created with `elasticsearch-service-tokens` when the file is missing (so a new
  root disk gets a new token; Elasticsearch keeps it in `/etc/elasticsearch/service_tokens`).
- `/var/lib/kibana/encryption-keys` (data disk): from `kibana-encryption-keys generate` on
  first boot. On the data disk so encrypted saved objects (rules, connectors) and sessions
  survive an image rebuild.

Kibana logs to stdout, so journald ships them (`service.name: kibana.service`). Telemetry is
off.

## Setup (every boot)

`elasticsearch-setup.service` runs `/usr/local/sbin/elasticsearch-setup` after Elasticsearch
is up; it fails and retries every 30 s until Elasticsearch answers. Every step is idempotent:

1. If `/etc/elasticsearch/elastic_password` (root:elasticsearch 0640) is missing,
   `elasticsearch-reset-password` sets a new `elastic` password and writes it there. That covers
   first boot and a new root disk on an old data disk. If the cluster rejects the password
   (HTTP 401), it only retries: Elasticsearch also answers 401 for a minute after a restart.
   A 401 that never stops (the setup unit keeps restarting) means the file doesn't match the
   data disk, e.g. a new data disk under an old root disk: remove the file and the next try
   resets the password.
2. PUTs the bodies in `/usr/local/share/elasticsearch-setup/`:
   - ILM policy `logs-homelab`: rollover at 30 days or 50 GB per primary shard, delete after
     365 days.
   - Component template `logs@custom`: the hook in Elasticsearch's built-in `logs` index
     template (`logs-*-*`) for our settings: ILM policy `logs-homelab` (the built-in `logs`
     policy never deletes), 0 replicas (one node), 2000 fields.
   - The **commands stream** (`logs-fluentbit.commands-*`, the redacted command lines users run;
     see "Commands data stream" below): ILM policy `logs-homelab-commands` (rollover at 7 days
     or 50 GB, delete 90 days after rollover, so docs are kept 90–97 days), component template
     `logs-fluentbit.commands@custom` (sets that policy) and index template
     `logs-fluentbit.commands` (priority 200).
   - The **OPNsense firewall stream** (`logs-pfsense.log-*`; see "OPNsense data streams"
     below): Elastic's pfSense integration ingest pipelines `logs-pfsense.log-1.25.5[-<part>]`,
     our pipeline `logs-pfsense.log-homelab` in front of them, component template
     `logs-pfsense.log@custom` (sets it as `index.default_pipeline`) and index template
     `logs-pfsense.log` (priority 200).
   - Role `opnsense-syslog` (`auto_configure` + `create_doc` on `logs-pfsense.log-us_homelab1.hl`
     and `logs-opnsense.audit-us_homelab1.hl`). Not part of the public `fluent-bit` role, so
     other hosts can't add fake firewall or audit entries; only the file realm user
     `opnsense-syslog` on this host has it (see "OPNsense syslog input").
   - Role `fluent-bit` (`auto_configure` + `create_doc` on `logs-fluentbit-us_homelab1.hl` and
     `logs-fluentbit.*-us_homelab1.hl`: the main stream plus any homelab dataset under
     `fluentbit.`, e.g. `fluentbit.commands`, so a new dataset needs no image rebuild).
     The writer credential is public on purpose: logging must not depend on OpenBao, and the
     role can only add docs to the homelab's own streams (any host can append to any of them,
     but none can read or delete). The namespace is fixed so it can't write to another site's
     streams; another site would get its own user and role.
3. Deletes the native `fluent-bit` user that older images created (404 = already gone).

The user `fluent-bit` (password `fluent-bit`, role `fluent-bit`) is in the **file realm**
(`/etc/elasticsearch/users` + `users_roles`, written at image build by `elasticsearch-users`),
not the native one: Elasticsearch lets any native user change its own password whatever its
role, so with a public password anyone who reaches 9200 could lock every host out of logging.
The API can't change a file realm password. Check after a rebuild (as root, `sudo -i`):

```sh
es="https://$(hostname -f):9200"
fb=(-s -u fluent-bit:fluent-bit --cacert /usr/local/share/ca-certificates/smallstep-homelab-prod.crt)
# Writes work: 201
curl "${fb[@]}" -o /dev/null -w '%{http_code}\n' -H 'Content-Type: application/json' \
  -X POST "${es}/logs-fluentbit-us_homelab1.hl/_doc" \
  -d "{\"@timestamp\":\"$(date -u +%FT%TZ)\",\"message\":\"file realm test\"}"
# Reads: 403
curl "${fb[@]}" -o /dev/null -w '%{http_code}\n' "${es}/logs-fluentbit-us_homelab1.hl/_search"
# Own password change: refused (403)
curl "${fb[@]}" -o /dev/null -w '%{http_code}\n' -H 'Content-Type: application/json' \
  -X POST "${es}/_security/user/fluent-bit/_password" -d '{"password":"changed-test"}'
# Realm: "authentication_realm":{"name":"default_file","type":"file"}
curl "${fb[@]}" "${es}/_security/_authenticate"
# No native user left: 404 (as elastic, password through a pipe, not argv; needs root)
curl -s -o /dev/null -w '%{http_code}\n' --cacert /usr/local/share/ca-certificates/smallstep-homelab-prod.crt \
  --config <(printf 'user = "elastic:%s"\n' "$(</etc/elasticsearch/elastic_password)") \
  "${es}/_security/user/fluent-bit"
```

Use the `elastic` password from the file on the node; don't copy it elsewhere.

An hourly cron (`elasticsearch-single-node-replicas`) sets `number_of_replicas: 0` on any
index with an unassigned replica. With one node a replica can never be placed, and some
indices that Kibana makes itself (e.g. Security's `.kibana-threat-intel-sources`,
`.threat-intel-indicators`, `.kibana-threat-reports`) come with one, which turns the cluster
yellow. So up to an hour after Kibana first starts, yellow is expected.

## Logs data stream

Every homelab host's fluent-bit writes to the data stream `logs-fluentbit-us_homelab1.hl`
(`logs-<dataset>-<namespace>`, namespace = `<region>.<provider>` like the hostnames, with `-`
as `_`; set by ansible-bootstrap-role's `cloud_region` / `cloud_provider`, which also become the
`cloud.region` / `cloud.provider` fields). Search all sites with `logs-*`, all of the homelab
with `logs-*-*.hl`. The name puts the built-in `logs` index template to work instead of one of
our own. From it: logsdb mode,
`best_compression`, `ignore_malformed` and `ignore_dynamic_beyond_limit` (a field of the wrong
type, or past the field limit, is skipped and listed in `_ignored` instead of the doc being
rejected), `@timestamp` set at ingest if missing, and the **failure store**: docs that still
fail (e.g. an object-vs-value mapping clash) go to `<stream>::failures`
instead of being dropped. Kibana's Data Set Quality page shows both (degraded and failed docs).
`action.auto_create_index` allows `logs-*-*`, so the first write creates the stream.

## OPNsense data streams

OPNsense sends its syslog here over TLS, to `fluent-bit-opnsense` on this host (see "OPNsense
syslog input"), which routes by program:

- `filterlog` (firewall rule hits) → `logs-pfsense.log-us_homelab1.hl`, with the raw syslog line
  in `message`. Its index template sets `index.default_pipeline` to `logs-pfsense.log-homelab`,
  which sets `event.module` / `event.dataset` and the internal networks for
  `network.direction` (RFC 1918 + ULA, and our HE IPv6 /48), runs Elastic's pfSense pipeline
  (it parses OPNsense too: ECS `source.*`, `destination.*`, `event.action` pass/block,
  `rule.id`, `observer.ingress.interface.name`, ...), then the built-in `logs@default-pipeline`
  that the template's own setting replaces. Elastic's pipeline drops lines from programs it
  doesn't know, so only send it those.
  The image build downloads the integration from Elastic's package registry
  (`https://epr.elastic.co/epr/pfsense/pfsense-<version>.zip`, what Fleet installs). It pins
  the zip by sha256 and checks Elastic's signature (`.zip.sig`, the same key as the apt repo),
  then applies our patches, if any (`ansible/roles/elasticsearch/files/pfsense-patches/`, no
  fuzz: a patch that no longer applies fails the build). It keeps only the pipelines and the
  license (**Elastic License 2.0**), in `/usr/local/share/elasticsearch-setup/pfsense-<version>/`.
  To upgrade, bump `elastic_pfsense_version` + `elastic_pfsense_sha256` in `ansible/site.yaml`.
  The geoip processors tag every doc `_geoip_database_unavailable_*`: the geoip downloader is
  off (`ingest.geoip.downloader.enabled: false`), so there are no databases. Harmless.
- `audit` (OPNsense's own audit log) → `logs-opnsense.audit-us_homelab1.hl`, fields from the
  RFC 5424 header only (`log.syslog.*`, `host.name`, `message`, the raw line in
  `event.original`). The built-in `logs` template and `logs@custom` cover it; nothing here.

Both use ILM policy `logs-homelab` (365 days) and the failure store, like the main stream. Only
role `opnsense-syslog` can write to them (see Setup).

## OPNsense syslog input

A second fluent-bit, `fluent-bit-opnsense.service` (same binary as the host's, config in
`/etc/fluent-bit-opnsense/`), not the host's own: the host's es output and filters match every
tag, so OPNsense's lines would also land in the public `logs-fluentbit` stream, stamped with
this VM's `host.name`. It runs as a systemd `DynamicUser` with no capabilities.

- **Input:** `syslog`, TCP **6514** with TLS (RFC 5425), newline framing (what syslog-ng's
  `network()` sends over TLS), RFC 5424 lines. Server cert: its own step cert for `${HOSTNAME}`
  in `/etc/fluent-bit-opnsense/certs/` (root-only; the service gets it through
  `LoadCredential`). The client must present a cert that chains to the step-ca root
  (`tls.verify_client_cert`); OPNsense uses its ACME cert from step-ca. Any step-ca cert
  passes, so the VM firewall (6514 from OPNsense only, in `tf_proxmox`) is what limits who can
  send. OPNsense's syslog-ng sends only its leaf cert (no intermediate), so `tls.ca_file` is
  `certs/client-ca.crt` = step root + the intermediate(s) from fluent-bit-opnsense's own step
  cert, written by `fluent-bit-opnsense-client-ca` after each new cert or rekey.
- **Routing:** only programs `filterlog` and `audit` are kept (others are dropped), then
  `rewrite_tag` → `opnsense.filterlog` / `opnsense.audit`. `opnsense.lua` builds each record:
  filterlog = the raw line in `message` (for the pfSense pipeline), audit = the fields
  above. Both also get `host.name` (OPNsense's hostname from the header), `service.name` (the
  program) and `cloud.*`, like the host fluent-bit's docs, so Kibana shows them the same way.
  Both set the record time from the line's RFC 3339 timestamp, with or without fractional
  seconds (fluent-bit's own parser needs them).
- **Outputs:** one es output per stream, as user `opnsense-syslog`, otherwise the host's es
  output settings (retry forever, drop permanent 4xx). Buffering is in memory: if
  Elasticsearch is down long enough to fill it, the input pauses and OPNsense's syslog-ng
  queues (and at its limit drops) lines.
- **User:** `opnsense-syslog` (role `opnsense-syslog`) in the **file realm**, like `fluent-bit`,
  but with a random password that `30_opnsense_syslog.sh` makes on first boot (and on any boot
  where the password file or the user is missing). It never leaves the VM:
  `/etc/fluent-bit-opnsense/es.env` (root 0600), read by systemd as the unit's
  `EnvironmentFile`. Both files are on the root disk, so a new root disk gets a new password.
- **Metrics:** `http://<host>:2021/api/v2/metrics/prometheus` (the host's fluent-bit has 2020),
  e.g. `fluentbit_output_dropped_records_total{name="elasticsearch-pfsense"}`. Not scraped yet.

Check after a rebuild (as root, `sudo -i`):

```sh
systemctl status fluent-bit-opnsense-step-certs.service fluent-bit-opnsense.service
ss -tlnp | grep -E ':(6514|2021) '
# Realm "default_file", roles ["opnsense-syslog"]; password through a pipe, not argv
curl -s --cacert /usr/local/share/ca-certificates/smallstep-homelab-prod.crt \
  --config <(printf 'user = "opnsense-syslog:%s"\n' "$(sed -n 's/^ES_PASSWORD=//p' /etc/fluent-bit-opnsense/es.env)") \
  "https://$(hostname -f):9200/_security/_authenticate"
# No client cert: the handshake fails ("peer did not return a certificate" in the journal)
openssl s_client -connect "$(hostname -f):6514" -CAfile /usr/local/share/ca-certificates/smallstep-homelab-prod.crt </dev/null
# Client CA bundle: 2 certs (root + intermediate)
grep -c 'BEGIN CERTIFICATE' /etc/fluent-bit-opnsense/certs/client-ca.crt
journalctl -u fluent-bit-opnsense -n 20
```

## Commands data stream

`logs-fluentbit.commands-us_homelab1.hl` will hold the command lines users run (audit `EXECVE`
records, arguments redacted on the host by ansible-bootstrap-role's fluent-bit lua), apart from
the main stream so it can have shorter retention (90 days) and tighter read access. Only
`elastic` can read it; Claude's read-only key covers `logs-fluentbit-*`, which doesn't match it.
Until ansible-bootstrap-role ships to it, the stream doesn't exist (the template is ready, the
first write creates it).

Its index template `logs-fluentbit.commands` copies the built-in `logs` template's
`composed_of` (`logs@mappings`, `logs@settings`, `logs@custom`, `ecs@mappings`, as of 9.6.0)
and adds `logs-fluentbit.commands@custom` last, so its ILM policy wins. Logsdb mode comes from
the stream name (`logs-*-*`), the failure store from `logs@settings`, so it behaves like the
main stream. After an Elasticsearch upgrade, compare with
`GET _index_template/logs` and update the list if the built-in one changed.

Check after a rebuild (as root, `sudo -i`; elastic password through a pipe, as above):

```sh
es="https://$(hostname -f):9200"
ca=(--cacert /usr/local/share/ca-certificates/smallstep-homelab-prod.crt)
# Settings a new backing index would get: lifecycle logs-homelab-commands, mode logsdb,
# failure_store enabled true
curl -s "${ca[@]}" -X POST \
  --config <(printf 'user = "elastic:%s"\n' "$(</etc/elasticsearch/elastic_password)") \
  "${es}/_index_template/_simulate_index/logs-fluentbit.commands-us_homelab1.hl?filter_path=template.settings.index.lifecycle,template.settings.index.mode,template.data_stream_options&pretty"
# fluent-bit may write to it: "has_all_requested" : true
curl -s "${ca[@]}" -u fluent-bit:fluent-bit -H 'Content-Type: application/json' \
  "${es}/_security/user/_has_privileges?filter_path=has_all_requested&pretty" \
  -d '{"index":[{"names":["logs-fluentbit.commands-us_homelab1.hl"],"privileges":["create_doc","auto_configure"]}]}'
```

## Config

- `discovery.type: single-node`; transport on `127.0.0.1` only (no transport TLS).
- HTTP on `0.0.0.0:9200`, TLS with the step cert. Who may connect is the Proxmox firewall's job
  (`tf_proxmox`).
- Heap: Elasticsearch's default automatic sizing from the VM's RAM.
- The package's install-time security auto-configuration (CA, keystores, elastic password hash)
  is removed in the image, since every clone would share it.
- Logs: the JSON (Elastic Common Schema) logs in `/var/log/elasticsearch/` (server,
  deprecation, indexing/search slow logs, ES|QL query log) go to fluent-bit with
  `service.name: elasticsearch.service`. The service runs with `UMask=0027`, so they're 0640.

## Upgrades

Both packages are pinned to the same version (`elasticsearch_version` in `ansible/site.yaml`)
and held. Upgrade by bumping it and rebuilding the image. Elastic's signing key is checked by its sha256 in the role;
if that ever changes, re-check the fingerprint against Elastic's docs first.
