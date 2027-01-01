# pfSense integration ingest pipelines (vendored)

The `*.yml` files here are copied byte for byte from Elastic's pfSense integration, package version
1.25.5, at elastic/integrations commit `d3f5fa56c6d52bc4738516a27bf88f6b778ce1a5`:
`packages/pfsense/data_stream/log/elasticsearch/ingest_pipeline/`. They parse OPNsense logs as well as
pfSense ones.

They are licensed under the Elastic License 2.0 (`LICENSE-Elastic-2.0.txt`, copied from the same commit's
`licenses/Elastic-2.0.txt`), not under this repository's license.

Don't edit them. `elasticsearch-setup` PUTs each one as `logs-pfsense.log-1.25.5[-<file>]` and, as Fleet
does, replaces `{{ IngestPipeline "<file>" }}` with that name on the way. Our own settings (internal
networks, `event.dataset`) are in `pipeline-logs-pfsense.log-homelab.json`, which calls these.

To upgrade: copy the new version's files into a new `pfsense-<version>/` directory, check that each file's
git blob hash matches upstream (`git hash-object <file>` vs the `sha` from the GitHub contents API at the
pinned commit), delete the old directory, and bump `pfsense_version` in `elasticsearch-setup` and the
pipeline name in `pipeline-logs-pfsense.log-homelab.json`.
