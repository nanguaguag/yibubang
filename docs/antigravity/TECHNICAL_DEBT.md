# 待修和验证台账

2026-12-22 核对至 `1a69af4`。**还有 19 个工程待办，其中 4 项未实施、15 项部分完成。** 优先级建议为 P1 十项、P2 九项。另列 8 组验证和 5 类条件性工作。这里按可独立验收的维护主题计数，不能把 19 项都解释为已复现的线上故障。

[历史清单逐组对照及重现命令](audits/DEBT_RECHECK_2026-12-22.md) · [已知问题](KNOWN_ISSUES.md) · [旧台账原文](../archive/2026-12-22/TECHNICAL_DEBT.md)

- 沿用原始 M 编号。相同根因、不同阶段的测试及历史别名只计一次。补充项使用本页短编号，便于交接。
- “部分”表示已有相关实现，仍有明确代码工作。“未实施”表示所列具体缺口尚无处理。历史证据不足、环境待测及产品选择单独列出。
- **先核查 V1**。旧 Worker 的跨批错误已在隔离环境复现。未读取生产数据，无法判断哪些账号需要补救。M08、M14 涉及条件性数据风险，优先于一般性能优化。

## P1 数据一致性、可复现错误和阻塞

| 编号 | 状态 | 代码证据与剩余工作 | 验收条件 |
| --- | --- | --- | --- |
| M08 | 部分 | [CloudOutbox._mutations](../../lib/db/cloud_outbox.dart) 一页共享读取快照，但流水在重发时重新读实体。[pullChanges](../../backend/src/sync_v2.ts) 的上界只限制变更序号，JOIN 读取最新值。需明确重放内容、分页语义和账号及换库代际 | 丢 ACK 后修正实体再重试，身份与内容一致。跨水位同题更新符合选定协议，换号或换库拒绝旧响应 |
| M14 | 部分 | [旧迁移备份 _backupLegacyFilesInternal](../../lib/repositories/question_bank_repository.dart) 已防并发重命名，仍仅复制主文件。与已修的 R2 快照分开。[exportRecords、_extractSqlite](../../lib/db/record_sync_service.dart) 仍整包读写 | 含未合并 WAL 的迁移后副本可独立完整恢复。大 ZIP 流式处理，磁盘满、强杀及替换失败保住旧库 |
| H1 | 未实施 | [智能更新 _run](../../lib/services/ykb_bank_smart_sync_service.dart) 能恢复可识别的暂存。旧版已删除 stage 和 .basehash 且误记完成的章缺少一次性校验 | 无暂存且假完成样本先比对内容，再安全补齐，跨账号及重复运行安全 |
| H2 | 未实施 | [DurableSyncQueue._settings、_eligible](../../lib/db/durable_sync_queue.dart) 只按操作类型过滤。[每日复习](../../lib/services/daily_review_service.dart) 入队前有专属开关，队列缺来源字段 | 区分普通和复习作答、斩题。旧任务明确标为未知来源，关闭、重开和手动重试均不误发或丢失 |
| H3 | 部分 | 控制台已减敏，但 [SyncResponseCache.record](../../lib/services/ykb_sync_service.dart) 仍按任务和题号保留最近 200 条完整请求及响应。[NoteService._processUploadItem](../../lib/services/note_service.dart) 也写入这一缓存，需限定诊断内容及账号范围 | 切号、退出及复制诊断时不透出上一个账号的笔记、附件或作答内容。尚无对外泄漏证据 |
| M13 | 部分 | [每日计划 initState、build](../../lib/screens/daily_plan_page.dart) 注入默认 SM-2，[卡片 _ensureConfiguredService](../../lib/widgets/daily_review_card.dart) 优先采用注入值。已复现选择 FSRS 后从计划进入仍用 SM-2 | 计划、独立卡片进入的预测和保存一致，切设置后下次会话生效，保留显式测试注入 |
| M12 | 未实施 | [getPeriodStats、tomorrowStartMs、nextWeekStartMs](../../lib/models/answer_statistics.dart) 仍在 Dart 累计明细，以固定 24 小时计算日界。洛杉矶两次切换均复现偏一小时 | 按日历构造边界，日、周、小时图和明细一致。十万条流水仅返回所需聚合 |
| M05 | 部分 | [UserDatabaseCoordinator.run](../../lib/db/user_database_coordinator.dart) 仍是 FIFO。云事务已按耗时调批，首次 [QuestionProjection.refresh](../../lib/db/question_projection.dart) 和换库仍可阻塞保存。含 DEBT-13、F3 | 分开记录等待与持锁时间，后台分片有让出点，验证前台不饥饿、跨库统计原子性及故障恢复 |
| M07 | 部分 | [pushMutations](../../backend/src/sync_v2.ts) 批写幂等，缺共享 D1 用量预算、分日推送和重启后冷却。含 DEBT-12 | 实测读写计量，多账号并发下可控退避，重启续传不重复确认，配额耗尽仍保留待发 |
| M10 | 部分 | [loadPage](../../lib/repositories/question_search_repository.dart) 已按末题 ID 分页，五列 LIKE 无命中仍扫描。[getSubjectTreeByIdentity](../../lib/models/subject.dart)、[getChaptersBySubject](../../lib/models/chapter.dart)、[复习概览 _scopePoolCounts](../../lib/services/daily_review_service.dart) 仍动态拼 IN 参数。含 DEBT-05、RISK-03 | 以 999 参数预算跑大目录和投影就绪概览。对比中文无命中及多库延迟，检索索引独立于只读题库并保留回退 |

## P2 启动、网络、题库和工程维护

| 编号 | 状态 | 代码证据与剩余工作 | 验收条件 |
| --- | --- | --- | --- |
| M03 | 部分 | [initializeActiveBank](../../lib/repositories/question_bank_repository.dart) 和隐藏页延迟加载已实现。[启动 _initializeQuestionBank](../../lib/main.dart) 仍启动全目录，课程页重复恢复主题。含 F1 | 冷、热、升级分测首屏可交互和后台任务重叠，非活动库工作不争用关键时段 |
| M04 | 部分 | [getTodaySummary](../../lib/services/daily_review_service.dart) 已合并同一在途请求并支持投影聚合。[计划页](../../lib/screens/daily_plan_page.dart) 完成后卡片仍再取概览，[getSubjectsWithChapters](../../lib/screens/choosed_subjects_page.dart) 逐课程读章 | 一次刷新一次概览，批查章节，换计划或数据变更后正确失效 |
| M06 | 部分 | [协议 v2 已发布](../operations/SYNC_V2_DEPLOYMENT.md)。[健康接口](../../backend/src/index.ts) 未报告特性、构建及 schema 能力 | 旧协议、缺特性的 v2、当前服务有明确兼容矩阵，能力不符保留队列并提示 |
| M09 | 部分 | [CloudSyncService._request](../../lib/services/cloud_sync_service.dart) 已取消读取、明确 HTTP 错误不切站，但主备各有超时，格式错误仍可能切站 | 整次操作共用期限，坏响应快速失败，断流可取消，账号及配额错误不重试 |
| M11 | 部分 | 已删题库写接口。[DatabaseHelper.database](../../lib/db/database_helper.dart) 缓存静态连接，[openBank](../../lib/db/question_bank_manager.dart) 仍按库 ID 缓存 | 统一句柄所有权，约束路径、版本和读租期。并发开库、换库和删除不复用旧连接 |
| M15 | 部分 | 状态归档已整理，Android 已统一 stable。[发布 verify](../../.github/workflows/release.yml) 尚缺同步后端类型检查、协议测试和迁移门禁，Actions v4 仍待评估。含 DEBT-11 | 在 CI 复核后端、兼容迁移及多平台矩阵，避免只通过 Flutter 即放行 |
| DEBT-07 | 部分 | [智能更新 _fetchManifest](../../lib/services/ykb_bank_smart_sync_service.dart) 已支持目录断点，旧分支仍取根的直接入口。自动整树 [BankRefreshWindow.open](../../lib/services/bank_creation_service.dart) 缓存一天。含 F2 | 深层身份无遗漏，慢速大库跨天能完成，不因过期反复从头抓取 |
| DEBT-09 | 部分 | 自动整树刷新可续，手动及 [BankCreationService.create](../../lib/services/bank_creation_service.dart) 没有同等持久任务。旧章节仍使用 +delta，整树沿用 nextVersion | 新建、手动重建中断后能恢复，版本与履历一致 |
| N1 | 未实施 | D7 已合并同题统计。[评论 _initData](../../lib/screens/comment_page.dart) 和[笔记 _loadNotes](../../lib/screens/question_detail/question_note_view.dart) 还缺按可见性合并与过期请求治理 | 对比 100 次翻题的请求数、峰值并发及字节数，迟到结果不串题或账号 |

## 单独验证

| 编号 | 需要的证据 |
| --- | --- |
| V1 | 在获准的生产副本比对历史事件、投影、墓碑及后续覆盖。区分幂等无变化与真正缺失，先出清单再决定补救。旧安装及旧备份另查私有日志残留，不直接写正式库 |
| V2 | Discussion #36 的版本、卡住时间、脱敏线程栈和同步时间线。隔离 Profile 复验慢帧、前台 SQL、云合并、冷备与恢复内存、超大章峰值及取消时延。原生扫描启动后仍可能跑完 |
| V3 | 新 Worker 用获准测试账号验 ACK、分页、删除、弱网、真实负载和 D1 全天计量。医考帮核对笔记真实创建 ID、写入幂等性、权限与目标地区网络 |
| V4 | 补用户库 v2/v3 独立历史样本、脱敏异常库，旧 Android SQLite、Windows 锁、macOS 别名及 Linux 恢复。FFI 和合成夹具不替代系统文件故障 |
| V5 | 多平台构建、覆盖升级、原生导入导出、真机字体与窄屏卡片、图片手势、Release 长跑和目标网络。跳过的联网测试独立列证 |
| V6 | 教材 375 页符号、239 个稀疏候选、36 页无文字、版次和 ISBN，以及 167 题答案分歧、6923 题图片信息。集合可能重叠，需人工复核，新增元数据核对 GET 和 Search |
| V7 | AI、存储、订阅、共享额度及赠金实际账单，含过期删除和出网。旧估算不代表真实支出 |
| V8 | 安装凭据滥用、共享 IP 误限、模型目录及退役回退、Cloud Run 可达性。代理链变化须重新确认可信来源 |

## 条件性工作

按需求另立项，暂不计入待修数。① 更强的设备证明或账号防滥用。② 超过 25 个片段的迭代检索及覆盖评测。③ Embedding 与向量库迁移、成功基线和检索质量验证。④ 旧合并库 AI 引用兜底。⑤ 固定学习时区与完整 FSRS 效果评测。
