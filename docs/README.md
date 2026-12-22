# 医不帮文档

[当前开发状态](antigravity/DEVELOPMENT_STATUS.md) · [本次交接](antigravity/SESSION_HANDOFF.md) · [待修与验证台账](antigravity/TECHNICAL_DEBT.md) · [版本发布说明](release-notes/README.md)

按使用目的查找资料。版本和部署以开发状态为准，问题数量以待修台账为准。历史报告描述当时的源码、验证环境和已知限制。

| 目的 | 从这里开始 |
| --- | --- |
| 使用、构建客户端 | [中文指南](project/README.md) · [English](project/README_EN.md) · [应用展示](../README.md) |
| 接手开发、设计变更或审查 PR | [工程索引](antigravity/README.md) · [工作规则](antigravity/AGENT_RULES.md) · [审查流程](antigravity/PR_REVIEW_WORKFLOW.md) |
| 查数据流和存储约束 | [架构](antigravity/ARCHITECTURE.md) · [数据库契约](antigravity/database_current.md) · [题库制作和管理](question-banks/README.md) |
| 排障、审计或验收 | [已知问题](antigravity/KNOWN_ISSUES.md) · [白盒审计和探针](antigravity/audits/README.md) · [测试策略](antigravity/TESTING_STRATEGY.md) |
| 维护同步服务、核对部署或升级 | [运维与部署](operations/README.md) · [客户端版本记录](release-notes/README.md) |
| 维护 AI 搜索 | [使用与运维](ai-search/README.md) · [检索上限](ai-search/RETRIEVAL_LIMITS.md) · [模型和费用](ai-search/COSTS_AND_BUILTIN_MODELS.md) · [验收](ai-search/VALIDATION.md) |
| 维护教材与医学语料 | [知识库](knowledge-base/README.md) · [处理与导入](knowledge-base/TEXTBOOK_EXECUTION.md) · [验证](knowledge-base/VALIDATION.md) |
| 追溯旧结论 | [历史档案](archive/README.md) · [历次状态与交接快照](archive/2026-12-22/README.md) |

## 放置和更新规则

1. 新文档按主题归档，各工具共用同一套目录。`antigravity/` 是仓库代理规则约定的工程入口，名称保留。根目录本机 `AGENTS.md` 由各工具发现，版本化规则见[工作规则](antigravity/AGENT_RULES.md)。
2. 状态只保留当前基线。交接写完成、未完成、第一步。行为变化更新[功能矩阵](antigravity/FEATURE_MATRIX.md)，问题进[已知问题](antigravity/KNOWN_ISSUES.md)，待办及验收条件进台账。长日志及旧状态按日期进入 `archive/`。
3. 审计保留原始发现、代码基线与复验命令。后续结论在索引串联。服务发布回执放 `operations/`，客户端发版正文保留在工作流读取的 `release-notes/`。
4. 脚本和资源保持原位。`docs/api-req-resp/`、`docs/yikaobang/`、`docs/Bugaoshan-Web/`、`.local/`、凭据、数据库、教材原件和生成产物不入库。提交前运行 `python3 scripts/check_docs.py` 检查 Git 暂存版本的本地链接和目录可达性。
