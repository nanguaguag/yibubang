# Discussion #36 卡死、数据一致性和请求开销审计

2026-12-22 · `main@f4d01052ac6e59734631fe216ef2367a403facdb` · 修复前的历史审计

> **后续进展**　[修复与回归记录](DISCUSSION_36_REPAIR.md)对应本次工作区。以下“当前”“未修复”、旧行号与测试结果均指审计时的 `f4d0105` 或文中指定标签。旧实现已调整，原卡死仍待现场取证。

## 结论与处置顺序

[用户反馈及跟帖](https://github.com/nanguaguag/yibubang/discussions/36)描述每天首次打开后约 3–4 分钟卡住，清理应用进程重开约 8–9 次后改善。**尚未拿到故障发生时的堆栈、构建号或时间线，不能确认 Android ANR、死锁或单一根因。** 本机 ADB 未复现，未发现能证明全局死锁的证据。

1. **排查故障时先区分整屏停顿与操作无反馈。** 如果动画仍在跑，优先量答题落库、退出等待与后台换库占库时间。如果动画和输入一起停，优先量 Dart 事件循环、整库计算、GC 和系统线程。只在某一页转圈的情况有独立复现。
2. **旧版本最值得查的是首次同步到换库的完整链路。** 目录和章节网络耗时决定重活何时出现。整库哈希和统计重算分别能阻塞 Dart 与前台 SQL。当前分支已有多项缓解，自建题库和数据量差异仍可能放大问题。没有证据证明第 4 分钟存在固定触发器。
3. **修复优先级最高的是独立发现的数据一致性缺陷。** 自建服务第二批提交失败后，即使缩批重放也会确认 500 条而只能拉到 158 条。客户端在途编辑也可被旧拉取覆盖。两项均在隔离环境复现，线上影响人数未知，均不能由此归因到 #36。

按潜在后果分级。P0 涉及静默数据缺失，P1 涉及主要交互、内容同步或数据隔离，P2 涉及局部体验、开销或维护。下文的“复现”均限定于列出的实验。源码风险仍需运行时验证。

## 版本与设备证据

| 样本 | 已知事实 | 推断限制 |
| --- | --- | --- |
| 反馈 | 首帖北京时间 2026-12-03 09:02。读取时共 4 条评论，维护者当晚建议升级 | 没有升级后结果，未知具体版本、库类型、开关、页面和数据量 |
| `v2.2.5` | `a849d37`，11 月 23 日，为反馈前的发布基线 | 用于重建旧路径，不能断言用户安装了该版本 |
| `v2.2.6` | 标签所指 `11cf2f7` 提交时间 12 月 3 日 20:59，晚于首帖 | 已包含哈希移出主 Isolate、延后安装与流水索引等优化 |
| 当前工作区 | `pubspec.yaml:19` 仍为 `2.2.6+216`，HEAD 为 12 月 6 日的 `f4d0105` | 标签后又合入独立校验、取消、分批恢复和目录续扫。仅凭版本号不能等同构建 |
| 已连接手机 | Android 13，23078RKD5C，`com.melonhu.yibubang`，2.2.6 / 2216，12 月 3 日 21:19:40 安装 | 检查时应用未运行，无本次帧时间。保留的 16 条退出记录中 15 条为用户停止，1 条为 12 月 1 日低内存退出。留存事件日志中未见对应 ANR 或崩溃。无法外推到反馈者手机 |

本次 ADB 只读核查，未覆盖安装、启动正式应用、清数据或读取私有题库。未用真实账户请求医考帮或自建生产 API，未变更线上服务。历史 Android 测量引自仓库[测试记录](../TESTING_STRATEGY.md)，与本次主机测试分列。

## 卡死路径与可证伪条件

### F1 · P1 · 启动后一段时间集中执行整库工作

旧版行号以 `git show v2.2.5:<路径>` 为准。

- `lib/main.dart:127–156` 的 `_checkAuthThenPull`、`_silentBankSmartSync` 在登录有效后按开关等待记录拉取，再等 15–34 秒。`lib/services/ykb_bank_smart_sync_service.dart:154` 的 `run` 在普通增量分支每轮默认最多 12 章、请求预算 28，`_jitter`（1428）使用 1.2–3.2 秒间隔。远端 RTT、请求失败、库大小都会改变时间点。
- 旧版 `run`（469–489）在有内容的批次复制正式库到工作文件、写章节、再导入。`lib/repositories/question_bank_repository.dart:614–755` 的 `_installValidatedFile` 在用户库协调区内整文件读取、同步 SHA-256、校验、换库及 ATTACH 重算。此时有两种等待，Dart 算哈希时 UI 无法处理下一帧，SQL 或文件操作期间前台读写也可能排队。
- 旧版 `lib/services/ykb_pull_service.dart:140` 的 `_pullBank` 在 300 行起处理整个身份的事务，按题 ID 和流水标题检查已答。对照 `lib/db/database_helper.dart` 的 `_repairCoreIndexes`，`v2.2.6` 第 737 行已补 `Activities(question_id,title)`。旧版缺该复合索引，数据量大时应对照执行计划。
- **四分钟是续传间隔。** 旧版在本轮结束且有剩余或失败才设定。当前 `lib/main.dart:111–147,194–260` 的 `_initializeQuestionBank`、`_checkAuthThenPull`、`_silentBankSmartSync`、`_runSilentBankSmartSync` 允许多端同步、答题/笔记队列及鉴权并行启动，题库任务有前台、开关、在途合并和退避判断。目录未完或章节剩余时完成后再等 4 分钟，下一轮还含随机延时。一次网络等待本身不能证明 UI 线程阻塞。
- 旧路径被部分缓解。当前 `lib/repositories/question_bank_repository.dart:27` 的 `_computeFileSha256InIsolate` 移出整库哈希。`lib/db/question_bank_manager.dart:113–149` 的 `_validateFileUncached` 在 Android 优先调用 `android/app/src/main/kotlin/com/melonhu/yibubang/BankValidator.kt:15,32` 的 `validate`、`inspect`，独立线程只读校验。`lib/services/ykb_bank_smart_sync_service.dart:748–777` 的 `_run` 在普通自动增量还有余项时推迟安装。不得把旧版每批都安装的结论直接套到 HEAD。

**如何区分**　对齐第一笔记录拉取、最后一个章节响应、安装起止和首次长帧。若未登录、智能更新关闭或故障前没有启动这些阶段，降低本项权重。重开后变快可能来自节流、投影命中或待处理项减少，需用日志确认。

### F2 · P1 · 自建题库仍走完整抓取和比较

`lib/services/ykb_bank_smart_sync_service.dart:150–155,383–449` 的 `_usesCompleteTree` 和 `_run` 对 `custom_` 前缀或来源 `ykb-created` 的题库调用 `BankCreationService.build`，在普通分批逻辑之前返回。成功检查后记 6 小时退避。`v2.2.5` 的 `run`（197–215）已有该分支。

`lib/services/bank_creation_service.dart:88,124–139,245–338,388–398` 的 `build` 逐项取目录、逐章取题、按题等待两次插入，最后在 sqflite 上跑 `PRAGMA integrity_check`。随后 `lib/services/question_bank_file_service.dart:106–139` 的 `hasChanges` 用 `EXCEPT` 比较内容，有变化才合并安装。即使最终无更新，前段开销已发生。普通增量的 12 章/28 请求预算和独立校验不能覆盖这整条路径。

**建议**　完整树也持久化进度，分配请求与前台 SQL 时间预算，按章提交、章内批量插入，最终产物复用独立校验。用目录未变、大章、断点、无权限四组数据验证。只在服务器有可靠变更标志时跳过内容复核。

### F3 · P1 · 统计重建和云端合并占用用户库，返回按钮持续等待

`lib/services/ykb_pull_service.dart:119–160,186–252` 的 `_pullForActiveBank`、`_pullBank` 有按账号和库的 10 分钟节流。通过检查后，在拿到第一份作答响应之前，读取整库题号、章节和父章节并构造 Map，再调用 `lib/db/data_transfer.dart:70,96` 的 `ensureQuestionCountProjection`、`rebuildAttachedQuestionCount`。文件指纹未命中时执行 ATTACH 及重建。安装路径 `lib/repositories/question_bank_repository.dart:784,859–973` 的 `_installValidatedFile` 也会在临界区内更新目录、历史与统计。

`lib/db/user_database_coordinator.dart:10–31,45–60` 的 `UserDatabaseCoordinator.run` 将其他用户库操作排在当前工作之后。`lib/screens/question_detail_page.dart:372–398` 的 `_buildPage` 拦截返回，等待 `lib/screens/question_detail/question_detail_controller.dart:68–96` 的 `finishTestAndFlush`、`_finishTestAndFlush` 完成保存。等待期间 `_isLeaving` 会忽略重复返回。这个路径能解释“点返回没反应”，无法单凭它证明整屏停帧。

**建议**　先取作答，按实际题号分片读取归属，空响应跳过全量 Map。首次关系构建和整库替换可评估分代生成、短事务切换，发布前核对文件基线和用户写入。继续使用原生 ATTACH、全局单列题号和只读内容库。先记录排队与持锁时长，再按耗时调整云合并批次。保存期间给出可见反馈，不能提前释放仍有写入的事务或丢弃未落库答案。

### F4 · P1 · 冷备份阻塞事件循环，另有快照一致性风险

`lib/services/cloud_sync_service.dart:372,567` 的 `_sync` 成功路径会检查自动备份。`lib/services/cloud_backup_service.dart:39,86–155` 的 `getAutoEnabled`、`checkAndRunAutoBackup`、`createBackup` 表明自动冷备默认关闭，只有开启且到期或手工触发时优先查此项。`readAsBytes` 后同步运行 SHA-256 与 GZip，原始字节和压缩缓冲可同时存活。`unawaited` 不会把 CPU 运算转移到后台线程。

`createBackup` 忽略 checkpoint 返回值，异常只记日志，读主文件与并发写没有共同快照边界。`restoreBackup`（274,306–345）先关库，随后直接写目标、清 WAL/SHM、重开。备份回滚分支不能覆盖进程中断和并发重开。尚未实测损坏。建议优先在协调区取得可验证的一致副本，压缩与校验移到后台并尽量流式处理。恢复先校验临时副本，再独占切换、登记恢复日志，测试 busy、磁盘满、并发答题和断电。

### 主机合成测量

[性能探针](discussion36_perf_test.dart)在 macOS Flutter test / SQLite 3.43.2 上创建临时库，20 万条题目关系、5 万条本地已答，5ms 周期计时。以下为最后一次运行，非 Android 性能指标。投影启动约 10ms 后提交轻量查询，第二次耗时包含这个延迟。

| 操作 | 总耗时 | 最大定时器间隔 | 独立观察 |
| --- | ---: | ---: | --- |
| 首次统计投影 | 503ms | 6ms | `SELECT 1` 排队 491ms |
| 同文件第二次 | 12ms | 6ms | `SELECT 1` 等待约 0ms |
| 按拉取逻辑读取三列并建 Map | 306ms | 65ms | 20 万项，未计网络与 JSON |
| 500 条问题组包 / 确认 | 108 / 68ms | 11 / 6ms | 使用真实 `CloudOutbox`，未计网络 |
| 100MiB 合成字节 SHA-256，两次 | 1240 / 1120ms | 1245 / 1122ms | 仅测 CPU 片段 |
| 同一缓冲 GZip，两次 | 1296 / 1200ms | 1299 / 1200ms | 可压缩的循环字节，非真实数据库 |

**判读**　首次投影时定时器照常运行而 SQL 等了近半秒。同步压缩时定时器本身也停了约 1.2 秒。前者需要缩短数据库独占时间，后者需要移动 CPU 工作。仓库 12 月 5 日的隔离 Android 合成记录中，sqflite_android 2.4.6 独立校验期间前台 SQL P95 为 3.023ms，使用共享 worker 的校验对照等待 633.154ms，百条云合并批次期间 P95 为 188.695ms。该记录没有复现反馈者故障。

## 在当前源码上复现的缺陷

### D1 · P0 · 自建多端同步可能确认未完整应用的事件

**调用链**　`lib/services/cloud_sync_service.dart:372,439–505` 的 `_sync` 一次最多取 500 条，向 `backend/src/index.ts:336` 的 `POST /api/sync` 处理器提交。`backend/src/sync_v2.ts:127,161–220,557–566` 的 `pushMutations` 先查重，把所有新事件的 `applied` 直接写成 1，再在语句列表后拼接业务 SQL，最后每 200 条语句分开调用一次 `db.batch`。跨批次失败时，前面已经提交的标记仍在。相同内容的重试直接返回确认序号。客户端 `lib/db/cloud_outbox.dart:438–455` 的 `acknowledge` 确认本批序号齐全后删除待发记录。

[故障注入脚本](discussion36_sync_probe.mjs)使用仓库内存 SQLite 夹具，每次 `batch` 自成事务。构造 250 条不同题目的作答与 250 条独立流水交替发送，避免因同类合并误判。初始游标为 0，用实际 `pullChanges`（`backend/src/sync_v2.ts:569`）读取并核对。

| 条件 | 实际提交或尝试的语句数 | 累计确认 | applied=1 | 题目 / 流水 | 实际拉回 |
| --- | --- | ---: | ---: | ---: | ---: |
| 正常对照 | 200、200、142 | 500 | 500 | 250 / 250 | 500 |
| 第二批开始前抛错，整批重放 | 200、200（中断） | 500 | 500 | 79 / 79 | 158 |
| 同样中断，按客户端缩小至 150 条重放 | 200、200（中断） | 500 | 500 | 79 / 79 | 158 |

500 条事件占前 42 条写标记语句，首个批次只剩 158 条业务语句。本例有 **342 条已确认变更在新设备拉不到**。事件日志仍有内容，导出或本地原数据未必丢失。未核查线上部署版本或存量，不推算真实损失率。已有单批回滚测试没有覆盖这个跨批次窗口。

**先修服务端**　按事件划分提交单元，计算每个单元的全部 SQL 成本，确保事件、业务结果、变更游标在同一个原子单元内生效。重复请求只确认已完成的同内容事件，保留顺序和删除语义。仅缩小客户端批量无法修复既有错误标记。历史对账应先在副本按事件顺序重建预期结果，与业务表及删除记录核对，区分幂等无变化、后续覆盖和真正缺失，避免直接重放旧值覆盖新值。验收覆盖首批、中间批、末批故障和响应丢失，重复同步后本夹具必须仍可拉回恰好 500 条。

### D2 · P0 · 拉取旧快照覆盖本地在途新编辑

`lib/db/cloud_outbox.dart:123–153,364–435,528,578–640,794` 的 `install`、`mutation`、`mergePage` 和 `mergePageBatched` 串联后可复现。以本机 seq1 上传为起点，等待回包期间再次编辑，触发器生成 seq2。确认 seq1 后拉回旧内容，闪卡、间隔复习项、复习计划均直接 `replace`。队列中 seq2 还在，但下次组包从已被覆盖的实体表取值。

[客户端探针](discussion36_probe_test.dart)验证闪卡正面从 `new` 退回 `old`，复习次数从 2 退回 1，计划名称从 `new` 退回 `old`，并检查新序号的发包内容。题目有单独的 `mergeQuestion` 字段保护，不能把该结果外推到全部实体。

**建议**　按账号、实体及序号保护仍待发的本地版本，保存重试所需的稳定内容。定义删除冲突策略。用“发出 → 本地二次修改 → 旧 ACK 与旧快照 → 重启 → 再同步 → 第二设备拉取”验收。还需覆盖历史页中途恢复。

### D3 · P1 · 部分无权限章节反复占满自动同步预算

`lib/services/ykb_bank_smart_sync_service.dart:572–586,625–643,674–691,737–785` 的 `_run` 在有暂存内容且还不能安装时重新持久化 `allPending`。下一轮仅过滤已写入暂存的内容章，已记在用户库的无权限章重新参与。`_fetchManifest`（879、1022–1037）的 7 天限制只在重建目录时应用，`_pendingForRun`（1881–1887）可在 24 小时内直接使用缓存队列。仅刷新状态的章节也有同类路径，探针专门验证了 203。

用合成题库 c1–c14，只有 c1 和 c14 可读取，其余返回 203。保持自动分支参数，连续调用三轮服务，跳过主程序的轮间定时器。

| 轮次 | 请求 | 回报剩余 | 是否安装 |
| --- | --- | ---: | --- |
| 1 | c1–c12 | 2 | 否 |
| 2 | c2–c13 | 1 | 否 |
| 3 | c2–c13 | 1 | 否 |

三轮都报成功，c14 没有机会执行。扩大末轮测试预算至 14 后完成安装。该现象会制造不必要的医考帮请求和长时间无进展，不能直接说明应用线程卡死。建议把暂存丢失时的重放清单和日常可执行队列分开，同一账号/范围/版本下尊重已持久化的 203 冷却及已核对状态。验收要求第二轮能到达 c14，丢失暂存后仍能补齐 c1。

### D4 · P1 · 正式只读题库含账号和斩题恢复信息

`lib/services/bank_sync_staging.dart:77,106,122` 的 `createIfNeeded`、`prepareVersion`、`record` 保存恢复日志。`lib/services/ykb_bank_smart_sync_service.dart:451–455,750–777` 的 `_run` 将暂存文件直接交给 `importFile`。D3 末轮安装后，用 `lib/db/question_bank_manager.dart:28–50` 的 `openBank` 只读打开正式文件，在 `YkbDeltaMeta.scope` 读到了合成账号，在 `YkbDeltaChapter.cuts_json` 读到了斩题 ID。

现有 `lib/services/bank_export_service.dart:46,87–108` 的 `prepare` 在导出副本清用户字段、移除非内容表并执行 VACUUM。此次没有证据表明标准导出会携带上述数据。问题在已安装文件的物理隔离。建议保留可恢复的私有暂存日志，从其生成只含内容的干净安装副本，清理后再计算哈希和校验。已安装库继续只读，用户状态只归用户库。验收应同时检查安装副本、历史备份、导出和换库强杀恢复。

### D5–D9 · 上传队列及页面

| 编号 | 实测现象和代码依据 | 影响与修复验收 |
| --- | --- | --- |
| D5 · P1 | `lib/db/durable_sync_queue.dart:148,169–210` 的 `run` 预取最多 15 条。处理 a 时删除 b，实际回调仍为 `[a,b]`。`lib/models/question.dart:666,707` 的 `resetQuestionAnswers` 可在重做时清理答题任务 | 领取时仅按 ID 和账号标记 sending，未检查受影响行数。按账号、任务版本或原始 payload、pending 状态原子领取，且仅影响一行时执行。验证删除、改写、暂停后旧任务均不发出 |
| D6 · P1 | `lib/services/ykb_sync_service.dart:690–706` 的 `_executeItemRequest` 发送答题 POST。MockClient 收到后抛连接重置，得到 `pending`、重试计数 1。`lib/db/durable_sync_queue.dart:104–119,249–270` 的 `_isSafePreSendOrAuthError`、`run` 把 SocketException 归到可安全重试 | 对端是否已落库未知，存在重复提交风险。分开发包前可确定失败和发包后结果未知，后者先核对或暂停。覆盖笔记上传和旧错误码残留，不可假定远端提供幂等性 |
| D7 · P2 | `lib/screens/question_detail/question_stat_view.dart:18–38` 的 `build` 每次新建 `_fetchQuestionStat`。同题父级构建 5 次，实际收到 5 次 `/allquestion/main/stat` | 按账号、appId 和题号复用在途请求，刷新或作答后按需失效。无数据也要复用。验收同题 5 次仅 1 请求，换题和换号正确刷新 |
| D8 · P1 | `lib/screens/search_page.dart:69–119,717–718` 的 `_search` 打开 loading，`_loadPage` 在空库早退。隔离用户库里等待真实提交回调完成后仍有进度圈 | 显式展示无可用库，所有出口收敛加载状态。另有旧搜索结果迟到污染新结果的源码风险，需查询代号保护并用乱序返回验收 |
| D9 · P2 | `lib/models/question_label.dart:34,62` 的 `fetchQuestionLabels` 仅接受字符串。相同有效标签，模拟数字 200 得 0 条，字符串 `'200'` 得 1 条 | `lib/common/request.dart:13,124–132` 的 `basicReq` 接受两种类型，建议统一业务码解析。尚未统计生产响应类型占比 |

## 数据库与网络的后续优化

以下为依据源码提出的改动，尚未实施。建议先保证确认和冲突协议正确，再减少请求和数据库往返。

| 场景 | 当前代码与具体成本 | 建议和验证 |
| --- | --- | --- |
| 解析页请求量 | `lib/screens/question_detail/question_page_item.dart:65–103` 的 `build` 按模式与答题状态展示解析。`lib/screens/question_detail/question_explain_view.dart:39,106,159–184` 的 `build` 按配置挂载统计、标签、笔记、评论。`lib/screens/comment_page.dart:266–302` 的 `_initData`、`_fetchComments` 在已登录时可能并发同步个人评论并拉列表。`lib/screens/question_detail/question_note_view.dart:65–84` 的 `_loadNotes` 可触发笔记同步 | 除 D7 外，按可见性延迟加载，缓存先显，按账号、题号及内容类型合并请求。翻题后忽略过期回包。按每 100 次换题记录请求数、峰值并发、取消数和字节数，避免将所有子组件算成每题必发 |
| HTTP 连接与解析 | `lib/common/request.dart:13,61–96,99–132` 的 `basicReq` 每次建并关闭 Client，默认 20 秒，支持部分可重放读取取消。响应在当前 Isolate 解码。`lib/services/cloud_sync_service.dart:668–744` 的 `_request` 也按次创建，超过 16KiB 同步压缩，回包整体解码 | 在同域、同取消范围复用连接，限制后台并发，为前台保留容量。避免取消单个读取时关闭其他请求。大包先测解码、压缩和峰值内存，再决定阈值与后台处理。通用重试仅用于可安全重放的请求 |
| 多端上传 | `CloudOutbox.mutation`（`lib/db/cloud_outbox.dart:364–435`）每条查一次 stream，流水等实体另查一次，`acknowledge`（438–455）逐条删除。500 个问题至少 500 次上下文读取和 500 次删除，未含选页 | 每页读取一次上下文，同类实体按参数上限分片批读，保持 seq 顺序。严格核对 ACK 后按 owner 和精确序号集合分片删除。测平台调用次数、排队 P95、重试内容一致性和并发编辑 |
| 多端下载 | `backend/src/sync_v2.ts:569` 的 `pullChanges` 在无变更页也会继续执行 11 类业务查询。`lib/db/cloud_outbox.dart:794–867` 的 `mergePageBatched` 保存整页 JSON，按最多 100 条及约 128KiB 估算分片，跨过大小阈值的末条仍计入 | 服务端无结果时保留相同游标语义直接返回空页，非空页从序号查询同时取得 kind，只查存在的类型。客户端减少重复编解码与事务内往返，按实测耗时调批量。回归删除、固定水位、页中断和恢复 |
| 多库搜索 | `lib/repositories/question_search_repository.dart:144–190` 的 `listSearchBanks`、`loadPage` 逐库查五列 `LIKE '%词%'` 并做 OFFSET 分页。无命中及深页仍可能扫描大量文本 | 先取消过时搜索、按最后 ID 翻页，再评估独立于只读题库的检索索引。用中文单字、多字、标点、冷启动、无命中和大偏移验证结果及开销，禁止直接改正式库 |
| 更新与图片 | `lib/services/app_update_service.dart:195,216–258,402,487–545` 的 `downloadAndInstall`、`showUpdateDialog` 在非 Windows 下载路径缺首包与流停滞超时，下载中禁用取消但仍可走浏览器关闭弹窗，回调继续 `setDialogState`。`lib/widgets/image_view.dart:162–166` 的 `_saveImage` 直接 GET | 增加取消、首包和空闲期限，异常时关闭 sink 并清理半成品，回调检查所属对话框是否仍挂载。模拟只发响应头、传一半断流和关闭弹窗 |
| AI 搜索 | `lib/services/ai_search_client.dart:245,288–307` 的 `search` 在响应头设 25 秒，正常 SSE 流有 90 秒空闲超时，非 200 分支直接等待读完正文。`ai_backend/app.py:268,377–390` 的 `search` 内 `stream` 有 165 秒整体限制 | 错误正文也应限制字节和空闲时间，测代理只发错误头、流中断和取消。区分首包、流空闲与全程时限，避免将一次 AI 请求挂起推断成全局卡死 |
| 诊断信息 | `lib/common/request.dart:99–119` 的 `basicReq` 打印非 200 原文，`lib/services/note_service.dart:258,319–332` 的 `uploadImage` 打印文件路径和响应，`lib/services/ykb_sync_service.dart:690,717–728` 的 `_executeItemRequest` 记录 payload 和响应 | 故障采样只收集阶段、状态码、大小和延迟，过滤请求参数、账号、题干、附件地址和笔记正文。不要直接要求用户公开完整 logcat 或用户库 |

## 旧实现、注释和测试漂移

源码能验证调用关系和行为，不能据此认定代码由 AI 生成。以下项目单独记录，未删除文件。

- **同名不同逻辑**　`lib/common/comment_flashcard.dart:2` 的 `buildCommentFlashcardBack` 只处理单个 imageUrl，`test/comment_flashcard_test.dart:3` 直接导入它。实际链路 `lib/models/comment.dart:161,296,397` 的 `flashcardBackContent` 及 `buildCommentFlashcardBack` 优先水印图，支持多图。`test/comment_features_test.dart:981` 也覆盖真实实现。建议统一入口，再迁移两套断言。
- **未发现生产入口**　从 `lib/main.dart` 的静态导入/导出检查和引用检索看，`lib/screens/identity_list_page.dart:9` 的 `IdentityListPage`、`lib/widgets/common/styled_card.dart:4` 的 `StyledCard` 暂未发现生产引用。清理前复查其他启动入口及测试。
- **只读接口仍暴露写方法**　`lib/db/database_helper.dart:155,200,211` 的旧题库 `DatabaseHelper.insert/update/delete` 未发现当前生产调用。与用于写本地状态的 `UserDBHelper` 分开核查，后续可收窄题库 API。本次没有发现经这三个方法写正式库的证据。
- **注释比实现承诺更多**　`backend/src/sync_v2.ts:557` 的单批原子性说明仅覆盖特定同类输入，D1 的交错样例实际分成三批。`lib/services/ykb_bank_smart_sync_service.dart:627` 的每周重试说明遗漏 D3 的缓存队列路径。`lib/db/durable_sync_queue.dart:197` 的发包保护不能覆盖 D5、D6。
- **文档基线滞后**　`docs/antigravity/README.md:3` 和 `docs/antigravity/database_current.md:3,9` 保留 schema25，`lib/db/database_helper.dart:279` 的 `UserDBHelper.schemaVersion` 已是 26。历史描述不可用于直接推断当前迁移状态。
- **教材 Worker 测试兼容性**　Node 24.24.0 直接运行 `textbook_worker/test_worker.mjs:4` 在顶层给只读 getter `globalThis.crypto` 赋值而失败。仅测试进程内兼容处理后通过。建议测试优先复用已有 Web Crypto，未据此认定线上 Worker 失败。

## 真机取证和验收方案

1. 先取得发生问题的具体构建、当前页面、库来源与规模、是否登录、自动拉取/更新/多端同步/冷备开关及大致时间。优先记录动画、翻题、返回和系统操作各自是否有反应。不要清应用数据或为复现覆盖正式安装。
2. 使用独立应用 ID 的 Profile 包和合成库，按相同答题节奏记录启动后至少 10 分钟。每组对照冷启动及紧接着重开，分别测关闭所有同步、仅拉记录、仅智能更新（普通库和自建库）、仅多端、仅冷备到期、全部开启。以 MockClient 回放慢请求、203、空响应和中断。优先比较旧标签、发布标签及 HEAD，同一轮只改变一个条件。
3. 以单调时钟关联 Flutter 帧、Dart 心跳、Android 主线程与 SQLite worker、内存/GC、协调区排队与持有时长、请求数量与大小、章节进度、换库与备份的起止。长帧对齐 CPU 才支持计算阻塞假设，帧正常而保存等待对齐长事务才支持数据库假设。
4. 仅在故障出现时采集短窗口系统跟踪与包相关退出记录，关联按键时刻。若有 ANR 堆栈，先对齐主线程及其等待对象。如无 ANR，继续按页面卡住、帧停顿和进程退出分别归因。已有手机可作对照，最终仍需反馈者同版本和同量级场景验证。
5. 每轮同时校验起止答案、用时、斩题、流水、待发序号、游标与安装文件。记录最慢操作、P95 和最大停帧，避免只看平均值。没有约定性能阈值，本次不宣称通过性能验收。

## 覆盖、命令与边界

扫描仓库内 `lib` 全部 176 个 Dart 文件（69,304 行），并检查平台启动与原生校验、云端 TypeScript、Python AI 服务、教材 Worker、脚本和测试。使用静态分析、导入可达性和全仓模式筛查，再对高风险调用链人工核对及故障注入。没有逐行人工验证所有平台分支，也未跑真实医考帮、D1、AI 供应商或正式账号的负载测试。

| 验证项 | 结果 |
| --- | --- |
| Dart 分析，含两份新增 Flutter 探针 | 无问题 |
| `flutter test --no-pub -j 4` | 518 通过，4 跳过 |
| Flutter 离线诊断 | 10 通过，包括 1 项性能测量和 9 项场景测试 |
| 同步后端 | TypeScript 类型检查通过，15 项 Node 测试通过。新增脚本三组注入/对照断言通过，复用夹具自动执行的 8 项与既有测试重叠 |
| AI 服务、教材 | Python 40 项通过，教材 Worker 直接运行的兼容性问题见上文 |

从仓库根目录、使用已安装依赖执行以下离线命令。**工作区探针已切换为修复验收。** 场景入口复用 [Flutter 常规回归](../../../test/discussion36_regression_test.dart)，服务端断言完整确认与完整拉取。性能输出中的 `baseline-*` 保留旧操作以供同机比较。

```sh
dart analyze lib test docs/antigravity/audits/discussion36_perf_test.dart docs/antigravity/audits/discussion36_probe_test.dart
flutter test --no-pub --reporter expanded -j 1 docs/antigravity/audits/discussion36_perf_test.dart docs/antigravity/audits/discussion36_probe_test.dart
node docs/antigravity/audits/discussion36_sync_probe.mjs
```
