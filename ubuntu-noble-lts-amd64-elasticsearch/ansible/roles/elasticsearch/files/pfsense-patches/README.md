# Patches to Elastic's pfSense integration pipelines

The image build downloads Elastic's pfSense integration (`elastic_pfsense_version` in
`ansible/site.yaml`, pinned by sha256 and checked against Elastic's signature), keeps its
`data_stream/log/elasticsearch/ingest_pipeline/*.yml`, then applies every
`<elastic_pfsense_version>/*.patch` here in name order, with
`patch --forward --fuzz=0 -p1` from the pipelines directory. Any hunk that doesn't apply exactly
fails the build, so a patch that upstream has made wrong is caught there, not in production.

There are no patches yet. To add one, unpack the pinned zip, copy its `ingest_pipeline/` to
`a/` and `b/`, edit under `b/`, and run `diff -ru a b > <version>/NN-what.patch`. Say why in
the patch's header (text before the first `---` line is ignored by `patch`).

On an upgrade, move the patches to the new version's directory. Drop any that upstream has made
unneeded; refresh any that no longer apply.

Don't patch the `{{ IngestPipeline "<file>" }}` references. `elasticsearch-setup` renders those
at PUT time, as Fleet does.
