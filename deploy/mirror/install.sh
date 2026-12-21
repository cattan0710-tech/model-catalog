#!/usr/bin/env bash
# Linux host with a local Docker daemon. Log in to the pull registry as root if needed.
set -euo pipefail
[[ $EUID = 0 && $(uname -s) = Linux ]] || { echo "Run as root on Linux" >&2; exit 1; }
for tool in docker python3; do command -v "$tool" >/dev/null; done
prefix=${IMAGE_PREFIX:-modelsphere.tencentcloudcr.com/4pdosc}
prefix=${prefix%/}
# This value will be written directly to a root cron environment line.
[[ $prefix =~ ^[a-z0-9][a-z0-9.-]*(:[0-9]+)?(/[a-z0-9][a-z0-9._-]*)+$ ]] || { echo "Invalid IMAGE_PREFIX" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
updater=/usr/local/sbin/modelsphere-catalog-update
cron=/etc/cron.d/modelsphere-catalog
[[ -d /etc/cron.d ]] || { echo "Install and enable cron first" >&2; exit 1; }
if [[ -e $cron ]] && ! grep -qxF '# Managed by modelsphere-catalog' "$cron"; then
  echo "Unmanaged cron file: $cron" >&2
  exit 1
fi

# Run the exact program we will install. A failed bootstrap never enables cron.
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
install -m 0755 "$here/update.py" "$stage/update"
cat >"$stage/cron" <<CRON
# Managed by modelsphere-catalog
IMAGE_PREFIX=$prefix
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * root /usr/local/sbin/modelsphere-catalog-update >>/var/log/modelsphere-catalog.log 2>&1
CRON
env -u MIRROR_IMAGE -u CATALOG_STATE_DIR -u CATALOG_CONTAINER -u CATALOG_PORT \
  IMAGE_PREFIX="$prefix" python3 "$stage/update"
install -m 0755 "$stage/update" "$updater"
install -m 0644 "$stage/cron" "$cron"
echo "Installed $updater and $cron. Verify the public ingress before releasing the website."
