# 当前开发状态

2026-12-22 · [文档目录](../README.md) · [交接](SESSION_HANDOFF.md) · [整理前开发流水](../archive/2026-12-22/DEVELOPMENT_STATUS.md)

| 范围 | 已确认 | 验证边界 |
| --- | --- | --- |
| 客户端 | [源码版本](../../pubspec.yaml) 2.2.6+216，[用户库 schema 26、题库 schema 1](database_current.md)。[v2.2.6 发布说明](../release-notes/v2.2.6.md) | `1a69af4` 包含后续修复。本轮未发布客户端，不能把当前源码行为归给已安装的 v2.2.6 |
| 自建同步 | [2026-12-22 部署](../operations/SYNC_2026-12-22.md)的 Worker `b07e4ae5-88b1-4f77-9978-33e939243408` 接管 100% 流量，主备域协议 2，未授权请求返回 401 | 未迁移数据库、核对存量或做生产写入测试。上次协议迁移见[11 月回执](../operations/SYNC_V2_DEPLOYMENT.md) |
| Discussion #36 | [D1–D9 修复](audits/DISCUSSION_36_REPAIR.md)覆盖云同步、智能更新、数据库、网络及遗留组件。Flutter 539 通过、4 跳过，Dart 分析无问题，同步后端 18 项、AI 后端 40 项及教材 Worker 通过 | 原卡死未复现，缺故障设备堆栈。主机首次投影仍有 307–622ms 排队样本。当前移动端性能与历史数据待复核 |
| 白盒清单 | [复核与重现](audits/DEBT_RECHECK_2026-12-22.md)确认每日计划算法和夏令时统计缺口。已按用途整理开发、审计、题库、部署、发布、历史文档 | 独立审计的 3 个失败断言对应 2 个问题，未混入常规测试。剩余工作以[维护台账](TECHNICAL_DEBT.md)为准 |
