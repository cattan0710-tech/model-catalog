#!/usr/bin/env bash
# From a full checkout: bash deploy/aliyun/build-bundle.sh OUT [EXPECTED_SHA]
set -euo pipefail

out=${1:?supply the destination catalog.bundle}
revision=${2:-$(git rev-parse HEAD)}
if [[ $(git rev-parse --is-shallow-repository) != false || $(git rev-parse HEAD) != "$revision" ]]; then
  echo "Expected a full checkout at $revision (fetch-depth: 0)" >&2
  exit 1
fi

# Actions can check out a detached HEAD. Give only that commit and its
# ancestors a stable name, without moving refs in the source checkout.
repo=$(mktemp -d)
trap 'rm -rf -- "$repo"' EXIT
git init -q --bare --initial-branch=master "$repo"
git -C "$repo" fetch -q --no-tags "$(git rev-parse --show-toplevel)" HEAD:refs/heads/master
mkdir -p "$(dirname "$out")"
git -C "$repo" bundle create - refs/heads/master > "$out"
git bundle verify "$out"
test "$(git bundle list-heads "$out")" = "$revision refs/heads/master"
