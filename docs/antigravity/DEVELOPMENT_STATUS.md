# 当前开发状态

2026-12-22 · [文档目录](../README.md) · [交接](SESSION_HANDOFF.md) · [整理前开发流水](../archive/2026-12-22/DEVELOPMENT_STATUS.md)

| 范围 | 已确认 | 验证边界 |
| --- | --- | --- |
| 客户端 | [源码版本](../../pubspec.yaml) 2.2.7+217，[用户库 schema 26、题库 schema 1](database_current.md)。[v2.2.7 发布说明](../release-notes/v2.2.7.md) | 附注标签 `v2.2.7` 对应 PR #42–#54 和同步修复。分发产物见 [GitHub Release](https://github.com/nanguaguag/yibubang/releases/tag/v2.2.7) |
| v2.2.7 发布门禁 | 合并 #54 后 Flutter 分析无问题，545 项通过、4 项跳过。同步后端类型检查和 18 项测试、教材 Worker 测试通过 | 七个安装包地址与发布脚本一致。题库清单、历史版本和数据地址保持原值。实际升级体验仍待设备验证 |
| v2.2.7 分发 | `d10996e` 已发布为 GitHub 最新正式版。回下载七个安装包和更新清单，全部 SHA-256 与发布前一致。四个 APK 使用正式证书 | [Actions](https://github.com/nanguaguag/yibubang/actions/runs/51076268222) 两次未获 macOS 构建机，自动发布跳过。已用 GitHub CLI 完成发布，详见[交接](SESSION_HANDOFF.md) |
| macOS 打包 | 从 `v2.2.7` 导出干净副本，在本机运行[同一构建脚本](../../scripts/build_macos_ci.py)生成 Intel 和 Apple 芯片通用包。签名校验通过，权限与 v2.2.6 公开包一致 | 沿用 ad hoc 签名，未公证。钥匙串保存与升级后读取待实测 |
| 自建同步 | [2026-12-22 部署](../operations/SYNC_2026-12-22.md)的 Worker `b07e4ae5-88b1-4f77-9978-33e939243408` 接管 100% 流量，主备域协议 2，未授权请求返回 401 | 未迁移数据库、核对存量或做生产写入测试。上次协议迁移见[11 月回执](../operations/SYNC_V2_DEPLOYMENT.md) |
| Discussion #36 | [D1–D9 修复](audits/DISCUSSION_36_REPAIR.md)覆盖云同步、智能更新、数据库、网络及遗留组件。修复阶段 Flutter 539 通过、4 跳过，Dart 分析无问题，同步后端 18 项、AI 后端 40 项及教材 Worker 通过 | 原卡死未复现，缺故障设备堆栈。主机首次投影仍有 307–622ms 排队样本。当前移动端性能与历史数据待复核 |
| 白盒清单 | [复核与重现](audits/DEBT_RECHECK_2026-12-22.md)确认每日计划算法和夏令时统计缺口。已按用途整理开发、审计、题库、部署、发布、历史文档 | 独立审计的 3 个失败断言对应 2 个问题，未混入常规测试。剩余工作以[维护台账](TECHNICAL_DEBT.md)为准 |
