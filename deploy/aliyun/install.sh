#!/usr/bin/env bash
# Linux host with a local Docker daemon. Login to ACR as root before installing.
set -euo pipefail
[[ $EUID = 0 && $(uname -s) = Linux ]] || { echo "Run as root on Linux" >&2; exit 1; }
for tool in docker python3; do command -v "$tool" >/dev/null; done
registry=${ACR_REGISTRY:-crpi-m351n5ri6g6oankf.cn-beijing.personal.cr.aliyuncs.com}
[[ $registry =~ ^[[:alnum:]][[:alnum:].-]*(:[0-9]+)?$ ]] || { echo "Invalid ACR_REGISTRY" >&2; exit 1; }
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
ACR_REGISTRY=$registry
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * root /usr/local/sbin/modelsphere-catalog-update >>/var/log/modelsphere-catalog.log 2>&1
CRON
env -u MIRROR_IMAGE -u CATALOG_STATE_DIR -u CATALOG_CONTAINER -u CATALOG_PORT \
  ACR_REGISTRY="$registry" python3 "$stage/update"
install -m 0755 "$stage/update" "$updater"
install -m 0644 "$stage/cron" "$cron"
echo "Installed $updater and $cron. Verify the public ingress before releasing the website."
