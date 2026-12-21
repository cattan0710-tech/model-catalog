#!/usr/bin/env bash
# Run from the repository root with local Docker. Never pushes or touches production.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
export CATALOG_STATE_DIR="$work/state"
export CATALOG_CONTAINER
CATALOG_CONTAINER="catalog-ci-$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"
export CATALOG_PORT
CATALOG_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p dist/aliyun
old_bundle=dist/aliyun/$CATALOG_CONTAINER-old.bundle
new_bundle=dist/aliyun/$CATALOG_CONTAINER-new.bundle
owner="tech.modelsphere.catalog-mirror=$CATALOG_STATE_DIR"
cleanup() {
  local cid
  while read -r cid; do
    [[ -z $cid ]] || docker rm -f "$cid" >/dev/null
  done < <(docker ps -aq --filter "label=$owner")
  rm -f -- "$old_bundle" "$new_bundle"
  rm -rf -- "$work"
}
trap cleanup EXIT
tip=$(git rev-parse HEAD)
first=$(git rev-parse HEAD^)
build() {
  docker build -q -f "$here/Dockerfile" --build-arg "CATALOG_BUNDLE=$1" --build-arg "CATALOG_REVISION=$2" .
}
update() {
  MIRROR_IMAGE="$1" python3 "$here/update.py" "${@:2}"
}
verify() {
  curl --noproxy '*' -fsS "http://127.0.0.1:$CATALOG_PORT/healthz" |
    jq -e --arg sha "$1" '.commit == $sha and (.problem | not)' >/dev/null
  jq -e --arg sha "$1" '.commit == $sha' "$CATALOG_STATE_DIR/current.json" >/dev/null
  test "$(docker exec "$CATALOG_CONTAINER" git -C /app/catalog.git rev-parse HEAD)" = "$1"
  docker inspect "$CATALOG_CONTAINER" | jq -e '.[0] | .HostConfig.ReadonlyRootfs and (.Mounts | length == 0)' >/dev/null
  docker exec "$CATALOG_CONTAINER" test ! -e /tmp/catalog.bundle
}

git init -q --bare --initial-branch=master "$work/old.git"
git -C "$work/old.git" fetch -q --no-tags "$(git rev-parse --show-toplevel)" "$first:refs/heads/master"
git -C "$work/old.git" bundle create - refs/heads/master > "$old_bundle"
bash "$here/build-bundle.sh" "$new_bundle" "$tip"
old=$(build "$old_bundle" "$first")
new=$(build "$new_bundle" "$tip")
if build "$new_bundle" "$first" >"$work/build.log" 2>&1; then
  echo 'Accepted mismatched revision' >&2
  exit 1
fi
update "$old"
verify "$first"
cid=$(docker inspect -f '{{.Id}}' "$CATALOG_CONTAINER")
test "$(docker port "$cid" 8000/tcp)" = "127.0.0.1:$CATALOG_PORT"

# Let the candidate succeed, then force a port conflict on the actual switch.
blocker=$(docker run -d --label "$owner" -p 127.0.0.1::8000 --entrypoint node "$new" -e 'setInterval(() => {}, 60000)')
occupied=$(docker port "$blocker" 8000/tcp)
if CATALOG_PORT="${occupied##*:}" update "$new" 2>"$work/conflict"; then
  echo 'Expected a port conflict' >&2
  exit 1
fi
grep -F "Restored previous mirror" "$work/conflict" || { cat "$work/conflict" >&2; exit 1; }
docker rm -f "$blocker" >/dev/null
verify "$first"
test "$cid" = "$(docker inspect -f '{{.Id}}' "$CATALOG_CONTAINER")"

update "$new"
verify "$tip"
next=$(docker inspect -f '{{.Id}}' "$CATALOG_CONTAINER")
test "$cid" != "$next"
update "$new"
test "$next" = "$(docker inspect -f '{{.Id}}' "$CATALOG_CONTAINER")"
if update "$old" 2>"$work/stale"; then echo 'Accepted stale data' >&2; exit 1; fi
grep -F 'Refusing non-fast-forward' "$work/stale" || { cat "$work/stale" >&2; exit 1; }
verify "$tip"
update "$old" --allow-rollback
verify "$first"
update "$new"
verify "$tip"

# Simulate interruption between stopping the current release and launching the next.
docker rename "$CATALOG_CONTAINER" "$CATALOG_CONTAINER-previous"
docker stop "$CATALOG_CONTAINER-previous" >/dev/null
update "$new"
verify "$tip"
echo "Catalog mirror update and recovery checks passed"
