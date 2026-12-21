"use strict";

const assert = require("node:assert/strict");
const { once } = require("node:events");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { catalogFiles, catalogRepo, git, tmp, variant } = require("../../catalog-server/test/helpers");
const { digest } = require("../../catalog-server/src/catalog");
const { BASE_MARK } = require("../../catalog-server/src/server");
const { createMirror } = require("./mirror");

const base = "/model-catalog/";
const site = "https://modelsphere.tech" + base;
const report = "models/m2/r.html";
const html = "<!doctype html><html><body>Measurement</body></html>\n";

test("the public mirror serves one complete catalog with its original commits", async (t) => {
  const repo = catalogRepo();
  const pages = tmp("mirror-pages-");
  t.after(() => {
    repo.rm();
    fs.rmSync(pages, { recursive: true, force: true });
  });
  fs.writeFileSync(path.join(pages, "index.html"), BASE_MARK);
  const first = repo.commit("2026-10-01T10:00:00Z", "catalog", { ...catalogFiles, [report]: "old" });
  const commit = repo.commit("2026-10-02T10:00:00Z", "update", { "models/m2/sglang-tp4.yaml": variant("sglang-tp4", "1.0.1"), [report]: html });
  const tip = repo.commit("2026-10-03T10:00:00Z", "docs", { "README.md": "README" });
  git(repo.dir, ["branch", "master", tip]);
  const server = await createMirror({ dir: repo.dir, pages });
  t.after(() => server.close());
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const origin = "http://127.0.0.1:" + server.address().port;
  const get = (rel, init) => fetch(origin + base + rel, init);
  assert.equal(git(repo.dir, ["symbolic-ref", "HEAD"]), "refs/heads/main");
  assert.equal((await (await fetch(origin + "/healthz")).json()).commit, tip);
  assert.equal((await (await get("api/v2/")).json()).write, false);
  assert.equal((await fetch(origin + "/index-v2.json")).status, 404);
  for (const route of ["", "models/m2/index.html"]) {
    const page = await get(route);
    assert.equal(page.headers.get("content-security-policy"), null);
    assert.equal(await page.text(), base);
  }
  const response = await get("index-v2.json");
  const index = await response.json();
  assert.equal(index.commit, commit);
  assert.equal(index.site, site);
  assert.equal(index.raw, site + "raw/");
  assert.equal(index.repo, catalogFiles["catalog.yaml"].repo);
  const headers = { "If-None-Match": response.headers.get("etag") };
  assert.equal((await get("index-v2.json", { headers })).status, 304);
  assert.equal((await get("index-v2.json", { headers: { "If-None-Match": JSON.stringify(tip) } })).status, 200);
  const v = index.models[0].variants.find((v) => v.id === "sglang-tp4");
  const history = (await (await get(v.history)).json()).revisions;
  assert.deepEqual(
    history.map((r) => r.commit),
    [commit, first],
  );
  for (const r of history) {
    const yaml = await get("raw/" + r.commit + "/" + v.path);
    assert.match(yaml.headers.get("content-type"), /^text\/plain/);
    assert.equal(digest(await yaml.bytes()), r.digest);
  }
  const pinned = "raw/" + commit + "/";
  const raw = await get(pinned + report);
  assert.equal(raw.headers.get("content-type"), "text/plain; charset=utf-8");
  assert.equal(raw.headers.get("x-content-type-options"), "nosniff");
  assert.match(raw.headers.get("cache-control"), /immutable/);
  assert.equal(await raw.text(), html);
  assert.equal((await get(pinned + report, { method: "HEAD" })).status, 200);
  const current = await get("models/m2/r%2ehtml?lang=en");
  assert.equal(current.headers.get("content-security-policy"), "sandbox allow-scripts allow-downloads");
  assert.match(current.headers.get("content-type"), /^text\/html/);
  assert.equal(await current.text(), html);

  for (const invalid of [
    "commit/" + commit,
    "blob/" + commit + "/catalog.yaml",
    "%62lob%2f" + commit + "/catalog.yaml",
    "api%2fv2%2fcatalog",
    "raw/master/" + v.path,
    "raw/" + commit.slice(0, 7) + "/" + report,
    pinned + "catalog.yaml",
    pinned + "models/m2/missing.html",
    pinned + "models/m2/secret.txt",
    pinned + "models/m2/nested/r.html",
  ])
    assert.equal((await get(invalid)).status, 404, invalid);
  assert.equal((await get(pinned + "models/..%2F..%2Fcatalog.yaml")).status, 400);
  assert.equal((await get("raw/%zz")).status, 400);
  assert.equal((await get("api/v2/init", { method: "POST" })).status, 405);
  assert.equal(repo.head(), tip);
});

test("an empty repository cannot become a public catalog", async (t) => {
  const repo = catalogRepo();
  t.after(repo.rm);
  await assert.rejects(createMirror({ dir: repo.dir }), /Missing catalog.yaml/);
});
