"use strict";
// The mirror image contains one immutable public catalog. Keep the standalone
// catalog-server's API, image and repository settings independent of this mirror.
const http = require("node:http");
const { Repo, text } = require("../../catalog-server/src/git");
const { Store } = require("../../catalog-server/src/store");
const { createServer } = require("../../catalog-server/src/server");
const { digest } = require("../../catalog-server/src/catalog");

const BASE = "/model-catalog/";
const SITE = "https://modelsphere.tech" + BASE;
const RAW = /^raw\/([0-9a-f]{40})\/(models\/[a-z0-9][a-z0-9._-]*\/[A-Za-z0-9][A-Za-z0-9._-]*\.(?:yaml|html))$/;

async function createMirror({ dir = "/app/catalog.git", pages = "/app/web" } = {}) {
  // Repo.open sets HEAD, which would write into the read-only image.
  if (text(dir, ["rev-parse", "--is-bare-repository", "--is-shallow-repository"]) !== "true\nfalse") {
    throw new Error("The mirror requires a bare repository with full history");
  }
  const repo = new Repo({ dir, branch: "master" });
  const store = await new Store({ repo }).start();
  const snap = store.snapshot;
  if (!snap.tree.has("catalog.yaml") || !snap.index.models.length) throw new Error("Missing catalog.yaml or no published models on master");

  // Each image carries one snapshot. Only the advertised site and raw URLs change.
  const index = JSON.stringify({ ...snap.index, site: SITE, raw: SITE + "raw/" }, null, 2) + "\n";
  const etag = JSON.stringify(digest(index));
  const catalog = createServer({ store, base: BASE, pages });

  return http.createServer((req, res) => {
    if (req.method !== "GET" && req.method !== "HEAD") return res.writeHead(405, { Allow: "GET, HEAD" }).end();
    // Use the catalog server's URL decoding before applying the route restrictions.
    let path;
    try {
      path = decodeURIComponent(new URL(req.url, "http://catalog").pathname);
    } catch {
      return res.writeHead(400).end();
    }
    if (path.includes("\0") || path.split("/").includes("..")) return res.writeHead(400).end();
    if (path.startsWith(BASE)) {
      const rel = path.slice(BASE.length);
      if (/^(?:api|commit|blob)\//.test(rel) && !/^api\/v2\/?$/.test(rel)) return res.writeHead(404).end();
      if (rel === "index-v2.json") {
        res.setHeader("Access-Control-Allow-Origin", "*");
        res.setHeader("Access-Control-Expose-Headers", "ETag");
        res.setHeader("ETag", etag);
        res.setHeader("Cache-Control", "no-cache");
        if (req.headers["if-none-match"] === etag) return res.writeHead(304).end();
        return res.writeHead(200, { "Content-Type": "application/json" }).end(index);
      }
      if (rel.startsWith("raw/")) {
        // The internal blob handler serves exact Git bytes as immutable text.
        const raw = RAW.exec(rel);
        if (!raw) return res.writeHead(404).end();
        req.url = BASE + "blob/" + raw[1] + "/" + raw[2];
        res.setHeader("X-Content-Type-Options", "nosniff");
      } else if (/^models\/[^/]+\/[^/]+\.html$/.test(rel) && !rel.endsWith("/index.html")) {
        // Standalone reports may run charts without inheriting the portal's origin.
        res.setHeader("Content-Security-Policy", "sandbox allow-scripts allow-downloads");
      }
    }
    catalog.emit("request", req, res);
  });
}

if (require.main === module) {
  createMirror()
    .then((server) => {
      server.listen(8000, "0.0.0.0", () => console.log("Serving " + SITE + " on port 8000"));
      for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => server.close());
    })
    .catch((error) => {
      console.error(error.message);
      process.exitCode = 1;
    });
}

module.exports = { createMirror };
