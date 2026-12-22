# 2026-12-22 白盒清单复核

基线 `1a69af4`。[当前待办](../TECHNICAL_DEBT.md)按独立维护主题统计。此页保存本次判定依据，后续只更新待办和对应回归记录。

## 怎样得到 19 项

| 来源 | 原始编号范围 | 当前归并结果 | 新计入 |
| --- | --- | --- | ---: |
| [v2.2.3 审计](V2_2_3_WHITE_BOX_AUDIT.md)和[逐项修复](A01_A20_REPAIR_LOG.md) | A01–A20 | 原始缺陷有修复记录。A14 参数预算、A18 日期、A19 服务配置在其他路径仍有缺口，分别归 M10、M12、M13 | 0 |
| [维护审计](POST_A20_STARTUP_SYNC_MAINTENANCE_AUDIT.md)和[启动回归](HOME_STARTUP_OPTIMIZATION_LOG.md) | M01–M15 | M01、M02 复验通过。M03–M15 保留，M12 的统计缺口未实施，其余 12 项部分完成 | 13 |
| [早期技术债](../../archive/development-history/TECHNICAL_DEBT.md) | DEBT-01–15 | 9 项已处理或原判断不成立，4 项并入 M 系列，07、09 尚有独立工作 | 2 |
| [早期审计](../../archive/early-audits/AUDIT_REPORT.md)、[改进建议](../../archive/early-audits/improve.md)、[历史问题账本](../../archive/development-history/KNOWN_ISSUES.md) | BUG-01–19、RISK-01–04、QBM、改进建议 1–7 | 旧编号部分重叠，RISK-03 归 M10。早期建议中的架构选型不直接算缺陷 | 0 |
| [卡死审计](DISCUSSION_36_FULL_AUDIT.md)、[修复](DISCUSSION_36_REPAIR.md)和[上版台账](../../archive/2026-12-22/TECHNICAL_DEBT.md) | D1–D9、F1–F4、历史状态及网络 | 9 个复现样例有回归，4 个卡死路径仍待取证。独立缺口为 H1、H2、H3、N1 | 4 |
| AI01–05、知识库及费用 | [专题验证](../../ai-search/VALIDATION.md)、[教材验证](../../knowledge-base/VALIDATION.md) | 已落地、待验收或条件性工作，详见下文 | 0 |

合计 13 + 2 + 4。H1、H2、N1 及 M12 的具体缺口未实施，其他 15 项有部分实现。每个主题有独立验收条件。同一缺口涉及多条 SQL、多个失败断言或多个症状时只计一次。

## 两个此前易误判的路径

- **M13，主入口复现**。[HomePage](../../../lib/screens/home_page.dart) 挂载 [DailyPlanPage](../../../lib/screens/daily_plan_page.dart)，其 `initState` 默认创建 `DailyReviewService()`，再由 `build` 传给 [DailyReviewCard](../../../lib/widgets/daily_review_card.dart)。`_ensureConfiguredService` 优先返回注入对象。[`_DailyReviewPageState._initializeService`](../../../lib/screens/daily_review_page.dart) 沿用这一引擎。设置同样为 FSRS 时，单独卡片进入会话得到 fsrsLite，计划页进入得到 sm2。[createConfigured](../../../lib/services/daily_review_service.dart) 存在，未被计划入口采用。原 [Widget 用例](../../../test/daily_review_ui_test.dart) 分别覆盖独立卡片和注入测试服务的计划页。
- **M12，统计时区复现**。[`_StatisticsPageState._load`](../../../lib/screens/statistics_page.dart) 使用 [tomorrowStartMs](../../../lib/models/answer_statistics.dart)。洛杉矶 2026-03-08 的终点为次日 01:00，2026-11-01 为当日 23:00，预期均为次日 00:00。两次失败属于同一自然日边界错误。A18 修复的[复习调度 calculateDueDate](../../../lib/services/spaced_repetition_engine.dart) 已用日历日期。
- **M08，序号与实体版本**。内存 SQLite 写入同题 A 后记下水位，再写 B，按旧水位拉取仍返回 B。[后端探针](post_a20_backend_probe.mjs) 的断言用来确认这个边界。未证明永久丢失。初写、更新、流水各 3 行变动，重复事件 0 行，仅是 SQLite total_changes。

在根目录复测，最后一条主动运行待修断言，当前退出码为 1。修复时保留正向期望，转入常规回归。

```sh
node --test docs/antigravity/audits/post_a20_backend_probe.mjs
flutter test --no-pub -j 1 docs/antigravity/audits/post_a20_current_state_probe_test.dart
TZ=America/Los_Angeles flutter test --no-pub -j 1 --dart-define=RECHECK_DEBT=true docs/antigravity/audits/post_a20_current_state_probe_test.dart
```

[Flutter 探针](post_a20_current_state_probe_test.dart)默认 3 项通过，追加检查后 3 通过、3 失败，分别对应 M12 两个日期及 M13 计划入口。后端 2 项通过。默认运行时十万关系的别名热读取十轮零行变化，整库重建期间 SELECT 1 等待 218ms。与 #36 二十万关系样本分开。以上均使用临时合成数据。

## 旧编号如何处理

| 记录 | 核查依据和归属 |
| --- | --- |
| A01–03、A17 | [CloudOutbox](../../../lib/db/cloud_outbox.dart) 事务序号、精确 ACK、分页与删除墓碑，[后端测试](../../../backend/test/sync_v2_test.mjs)及[客户端回归](../../../test/cloud_outbox_test.dart)。计费与实体时间边界归 M07、M08 |
| A04–06 | [官方队列](../../../test/official_sync_queue_test.dart)和[笔记并发](../../../test/note_sync_race_test.dart)覆盖错误、退避、所有权和修订。真实 ID 契约归 V3，复习来源归 H2 |
| A07、A08、A12、A15 | [保存](../../../test/question_write_safety_test.dart)、[切章](../../../test/cross_chapter_navigation_test.dart)、[投影](../../../test/question_projection_cache_test.dart)、[协调器](../../../test/user_database_coordinator_test.dart)有回归。排队和连接所有权归 M05、M11 |
| A09–11、A13–14、A18–19 | [复习事务](../../../test/review_write_safety_test.dart)、[范围与抽题](../../../test/daily_review_service_test.dart)、[日历](../../../test/spaced_calendar_test.dart)。1005 课程用例执行 buildDailySession，未证明所有概览和目录 SQL 都遵守参数预算 |
| A16、A20 | [导入替换恢复](../../../test/record_replace_safety_test.dart)和[迁移安全](../../../test/database_history_safety_test.dart)。旧迁移文件复制另归 M14，真实脏库和缺失的 v2/v3 样本归 V4 |
| DEBT-01–04、06、08、10、14、15 | 前四项旧 Cards、升级嵌套、重复重算及当时 lint 已处理。06 归已修 A12，08/10 见[制作](../../../test/bank_creation_test.dart)和[来源](../../../test/bank_release_state_test.dart)。14 的 [rebuildQuestionCount](../../../lib/db/data_transfer.dart) 已转义路径。15 的 EF 永久锁死结论不成立，自然日归 A18 |
| DEBT-05、11–13 | 05→M10，11→M15，12→M07，13→M05。DEBT-07、09 单独保留 |
| BUG-01–05、06–10、11–19 | 历史账本记录了筛选、路由、导入、主观题、旧 SQLite、同步设置、升级镜像、笔记及闪卡迁移、复习和跨章布局的修复。见[主观题](../../../test/subjective_question_test.dart)、[兼容性](../../../test/sqlite_compatibility_test.dart)、[升级](../../../test/app_update_service_test.dart)和[导航](../../../test/bank_management_navigation_test.dart)。未逐一在原故障设备重放 |
| RISK-01–04、QBM-FIX-01–06、QBM-PERF-01 | 安装已改文件复制及流式路径，用户记录 ZIP 另归 M14。评论 309 和最后进度旧条件已处理，全文扫描归 M10。[订阅来源](../../../test/bank_source_catalog_test.dart)、[缓存](../../../test/bank_artifact_cache_test.dart)、[管理页](../../../test/bank_management_flow_test.dart)及[身份树](../../../test/bank_identity_performance_test.dart)有回归 |
| improve 1–7 | 斩题兼容、主观题自评、答案空值、图片失败兜底、ID、Notes 外键与 HTTP 分别见[斩题](../../../test/question_cut_test.dart)、[主观题](../../../test/subjective_question_test.dart)、[图片](../../../test/image_view_test.dart)、[ID](../../../test/generate_simple_id_test.dart)、A20 和 A04。早期首页串行、统计及诊断建议归 M04、M12、H3 |
| D1–D9、F1–F4 | [修复复测](DISCUSSION_36_REPAIR.md)含混合事件中断、在途修改、权限章、暂存日志、旧任务、未知写、统计复用、搜索和标签。D1/D4 存量归 V1。F1→M03，F2→DEBT-07，F3→M05，F4 的冷备计算已移出主 Isolate，实机验收归 V2 |
| AI01–05 | 安装凭据及代理信任归 V8，教材引入和页图阅读已落地，账单归 V7，旧合并库引用仍受 [listSearchBanks](../../../lib/repositories/question_search_repository.dart) 范围限制。迁移、扩大检索和设备证明按需求另立项 |

资料来源还包括[历史开发账本](../../archive/development-history/DEVELOPMENT_STATUS.md)和[本轮前的交接](../../archive/2026-12-22/SESSION_HANDOFF.md)。旧记录中的“已完成”只适用于当时验证路径。
