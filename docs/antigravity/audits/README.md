# 审计、修复和复现

先查[待修与验证台账](../TECHNICAL_DEBT.md)，再按基线追溯。[2026-12-22 编号对照](DEBT_RECHECK_2026-12-22.md)解释计数和本次复现结果。历史报告中的未修、未部署和行号仅适用于原基线。

| 范围 | 原始问题 | 后续证据 |
| --- | --- | --- |
| Discussion #36 | [全仓审计与设备现场](DISCUSSION_36_FULL_AUDIT.md) | [D1–D9 修复与复验](DISCUSSION_36_REPAIR.md) · [Worker 发布](../../operations/SYNC_2026-12-22.md) |
| M01–M15 | [启动、同步与维护](POST_A20_STARTUP_SYNC_MAINTENANCE_AUDIT.md) | [首页首轮优化](HOME_STARTUP_OPTIMIZATION_LOG.md) · [日期和计划入口重测](DEBT_RECHECK_2026-12-22.md) |
| A01–A20 | [v2.2.3 白盒报告](V2_2_3_WHITE_BOX_AUDIT.md) | [逐项修复日志](A01_A20_REPAIR_LOG.md) · [v2 首次上线](../../operations/SYNC_V2_DEPLOYMENT.md) |
| BUG、RISK、DEBT、QBM | [早期审计](../../archive/early-audits/AUDIT_REPORT.md) · [改进建议](../../archive/early-audits/improve.md) | [历次问题账本](../../archive/development-history/KNOWN_ISSUES.md) · [早期技术债](../../archive/development-history/TECHNICAL_DEBT.md) |

## 探针选择

- [#36 功能入口](discussion36_probe_test.dart)、[性能样本](discussion36_perf_test.dart)、[跨批中断](discussion36_sync_probe.mjs)按[修复复验命令](DISCUSSION_36_REPAIR.md#下一步与复验命令)运行。
- [M 系列 Flutter](post_a20_current_state_probe_test.dart) 和[后端](post_a20_backend_probe.mjs)见[复核记录](DEBT_RECHECK_2026-12-22.md)。额外断言会暴露当前未修缺陷。
- [旧版 Flutter](v2_2_3_reproduction_test.dart) 和[旧版 SQL](backend_sql_probe.py)为 aa0a2d9 历史证据，不能作为当前正确性门禁。
