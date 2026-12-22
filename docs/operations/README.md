# 运维、部署与升级验证

[当前基线](../antigravity/DEVELOPMENT_STATUS.md) · [测试策略](../antigravity/TESTING_STRATEGY.md) · [客户端发布说明](../release-notes/README.md)

| 范围 | 操作依据与回执 |
| --- | --- |
| 自建多端同步 | [2026-12-22 Worker 修复和回滚点](SYNC_2026-12-22.md) · [2026-11-15 协议 v2 初次迁移](SYNC_V2_DEPLOYMENT.md) · [正式绑定配置](../../backend/wrangler.jsonc) |
| 客户端更新 | [Android 数据保留夹具和模拟器验收](android-update-fixture.md) · [发布工作流](../../.github/workflows/release.yml) |
| 搜索与教材 | [Cloud Run 操作](../ai-search/README.md) · [费用与模型](../ai-search/COSTS_AND_BUILTIN_MODELS.md) · [知识库增量运维](../knowledge-base/README.md) · [教材实施](../knowledge-base/TEXTBOOK_EXECUTION.md) |

发布回执记录生效时间、前后版本、流量、绑定、是否迁移、健康检查、写入验证边界和回退依据。回退前核对当前部署，旧记录中的版本不能直接用于后续回退。
