# TSuite AI Agent 部署运行手册

本文是 AI Agent 执行 TSuite 发布、远程支持和客户部署时的统一入口。开始操作前必须完整阅读本文，
再按链接读取目标模块的专项说明。本文记录稳定拓扑、操作顺序、状态判断和安全边界，不保存任何密钥。

以后用户只需给出类似指令：

```text
按照 TSuite AI Agent 部署运行手册，把 srm 的 <提交或版本> 发布并部署到 dtaut-srm-prod-01。
```

Agent 应自行完成状态盘点、版本包含关系验证、构建跟踪、客户升级、migrate、健康检查、记录和会话关闭；
只有缺少客户授权、目标环境或发布版本等会实质改变结果的信息时，才向用户确认。

## 1. 任务完成标准

发布或部署任务必须形成完整闭环：

1. 确认目标环境、站点、当前镜像、数据库模式和期望版本；
2. 确认待发布代码已经提交并推送，目标 Tag 确实包含该提交；
3. 确认共享组件使用最新的已发布不可变 Tag，不能使用分支、裸 SHA 或 `latest`；
4. GitHub Actions 构建并推送到 GHCR 后，记录源码 commit、镜像 Tag 和 digest。按[等待镜像同步后再部署](#等待镜像同步后再部署)验证目标库；
5. 升级前在客户服务器本机生成并校验数据库、站点配置与附件备份。
6. 目标镜像已经在客户服务器实际运行，必要的 `bench migrate` 已成功执行；
7. HTTP、容器、队列、调度器和关键业务功能验证通过；
8. 按[验收后镜像清理](#验收后镜像清理)复核本机保留清单，清理旧镜像和构建缓存，记录清理结果和磁盘余量；
9. 记录部署结果并关闭临时支持会话。

只完成构建、只修改 inventory、只执行 `docker pull` 或只看到容器处于 running，都不能宣布部署完成。

### 部署记录

每次部署在 `docs/releases/` 写一份记录，包含镜像与框架摘要、备份路径与 SHA-256、隔离恢复、迁移结果、验收项、非目标容器基线和未验证项。

记录在验收完成后提交 PR。这类纯文档记录由执行者创建后直接合并，不必等待人工审批；只有部署失败、存在未决风险或用户要求独立审查时才保留待审。其余改动仍按工作区规则走 PR 并在获得授权后合并。

### 当前版本（2026-12-18）

| 环境 | 应用镜像 | frappe_ext | tBI | tAI | TAI-Agno | Engine |
| --- | --- | --- | --- | --- | --- | --- |
| 正式 `tai.trinfo.net` | `tsuite-apps@sha256:b6c76766…`（0.0.100） | 0.0.23 | 0.0.54 | 0.0.94 | 0.1.9 | 0.1.21 |
| 测试 `test.tai.trinfo.net` | `tsuite-apps@sha256:a9164003…`（本机构建，含 Z16） | 0.0.24 | 0.0.54 | 0.0.94 | 0.1.9 | 0.1.21 |

测试站已安装 base、quality 与 z16，含演示数据。tBI、tAI 等沿用包版本号，代码提交与回退点见[测试站部署记录](releases/tai-test-20261218-z16.md)。

正式站于 2026-12-08 从 `tai-customer` 0.0.87 / Agno 0.1.3 / Engine 0.1.19 切换，记录见[正式站升级记录](releases/tai-customer-20261208-v0096.md)；测试站 Agno 升级见[测试站 Agno 记录](releases/tai-test-20261208-v0096-agno.md)。2026-12-09 两站先后升级到应用 0.0.97 / tBI 0.0.51，见[测试站升级记录](releases/tai-test-20261209-v0097.md)与[正式站升级记录](releases/tai-customer-20261209-v0097.md)；2026-12-10 两站先后升级到 0.0.98 / tBI 0.0.52 / tAI 0.0.93，见[测试站升级记录](releases/tai-test-20261210-v0098.md)与[正式站升级记录](releases/tai-customer-20261210-v0098.md)；2026-12-11 测试站与正式站先后升级到 0.0.99 / tBI 0.0.53，并撤回已被正式版本包含的临时补丁，见[测试站升级记录](releases/tai-test-20261211-v0099.md)与[正式站升级记录](releases/tai-customer-20261211-v0099.md)；2026-12-17 两站先后把 Agno 升级到 0.1.9，并升级到应用 0.0.100 / tBI 0.0.54 / tAI 0.0.94，见[测试站升级记录](releases/tai-test-20261217-v0100.md)与[正式站升级记录](releases/tai-customer-20261217-v0100.md)。本节是当前版本事实来源；下文按日期记录的“当前”只代表当时状态。

## 2. 当前生产拓扑与事实来源

| 角色 | 当前地址或入口 | 主要职责 | 事实来源 |
| --- | --- | --- | --- |
| GitHub | `transinfosh/*` | 源码、不可变 Tag、Actions、GHCR 发布源 | 远端仓库与 Actions 运行记录 |
| 镜像仓库 | `registry.trinfo.net` → FRP → 2.52 | 客户部署默认镜像来源 | Registry manifest 与发布同步记录 |
| 部署控制机 | `adam@192.168.2.52` | 部署仓库、Ansible、发布文件、支持页面、FRPC | `/srv/tsuite-deploy`、`/etc/frp`、`/etc/tsuite-connect-control` |
| 公网 edge | `edge.trinfo.net` | Caddy、FRPS、SSH enrollment 和反向隧道 | `/etc/caddy`、`/etc/frp`、`/etc/tsuite-support` |
| 支持管理页 | `https://edge.trinfo.net/connect/` | 本地密码+TOTP（GitHub SSO 备用）、创建/查看/关闭支持会话 | 控制机 `tsuite-connect-console.service` |
| 客户单机部署 | 临时支持隧道内访问 | Frappe、Redis、队列、调度器及站点 | `/opt/tsuite-deploy/deployment.state` 和 Docker 实际状态 |

部署控制机是唯一日常部署工作台。开发机可修改和推送代码，但不应作为长期发布制品、Vault、客户文件
或运维私钥的唯一保存位置。公网 edge 只做入口和中转，不保存业务仓库、Ansible inventory 或客户部署制品。

控制机关键目录：

```text
/srv/tsuite-deploy/repositories/   部署仓库
/srv/tsuite-deploy/files/          客户下载文件
/srv/tsuite-deploy/logs/           部署日志
/srv/tsuite-deploy/backups/        控制面配置备份
/etc/frp/frpc.toml                 FRPC 配置和 Token（受限权限）
/etc/tsuite-connect-console/       GitHub OAuth 配置
/etc/tsuite-connect-control/       固定 Host Key 与 broker 通道配置
```

控制机支持通道由专用 `tsuite-connect-operator` broker 管理：

```text
/etc/tsuite-connect-control/bridge_ed25519         调用 edge forced-command 的固定 key
/etc/tsuite-connect-control/edge_operator_ed25519  edge forced session proxy key（不能登录 Shell）
/var/lib/tsuite-connect-operator/sessions/          每会话独立 customer operator key
```

Web 服务不能读取以上私钥。`adam` 也不直接读取私钥，只能通过最小 sudo 调用 broker 的受限动作。
固定私钥必须归 `tsuite-connect-operator` 所有且权限为 `0600`；不能使用组可读的 `0640`，否则
OpenSSH 会因私钥权限过宽而拒绝加载。

客户单机关键目录：

```text
/opt/tsuite-deploy/.env
/opt/tsuite-deploy/deployment.inputs
/opt/tsuite-deploy/deployment.state
/opt/tsuite-deploy/compose.generated.yaml
/opt/tsuite-deploy/rollback/
```

### 内网 Project Management 现场补充（2026-10-10）

- `adam@192.168.2.50` 的实际运行站点为 `portal.trinfo.net`，Compose project 为 `frappe`，配置位于 `/home/adam/gitops/frappe-compose.yml`，sites volume 为 `frappe_docker_sites`。
- 2026-12-13 升级到 `tsuite-internal 0.0.31@sha256:f3d38153…`（框架 `16.65.0-ts.5-ext-0.0.24`、Frappe 16.65.0、frappe_ext 0.0.24、helpdesk 16.3.0），记录见[门户升级记录](releases/portal-20261213-v0031.md)。
- 2026-12-17 升级到 `tsuite-internal 0.0.32@sha256:10d50d55…` 修复 helpdesk 白屏（socket 未声明）并把 NLTK 语料放入 sites volume 的 `nltk_data/`，Compose 服务增加 `NLTK_DATA` 指向该目录，记录见[白屏修复记录](releases/portal-20261217-v0032.md)。
- 盘点时应用镜像为 `ghcr.io/transinfosh/project_management:0.0.19`；`/opt/tsuie-deploy/deployment.state` 仍记录旧站点 `office.trinfo.net` 和 0.0.3，不能作为该节点的升级输入，也不要在此次升级中接管或重建部署。
- 该节点升级沿用现场 Compose，先停止入口和后台写入，在本机备份数据库、站点文件与 Compose 并校验 SHA-256，再更新应用镜像、迁移并验证。
- 控制机通过其独立 identity `~/.ssh/tsuite_deploy_ed25519` 连接该内网节点，无需临时支持隧道。

### 2026-10-25 镜像来源与版本复核

- 2.50 实际运行 Project Management 0.0.25，数据库主版本 18；旧单机 state 继续仅供追溯。
- 内网 Customer 为 0.0.59，Control 为 0.0.31，TAI Service 为 v0.1.25，Engine 为 v0.1.16，
  tai-auth 为 v0.1.0-internal-demo.2。已按镜像标签与摘要核对 inventory 和发布锁；不能用较早的
  0.0.21.post1、0.0.18 等记录回退现场。
- 默认部署镜像来源为自建 Registry。现有 Compose 先准备同版本换源配置，保留运行容器；
  是否已经重建、迁移和完成业务验收以该次部署记录为准。
- 本次已准备 2.50、2.181、2.182、2.183 的 10 个 Compose/环境文件与只读凭据，34 个容器的
  ID、启动时间保持不变；重复准备为 0 变更。原 `local/frpc` 沿用现场本地构建与缓存。
- 四台现有 Docker 的 `http-proxy.conf` 已加入自建仓库的 NO_PROXY，但本次没有重启 daemon。
  继续部署前先读取实际 `docker info --format '{{.NoProxy}}'`；仍未包含仓库域名时，在获准的
  维护窗口重启 Docker 后再拉取。控制机 2.52 的无代理 Docker 已实际拉取并运行 PostgreSQL 18
  的 `pg_dump --version`，返回 18.6；只读前置镜像检查通过不代表客户 daemon 的代理配置已加载。

### 内网 TAI/TBI 查询服务现场补充（2026-10-17）

- `192.168.2.183` 的站点为 `tai.trinfo.net`，Compose project `frappe-customer`，配置目录
  `/opt/tsuite-deploy/frappe-customer`；数据库位于 `192.168.2.185`，不要按单机接管流程操作。
- 该节点的 `tbi-query` 与普通 backend 使用同一应用镜像、sites volume 和 Secret 挂载。
  Frontend 将镜像声明的精确查询路由转发到 `tbi-query:8082`，Engine 桥接仍使用 `backend:8000`。
- 不得只升级 Engine 或恢复旧 Compose 而遗漏查询服务。新部署使用当前 `frappe_stack` 的自动配置
  和检查；验收必须执行 [TBI 查询部署检查](../multi-node/README.md#tbi-独立查询服务与部署检查)，
  并实际并发加载使用 Gateway 的仪表板，不能仅以首页 ping 或逐张查询代替。
- 配置补齐不涉及业务镜像或数据库迁移。2026-10-17 回退配置及部署记录保存在控制机
  `/srv/tsuite-deploy/files/releases/tai-query-20261017/`；不要覆盖旧发布目录里的不可变工具快照。
- 2026-10-21 核实：现场第一方问答使用 `queue-tai-runtime` 消费 `tai_runtime`，与 backend 和
  tbi-query 使用同一应用镜像、sites volume 及 Secret。客户升级必须启用
  `frappe_enable_tai_runtime_queue`；普通 short/long worker 不消费这个队列。升级后检查专用
  worker 的运行状态、镜像和实际 RQ 订阅，并以真实问答验收，避免配置重建遗漏现场 worker。

### 内网 TAI/TBI 发布复核（2026-10-30）

- 2.183 已实际升级至 Customer 0.0.62（TBI 0.0.22、frappe_ext 0.0.12、Frappe 16.53.0）和 Engine 0.1.18；正式镜像及 inventory 均使用自建 Registry digest。其余节点没有随此次任务升级。
- host_vars 保留现场 vendor 提交及 short/long/tai_runtime 队列，不启用旧 delivery watcher。26 条查询路由、Engine backend 回调、公网登录、队列与仪表板并发验收通过。
- 正式停写备份已复制到控制机并核对 SHA256，数据库在隔离 PG18 恢复成功。P1、102 保留原状；AHRD 因源库缺少历史字段 EnLicTradN，经用户确认恢复原发布范围。本地及 Gateway 共 48 个真实图表查询、用户授权的真实 DeepSeek 问答也已通过，验收会话已归档。
- 固定版本、备份与验收证据见[本次部署记录](releases/tai-customer-20261030-v0062.md)，不以较早的 0.0.59/0.1.16 inventory 回退现场。

### 内网 TAI/TBI 企业微信统一入口发布（2026-10-30）

- 2.183 当前为 Customer 0.0.64（TBI 0.0.25、frappe_ext 0.0.13、Frappe 16.53.0）；Engine 保持 0.1.18，容器 ID 未变。应用镜像固定为自建仓库 `sha256:7aff1b52479c46a6ca571b06194fb4c0ce686167a3ef10758f613e66a3b05433`，不得以更早的 0.0.62 inventory 回退。
- 通用企业微信入口 `/wecom/login` 已上线，先复用 tai 应用并用站内回跳参数进入 TBI；tAI 旧入口兼容，已知旧默认首页迁为业务页。Ask AI 使用当前工作区的新对话入口，全部资源版本同步刷新。
- 停写备份及异地 SHA256、隔离 PG18 恢复、迁移、运行镜像、中英文/公网登录、查询服务和本地/Gateway 48 个并发请求通过；维护模式 0，调度器和三类 worker 正常。真实企业微信客户端授权需实际点击验收；没有发送真实模型请求。版本、恢复点及证据见[本次部署记录](releases/tai-customer-20261030-v0064-wecom.md)。

### 内网 TAI/TBI 交互分组发布（2026-11-03）

- 2.183 当前为 Customer 0.0.66，包含 TBI 0.0.28、frappe_ext 0.0.14、Frappe 16.53.0-ts.13；固定镜像摘要为 `sha256:110fb18972c3b37e9d8c3453201a36e4483606996e857bc3afb23f454271c8e0`。183专属host_vars锁定当前镜像，不使用更早的全局版本回退现场。
- 报表明细分组、仪表板交互编辑与累积选择、高亮置灰禁选、配置保存不重复查询已上线；Engine 0.1.18及容器身份保持。八个应用容器、迁移、26条查询路由、三类worker、公网登录、48个并发查询及一次真实问答通过，验收会话已归档。
- 停写备份已异地校验并在隔离PG18恢复。原`tbi-99ca61d32ad1`补丁已撤回，正式源码包含其提交。补丁工具现将`tbi-query`纳入应用容器身份；历史工具缺少该服务会误报容器重建，不能绕过身份检查。
- 控制机和183的GitHub取码出口不可用。本次vendor使用现场相同固定提交的本地Git镜像，完成后恢复原origin；应用镜像仍使用Registry固定digest。网络出口问题未修改，未来取码须先验证。
- 版本、恢复点、镜像同步处理和验证证据见[本次发布记录](releases/tai-customer-20261103-v0066-interactions.md)。仅升级183，未升级其他节点或Engine。

### 内网 TAI/TBI 仪表板专用图表与搜索发布（2026-11-04）

2.183 当前为 Customer 0.0.67 / TBI 0.0.29，Engine 0.1.18 保持原容器。备份异地哈希与隔离恢复、migrate、8个应用容器、查询服务、48个真实图表查询、搜索分页和一次已归档真实问答验收通过。源码、固定摘要、镜像同步恢复及备份见[发布记录](releases/tai-customer-20261104-v0067-search.md)。

### 内网 TAI/TBI 独立测试环境首次创建（2026-11-14）

- 2.183 新增 `test.tai.trinfo.net` / Compose 项目 `frappe-test`，配置为
  `/opt/tsuite-deploy/frappe-test/compose.yml`，HTTP 仅绑定 `127.0.0.1:8083`。
- 首次创建版本 Customer 0.0.68 / TBI 0.0.30 / frappe_ext 0.0.15 / Frappe 16.53.0-ts.14，
  Engine 0.1.18 为独立实例；全部镜像使用 Registry 固定 digest。测试升级不修改演示镜像锁。
- 演示数据复制至 2.185 的独立数据库 `tai_test`，owner `tai_test_app`；Redis、sites volume、
  Engine Token 与 Gateway 签名均隔离。测试 Gateway 连接 `XuzhouHDL`、`AmborTest` 按用户要求关闭，
  演示站点对应连接保持启用。测试站点 scheduler、邮件和企业微信等对外动作默认关闭。
- DNS 使用用户配置的 `*.tai.trinfo.net`，FRP 和 Caddy 精确匹配测试域名，证书单独申请。
  新隧道为 `tai-test-frpc.service`，演示隧道没有重启。
- 备份、迁移、登录、资源、独立查询及 Engine、队列、原演示容器保持不变等证据见
  [测试环境部署记录](releases/tai-test-20261114-v0068.md)。没有执行真实收费模型问答；
  原站已有停用 Dataset 保持停用，测试验收没有自动修改业务 SQL。
- 测试日常运维只使用专用 inventory 与 `frappe-test` Compose，不能直接复用写死
  `frappe-customer` 的原 customer playbook；首次复制脚本拒绝覆盖已有同名数据库。

### 内网 TAI/TBI 测试环境性能版本升级（2026-11-14）

- 测试站点当前为 Customer 0.0.69 / TBI 0.0.31 / Engine 0.1.19，包含前端异步加载与刷新保留结果、
  Engine 实例池与连接复用改进；框架及共享组件版本沿用首次创建版本。仅升级 `frappe-test`，演示容器保持不变。
- 应用与 Engine 经 GitHub Actions 构建并同步至自建 Registry，以 digest 锁定；测试库停写备份已异机校验，
  在临时 PG18 数据库完成恢复核对后迁移。11 个服务、26 条查询路由、三类 RQ 队列、公网登录与查询通过。
- Playwright 验证 28 次真实看板查询全部成功，刷新时保留已有图表；真实问答成功且会话已归档。
  首次加载三次采样中位数由 3764 ms 到 4030 ms，线上首次加载仍约 4 秒，不能据此宣称稳定提速。
- 测试资源上限保持 Engine 1 个 worker、2 个查询线程、8 个在途请求、默认池大小 2；
  两个 Gateway 连接继续停用，邮件与计划任务继续暂停，原有停用 Dataset 未启用。
- 当前镜像摘要、源码、备份、回退点、镜像同步恢复及验收证据见
  [测试环境升级记录](releases/tai-test-20261114-v0069.md)。临时下载代理隧道已关闭。

### 内网 TAI/TBI 测试站点功能版本升级（2026-11-16）

- 测试站点 `test.tai.trinfo.net` 当前为 Customer 0.0.70 / TBI 0.0.32，包含批量元数据优化、
  图表设置与配色编辑、显式交互匹配及真实 Engine 图表链路相关改动。
- 发布流水线和自建 Registry 同步最终成功，应用镜像固定为
  `sha256:5065f6ffed4cf6bbe6cf5861f1055e3547b3c556137f30930a6d030a4c2eb0b1`。
  Engine 为 0.1.19，测试资源上限、独立数据库和出站动作限制沿用既有配置。
- 停写备份、异机 SHA-256、隔离数据库恢复、迁移、11 个服务、26 条查询路由、三类队列、
  公网登录与资源、七图并发查询、真实浏览器页面及一次简短真实问答通过。演示 12 个容器状态比对一致。
- 镜像同步补齐、备份、实际验证范围及回退点见
  [本次发布记录](releases/tai-test-20261116-v0070.md)。P1 停用 Dataset 和 102 空图表限制仍按原状态记录。

### 内网 TAI/TBI 测试站插件版本管理升级（2026-12-07）

- `test.tai.trinfo.net` 已升级至 Customer 0.0.92、tBI 0.0.49、Agno 0.1.7，继续使用独立的
  `frappe-test` 和 `frappe-test-agno` 项目。Engine 0.1.21 与 Redis 8.6.7 保持原容器。
  `deployment.json` 已同步实际 Agno 镜像。正式站项目及其 Engine 容器身份核对一致。
- 停写后的两库归档已在 2.185 隔离恢复，异机备份完成 SHA-256 核对。迁移后维护模式恢复为 0，
  调度保持暂停、邮件保持静默。11 个服务、26 条查询路由、公网登录与 Agno 插件读取均通过。
- 固定镜像摘要、备份与回退点、Registry 补同步和验收范围见
  [本次发布记录](releases/tai-test-20261207-v0092.md)。

### 内网 TAI/TBI 正式站点对齐测试版本（2026-11-18）

- 正式站点 tai.trinfo.net 当前为 Customer 0.0.70 / TBI 0.0.32 / frappe_ext 0.0.15 / Engine 0.1.19，
  固定镜像与 test.tai.trinfo.net 一致。临时补丁已确认纳入目标源码并撤回，迁移、异机备份与隔离恢复通过。
- 正式业务记录数量核对通过，维护模式 0、调度器启用，三类队列、26 条查询路由、公网登录、
  AHRD 七图及 XuzhouHDL Gateway 三轮并发、浏览器 BI/AI 页面和一次真实问答通过。
- AmborTest 远端 SQL Server 拒绝 biread 登录，旧 0.0.67 镜像的最小查询同样失败，尚需维护数据源认证。
  P1 既有停用 Dataset 和 102 无启用图表的限制继续存在。测试项目容器身份核对一致。
- 固定版本、恢复点和实际验证范围见[本次发布记录](releases/tai-customer-20261118-v0070.md)。

### tai.trinfo.net 时差检测临时接口（2026-11-18）

用户要求仅临时补齐Gateway v0.3.12配套接口；正式镜像仍为Customer 0.0.70 / TBI 0.0.32 / Engine 0.1.19，没有重建或重启容器。新增单个时差检测模块及接口错误中文翻译，真实AH-IT-02自动上报已验证正常。该新增模块不在通用patch.py第一版修改既有文件的范围内，台账位于 `/opt/tsuite-deploy/patches/frappe-customer/additions/tbi-clock-api-20261118/`；旧标准补丁列表不显示它。后续正式升级必须额外检查该台账，证明目标TBI包含 `1c1349265a43da8858a0e933e025cc05cb0b55a3`，再安排专用撤回。备份、验证及命令见[临时接口记录](releases/tai-customer-20261118-clock-api-overlay.md)。

## 3. 不可违反的边界

- 不在 Git、聊天、命令参数或普通日志中写入 OAuth Secret、FRP Token、Registry 密码、GHCR Token、Vault 密码、
  数据库密码或 SSH 私钥；只记录受限文件路径。
- 不把开发机私钥复制到控制机。控制机必须使用独立 identity，公钥按最小权限授权。
- 不移动或覆盖已经发布的 Git Tag，不覆盖已经部署过的镜像 Tag；修复后递增版本重新发布。
- 构建使用的 `tsuite-base`、`tai-chat`、`transinfo-ui` 等共享组件必须是远端已存在、版本匹配的
  不可变 Tag。所谓“最新”是最新正式 Tag，不是 `main`、`latest` 或本地工作区内容。
- 不把“旧 Compose 接管”当成日常升级。已有 `/opt/tsuite-deploy/deployment.state` 且当前容器使用
  TSuite 目标 sites volume 时，应走升级流程。
- 不因 Docker network 地址冲突直接删除正在运行的网络、容器或 volume。先识别占用者，再选择未占用
  子网或停止已确认废弃的旧项目。
- 不自动恢复升级前数据库。Frappe schema 迁移未必向后兼容，回退镜像前必须评估数据库兼容性。
- 不删除旧容器、旧 volume 或备份，直到新部署登录、后台任务和关键业务验证全部通过。
- 临时支持会话提供完整 root 权限，必须获得客户授权；完成后立即关闭，不等待自动过期。

## 4. Agent 开始任务时的固定检查

先确认工作目录和仓库规则：

```bash
cd /srv/tsuite-deploy/repositories/tsuite_deploy
sed -n '1,220p' AGENTS.md
git status --short
git remote -v
git fetch --tags origin
```

存在无关未提交修改时必须保留，不得 reset、checkout 或覆盖。需要更新仓库时，先说明冲突文件并采用
不会破坏现场修改的方式处理。

检查控制面：

```bash
systemctl is-active nginx tsuite-frpc tsuite-connect-console tsuite-github-egress
curl -fsS http://127.0.0.1:8081/_tsuite-control-health
curl -sS -o /dev/null -w '%{http_code}\n' https://edge.trinfo.net/_tsuite-control-health
curl -sS -o /dev/null -w '%{http_code}\n' https://edge.trinfo.net/connect/
```

预期公网健康检查为 `200`，未登录支持页面通常为 `401` 或进入 GitHub 登录流程。若服务异常，先读取：

```bash
journalctl -u tsuite-frpc -u tsuite-connect-console -u tsuite-github-egress -n 200 --no-pager
```

不得在未诊断原因前反复重装服务。

## 5. 判断任务类型

### 5.1 新安装

客户服务器没有目标站点、没有需保留的 sites volume，也没有有效的 TSuite 部署状态。使用
`single-node` 新安装流程。

### 5.2 已有 TSuite 部署升级

`/opt/tsuite-deploy/deployment.state` 存在，当前站点和目标 sites volume 已由生成的 Compose 使用。
重新运行 `sudo tsuite-deploy`，输入新镜像 Tag。脚本会备份、拉取镜像、重建容器、安装缺失应用、
执行 `bench migrate` 和健康检查。

### 5.3 旧 Compose 首次接管

站点仍由另一份 Compose 和旧 sites volume 运行，且尚未成功纳入 `/opt/tsuite-deploy`。只有此场景才使用
`--adopt-existing-site`。接管成功后，后续一律按“已有 TSuite 部署升级”处理。

### 5.4 多节点 Ansible 部署

目标属于 Control、Runtime、Customer、Database 或 Relay inventory 时，使用 `multi-node/ansible`，
不得混用单机交互脚本。先阅读 [多节点部署说明](../multi-node/README.md)。

## 6. 发布镜像

### 6.1 发布前证明目标提交已推送

在业务仓库执行：

```bash
git status --short
git fetch origin --tags
git rev-parse HEAD
git rev-parse origin/<目标分支>
git log -1 --oneline
```

工作区必须没有遗漏的目标改动，远端目标分支必须包含待发布提交。创建 Tag 后再次证明：

```bash
git merge-base --is-ancestor <必须包含的提交> <发布Tag>^{commit}
git ls-remote --exit-code --tags origin refs/tags/<发布Tag>
```

第一条命令返回 `0` 才表示 Tag 包含目标提交。

### 6.2 共享组件版本

检查业务镜像的发布工作流或构建参数，确认 `tsuite-base` 及其他共享组件：

1. 使用 `v<version>` 不可变 Tag；
2. Tag 与组件自身版本一致；
3. 远端 Tag 已存在；
4. 选择的是最新正式版本；若最新版本不兼容，必须记录固定旧版本的理由。

不要仅凭本地缓存或镜像列表判断“最新”。

### 6.3 触发并跟踪构建

Frappe 业务镜像由 `transinfosh/tsuite` 统一构建：`tsuite-framework` 是框架层，`tsuite-apps` 是
应用层。两者都由 `release/*.json` 清单锁定不可变 Tag 和提交，清单改动走 PR，再从 `main` 触发：

```bash
gh workflow run publish-tsuite-framework.yml --repo transinfosh/tsuite --ref main
gh workflow run publish-tsuite-apps.yml --repo transinfosh/tsuite --ref main
gh run list --repo transinfosh/tsuite --limit 10
gh run watch --repo transinfosh/tsuite <run-id> --exit-status
```

应用仓库打 Tag 不再自动构建业务镜像；`frappe_ext` 发布也不再自动构建框架镜像。发布步骤、失败
处理和切换清单见
[镜像发布](https://github.com/transinfosh/tsuite/blob/main/docs/%E5%B9%B3%E5%8F%B0/Docker%E9%95%9C%E5%83%8F%E4%BB%93%E5%BA%93/%E9%95%9C%E5%83%8F%E5%8F%91%E5%B8%83.md)。

独立 Python 服务（`tai-service`、`tbi-engine`、`tai-auth`）仍由本仓库 `.github/workflows/build-images.yml`
构建。使用 GitHub CLI 时必须指定仓库并持续跟踪：

```bash
gh workflow list --repo transinfosh/<repo>
gh run list --repo transinfosh/<repo> --limit 10
gh run watch --repo transinfosh/<repo> <run-id> --exit-status
```

构建成功后记录源码 commit、版本和 GHCR 的完整镜像摘要。若 Actions 摘要未提供 digest，用获准的
GHCR 只读凭据查询精确标签。构建失败时修复根因并发布新 Tag。接下来由 AI 按下文等待镜像就绪。

### 6.4 部署镜像来源与已有 Compose

#### 等待镜像同步后再部署

2.52 每 5 分钟扫描 GHCR。等待时间取决于下一轮扫描、前序镜像排队、缺失层大小、传输速度和写入校验。
大镜像可能超过 10 分钟。从 GHCR 发布成功起，由 AI 在同一任务内持续跟踪，以目标镜像验收为准。

1. 展开目标 Compose 或 inventory，列出本次部署实际使用的全部镜像。对每个新发布的镜像记录
   `registry.trinfo.net` 上的精确版本和 GHCR 源摘要。多平台镜像使用最外层清单索引的摘要。
2. 用 Registry 只读账号立即检查目标地址。标签暂未出现时，每 30–60 秒重新查询一次。本次新发布镜像的
   目标摘要与源摘要一致，且完整镜像清单通过部署检查后，即可进入备份、重建和迁移步骤。
3. 如果目标尚未就绪，查看 2.52 的白名单、扫描时间和下载日志。确认当前版本仍在排队、下载或正常重试时，
   继续等待并定期复查。若该包在发布后完成了一轮扫描，目标版本仍不可读，检查是否漏扫或存在同步错误。

   ```bash
   sudo systemctl is-active registry-ghcr-sync.service registry-ghcr-tunnel.service
   sudo cat /var/lib/registry-ghcr-sync/status.json
   sudo journalctl -u registry-ghcr-sync.service -n 100 --no-pager
   ```

4. 如果鉴权失败、目标摘要不同或同步停滞，暂停现场部署，记录镜像名、版本、期望摘要与当前状态，
   按本节链接的 GHCR 镜像同步运维手册排查或补传精确版本。现场容器继续运行，直到镜像门禁通过。
   禁止用 `latest`、其他版本或 GHCR 地址临时代替目标镜像。

在 2.52 可用安装好的 `/usr/local/libexec/registry/crane digest` 查询目标标签的摘要。使用已授权的
只读 Docker 登录配置，保留 `registry.trinfo.net` 的 `NO_PROXY` 设置。命令返回的摘要与 GHCR
发布摘要比对；随后用 `tools/check-registry-images.py` 核对全部镜像的 manifest 均可读。
状态文件中的成功扫描时间只用于定位进度，部署依据为实际目标镜像和摘要。

#### 部署镜像清单

部署与升级先按[镜像来源契约](../shared/contracts/README.md#镜像来源)读取本次全部镜像，
包括数据库、Redis、独立服务和临时备份工具。默认使用自建仓库和只读账号；部署前检查完整镜像清单，
构建工作流继续向 GHCR 发布，2.52 轮询同步到自建仓库。核对目标摘要后再部署，缺少版本时按
[GHCR 镜像同步运维手册](https://github.com/transinfosh/tsuite/blob/main/docs/%E5%B9%B3%E5%8F%B0/Docker%E9%95%9C%E5%83%8F%E4%BB%93%E5%BA%93/GHCR%E9%95%9C%E5%83%8F%E5%90%8C%E6%AD%A5%E8%BF%90%E7%BB%B4%E6%89%8B%E5%86%8C.md) 检查或补传。

AI 直接维护现场 Compose 时也执行该契约。保留项目名、volume、端口、Secret、网络与原版本；
先备份原 Compose/`.env`，只变更镜像来源并核对源目标摘要。运行中的容器无需为了修改拉取地址而重建，
配置准备完成与容器实际切换分别记录；下一次经授权升级时再按原流程重建、迁移和验收。
旧 `deployment.state` 与实际运行版本不一致时，以现场证据为准，不根据旧 inventory 覆盖运行版本。

## 7. 创建客户临时支持会话

1. 运维人员打开 `https://edge.trinfo.net/connect/`，使用获准的本地账号、密码和 TOTP 登录；GitHub 组织账号作为备用登录方式；
2. 使用固定、可复用的客户环境标识，例如 `dtaut-srm-prod-01`；同一机器不要每次换名字；
3. 点击“创建会话”；一次创建即返回默认 Linux 客户命令和支持端命令。需要 Windows 客户机时点击客户命令旁的 Windows 按钮，页面自动更新命令；客户接入前可以切换，接入后被控机系统锁定；
4. 将页面生成的客户执行命令通过安全渠道交给客户；领取链接默认 15 分钟有效；
5. 客户执行页面提供的单条接入命令，无需另输会话码；
6. 页面状态变为“已连接”后，记录完整 12 位会话 ID。

页面不持久保存原始客户或支持机命令，这是安全设计，不是数据丢失。需要重发时关闭旧会话并
创建新会话，不尝试从日志恢复 Token。

客户机可能因断网、强制关闭或旧版清理失败而残留 `/etc/tsuite-support-client`。新版 bootstrap 会
使用新会话的专用登记密钥向 edge 核对残留配置中的完整旧会话 ID：只有 edge 已将旧会话标记为
`closed` 或 `expired` 时才自动清理本机残留并继续；任何活动状态、缺失状态或无效本机配置都拒绝
覆盖。不要为绕过检查而直接删除临时用户、sudoers 或会话目录，应先查清 edge 与客户机两侧状态。

在控制机查看会话状态的受限命令为：

```bash
sudo -n -u tsuite-connect-operator \
  /usr/local/bin/tsuite-connect-console-action list
sudo -n -u tsuite-connect-operator \
  /usr/local/bin/tsuite-connect-console-action show <SESSION_ID>
```

开始部署前必须确认状态为 `enrolled`、`tunnel_reachable` 为 true，且未超过当前 `expires_at`。
新会话从接入起按闲置窗口自动续期，仅实际标准输入和发起 `run` 的那一次命令输入计为活动；
任务运行、输出、页面刷新与隧道保活均不续期。长任务无输入超过闲置窗口仍会到期。`expires_at` 会变化，不能按创建时缓存的期限删 key。新逻辑只作用于升级后重新创建的会话。

### 任意 Linux / Windows 支持机到客户

支持机执行页面生成的支持命令即可，完整会话 ID 已绑定在凭据中。工具自动在支持机生成
私钥，通过 Edge 的 HTTPS 接口向控制机领取一次性会话专属证书，然后直接经 Edge 的受限
SSH 代理到客户；无需 GitHub 再登录或到控制机的 SSH 权限。客户未接入时自动等待。
凭据默认 15 分钟内领取且仅能领取一次，必须像密码一样保管完整命令。再次连接使用工具
输出的本机 `connect.py --resume` 命令；支持机不保存控制机或 Edge 的长期私钥。

Windows 支持机在会话命令页选择“支持机操作系统 = Windows”，使用原生 64 位 PowerShell 5.1/7
和 OpenSSH Client，无需 WSL/Python。AI 首次执行网页支持命令时追加 `-Command 'hostname'`；
再次连接通过独立 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File <本机会话目录>/connect.ps1
-Mode Resume -Command '<远端命令>'` 进程执行，并检查退出码。Linux 客户命令传给远端 Shell，Windows
客户命令自动以 PowerShell UTF-16LE 编码执行。支持机与客户机系统选项独立；客户命令仍按客户机系统生成。
Windows 原生支持机要求 Windows 10 1809+ / Windows 11 / Server 2019+；详细生命周期和验收见专项说明。

支持机的真实输入沿用原活动上报机制，状态轮询不续期。网页普通关闭仍由控制机原有独立
operator key 确认客户清理，随后撤销 Edge CA 信任和隧道；支持机的本地清理程序按会话状态和
最后确认租约删除临时文件。协议变更时，客户 Linux/Windows CA 信任、Edge manager/bridge/受限 Shell 与
控制机 broker/页面/sudoers 必须同步更新；已接入旧会话继续使用原连接方式。

### 控制机到客户的 SSH 前置条件

控制机的 `tsuite-connect-operator` broker 独占 bridge、edge forced proxy 和每会话客户私钥；Web
服务与日常账号均不能直接读取这些文件。broker 固定 edge 与客户 Host Key，并根据完整 12 位会话 ID
选择对应的独立客户 identity。禁止绕过 broker 读取密钥、手工拼接 SSH，或使用
`StrictHostKeyChecking=no`。

页面显示会话已连接后，先读取状态；只有 `status=enrolled` 且 `tunnel_reachable=true` 才能连接：

```bash
SESSION_ID=<SESSION_ID>
sudo -n -u tsuite-connect-operator \
  /usr/local/bin/tsuite-connect-console-action show "$SESSION_ID"
sudo -n -u tsuite-connect-operator \
  /usr/local/bin/tsuite-connect-console-action ssh "$SESSION_ID"
```

执行单条远端命令使用 broker 的 `run`，不要把密码或 Token 拼入命令行：

```bash
sudo -n -u tsuite-connect-operator \
  /usr/local/bin/tsuite-connect-console-action run "$SESSION_ID" -- sudo tsuite-deploy
```

## 8. 客户单机升级标准流程

### 8.1 只读盘点

进入客户服务器后先执行并保存非敏感结果：

```bash
hostnamectl
timedatectl status
docker version
docker compose version
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}'
docker network ls
sudo grep -E '^STATE_(SITE_NAME|IMAGE|APPS|DB_MODE|DOCKER_SUBNET|ADOPT_)' \
  /opt/tsuite-deploy/deployment.state
sudo docker compose --project-directory /opt/tsuite-deploy \
  -f /opt/tsuite-deploy/compose.generated.yaml ps
```

对数据库只记录模式、主机、端口和版本，不输出密码。若 PostgreSQL 安装在宿主机，明确记录服务端主版本；
镜像中的 `pg_dump` 版本较低时，当前单机脚本会使用匹配主版本的临时 PostgreSQL 客户端备份。

同时检查网络是否重叠：

```bash
docker network inspect $(docker network ls -q) \
  --format '{{.Name}}: {{range .IPAM.Config}}{{.Subnet}} {{end}}'
ip -4 route show
```

### 8.2 备份与部署工具

先确认客户服务器本机有足够空间。常规升级的数据库、站点配置、公私有附件和 Compose 配置备份只保存在客户服务器的持久存储中，例如现有 sites volume 或部署目录下的 `rollback/<UTC时间>/`。
迁移前在本机确认备份文件可读并校验 SHA-256。控制机仅在部署记录中保存备份的本机路径、时间和摘要。
定期异机灾备按独立计划执行。高风险迁移需要额外的异机副本时，按该次变更的备份安排执行。

更新部署工具不会自动升级应用：

```bash
curl -fsSL https://raw.githubusercontent.com/transinfosh/tsuite_deploy/main/install.sh | sudo bash
sudo tsuite-deploy --dry-run
sudo tsuite-deploy
```

正式生产宜通过 `TSUITE_DEPLOY_REF=<不可变Tag或commit>` 固定部署工具版本。交互时沿用现有站点、数据库模式、
密码和网络，只有应用镜像输入新的已验证 Tag。不得因本次是“升级”而重新执行接管。

### 8.3 迁移和验证

`tsuite-deploy` 对已有站点会自动执行 `bench migrate`。仍需从日志确认 migrate 成功，而不是只看脚本退出码：

```bash
cd /opt/tsuite-deploy
sudo docker compose -f compose.generated.yaml ps
sudo docker compose -f compose.generated.yaml logs --tail=200 backend scheduler queue-short queue-long
sudo docker compose -f compose.generated.yaml exec -T backend \
  bench --site <SITE_NAME> list-apps
```

然后验证：

- 运行镜像 Tag/digest 与发布记录一致；
- 站点首页和登录正常；
- Redis、WebSocket、scheduler、short/long queue 正常；
- 目标 app 已安装，schema 和 patch 已迁移；
- 本次变更涉及的关键业务流程可用；
- 无持续增长的 traceback、重启循环或失败 job。

## 9. 失败处理与回退

升级失败时先保存现场日志，不要立即清理。`/opt/tsuite-deploy/rollback/<UTC时间>/` 保存配置快照，脚本
会输出恢复 `.env`、Compose、deployment state 和 `frappe_docker` commit 的命令。

处理顺序：

1. 判断失败发生在备份、拉取、网络创建、容器启动、migrate 还是健康检查；
2. 若数据库尚未迁移，可恢复旧配置和旧镜像后验证；
3. 若 migrate 已修改数据库，先评估 patch 可逆性；未经确认不要只回退镜像；
4. 需要恢复数据库时，使用已校验的站点备份，并记录恢复时间点和 SHA-256；
5. 恢复后重新验证站点、队列、调度器和业务功能。

网络重叠错误 `Pool overlaps with other one on this address space` 不是 PostgreSQL 升级问题。读取现有 Docker
网络、路由和 `STATE_DOCKER_SUBNET` 后，选择不冲突子网；只有确认旧项目已经完全接管且无需保留时，才停止
并删除旧 Compose 资源。

## 10. 结束会话与交付记录

### 验收后镜像清理

升级前，在每台目标 Docker 宿主机上记录本次升级涉及的各 Compose project 容器的实际镜像 ID。
用 `docker ps -aq --filter "label=com.docker.compose.project=$project"` 列出对应容器，再用
`docker container inspect --format '{{.Image}}' <容器ID>...` 记录镜像 ID，每行一个。保存到本机
此次回退记录。固定的 Tag 或 RepoDigest 也可作为显式保留引用。同一宿主机升级多个项目时合并本次各项目的旧镜像。

单机脚本保存清单到 `rollback/<UTC时间>/image-ids.txt`。脚本验证 HTTP 并写入部署状态后，
自动预演再执行清理。预演失败、既有部署无法读取回退清单或清理执行失败时给出警告，
部署结果仍以部署本身为准。仍需完成第 8.3 节的业务验收，并查阅脚本的清理记录。

使用现场 Compose 或 Ansible 部署时，现场验收通过后，在各目标 Docker 宿主机上使用同一版本仓库中的
[`tools/prune-old-images.py`](../tools/prune-old-images.py)：

```bash
sudo python3 tools/prune-old-images.py --dry-run --keep-from-file "$rollback_image_file" --prune-builder
# 复核 KEEP 和 REMOVE 后，再执行：
sudo python3 tools/prune-old-images.py --apply --keep-from-file "$rollback_image_file" --prune-builder
```

首次全新安装没有上一版时，省略 `--keep-from-file`。默认有任一回退引用未匹配即停止清理，
此时应先核对升级前清单。工具保留全机运行中容器和其他仍存在的容器引用的镜像，以及本次指定的上一版
回退镜像。其余未引用本地镜像按 ID 删除，Docker 报多标签或其他冲突的镜像保留并记录异常。
需要释放一次性容器引用时，可在预演和执行时都加 `--remove-exited-configurator <project>`，仅处理指定项目
退出码为 0 的已退出 configurator。清理禁止删除数据卷或备份。保存清理输出及前后 `df -h /` 的可用空间。

### 关闭会话与记录

部署验证完成后，在支持管理页点击红色“关闭会话”并确认。普通关闭会先通过客户通道确认清理任务已经
调度，之后才撤销堡垒机连接并删除控制机的会话私钥；若撤销失败，控制机会持久化清理确认并可在客户
隧道消失后继续重试。普通“关闭”按钮
只返回列表。只有运维人员记录客户侧残留风险后，才可在控制机执行带 `--closed-by` 与 `--reason` 的
`force-close`；强制关闭不代表客户清理完成，仍需依赖客户 expiry timer 并跟踪残留。edge 历史必须
保留关闭人、关闭方式与关闭原因。

每次交付至少记录：

```text
客户环境标识：
站点：
会话 ID：
部署前镜像：
部署后镜像：
业务源码 commit：
镜像 digest：
tsuite_deploy commit/ref：
数据库模式与版本：
客户服务器上的备份路径、时间与 SHA-256：
migrate 结果：
健康检查结果：
回退点：
镜像清理结果、保留的回退镜像及清理前后磁盘余量：
执行人和完成时间：
```

记录中不得包含一次性会话码、密码、Token 或私钥。

## 11. 多节点最小命令链

多节点部署必须使用对应 inventory 和加密 Vault：

```bash
cd /srv/tsuite-deploy/repositories/tsuite_deploy/multi-node/ansible
ansible-playbook -i inventories/<inventory>/hosts.yml playbooks/preflight.yml \
  --vault-password-file <受限Vault密码文件>
# deploy-all 前从各目标 Docker 宿主机记录本次升级前的镜像 ID。
ansible-playbook -i inventories/<inventory>/hosts.yml playbooks/deploy-all.yml \
  --vault-password-file <受限Vault密码文件>
ansible-playbook -i inventories/<inventory>/hosts.yml playbooks/verify.yml \
  --vault-password-file <受限Vault密码文件>
```

完成 verify 和现场验收后，在各目标 Docker 宿主机上按[验收后镜像清理](#验收后镜像清理)先预演再执行，
使用该宿主机的回退清单，记录清理前后的磁盘余量。

实际 inventory 和加密 Vault 保存在控制机，不从聊天重建。修改 inventory 前先备份加密文件，验证时避免
任何 `--diff` 或高 verbosity 输出 Secret。正式环境应使用 digest 锁定；内部演示允许 Tag 的配置不能复制到生产。

## 12. 控制面维护与恢复

控制机服务：

```text
nginx.service
tsuite-frpc.service
tsuite-connect-console.service
tsuite-github-egress.service
tsuite-connect-operator-gc.timer
```

控制机日常免密权限由 `/etc/sudoers.d/tsuite-deploy-operator` 限定，只允许：

- 页面以 `tsuite-connect-operator` broker 身份执行会话 `create`、接入前 `set-platform`、`list`、`show`、普通 `close`；
- `adam` 以 broker 身份执行 `list`、`show`、带关闭人参数的普通 `close`、带原因的 `force-close`、
  `ssh` 和 `run`；
- 精确重启 `nginx`、`tsuite-frpc`、`tsuite-connect-console`、`tsuite-github-egress`。

2026-09-08 现场更新：用户已为 `adam` 增加 `(ALL : ALL) NOPASSWD: ALL`，
已通过 `sudo -n -l` 和 `sudo -n /usr/bin/id -u`（返回 `0`）核实；当前控制机部署无需再次输入 sudo 密码。
上面的精确会话与重启规则仍保留。旧配置备份
`/srv/tsuite-deploy/backups/control-sudoers/99-tsuite-bootstrap.before-hardening` 不应作为部署步骤恢复。

edge 服务：

```text
caddy.service
tai-frps.service
tsuite-support-gc.timer
```

控制面备份必须异机保存，至少包含：

- `/etc/frp/frpc.toml`；
- `/etc/tsuite-connect-console/`（仅 OAuth 配置）；
- `/etc/tsuite-connect-control/`（必须作为 Secret 加密备份）；
- 不备份 `/var/lib/tsuite-connect-operator/sessions/`；其中是短期会话私钥，关闭或过期后必须删除；
- `/srv/tsuite-deploy/repositories/` 中的 inventory 与加密 Vault；
- Vault 密码文件和部署 identity（通过独立 Secret Manager 或离线加密备份）；
- edge 的 Caddy、FRPS、support-session 配置和 SSH Host Key。

恢复到新机器时，先恢复 SSH Host Key 或显式更新固定指纹，再恢复受限密钥和服务。禁止为“快速恢复”关闭
Host Key 校验。

## 13. 当前上线前仍需闭环的事项

以下项目没有完成前，系统可用于受控部署，但不能称为完全无人值守：

1. 配置控制机和 edge 的异机备份，并完成一次恢复演练；
2. 为 FRPC、支持管理页和会话 GC 配置告警；
3. 为会话历史和客户环境登记建立保留期、归档与分页策略。

Agent 每次开始部署时应先检查这些事项的当前状态。若缺项直接影响本次任务，应先补齐；若不影响本次受控
操作，应在交付记录中明确剩余风险，不能静默忽略。

## 14. 专项文档

- [仓库总览](../README.md)
- [部署控制机](../control-node/README.md)
- [临时远程支持会话](https://github.com/transinfosh/tsuite-connect)
- [单机部署](../single-node/README.md)
- [多节点部署](../multi-node/README.md)
- [共享部署契约](../shared/contracts/README.md)
- [临时 Python / 提示词补丁](../patch-deploy/README.md)

## 15. 临时补丁与正式升级衔接

不改变依赖、数据库结构或前端资源的小范围 Python / 提示词修复，可在控制机使用
`patch-deploy/patch.py` 的 `check`、`apply`、`status` 和 `rollback`，遵循专项文档的维护窗口要求。
指定已推送 commit；先核对全部应用容器，再保存目标宿主机和控制机备份。
不能通过只修改 backend、执行整套 `bench update` 或重建容器来应用临时补丁。

正式升级前先查询补丁台账。存在活跃补丁时，为每个涉及 app 执行 `verify-upgrade`，
证明正式源码提交包含修复；未完成或回滚失败的补丁先处理，不继续升级。
镜像准备就绪后，在同一维护窗口撤回补丁，再按现有正式升级流程执行迁移与验证。
这一步需要明确执行；第一版未自动嵌入全部历史单机与 Ansible 部署入口。

## 使用独立支持服务

业务部署统一使用 `adam@192.168.2.52` 上现有的支持服务，入口为
[支持管理页面](https://edge.trinfo.net/connect/)。按本手册创建会话、执行页面当前生成的命令、
完成业务部署并关闭会话，无需在部署仓库下载或安装支持工具。

支持工具源码、发布、安装和升级由 [tsuite-support](https://github.com/transinfosh/tsuite-connect)
独立维护。`tsuite_deploy` 不锁定支持工具版本，也不自动升级服务；安装新的业务部署节点不安装支持服务。
支持服务维护应在独立仓库执行，并先阅读其 `docs/operations.md`；
本手册继续负责业务部署、部署机及现有 FRP、Nginx/Caddy 共享路由。
