# 跨会话交接

2026-12-22 · [开发基线](DEVELOPMENT_STATUS.md) · [历史交接](../archive/2026-12-22/SESSION_HANDOFF.md)

## 2026-12-22 客户端 v2.2.7

- [版本说明](../release-notes/v2.2.7.md)覆盖 v2.2.6 后合入的 PR #42–#54、`1a69af4` 同步修复和文档整理。`7c7c8ab` 合入远端章节转场变更。构建号 217，发布标签 `v2.2.7`，分发清单保留所有题库和历史数据字段。
- 本机 `flutter analyze --no-fatal-infos` 无问题，`flutter test --no-pub` 545 通过、4 跳过。同步后端类型检查及 18 项测试、教材 Worker 测试通过。[发布流程](https://github.com/nanguaguag/yibubang/actions/workflows/release.yml)负责四平台打包和发布，[产物列表](https://github.com/nanguaguag/yibubang/releases/tag/v2.2.7)包含安装包与清单。
- macOS 日常和发布工作流共用[打包脚本](../../scripts/build_macos_ci.py)。已在隔离副本对照 v2.2.6 公开包核实签名权限，并验证异常恢复。下次验收时先在独立 macOS 账户用测试凭据验证记住、重开及清除流程。
- 版本发布未处理历史事件或改动个人数据。M12、M13 仍可通过专项探针复现，Discussion #36 仍缺原始故障现场。

## 同步修复与白盒复核

- `1a69af4` 保存 Discussion #36 产品修复、回归和[正式 Worker 回执](../operations/SYNC_2026-12-22.md)。主备域健康及未授权检查通过。
- 复核从 BUG、DEBT 到 A、M 和 #36 的历次记录。在[待修台账](TECHNICAL_DEBT.md)区分代码工作、待验证和条件性需求。在[复核记录](audits/DEBT_RECHECK_2026-12-22.md)保存复现命令及历史别名。
- [文档总入口](../README.md)按主题导航。强制阅读路径、审计脚本及客户端发布说明路径已保留。旧长日志在[归档](../archive/2026-12-22/README.md)。

## 未完成与下一步

**第一步**　先确认是否有获准的生产副本。用副本将 `sync_mutations` 按账号与实体和投影、墓碑、后续变更逐项核对，只输出差异。未确认前不重放旧事件，不修改生产用户数据。

- 本地可独立推进 M13、M12。先运行带 `RECHECK_DEBT` 的[审计用例](audits/DEBT_RECHECK_2026-12-22.md)，再分别修复计划入口配置和统计日界，补入常规测试。
- #36 需要反馈者版本及脱敏现场，再按[隔离取证方案](audits/DISCUSSION_36_FULL_AUDIT.md#真机取证和验收方案)复验 SQL 等待和慢帧。旧库、旧备份及设备数据未改写。
