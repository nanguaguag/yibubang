# 跨会话交接

2026-12-22 · [开发基线](DEVELOPMENT_STATUS.md) · [历史交接](../archive/2026-12-22/SESSION_HANDOFF.md)

## 本次完成

- `1a69af4` 保存 Discussion #36 产品修复、回归和[正式 Worker 回执](../operations/SYNC_2026-12-22.md)。主备域健康及未授权检查通过。未推送 Git 或发版客户端。
- 复核从 BUG、DEBT 到 A、M 和 #36 的历次记录。在[待修台账](TECHNICAL_DEBT.md)区分代码工作、待验证和条件性需求。在[复核记录](audits/DEBT_RECHECK_2026-12-22.md)保存复现命令及历史别名。
- [文档总入口](../README.md)按主题导航。强制阅读路径、审计脚本及客户端发布说明路径已保留。旧长日志在[归档](../archive/2026-12-22/README.md)。

## 未完成与下一步

**第一步**　先确认是否有获准的生产副本。用副本将 `sync_mutations` 按账号与实体和投影、墓碑、后续变更逐项核对，只输出差异。未确认前不重放旧事件，不修改生产用户数据。

- 本地可独立推进 M13、M12。先运行带 `RECHECK_DEBT` 的[审计用例](audits/DEBT_RECHECK_2026-12-22.md)，再分别修复计划入口配置和统计日界，补入常规测试。
- #36 需要反馈者版本及脱敏现场，再按[隔离取证方案](audits/DISCUSSION_36_FULL_AUDIT.md#真机取证和验收方案)复验 SQL 等待和慢帧。旧库、旧备份及设备数据未改写。
