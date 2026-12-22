# Discussion #36 修复与回归记录

2026-12-22 · 基于 `main@f4d0105` 的工作区 · [历史审计与复现条件](DISCUSSION_36_FULL_AUDIT.md) · [反馈原文](https://github.com/nanguaguag/yibubang/discussions/36)

**D1–D9 的原始离线样例已通过相反预期的回归。** 缺少反馈者卡住时的堆栈和时间线，不能把其中任何一项定为原卡死根因。以下代码行号只对应本轮工作区。离线复验时未部署服务、查询生产数据或更改手机正式安装。后续已单独发布 Worker，见[部署回执](../../operations/SYNC_2026-12-22.md)。

## 1. 自建云同步

- **D1**　[pushMutations 与 commitEvents](../../../backend/src/sync_v2.ts#L127) 在切分过大的 SQL 批次时按事件分组。事件记录、实体更新和触发器生成的变更在同一事务生效。并发唯一键冲突整批回滚。确认已处理事件时核对账号、内容与 applied，拒绝同批重复标识。上限沿用每事务 200 条语句。旧版本已错误标成 applied 的事件不能用此检查自动恢复。
- **D2**　[CloudOutbox.mergePage](../../../lib/db/cloud_outbox.dart#L536) 对同一账号、实体仍待发的闪卡、间隔复习项和复习计划保留本地编辑。显式删除仍沿用原有墓碑策略。待发题目继续按字段掩码保护。[mutationPage](../../../lib/db/cloud_outbox.dart#L365) 在同一事务内读取一页、一次 stream 和按类型分片的实体。网络等待不占这个事务。[acknowledge](../../../lib/db/cloud_outbox.dart#L445) 只接受整数序号，整批确认齐全后按账号和精确序号集合删除。
- [pullChanges](../../../backend/src/sync_v2.ts#L577) 在游标页取得变更类型，空页跳过业务表，单一题目变更页只读题目表。固定水位与下一页游标语义保留。[mergePageBatched](../../../lib/db/cloud_outbox.dart#L816) 把进度和本片数据一起提交，起始上限 100 条，超过 48ms 时后续批量减半，低于 16ms 时逐步恢复。约 128KiB 的估算预算允许超大单条独立提交。[_mergeQuestions](../../../lib/db/cloud_outbox.dart#L912) 批读字段掩码并批量写入。
- [内存 SQLite 故障注入](discussion36_sync_probe.mjs) 交替写入 250 道题和 250 条流水。对照、首批中断、中间批中断后原批重放、中间批和末批中断后按 150 条重放，五组均确认 500、应用 500、拉回 500。历史第二批中断样例仅拉回 158。[后端测试](../../../backend/test/sync_v2_test.mjs) 还覆盖事务内回滚、ACK 丢失、删除、重复序号、账号不符、未完成事件和空页读取。

## 2. 智能同步与数据库等待

- **D3**　[YkbBankSmartSyncService._run](../../../lib/services/ykb_bank_smart_sync_service.dart#L315) 在用户库同一事务内保存已核对或无权限章节及缩小后的重放队列。内容章依赖私有日志，暂存丢失仍可重拉。203 冷却按账号、版本与时间检查。14 章夹具首轮 c1–c12，次轮只请求 c13、c14 并完成安装。
- **D4**　[QuestionBankRepository._installValidatedFile](../../../lib/repositories/question_bank_repository.dart#L788) 在发布前让 [BankSyncStaging.cleanInstallCopy](../../../lib/services/bank_sync_staging.dart#L131) 清除私有副本的两张日志表，再计算哈希和校验。原日志保留至安装成功。回归断言安装文件没有日志表和合成账号，用户库斩题仍在。此前安装的旧文件及其历史备份未批量改写。
- [BankRefreshWindow.open](../../../lib/services/bank_creation_service.dart#L83) 与 [BankCreationService.build](../../../lib/services/bank_creation_service.dart#L150) 为自动整树刷新缓存目录及章节断点，默认每轮最多 12 章、28 次请求。缓存按账号、原库指纹、版本与构建所用身份树字段隔离，超过一天后再次打开会重建。每章事务内每 64 题批量写入，进度随章提交，发布前移除私有进度表。手工构建仍独立执行，完整树请求失败或无权限时不发布不完整题库。
- [YkbPullService.loadQuestionMetadata](../../../lib/services/ykb_pull_service.dart#L188) 仅查询返回的题号，每片 400 个，收到有效题目后才准备投影。[QuestionProjection.refresh](../../../lib/db/question_projection.dart#L54) 按题号有序写入。首次投影及完整换库仍使用同一用户库协调区与原生 ATTACH，避免读到部分统计。[答题页 _buildPage](../../../lib/screens/question_detail_page.dart#L372) 在确认退出后保存超过 400ms 时显示提示，失败保留当前页。
- [encodeUserSnapshot](../../../lib/services/cloud_backup_service.dart#L44) 在维护锁内检查 WAL checkpoint 并复制一致副本，锁外由 [encodeSnapshotFile](../../../lib/services/cloud_backup_service.dart#L20) 在独立 Isolate 流式计算哈希、压缩。恢复在后台解压并核对提供的校验值，再走 [RecordSyncService.replaceDatabaseBytes](../../../lib/db/record_sync_service.dart#L102) 的临时库校验、替换日志和回滚。压缩结果及还原的完整字节仍占内存。

## 3. 请求、队列与页面

- **D5、D6**　[DurableSyncQueue.run](../../../lib/db/durable_sync_queue.dart#L149) 领取时核对账号、内容、创建时间、状态及到期时间，必须实际改动一行。清理前一次的响应，避免沿用旧鉴权错误。答题提交或新增笔记发生连接重置等不确定结果时暂停，保留明确错误提示，先核对远端再手动重试。已删除、改写或暂停的预取旧任务不执行。
- **D7–D9**　[QuestionStatView._refresh](../../../lib/screens/question_detail/question_stat_view.dart#L46) 对相同账号、题目、应用和答案复用结果，同题连续构建五次只请求一次，换号、换题重新请求。[搜索提交与分页](../../../lib/screens/search_page.dart#L71) 收起空库进度并忽略旧结果。[QuestionSearchRepository.loadPage](../../../lib/repositories/question_search_repository.dart#L160) 按每库的末题 ID 翻页，测试连续三页 80、80、1 条无遗漏和重复。[fetchQuestionLabels](../../../lib/models/question_label.dart#L35) 兼容数字和字符串 `200`，缓存区分账号，最多 256 项。
- [basicReq](../../../lib/common/request.dart#L13) 在参数副本附加凭据，避免回写业务对象。[SyncCancellation.withClient](../../../lib/services/sync_cancellation.dart#L36) 每任务每来源最多保留一个空闲客户端，并发读各自可超时，完成时释放。非幂等写单独等待响应。[CloudSyncService._request](../../../lib/services/cloud_sync_service.dart#L668) 将大包压缩和解码移出 UI Isolate，自动切换端点只用于 GET 和按序号幂等的同步请求。移除多处原始正文、路径和参数日志，应用内诊断仍含业务信息，不能直接公开上传。
- [AI 错误正文](../../../lib/services/ai_search_client.dart#L244) 最多 64KiB，读取总时限 15 秒。[下载更新](../../../lib/services/app_update_service.dart#L210) 非 Windows 路径增加首包和流空闲超时，取消时关闭请求，完成前用独立 .part 文件。[保存图片](../../../lib/widgets/image_view.dart#L162) 增加超时和失败反馈。

## 4. 维护与验证

[评论转闪卡测试](../../../test/comment_flashcard_test.dart) 改测真实的 [buildCommentFlashcardBack](../../../lib/models/comment.dart#L397)。删除仅测试引用的另一实现、没有外部引用的 IdentityListPage 和 StyledCard，以及旧题库 [DatabaseHelper](../../../lib/db/database_helper.dart#L50) 未使用的增删改入口。用户库接口保留。修正文档版本至 [UserDBHelper.schemaVersion](../../../lib/db/database_helper.dart#L256) 26。教材 Worker 测试复用 Node 提供的 Web Crypto。没有依据认定这些历史问题的作者。

| 验证 | 本轮结果 |
| --- | --- |
| Dart 静态分析，含探针 | 0 问题 |
| Flutter 全量 | 539 通过、4 跳过、0 失败 |
| 单独串行探针 | 14 通过，其中 13 项[场景回归](../../../test/discussion36_regression_test.dart)已计入全量，另 1 项性能测试 |
| 同步 Worker | 类型检查和 18 项测试通过，另有五组故障注入。脚本自动运行的夹具测试不重复计数 |
| AI 后端、教材 Worker | Python 40 项通过，Node 24.24.0 直接运行教材测试通过 |

[性能探针](discussion36_perf_test.dart) 最后一次串行执行使用 macOS、SQLite 3.43.2、20 万题关系和 5 万已答，心跳周期 5ms。所有数字来自合成样本，设备及运行负载会改变结果。下列旧操作与新操作在同一次运行内测量。

| 操作 | 总耗时 | 最大计时器间隔 |
| --- | ---: | ---: |
| 首次投影 / 同文件命中 | 320 / 11ms | 6 / 6ms |
| 旧全库预读 / 新取 500 个题号 | 376 / 7ms | 81 / 6ms |
| 500 条组包 / 确认 / 合并 | 5 / 5 / 114ms | 6 / 6 / 10ms |
| 原同步 SHA-256 两轮，100MiB | 1281 / 1130ms | 1284 / 1130ms |
| 原同步 GZip 两轮，100MiB | 1249 / 1246ms | 1253 / 1250ms |
| 后台读取同一 100MiB 样本并计算 SHA-256、GZip | 1445ms | 7ms |

最后一行不含 WAL、文件快照复制和上传。首次投影时轻量查询等待 307ms，另一次运行等待 622ms，缓存命中后分别为 0、3ms。SQLite 排队仍能影响保存和返回，不能据此宣称真机卡死已消除。

## 下一步与复验命令

1. 在授权的生产副本按账号及事件顺序对照业务表、删除记录与后续覆盖。先输出差异清单，避免盲目重放历史旧值。本次发布不会自动修正历史投影。
2. 在隔离 Profile 包按[原报告取证步骤](DISCUSSION_36_FULL_AUDIT.md#真机取证和验收方案)收集故障构建与题库规模、慢帧、SQL 排队、换库及备份时间线。额外验证大库刷新跨天、Android 真机校验、缓存损坏和恢复中断。

```sh
dart analyze lib test docs/antigravity/audits/discussion36_perf_test.dart docs/antigravity/audits/discussion36_probe_test.dart
flutter test --no-pub -j 4
flutter test --no-pub -j 1 --reporter expanded docs/antigravity/audits/discussion36_probe_test.dart docs/antigravity/audits/discussion36_perf_test.dart
(cd backend && npm run typecheck && npm test)
node docs/antigravity/audits/discussion36_sync_probe.mjs
(cd ai_backend && .venv/bin/python -m unittest discover)
node textbook_worker/test_worker.mjs
```
