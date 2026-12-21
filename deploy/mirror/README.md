# 发布和部署只读模型目录

`catalog-mirror` 把网页、只读服务和发布提交可达的 Git 历史打进一个镜像。官网从 `https://modelsphere.tech/model-catalog/` 加载目录、历史 YAML 和报告。仓库浏览及提交详情链接仍指向 GitHub。服务器只需从选定的镜像仓库拉取镜像，运行时无需访问 GitHub、配置 VPN、安装 Git 或挂载数据卷。

只用于公开目录。历史中可能包含当前分支已删除的文件。发布前应确保整个可达历史都可公开。若要写入配方或使用私有仓库，请参阅[通用 catalog-server](../../catalog-server/README.md)。

## 1. 配置发布

1. [catalog-mirror 工作流](../../.github/workflows/catalog-mirror.yml) 使用 ModelSphere 组织的 Actions Secrets `DOCKERHUB_USERNAME` 和 `DOCKERHUB_TOKEN` 登录 Docker Hub。确认上游 `modelsphere/model-catalog` 可使用这两项密钥且账号有权推送 `4pdosc/catalog-mirror`。部署服务器无需构建用的推送凭据。
2. PR 和 fork 只执行测试。合入上游 `master` 或在该分支手动运行时，测试通过后发布 Linux amd64 和 arm64 镜像，标签为 `production-sha-<40 位提交 SHA>` 和 `production`。
3. 国内分发沿用组织的镜像同步。工作流只推送和校验 Docker Hub。同步可能有延迟，安装前请在实际拉取源确认目标架构和版本，不能仅依据 Actions 的成功状态。

| 用途 | 镜像地址 |
| --- | --- |
| Docker Hub 发布源 | `docker.io/4pdosc/catalog-mirror:production` |
| 腾讯云，服务器默认 | `modelsphere.tencentcloudcr.com/4pdosc/catalog-mirror:production` |
| 公司 Harbor | `harbor.4pd.io/hardcore-tech/catalog-mirror:production` |

原有 GitHub Pages、GHCR 镜像和 Helm Chart 继续按各自流程发布。此镜像单独使用 [Dockerfile](Dockerfile) 和只读入口。构建中间文件 `catalog.bundle` 仅传递一个分支，最终镜像中只保留导入后的裸仓库。历史放在最后一层，更新数据时可以复用未变化的服务层。

## 2. 安装并检查本机服务

使用与官网入口 Nginx 在同一台机器上的 Linux 主机，需本机 Docker Engine、Bash、Python 3.9+、已启用的 cron（支持 `/etc/cron.d`）和 curl。把 `install.sh`、`update.py` 放在同一目录，在该目录执行以下命令。

```sh
IMAGE_PREFIX=modelsphere.tencentcloudcr.com/4pdosc
# 仅在拉取需要认证时，使用拥有读取权限的账号登录对应仓库
# sudo docker login "${IMAGE_PREFIX%%/*}"
sudo docker pull "$IMAGE_PREFIX/catalog-mirror:production"
sudo docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$IMAGE_PREFIX/catalog-mirror:production"
# 确认输出与待部署的 master 提交相符后再安装
sudo env IMAGE_PREFIX="$IMAGE_PREFIX" bash install.sh
curl -fsS http://127.0.0.1:18081/healthz
curl -fsS http://127.0.0.1:18081/model-catalog/index-v2.json
```

切换到 Harbor 时把 `IMAGE_PREFIX` 设为 `harbor.4pd.io/hardcore-tech`，直连 Docker Hub 时设为 `docker.io/4pdosc`。将前缀传给安装器会同时更新首次部署和定时任务。迁移已有安装时，用新脚本重新执行安装命令，确认 `/etc/cron.d/modelsphere-catalog` 记录了所选前缀。单次手动更新可设置 `MIRROR_IMAGE` 指定完整镜像名，优先于前缀。

`/healthz` 的 `commit` 应与镜像的 Git SHA 一致，且无 `problem`。索引的 `commit` 指向最近一次变更目录数据的提交，可能早于镜像版本。历史配方使用各自修订的提交号，报告使用索引的提交号。

首次部署通过后，安装器才会启用 `/etc/cron.d/modelsphere-catalog`。它每 5 分钟运行 `/usr/local/sbin/modelsphere-catalog-update`，日志追加到 `/var/log/modelsphere-catalog.log`。请按主机的策略轮转日志。状态和互斥锁保存在 `/var/lib/modelsphere-catalog-mirror/`，请保留此目录。升级脚本时可重新运行安装器。

更新器只绑定 `127.0.0.1:18081`，以非 root 用户运行只读容器。它先按镜像 ID 在临时回环端口验证网页、只读能力、索引、配方摘要和报告，再替换旧容器并复验正式端口。相同镜像重复执行只做健康检查。数据更新也会重新启动服务，切换时有短暂停顿。候选检查失败时保留当前服务，切换失败时恢复旧容器。意外中断后下一次执行会按最后成功的记录恢复。

## 3. 接入官网，最后发布官网

按[官网部署指南](https://github.com/modelsphere/modelsphere-website/blob/develop/infra/deploy/README.md)先检查本机服务，将宿主机 HTTPS 入口的 `/model-catalog/` 原样转发到 `http://127.0.0.1:18081`，保留原官网路由。只开放 GET、HEAD，去除上行 Cookie 和 Authorization。执行 `sudo nginx -t && sudo systemctl reload nginx` 后，从含新验收脚本的官网工作树运行以下命令。

```sh
CATALOG_PROBE_BASE=http://127.0.0.1:18081/model-catalog/ bash infra/deploy/check-catalog.sh
bash infra/deploy/check-catalog.sh
```

先确认本机和公网检查均通过，再发布使用新数据源的官网。公网检查失败时保留官网现有数据源。服务仅公开目录读取功能，`raw/<完整提交 SHA>/models/<模型>/<文件>` 只返回 YAML 或 HTML 的纯文本字节。

## 4. 手动回滚

先暂停上述 cron 条目，避免下轮自动更新覆盖回滚结果。将 `SHA` 换为已同步到所选拉取源的完整提交号。服务与目录历史将一起回退。

```sh
IMAGE_PREFIX=modelsphere.tencentcloudcr.com/4pdosc
SHA='<40 位提交 SHA>'
sudo env MIRROR_IMAGE="$IMAGE_PREFIX/catalog-mirror:production-sha-$SHA" \
  /usr/local/sbin/modelsphere-catalog-update --allow-rollback
curl -fsS http://127.0.0.1:18081/healthz
```

重新验收公网入口。确认 `production` 已修复并且是当前提交的后继版本后，再恢复 cron。常规自动更新拒绝退回旧提交或切换到不相干的历史。

## 本地构建和测试

在干净、包含完整历史的仓库根目录运行。脚本从当前 HEAD 生成镜像中的 `master`，未提交的模型文件不会随镜像发布。集成测试还需要 Docker、Git、Python 3、Bash、curl 和 jq。

```sh
npm ci
npm ci --prefix catalog-server
node --test deploy/mirror/mirror.test.js
bash deploy/mirror/test-update.sh
sha=$(git rev-parse HEAD)
bash deploy/mirror/build-bundle.sh dist/mirror/catalog.bundle "$sha"
docker build -f deploy/mirror/Dockerfile --build-arg "CATALOG_REVISION=$sha" -t catalog-mirror:local .
```
