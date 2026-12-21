#!/usr/bin/env python3
"""Deploy the public read-only mirror from a single ACR image. Run on the Docker host."""
import argparse
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.request
from urllib.parse import quote

REGISTRY = os.getenv("ACR_REGISTRY", "crpi-m351n5ri6g6oankf.cn-beijing.personal.cr.aliyuncs.com")
PREFIX = f"{REGISTRY}/ct-modelsphere"
STATE = Path(os.getenv("CATALOG_STATE_DIR", "/var/lib/modelsphere-catalog-mirror")).resolve()
PORT = int(os.getenv("CATALOG_PORT", "18081"))
NAME = os.getenv("CATALOG_CONTAINER", "modelsphere-catalog-mirror")
PROBE = NAME + "-check"
PREVIOUS = NAME + "-previous"
OWNER = "tech.modelsphere.catalog-mirror"
LABEL = "org.opencontainers.image.revision"
RECORD = STATE / "current.json"
BASE = "/model-catalog/"
SITE = "https://modelsphere.tech" + BASE
HTTP = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def command(*args):
    return subprocess.check_output(args, text=True, timeout=600).strip()


def docker(*args):
    return command("docker", *args)


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def image(ref):
    # Resolve once. A concurrent pull must not change what we validate and deploy.
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", ref):
        docker("pull", ref)
    info = json.loads(docker("image", "inspect", ref))[0]
    rev = (info["Config"].get("Labels") or {}).get(LABEL, "")
    require(re.fullmatch("[0-9a-f]{40}", rev), f"Missing Git revision on {ref}")
    pinned = re.search(r":production-sha-([0-9a-f]{40})$", ref)
    require(not pinned or pinned.group(1) == rev, f"Revision label disagrees with {ref}")
    return info["Id"], rev


def container(name):
    found = docker("ps", "-aq", "--no-trunc", "--filter", f"name=^/{name}$")
    if not found:
        return None
    info = json.loads(docker("container", "inspect", found))[0]
    require((info["Config"].get("Labels") or {}).get(OWNER) == str(STATE),
            f"Refusing to manage foreign container: {name}")
    return info


def remove(name):
    info = container(name)
    if info:
        docker("rm", "-f", info["Id"])


def launch(name, release, port):
    opts = ["--restart", "unless-stopped"] if name == NAME else []
    docker("run", "-d", "--name", name, "--label", f"{OWNER}={STATE}",
           "--read-only", "--cap-drop=ALL", "--security-opt", "no-new-privileges",
           "-p", f"127.0.0.1:{port}:8000", *opts, release["image"])


def check(port, revision):
    def get(path):
        with HTTP.open(f"http://127.0.0.1:{port}" + path, timeout=5) as response:
            return response.read()

    health = json.loads(get("/healthz"))
    require(health.get("commit") == revision and not health.get("problem"), f"Health: {health}")
    index = json.loads(get(BASE + "index-v2.json"))
    require(index["site"] == SITE and index["raw"] == SITE + "raw/", "Wrong mirror URLs")
    require(json.loads(get(BASE + "api/v2/"))["write"] is False, "Write API enabled")
    scripts = re.findall(rb'src="(/model-catalog/assets/[^"]+\.js)"', get(BASE))
    require(scripts and get(scripts[0].decode()), "Missing mirror web assets")
    variant = index["models"][0]["variants"][0]
    history = json.loads(get(BASE + quote(variant["history"])))
    rev = history["revisions"][-1]
    body = get(BASE + "raw/" + rev["commit"] + "/" + quote(variant["path"]))
    require("sha256:" + hashlib.sha256(body).hexdigest() == rev["digest"], "YAML digest mismatch")
    # The published index commit can differ from HEAD after a code-only release.
    for model in index["models"]:
        if model["reports"]:
            path = "models/" + model["name"] + "/" + model["reports"][0]
            html = get(BASE + "raw/" + index["commit"] + "/" + quote(path))
            require(b"<html" in html.lower(), "Invalid report")
            break


def wait_ready(port, revision):
    for attempt in range(25):
        try:
            check(port, revision)
            return
        except (OSError, http.client.HTTPException, ValueError, RuntimeError, KeyError, IndexError):
            if attempt == 24:
                raise
            time.sleep(1)


def matches(info, record):
    return (info and info["Image"] == record["image"]
            and info["HostConfig"]["PortBindings"] == {
                "8000/tcp": [{"HostIp": "127.0.0.1", "HostPort": str(record["port"])}]
            })


def restore(record):
    """Recover an interrupted switch before accessing the registry."""
    live, previous = container(NAME), container(PREVIOUS)
    if not record:
        require(not previous, "Missing release record for previous container")
        if live:
            remove(NAME)
        return
    if previous:
        if matches(live, record):
            remove(PREVIOUS)  # interrupted after committing the successful switch
        else:
            require(matches(previous, record), "Previous image mismatch")
            remove(NAME)
            docker("rename", PREVIOUS, NAME)
            live = container(NAME)
    if not live:
        launch(NAME, record, record["port"])
    else:
        require(matches(live, record), "Unexpected live image")
        if not live["State"]["Running"]:
            docker("start", NAME)


def deploy(allow_rollback):
    docker("info")
    record = json.loads(RECORD.read_text()) if RECORD.exists() else None
    remove(PROBE)
    restore(record)
    image_id, rev = image(os.getenv("MIRROR_IMAGE", PREFIX + "/catalog-mirror:production"))
    release = dict(image=image_id, commit=rev, port=PORT)
    if record == release:
        wait_ready(PORT, rev)
        return

    try:
        launch(PROBE, release, "")
        address = docker("port", PROBE, "8000/tcp")
        wait_ready(int(address.rsplit(":", 1)[1]), rev)
        if record and not allow_rollback:
            # Check ancestry using Git in the candidate. The host needs no Git checkout.
            try:
                docker("exec", PROBE, "git", "-C", "/app/catalog.git", "merge-base",
                       "--is-ancestor", record["commit"], rev)
            except subprocess.CalledProcessError as exc:
                raise RuntimeError("Refusing non-fast-forward release. Check the target SHA.") from exc
    finally:
        remove(PROBE)

    try:
        if record:
            docker("rename", NAME, PREVIOUS)
            docker("stop", PREVIOUS)
        launch(NAME, release, PORT)
        wait_ready(PORT, rev)
        pending = STATE / "pending.json"
        pending.write_text(json.dumps(release, indent=2) + "\n")
        pending.replace(RECORD)
    except BaseException:
        restore(record)
        if record:
            wait_ready(record["port"], record["commit"])
            print("Restored previous mirror", record["commit"], file=sys.stderr)
        raise
    remove(PREVIOUS)
    print(f"Serving {SITE} at 127.0.0.1:{PORT}, revision {rev}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--allow-rollback", action="store_true", help="allow an explicitly pinned older release")
    args = parser.parse_args()
    if args.allow_rollback:
        require(re.search(r"(?:^sha256:[0-9a-f]{64}|:production-sha-[0-9a-f]{40})$", os.getenv("MIRROR_IMAGE", "")),
                "Rollback requires a pinned MIRROR_IMAGE")
    os.umask(0o077)
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(STATE.stat().st_uid == os.geteuid() and not STATE.stat().st_mode & 0o022,
            "Use a private state directory owned by the update user")
    with (STATE / "update.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("Catalog update already in progress")
        try:
            deploy(args.allow_rollback)
        except (OSError, http.client.HTTPException, RuntimeError, subprocess.SubprocessError) as exc:
            sys.exit(f"Catalog update failed: {exc}")
