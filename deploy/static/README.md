# Static data for modelsphere.tech

The [catalog-mirror workflow](../../.github/workflows/catalog-mirror.yml) consumes the `github-pages` artifact from a successful upstream `pages` run on `master`. It checks out that run's commit with full history and augments a private copy of the site. The GitHub Pages deployment is unchanged. The website serves the resulting files through its existing Nginx container.

## Publication

The workflow publishes `docker.io/4pdosc/catalog-mirror:production` and `:production-sha-<full source SHA>` for linux/amd64 and linux/arm64 using the ModelSphere organization secrets `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN`. PRs and forks cannot publish. Superseded builds skip publication. To regenerate an expired artifact, run the existing Pages workflow on `master`.

The same tags can be pulled from `modelsphere.tencentcloudcr.com/4pdosc/catalog-mirror` or `harbor.4pd.io/hardcore-tech/catalog-mirror` after external replication. Check the expected revision before using a replica. The website image is released independently.

## Data contract

- This is a data-only image. Use `docker create <image> /unused` and `docker cp <container>:/catalog/. <directory>` to extract the files, then remove the temporary container. No Git repository, server process or host updater is included.
- `manifest.json` records the source revision, the latest catalog data commit, and SHA-256 checksums of every other file. Verify these before switching the website's read-only mount to the new release.
- Serve the directory at `/model-catalog/`. Recipe files under `raw/<commit>/models/…` use the commit in each history entry, including retired variants. Report URLs use the selected index's data commit. Identical files share storage via hard links. Only use this export with public history.
- Serve `raw/` as plain text with `nosniff` and sandbox directly rendered HTML reports. The canonical repository links still point to GitHub.

## Local check

From a full checkout with Node 24, Python 3 and Docker, run:

```sh
npm ci
npm run build:site
python3 deploy/static/export.py
mkdir -p dist/static
tar -C site -cf dist/static/catalog.tar .
docker build --build-arg REVISION="$(git rev-parse HEAD)" \
  -f deploy/static/Dockerfile -t catalog-data:test dist/static
```
