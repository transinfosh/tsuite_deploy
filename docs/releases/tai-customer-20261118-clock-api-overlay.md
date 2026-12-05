# tai.trinfo.net 临时时差检测接口补丁

用户要求仅临时新增Gateway配套接口，不完整部署。正式镜像保持Customer 0.0.70 / TBI 0.0.32 / Engine 0.1.19，未改Compose、数据库schema、依赖、提示文案或云端表单前端。

2026-11-18在2.52控制机执行单独的新增模块补丁：向frappe-customer全部8个应用容器加入 `tbi/data_gateway_clock.py`，来源为已推送TBI提交 `1c1349265a43da8858a0e933e025cc05cb0b55a3`，模块SHA-256为 `369b1a88d72680c4653577989d785ee869ffb64ea928d4cc4bae90e360ce32c8`。`translations/zh.csv`仅追加接口错误的中文译文并刷新翻译缓存；英文及中文显示均验证。没有重启或重建任何容器，没有运行migrate或修改系统时间。

接口公网HTTPS可访问，错误设备Token正确返回403。已从真实AH-IT-02自动上报读取到 `status=ok`，估算偏差 `-0.0` 秒，样本时间 `2026-11-18T05:38:35.338473+00:00`。这是约值及单次样本，不表示绝对时间精度保证。原正式站、独立测试站、Engine容器的ID、镜像、启动时间和重启数均保持。

## 备份和撤回

通用 `patch-deploy/patch.py` 第一版不支持新增文件，本次使用专用脚本，不将其伪装成可由旧工具自动撤回的修改文件补丁。原文件存在状态/权限/内容在修改前异机保存。

- 2.183台账和操作脚本：`/opt/tsuite-deploy/patches/frappe-customer/additions/tbi-clock-api-20261118/`。
- 2.52备份、脚本、来源、应用和验证记录：`/srv/tsuite-deploy/release-work/tbi-clock-api-overlay-20261118/`。
- 修改前异机 `before.json` 的SHA-256：`0197fe10a6e7a61e406b67a2ab6da0852c64b32e0184af896d3291b4a2cc7dc6`。
- 数据库无修改，不需要数据库回退；撤回脚本恢复CSV、移除新增模块，并重启原应用容器清除导入缓存，须安排维护窗口。

在2.52检查和撤回：

```bash
ssh -i ~/.ssh/tsuite_deploy_ed25519 adam@192.168.2.183 \
  'sudo python3 /opt/tsuite-deploy/patches/frappe-customer/additions/tbi-clock-api-20261118/host.py status'

# 仅在需要撤回且已安排维护窗口时执行
ssh -i ~/.ssh/tsuite_deploy_ed25519 adam@192.168.2.183 \
  'sudo python3 /opt/tsuite-deploy/patches/frappe-customer/additions/tbi-clock-api-20261118/host.py rollback'
```

## 正式升级前检查

该新增模块位于容器可写层，重建会丢失。标准patch.py只读取顶层JSON台账，不能反映本次additions子目录记录；未来维护必须同时检查本目录及现场README。目标TBI正式源码须包含上述1c13492提交；在维护窗口按专用脚本撤回后再升级。不能因标准补丁列表为空或仍显示0.0.32就推断无此临时接口。
