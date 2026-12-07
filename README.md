# TSuite Deploy

TSuite 平台部署仓库；其中包含面向 Ubuntu 单机服务器的交互式 Frappe Docker 部署工具。脚本会自动下载
`frappe_docker`，安装缺失的软件，生成部署配置，并完成站点创建、应用安装和迁移。
本仓库不复制或跟踪 `frappe_docker` 的文件，两者可以独立升级。

## 部署模块

- [AI Agent 部署运行手册](docs/AI_AGENT_DEPLOYMENT_RUNBOOK.md)：面向自动化代理的统一操作入口，覆盖发布、远程接入、客户部署、验证、回退与安全边界。
- [single-node](single-node/README.md)：单台 Ubuntu 上的交互式 Docker Compose 部署，覆盖新安装、已有站点更新和旧 Compose 接管。
- [multi-node](multi-node/README.md)：以 Ansible 编排 Control、Runtime、Customer 及可选数据库/入口节点。
- [control-node](control-node/README.md)：集中保存部署仓库、Ansible inventory、发布制品和支持管理页面，并通过 FRPC 接入公网 edge。
- 远程支持：直接使用 `192.168.2.52` 上已部署的 TSuite Connect，入口为[支持管理页面](https://edge.trinfo.net/connect/)。工具由独立仓库 [tsuite-support](https://github.com/transinfosh/tsuite-connect) 维护。
- [shared/contracts](shared/contracts/README.md)：两种部署形态共同遵循的发布、备份与健康检查约定；该目录不参与运行时部署。

根目录的 [install.sh](install.sh) 是单机部署的兼容安装入口，既有的 `curl … | sudo bash` 命令保持有效。

## 功能

- 检测并通过 Docker 官方 apt 仓库安装 Docker Engine、Buildx 和 Compose 插件；
- PostgreSQL 可选择容器部署或安装在 Ubuntu 本机；
- 支持任意包含 Frappe 应用的自定义镜像；
- 默认从自建 Registry 拉取；首次认证安全提示输入只读账号，兼容显式选择其他仓库；
- 在修改系统前确认代理设置，并可同时应用到 APT、Docker daemon 和 Frappe 容器；
- 自动部署 Redis、后端、前端、WebSocket、队列和调度器；
- 新站点自动创建并安装指定应用，已有站点升级前自动备份；当旧镜像的
  `pg_dump` 低于 PostgreSQL 服务端主版本时，会自动使用匹配版本的临时客户端完成备份；
- 重复运行时安装缺失应用、执行 `bench migrate` 并重启服务；
- 重试未完成的部署时，默认恢复上次确认的镜像、应用、站点和网络输入；数据库密码仍沿用原值；
- 升级前保存配置快照，失败时输出恢复旧配置的方法；
- 默认仅监听 `127.0.0.1:8080`，避免未配置 HTTPS 时直接暴露公网；
- 支持 `--dry-run`，用于预览系统操作和检查生成的配置。

## 快速使用

不需要克隆 Git 仓库，一条命令即可安装并启动部署：

```bash
curl -fsSL https://raw.githubusercontent.com/transinfosh/tsuite_deploy/main/install.sh | sudo bash && sudo tsuite-deploy
```

安装器会检查下载结果的 Bash 语法，然后把部署脚本安装到
`/usr/local/sbin/tsuite-deploy`。

默认镜像为：

```text
registry.trinfo.net/transinfosh/project_management:0.0.25
```

脚本会逐项询问镜像、应用名、站点名、数据库模式、端口、代理和密码。密码输入
不会回显；直接回车会使用随机生成的强密码。

数据库密码不设置最低长度，`postgres` 这类普通密码也可以使用。为了能够安全写入
Compose 的 `.env` 文件，密码应使用字母、数字以及
`._~!@%^+=-`；输入为空或包含不兼容字符时，脚本会原地提示重新输入，不会退出部署。

检测到已有部署时，脚本会读取 `deployment.state`、`.env` 和上次确认时写入的
`deployment.inputs`。若上次部署未完成，`deployment.inputs` 中的非敏感输入优先作为
重试默认值：

- 应用镜像默认使用上次确认的版本；没有未完成的部署时才使用当前已部署版本；
- PostgreSQL 容器或本机部署方式自动沿用，不会重复询问；
- 数据库密码默认保持不变；
- `frappe_docker` 默认使用上次确认的 ref；没有未完成的部署时固定到上次部署的准确 commit，不会自动跟随 `main`；
- 已有站点不再询问未使用的 Administrator 初始密码。

部署前可先预览：

```bash
tsuite-deploy --dry-run
```

`--dry-run` 会把生成结果留在 `/tmp/tsuite-deploy-dry-run.*` 中供检查，不会改动
目标部署目录、安装软件或启动容器。

## 更新部署工具

服务器不需要执行 `git pull`。重新下载安装器即可把
`/usr/local/sbin/tsuite-deploy` 更新到最新的 `main`：

```bash
curl -fsSL https://raw.githubusercontent.com/transinfosh/tsuite_deploy/main/install.sh | sudo bash
```

更新部署工具不会自动升级正在运行的应用。更新完成后再执行：

```bash
sudo tsuite-deploy
```

脚本会读取 `/opt/tsuite-deploy` 中的现有状态；输入新的应用镜像标签才会执行镜像
升级。如果需要固定部署工具版本，可以把 `TSUITE_DEPLOY_REF` 设置为仓库中实际存在
的 Tag 或 commit。也可以通过 `TSUITE_DEPLOY_INSTALL_PATH` 修改安装位置。

## 数据库模式

### PostgreSQL 容器

推荐用于单机部署。数据库数据保存在 Docker volume 中，部署目录中的 `.env`
保存数据库管理密码，文件权限为 `600`。

### Ubuntu 本机 PostgreSQL

脚本安装 Ubuntu 提供的 PostgreSQL，创建独立管理角色，并只允许部署专用 Docker
子网连接。容器通过 `host.docker.internal` 访问宿主机数据库。

## 私有镜像和私有源码

部署默认从 `registry.trinfo.net` 拉取。使用运维发放的 `registry-pull` 只读账号，首次登录后
凭据保存在 Docker Client 和部署目录 `.registry-credentials` 中（执行用户所有、权限 `0600`）。
凭据按仓库域名匹配，不写入 Compose、`deployment.inputs`、业务容器环境或日志。

已有部署的 GHCR 镜像会在交互默认值中改为自建仓库的同名、同版本地址；显式输入其他仓库仍然有效。
镜像不存在时中止，先由运维补齐原版本，不会自动升级版本或回源 GHCR。
数据库与 Redis 优先固定到既有容器镜像的 RepoDigest；尚未运行时沿用 Compose 中的版本，
仅变更可识别的镜像来源。新安装默认 PostgreSQL 15.17
和 Redis 8.6-alpine。可通过 `TSUITE_IMAGE_REGISTRY`、`TSUITE_POSTGRES_IMAGE`、`TSUITE_REDIS_IMAGE`
显式覆盖镜像来源。选择 GHCR 时保留旧 `.ghcr-credentials` 的读取和保存兼容性；GHCR 只读
Token 和自建仓库密码相互独立。

AI 直接维护现场 Compose 的流程见[部署镜像来源契约](shared/contracts/README.md#镜像来源)，
不需要为了使用自建仓库先接管或重建现有站点。

## 代理

脚本会在任何安装操作之前询问是否启用代理，并显示最终配置供确认。启用后会写入：

- `/etc/apt/apt.conf.d/90-tsuite-deploy-proxy`
- `/etc/systemd/system/docker.service.d/tsuite-deploy-proxy.conf`
- 部署目录中的 `compose.proxy.yaml`

脚本顶部的 `DEFAULT_HTTP_PROXY`、`DEFAULT_HTTPS_PROXY` 和 `DEFAULT_NO_PROXY`
可作为团队默认值，也可在交互过程中修改。

脚本只管理以上带有 `tsuite-deploy` 名称的代理配置；后续选择不使用代理时会移除
这些配置。变更 Docker daemon 代理需要重启 Docker 服务，执行前请确认服务器上
其他容器可以承受这次重启。

## 生产环境建议

- 使用域名作为 Frappe 站点名；
- 保持默认的 `127.0.0.1` 监听，并在前面配置 Nginx、Caddy 或云负载均衡；
- 为反向代理启用 HTTPS；
- 定期把站点备份复制到服务器之外；
- 监控磁盘、PostgreSQL、Redis、队列和调度器；
- 升级镜像前先在测试环境验证；
- Docker 发布端口可能绕过 UFW，公网访问控制应使用云防火墙或
  `DOCKER-USER` iptables 链。

## 文件结构

脚本默认将运行环境写入 `/opt/tsuite-deploy`：

```text
/opt/tsuite-deploy/
├── .env
├── compose.generated.yaml
├── compose.proxy.yaml
├── deployment.state
└── frappe_docker/
```

`frappe_docker` 会按照交互中选择的分支、标签或提交检出，并在
`deployment.state` 中记录实际提交 SHA。

## 镜像升级与回退

重新运行脚本，把应用镜像从例如 `:0.0.2` 改为 `:0.0.3`，脚本会依次：

1. 备份现有站点及文件；
2. 保存 `.env`、Compose 覆盖文件和部署状态；
3. 拉取并验证新镜像；
4. 启动新容器、安装缺失应用并执行 `bench migrate`；
5. 健康检查通过后记录新镜像版本。

配置快照保存在部署目录的 `rollback/<UTC 时间>/`。如果升级失败，脚本会显示
恢复旧配置的命令。由于数据库迁移不一定支持向后兼容，脚本不会自动恢复数据库；
需要先评估迁移影响，再决定是否使用站点备份恢复。

## 限制

- 当前面向单台 Ubuntu 服务器，不替代 Kubernetes、Swarm 或多节点高可用方案；
- 不自动申请域名或 TLS 证书；
- 自动备份仍保存在站点 volume 内，应另行配置异地备份；
- 数据库从容器迁移到本机或反向迁移不属于自动升级范围。

## 多节点部署工程

`multi-node/ansible/` 提供内部准生产环境的三应用节点加独立数据库节点部署骨架，与上面的单机交互式工具相互独立：

```text
customer_nodes  Frappe + frappe_ext/tbi/tai + tbi-engine
runtime_nodes   tai-service + 在线 Embedding 调用
control_nodes   Frappe + tai_control + Redis + Phoenix
database_nodes  PostgreSQL 18 + pgvector（Control/Customer/Runtime/Phoenix）
```

内部演示环境使用可识别的业务数据库名：Control 为 `tai_control`，Customer 为 `tai`，
TAI Service 为 `tai_service`。Frappe 登录角色分别为 `tai_control_app` 和 `tai_app`；
TAI Service 的 `tai_runtime_*` 角色属于运行时安全契约，数据库改名时不应同步改名。

Frappe、Redis、tbi-engine、tai-service 和 Phoenix 以 Docker/Compose 运行；PostgreSQL 18
直接安装在独立数据库服务器上，不使用 Docker。`cloudflared` 或 `frpc` 由宿主机 Systemd 守护。
业务域名不随入口实现改变，因此后续可以把
`ingress_provider` 从 `cloudflare` 改为 `frp`，而不修改 tai/tai-service/tai_control 的外部地址。

### 独立 PostgreSQL 18

把独立数据库服务器加入 inventory 的 `database_nodes`，并设置
`external_database_enabled: true`、允许访问的应用节点 CIDR 和 8G 内存对应的 PostgreSQL 参数，
再单独执行：

```bash
cd multi-node/ansible
ansible-playbook -i inventories/internal-demo/hosts.yml playbooks/database.yml
```

该 playbook 会在 `database_nodes` 上从 PostgreSQL 官方 PGDG 仓库安装 PostgreSQL 18、客户端和
pgvector，并只允许 inventory 配置的应用节点通过 SCRAM 认证访问。数据迁移仍应先暂停写入，
使用 `pg_dump`/`pg_restore` 完成角色和数据库迁移，再运行 `control.yml`、`runtime.yml`、
`customer.yml` 切换连接。验收通过前不要删除旧容器或数据卷；迁移归档应保存在数据库服务器的
受限目录并记录 SHA-256。

### GHCR 镜像发布

三节点部署默认不再在目标服务器构建 Node 资产或 Docker 镜像。Frappe 业务镜像由
`transinfosh/tsuite` 统一构建，清单锁定不可变 Tag 和提交：

| 镜像 | 清单 | 内容 |
| --- | --- | --- |
| `tsuite-framework` | `release/tsuite-framework.json` | `frappe`（tsuite fork）+ `frappe_ext` |
| `tsuite-apps` | `release/tsuite-apps.json` | 业务应用和共享前端包 |

应用仓库打 Tag 后，更新 tsuite 清单并通过 PR 合并，再从 `main` 手动触发构建；`frappe_ext` 发布
同样不再自动构建框架镜像。完整步骤和失败处理见
[镜像发布](https://github.com/transinfosh/tsuite/blob/main/docs/%E5%B9%B3%E5%8F%B0/Docker%E9%95%9C%E5%83%8F%E4%BB%93%E5%BA%93/%E9%95%9C%E5%83%8F%E5%8F%91%E5%B8%83.md)。

本仓库 `.github/workflows/build-images.yml` 只构建独立 Python 服务：

| Tag 所在仓库 | 发布镜像 |
| --- | --- |
| `tai-service` | `registry.trinfo.net/transinfosh/tai-service:<tag>` |
| `tbi-engine` | `registry.trinfo.net/transinfosh/tbi-engine:<tag>` |
| `tai-auth` | `registry.trinfo.net/transinfosh/tai-auth:<tag>` |

工作流使用 `type=gha,mode=max` 保存 BuildKit layer cache。GHCR 保留发布源，2.52 定时同步到自建
Registry。AI 按[等待镜像同步后再部署](docs/AI_AGENT_DEPLOYMENT_RUNBOOK.md#等待镜像同步后再部署)检查
目标 manifest 和摘要；缺少版本时按 [GHCR 镜像同步运维手册](https://github.com/transinfosh/tsuite/blob/main/docs/%E5%B9%B3%E5%8F%B0/Docker%E9%95%9C%E5%83%8F%E4%BB%93%E5%BA%93/GHCR%E9%95%9C%E5%83%8F%E5%90%8C%E6%AD%A5%E8%BF%90%E7%BB%B4%E6%89%8B%E5%86%8C.md) 补传。

### 自建 Registry 拉取与代理

两个示例 inventory 的 `deployment_registry` 默认是 `registry.trinfo.net`，应用及 Redis、PostgreSQL、
Phoenix 等运行依赖均从该仓库读取；只读凭据由加密 Vault 的 `vault_registry_username` 与
`vault_registry_password` 提供。发布账号 `registry-ci` 仅供 CI/运维同步，不能发给客户部署。
`registry_images` 在备份、迁移和重建服务前检查本次所需的镜像；缺少任一版本时停止。

`internal-demo` 的内网代理和外网的 `vault_external_deployment_http_proxy` 可继续用于 Git、apt 等
剩余上游下载。Registry 已加入 `NO_PROXY`，不经这些代理。Docker daemon 代理文件权限为 `0600`；
默认不向业务容器传播代理。更改代理配置可能重启 Docker，本次仅换镜像来源时应保留现场代理设置。

新客户先从 `vault.example.yml` 创建并加密 Vault，再由运维注入只读密码。示例文件不含真实密码。

### 独立公网 Customer 节点

`multi-node/ansible/inventories/ruisu-customer/` 用于域名直接解析到服务器的独立 Customer 节点。该 inventory
固定使用数据库 `tai` 和登录角色 `tai_app`，数据库密码读取
`vault_customer_db_password`。
使用本机 Caddy 自动申请 HTTPS 证书，不经过内部 FRP；部署前需放行 TCP 80/443。当前节点无法访问
内部 Benchmark SQL Server，因此 `enable_benchmark` 保持关闭。

该节点暂时复用内部演示 Vault 中的 Registry 只读、数据库及服务级部署 Secret，执行命令时显式加载。
客户专属的 Control Client ID 和 Client Secret 由客户在本站 `TAI Settings` 中维护，部署 inventory
将对应覆盖值留空，不得使用内部演示租户凭据覆盖客户设置：

```bash
cd multi-node/ansible
ansible-playbook -i inventories/ruisu-customer/hosts.yml playbooks/preflight.yml \
  -e @inventories/internal-demo/vault.yml --vault-password-file ../.vault-pass
ansible-playbook -i inventories/ruisu-customer/hosts.yml playbooks/customer.yml \
  -e @inventories/internal-demo/vault.yml --vault-password-file ../.vault-pass
```

组织需要完成一次性配置：

1. 允许上述私有仓库调用 `tsuite_deploy` 的 reusable workflow；
2. 统一使用名为 `APP_SOURCE_TOKEN` 的专用 fine-grained Token，只授予构建涉及的私有源码仓库
   `Contents: read`，不要复用个人管理 Token。GitHub Team 及以上套餐可以把它配置为组织级 Secret，
   并将 Repository access 限定为 `tai`、`tai_control`、`tai-service`、`tbi-engine` 和 `tai-auth`。
   当前 `transinfosh` 为 GitHub Free，组织级 Secret 无法提供给私有仓库，因此需要把同一个值保存到
   五个仓库；可以在本地一次输入后批量设置，无需逐个打开网页：

   ```bash
   read -rsp "APP_SOURCE_TOKEN: " app_source_token_value
   printf '\n'
   for repo in tai tai_control tai-service tbi-engine tai-auth; do
     printf '%s' "$app_source_token_value" |
       gh secret set APP_SOURCE_TOKEN --repo "transinfosh/$repo"
   done
   unset app_source_token_value
   ```
3. 确认 Actions 的 `GITHUB_TOKEN` 具有 `packages: write`，服务器 Vault 配置自建 Registry 只读凭据。如果容器包保持私有，还需在 GHCR 包设置中授予对应仓库 Actions 写入权限；
4. 如果标准 GitHub Runner 的磁盘不足，在仓库变量 `TAI_BUILD_RUNNER` 中填写大磁盘或
   self-hosted runner 标签。

Frappe 业务镜像由 `tsuite-apps` 统一发布，清单锁定应用 Tag 与提交；`tai-control` 仍是独立镜像。
调整组合依赖时，先更新 tsuite 清单并完成构建，再更新 inventory。

镜像构建并同步完成后，把 inventory 的 `customer_frappe_image` 改为 `tsuite-apps` 的摘要，再执行部署：

```bash
cd multi-node/ansible
ansible-playbook playbooks/preflight.yml --vault-password-file ../.vault-pass
ansible-playbook playbooks/deploy-all.yml --vault-password-file ../.vault-pass
```

`build-images.yml` 也保留 `workflow_dispatch`，用于重试独立服务镜像；正式发布仍应使用
不可变 Tag，不要覆盖已经部署过的镜像标签。

#### 发布与部署演练清单

以下示例使用预发布 Tag `v0.1.0-internal-demo.1`。开始前应确认所有待发布改动已经提交并推送，
尤其是 `tai`、`tbi` 和 `tai-service` 的跨应用接口改动；不要给仍有未提交改动的旧 commit 打 Tag。

1. 框架有更新时，更新 `tsuite` 仓库的 `release/tsuite-framework.json`，合并后运行
   `Publish tsuite-framework`；没有框架改动时沿用现有 `tsuite-framework`。`frappe_ext` 发布
   不再自动构建框架镜像。等框架构建和同步完成、记录 digest 后再执行第 2 步。
2. 应用发版后更新 `release/tsuite-apps.json` 的版本号、Tag 和提交，合并后运行
   `Publish tsuite-apps`。步骤和失败处理见 tsuite 仓库的
   [镜像发布](https://github.com/transinfosh/tsuite/blob/main/docs/%E5%B9%B3%E5%8F%B0/Docker%E9%95%9C%E5%83%8F%E4%BB%93%E5%BA%93/%E9%95%9C%E5%83%8F%E5%8F%91%E5%B8%83.md)。
3. 确认 `tsuite` 仓库配置了仓库级 `APP_SOURCE_TOKEN`，并检查 GHCR 包权限和现场 Vault 中的
   `vault_registry_username`、`vault_registry_password`。可以先手动运行一次应用构建，用临时
   演练版本验证权限；手动运行不会代替正式版本发布。
4. 独立服务（`tai-service`、`tbi-engine`、`tai-auth`）仍按原流程发布。全部相关镜像构建成功后，
   等待 2.52 同步完成并记录 `tsuite-apps` 摘要，再进入部署阶段。
5. 确认自建 Registry 中存在以下不可变镜像，并记录构建对应的 commit：

   ```text
   registry.trinfo.net/transinfosh/tsuite-apps:0.0.93
   registry.trinfo.net/transinfosh/tsuite-framework:16.62.0-ts.3-ext-0.0.23
   registry.trinfo.net/transinfosh/tai-control:0.1.0-internal-demo.1
   registry.trinfo.net/transinfosh/tai-service:v0.1.0-internal-demo.1
   registry.trinfo.net/transinfosh/tbi-engine:v0.1.0-internal-demo.1
   registry.trinfo.net/transinfosh/tai-auth:v0.1.0-internal-demo.1
   ```

6. 把 inventory 中的 `customer_frappe_image` 更新为 `tsuite-apps@<digest>`，`customer_image_tag`
   填清单内的 tai 应用版本（如 `0.0.92`）；`control_frappe_image` 仍指向 `tai-control`，现场
   `host_vars` 里固定镜像的覆盖项要一并更新。独立服务的 `deployment_image_tag` 仍按其各自发布
   流程设置。然后先执行 `preflight.yml`，通过后执行 `deploy-all.yml` 和 `verify.yml`：

   ```bash
   cd multi-node/ansible
   ansible-playbook playbooks/preflight.yml --vault-password-file ../.vault-pass
   ansible-playbook playbooks/deploy-all.yml --vault-password-file ../.vault-pass
   ansible-playbook playbooks/verify.yml --vault-password-file ../.vault-pass
   ```

7. 验证失败时停止继续发布，不覆盖原 Tag。修复代码后递增预发布序号并重新构建；需要回退时，
   将对应应用镜像 Tag 改回上一组已验证版本，再重新执行部署。数据库迁移是否可逆仍需单独评估。

内部演示环境通过阿里云百炼在线 `text-embedding-v4` 为 tai-service 生成 1024 维向量，向量仍
保存在控制节点的 pgvector。在线 Endpoint、模型和回填批次由 inventory 配置，API Key 只保存在
Ansible Vault，并以只读 Secret 文件挂载到 tai-service；运行节点不再部署本地 Embedding 模型。

运行节点到控制面和 Phoenix 的服务间调用使用局域网地址，不经过 Cloudflare Tunnel；JWT 的
`issuer` 仍保持公网 HTTPS 域名。容器通过 `extra_hosts` 把控制面域名解析到控制节点，并保留
正确的 Frappe `Host`，避免同一局域网内的请求绕行公网代理。正式环境应把这组内部 HTTP 地址
替换为私网 TLS 或服务网格地址。
控制面 Frappe 和 Phoenix 仅额外绑定控制节点指定的局域网地址，不使用 `0.0.0.0`；公网访问
仍由 Cloudflare Tunnel 提供。
部署时还会通过只读 Secret 文件幂等同步控制面的 Runtime Store HMAC 密钥，确保控制面与
tai-service 使用同一个 Vault 值；密钥不会出现在命令参数或任务日志中。
控制站点创建后，部署角色会以数据库管理员身份启用 `vector` 扩展，再由应用身份初始化派生
向量索引，避免仅使用 pgvector 镜像却未对站点数据库启用扩展。

### 当前版本策略

内部演示阶段使用：

```yaml
release_lock_state: unlocked-internal-demo
allow_unlocked_revisions: true
```

这表示内部演示暂时允许使用 Tag，而不强制锁定镜像 digest。默认的 `registry` 模式直接拉取
inventory 中分别锁定的五个自建 Registry 镜像；`local_bundle` 仅作为故障恢复路径，启用时
才需要运行 `multi-node/tools/create-source-bundle.sh` 生成带 SHA256 的统一源码快照。
`production` inventory 会拒绝 `unlocked` 状态。

正式 Release 时无需修改部署角色，但必须将发布工作流摘要中的实际源码 commit 和镜像 digest
写入 `multi-node/ansible/versions.yml`，并在目标 inventory 使用 digest 引用。例如对 tai-service：

```yaml
tai_service_release_lock: true
tai_service_release_version: "0.1.1"
tai_service_source_commit: "<发布 Tag 所指向的 40 位 commit>"
tai_service_image: >-
  registry.trinfo.net/transinfosh/tai-service@sha256:<Publish GHCR image 工作流输出的 digest>
```

正式 tai-service Tag 必须与 `pyproject.toml` 的版本完全匹配（如 `0.1.1` 对应
`v0.1.1`）。发布工作流会校验此约束，并将实际检出的 40 位 commit、语义 Tag 和 digest
写入 Actions 摘要及 OCI 镜像标签。`v0.1.0-internal-demo.5` 仍仅用于当前内部演示；在正式
Tag 和 digest 均已发布前，不应把运行 inventory 改成猜测的版本号。

### 前置条件

- 三台 Ubuntu 24.04 x86_64 虚拟机，SSH 用户具有免交互 sudo 权限；
- 控制机安装 Ansible Core；
- 准备两个包含应用代码和前端资产的 Frappe 镜像：
  - 客户镜像：`frappe + frappe_ext + tbi + tai`；
  - 控制镜像：`frappe + frappe_ext + tbi + tai + tai_control`；
- 在 Cloudflare Zero Trust 创建三条 Tunnel，并把公网 hostname 分别指向本机服务；
- 准备业务模型 Key、阿里云百炼 Embedding Key 及各类数据库、服务 Token。

所有参与聚合构建的业务应用必须先推送同名发布 Tag。内部演示可按 Tag 部署；正式发布还应在
`multi-node/ansible/versions.yml` 中记录构建后的镜像 digest。

### 初始化

```bash
cd multi-node/ansible
ansible-galaxy collection install -r requirements.yml
cp inventories/internal-demo/hosts.example.yml inventories/internal-demo/hosts.yml
cp inventories/internal-demo/vault.example.yml inventories/internal-demo/vault.yml
cp inventories/internal-demo/control_private.example.yml inventories/internal-demo/control_private.yml
ansible-vault encrypt inventories/internal-demo/vault.yml
ansible-vault encrypt inventories/internal-demo/control_private.yml
```

然后修改主机地址、域名、镜像和 Vault Secret，执行：

```bash
ansible-playbook playbooks/preflight.yml --ask-vault-pass
ansible-playbook playbooks/deploy-all.yml --ask-vault-pass
```

内部演示 inventory 会从 Ansible Vault 的 Client ID/Secret 幂等初始化 `internal-demo` 租户与
客户端凭据。凭据仅通过容器内只读 Secret 文件进入控制面，数据库只保存 Secret 哈希。客户节点
部署会把 Client ID 写入站点配置，并把 Client Secret 作为只读文件挂载；Secret 不会写入
`site_config.json`。正式环境仍建议使用控制面生成一次性 Secret，再导入正式 Secret Manager。

### 入口切换

Cloudflare 阶段：

```yaml
ingress_provider: cloudflare
```

以后准备好公网 FRP 服务器后修改为：

```yaml
ingress_provider: frp
frp_server_addr: frp.example.net
```

FRP 模式需要在 inventory 中增加一台 `relay_nodes` 公网中转机。部署会在该机器上安装：

- `frps`：仅将 HTTP 虚拟主机端口绑定至 `127.0.0.1`，外部不能绕过 HTTPS；
- Caddy：监听公网 `80/443`，自动申请和续期证书，再将请求按 `Host` 转给 `frps`；
- `tai-frps.service`：使用 token 认证，并强制 `frpc` 通过 TLS 连接。

在 `group_vars/all.yml` 中补齐中转配置，并在 Vault 中设置一个至少 32 字符的随机 token：

```yaml
ingress_provider: frp
frp_server_addr: frp.example.net
frp_caddy_email: ops@example.net
frp_public_hostnames:
  - tai.example.net
  - api.example.net
  - control.example.net
  - phoenix.example.net
```

```yaml
vault_frp_auth_token: replace-with-a-long-random-token
```

`frp_server_addr` 必须能够从 customer、runtime、control 三个节点访问。所有
`frp_public_hostnames` 的 A/AAAA 记录必须指向 `relay_nodes` 的公网地址，并在云防火墙与
本机防火墙中放行 `80/tcp`、`443/tcp` 和 `7000/tcp`。运行 `deploy-all.yml` 时会先部署中转机，
再启动各节点的 `frpc`。

先用临时子域名验证 FRP 的 HTTPS、WebSocket、真实客户端 IP 和上传限制，再切换原业务域名
DNS，可以把停机窗口控制在 DNS 切换时间内。
