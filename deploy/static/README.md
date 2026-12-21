# Static catalog trial

This branch uses the existing Pages build and publishes a data-only image. The original Pages and catalog-server workflows stay unchanged. Only pushes to `cattan0710-tech/model-catalog:test/catalog-static` can update the ACR test tags. Configure the fork's Actions secrets `ACR_USERNAME` and `ACR_PASSWORD` for the Beijing personal registry. Optional `ACR_REGISTRY` is the hostname only. Ensure `ct-modelsphere/catalog-mirror` exists or that the account can create it.

The image has `:develop` and `:sha-<full fork commit>` tags. The files are platform independent. Pull with `--platform linux/amd64` and use `docker create` with a placeholder command and `docker cp` to read `/catalog/.` without starting the container. The website image has its own release process and credentials.

With a full, clean checkout and Node 24, run the following from the root.

```sh
npm ci
npm run validate:schema
npm run build:site
python3 deploy/static/export.py
mkdir -p dist/static
tar -C site -cf dist/static/catalog.tar .
docker build --platform linux/amd64 --build-arg REVISION="$(git rev-parse HEAD)" \
  -f deploy/static/Dockerfile -t catalog-data:test dist/static
```

`manifest.json` records the build revision, the data commit from the index, and the SHA-256 of every other file. Verify it before switching the served directory. Current and deleted variant histories supply the YAML revisions. Reports use the index commit, including prior data snapshots. Deduplication uses hard links. Serve `raw/` as plain text with `nosniff` and sandbox standalone HTML reports. Keep the original GitHub repository links. Do not use this workflow with private history.
