# Build from the repository root after running deploy/aliyun/build-bundle.sh.
# Only this China mirror embeds data. Keep the general catalog-server image independent.
FROM node:24-slim AS web
WORKDIR /src
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY catalog.yaml ./
COPY asserts/ asserts/
COPY hack/lib/ hack/lib/
COPY server/ server/
COPY web/ web/
RUN npm run build:web

FROM node:24-slim AS dependencies
WORKDIR /app
COPY catalog-server/package.json catalog-server/package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund

FROM node:24-slim AS runtime
RUN apt-get update \
  && apt-get install -y --no-install-recommends git \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /app

# Import only the approved ref in an empty repo, never copy the checkout's .git.
# Neither the transport bundle nor the builder's credentials go into the final stage.
FROM runtime AS history
ARG CATALOG_BUNDLE=dist/aliyun/catalog.bundle
COPY ${CATALOG_BUNDLE} /tmp/catalog.bundle
ARG CATALOG_REVISION
RUN git init --quiet --bare --initial-branch=master catalog.git \
  && cd catalog.git \
  && git bundle verify /tmp/catalog.bundle \
  && test "$(git bundle list-heads /tmp/catalog.bundle)" = "$CATALOG_REVISION refs/heads/master" \
  && git -c fetch.fsckObjects=true fetch --quiet --no-tags --no-write-fetch-head /tmp/catalog.bundle refs/heads/master:refs/heads/master \
  && test "$(git rev-parse HEAD)" = "$CATALOG_REVISION" \
  && git fsck --connectivity-only --no-dangling

FROM runtime
COPY --from=dependencies /app/node_modules/ catalog-server/node_modules/
COPY catalog-server/package.json catalog-server/
COPY catalog-server/src/ catalog-server/src/
COPY --from=web /src/dist/web/ web/
COPY deploy/aliyun/mirror.js deploy/aliyun/
USER node
ENV NODE_ENV=production
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s \
  CMD ["node", "-e", "fetch('http://127.0.0.1:8000/healthz').then(r=>r.json()).then(x=>process.exit(x.commit===process.env.CATALOG_REVISION && !x.problem ? 0:1))"]
CMD ["node", "deploy/aliyun/mirror.js"]

# Keep changing history and metadata last, so data-only builds can reuse app layers.
COPY --from=history --chown=node:node /app/catalog.git/ catalog.git/
ARG CATALOG_REVISION
ENV CATALOG_REVISION=${CATALOG_REVISION}
LABEL org.opencontainers.image.revision=${CATALOG_REVISION}
