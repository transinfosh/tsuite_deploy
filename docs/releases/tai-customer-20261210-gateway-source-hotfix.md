# 2.183 正式站 tBI 网关来源导入临时补丁

2026-12-10（上海时区），在 2.183 正式站 `tai.trinfo.net`（Compose 项目 `frappe-customer`）应用临时补丁 `tbi-17901b2d4b64`。从 2.52 控制机执行，部署工具为 `fac60f7`。此前同一补丁已在测试站验证表和视图列表、字段读取、草稿导入与重复提交。 [tBI PR #106](https://github.com/transinfosh/tbi/pull/106)

## 基线与窗口

- 源码基线为 tBI 0.0.52（`ef2c3d5`），补丁提交为 `17901b2d4b640fa09f16110b624bf7cbc400ceb7`。同步 `tbi/semantic/automation.py` 和 `tbi/source_metadata.py`。
- 七个应用容器继续使用 `tsuite-apps@sha256:59fb0a47645a3f286c6142cbf66bfbead3365cd10aba1e0caa42effd6fb76d3e`（0.0.98）。容器原位停止并启动，ID 均保留。测试站、Agno、Engine 和 Redis 未重启。
- 17:07:18 至 17:07:20 的首次维护开关验证后恢复入口，未写入补丁。实际切换窗口为 17:07:46 至 17:08:13，开始前及停写后均为 0 个在途 tAI Run 和 0 个繁忙 RQ worker。
- 两个文件均与测试站补丁字节一致。站点数据库为 2.185 的 PostgreSQL 18.6。本次仅覆盖 Python 文件，无 schema 变更、迁移、镜像替换或镜像清理。

## 回退

- 2.183 台账为 `/opt/tsuite-deploy/patches/frappe-customer/tbi-17901b2d4b64.json`，应用后台账 SHA-256 为 `5fc3ee4f1a8a1533991174ca3af03c5922a7374d021bafabe48a081444340d87`。
- 2.52 回退备份为 `/srv/tsuite-deploy/backups/patches/adam_192.168.2.183/frappe-customer/tbi-17901b2d4b64.json`，SHA-256 为 `2e6fea52bea025b8220e735b25d158e2be60e681e22e8c7d7dcc0bad905654ec`。
- 回退在维护窗口用 `patch.py rollback`，指定 `--project frappe-customer --id tbi-17901b2d4b64`。正式升级前用 `verify-upgrade` 确认正式源码包含补丁，再按部署手册撤回。

## 现场验证

- 公网 ping 与登录入口返回 HTTP 200，tBI 查询容器健康，两个 RQ worker 均恢复注册。已确认 `maintenance_mode=0`、`pause_scheduler=0`。
- 正式站按原语义模型绑定复验。泰昌人防目录返回 3,815 个表和视图，样本字段 485 个。泰昌电材目录返回 3,810 个表和视图，样本字段 484 个。泰昌人防的所选来源同步预检也返回对应表和预检令牌。未在正式站创建语义草稿，实际导入以此前测试站验收为准。
- 首次验收在网关重连期间超时。业务读取随后恢复。WebSocket 日志另显示网关心跳接口返回 HTTP 429，站点的一个心跳限流计数器累计 3,770 次且无 TTL。仅为该计数器恢复配置约定的 60 秒过期，保留计数和阈值。
  17:12:32 核对两项登记均恢复为在线。之后同一限流计数器重新按 60 秒窗口创建，实查计数为 4、剩余 TTL 为 41 秒。再次读取两个工作区的来源目录和字段，结果数量与上次一致。

## 第二次累积热部署（18:31–18:32）

按用户要求将 [tBI PR #106](https://github.com/transinfosh/tbi/pull/106) 后续修复（源提交 `f8de8af`）一并热部署到 2.183 正式站，包含：锁外读取源库元数据、移除 `_get_source_workspace` 的连接与语义模型 `FOR SHARE` 锁、推荐关系按已绑定表收窄、批量导入名称投影复用、30 秒网关元数据期限，以及工作台每批 32 项分批提交与失败续跑前端和中文文案。

### 窗口与覆盖内容

- 维护窗口为 `2026-12-10 18:31:18 CST` 至 `18:32:47 CST`，停写前与停写后均为 0 个在途 `TAI Run` 和 0 个繁忙 RQ worker。
- 先通过 `patch.py rollback --project frappe-customer --id tbi-17901b2d4b64` 撤回初版 2 文件补丁，使 7 个应用容器回到 0.0.52（`ef2c3d5`）基线。
- **后端 Python 补丁 `tbi-6f1c43ddfce8`**：基于 `ef2c3d5` 构建并推送至 `origin/patch/gateway-semantic-source-import-f8de8af` 的 2 文件累积提交 `6f1c43ddfce84cb24b91bba189aa52b60f767c9e`（`tbi/semantic/automation.py`、`tbi/source_metadata.py`，与 `f8de8af` 字节一致），由 `patch.py apply` 同步至全部 7 个应用容器并原地重启容器（原容器 ID 均保留）。
  - 2.183 台账：`/opt/tsuite-deploy/patches/frappe-customer/tbi-6f1c43ddfce8.json`，SHA-256 `498ea749acf873952d14381014eb05571b3e3033f457611407c55384bbf28f19`。
  - 2.52 备份：`/srv/tsuite-deploy/backups/patches/adam_192.168.2.183/frappe-customer/tbi-6f1c43ddfce8.json`，SHA-256 `3b016c33256f26870729cd4f0803fe727865d371af4263564646069b87a11862`。
- **前端与中文翻译临时覆盖 `tbi-frontend-overlay-f8de8af`**（超出 `patch.py` 第一版 `.py` 边界，独立留档与双端备份，已全部写入 7 个应用容器并执行 `clear-cache` / `clear-website-cache`）：
  - `apps/tbi/tbi/public/frontend/tbi-desk.js`（`sites/assets/tbi` 软链指向该目录）：原基线 SHA-256 `620623183b8e88703884e6bb76b5fce88e9f4ae492bbd77465904b5d4cbaed2a`，覆盖后 `ac54d169b87a4430d57079a9cabd0651507261fbb56417a9adb3841ccd9cbdc8`。
  - `apps/tbi/tbi/translations/zh.csv`（在 `ef2c3d5` 基线上仅追加 PR #106 的 2 条中文翻译）：原基线 SHA-256 `df049d77440fbcb4874fec0a8c3a068fcc36922f248fa9702582305e59e1a8ea`，覆盖后 `6fdc4e04d9bc0328d34e8d28a46ef094a7b4df1513a2b1df4dab60fbfa21836b`。
  - 2.183 台账与原文件备份：`/opt/tsuite-deploy/patches/frappe-customer/additions/tbi-frontend-overlay-f8de8af/`（`manifest.json` SHA-256 `391b56b5e4188574d34b01f745ac0fbca3e9d8e5a8c783093987128b2d8d43a5`）。
  - 2.52 异地备份：`/srv/tsuite-deploy/backups/patches/adam_192.168.2.183/frappe-customer/tbi-frontend-overlay-f8de8af/`。

### 回退与正式升级前检查

- 撤回 Python 补丁：维护窗口执行 `patch.py rollback --project frappe-customer --id tbi-6f1c43ddfce8`。
- 撤回前端与翻译覆盖：从 `/opt/tsuite-deploy/patches/frappe-customer/additions/tbi-frontend-overlay-f8de8af/original/` 将 `tbi-desk.js` 与 `zh.csv` 拷回 7 个应用容器（`frappe:root` `0644`）并执行 `clear-cache` / `clear-website-cache`。
- 后续正式镜像升级前，须核实目标 tBI 镜像包含 `f8de8af`，并同时撤回 `tbi-6f1c43ddfce8` 与 `tbi-frontend-overlay-f8de8af`。

### 第二次现场验证

- 公网 `/api/method/ping` 与 `/login` 均返回 HTTP 200；公网 `/assets/tbi/frontend/tbi-desk.js` 实测 SHA-256 为 `ac54d169b87a4430d57079a9cabd0651507261fbb56417a9adb3841ccd9cbdc8`（与目标完全一致），`asset_version()` 已刷新为 `18efdde095d08200-18efd1261ecf9400-18efd105fd5eb000`。
- 7 个应用容器均正常运行且保留原 ID，`tbi-query` 状态为 `healthy`，2 个 RQ worker 空闲在线，`maintenance_mode=0`、`pause_scheduler=0`。
- 站点中文翻译缓存已实查命中 PR #106 新增的 2 条分批导入提示文案。
- 正式站只读复验（每入口独立事务，未创建草稿）：
  - 泰昌人防（`045f1ncvee`）：目录 3,815 项（0.71s），`dbo.!0125prodbycls` 21 列（0.24s），推荐关系 0 条（0.02s，跳过源库），同步预检通过（0.55s）。
  - 泰昌电材（`55iid07bt1`）：目录 3,810 项（0.55s），`dbo.!0126prodbycls` 21 列（0.23s），推荐关系 0 条（0.34s），同步预检通过（0.56s）。
- 附带观测：同一长事务跨多次网关查询期间若遇网关心跳更新登记记录，`tbi/data_gateway_enrollment.py` 的 `FOR SHARE` 会在 PostgreSQL `REPEATABLE READ` 下触发 `40001 SerializationFailure`，已记录待后续锁瘦身 PR 一并排查。
