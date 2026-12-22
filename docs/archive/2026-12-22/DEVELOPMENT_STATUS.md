> 2026-12-22 整理前快照。下文的版本、交接和待办属于各自记录日期。请查阅[现行基线](../../antigravity/DEVELOPMENT_STATUS.md)和[复核台账](../../antigravity/TECHNICAL_DEBT.md)。

# 当前开发状态

## 2026-12-22 Discussion #36 修复完成，生产对账和故障现场验证待办

- 按云同步、智能同步和数据库、网络与页面、旧实现清理的顺序完成 D1–D9 源码修复。详见[修复与回归记录](../../antigravity/audits/DISCUSSION_36_REPAIR.md)。
- 全量 Flutter 539 通过、4 跳过。静态分析 0 问题，单独探针 14 通过，同步后端类型检查和 18 项测试、AI 后端 40 项、教材 Worker 测试通过。跨批中断及重试五组均拉回 500/500 条。
- 仍未复现反馈者原始卡死。首次统计重建仍可能排队。未部署 Worker，未处理历史错标事件，未改手机正式安装或数据。

## 2026-12-22 Discussion #36 全仓复核（修复前基线）

- 在 `main@f4d0105` 对比 v2.2.5、v2.2.6 和当前源码，检查 ADB 留存记录。未复现反馈者卡死，尚无 ANR 根因结论。详见[完整报告和复现命令](../../antigravity/audits/DISCUSSION_36_FULL_AUDIT.md)。
- 隔离复现自建同步跨批次错误确认、三类在途编辑回退、无权限章节重复同步、正式库残留暂存信息、旧任务执行和不确定写重试等问题。已录入[已知问题](../../antigravity/KNOWN_ISSUES.md)。本次仅增加文档和诊断脚本。
- Dart 分析通过，Flutter 常规 518 通过、4 跳过，另有 10 项诊断通过。同步后端类型检查及 15 项测试、跨批故障注入、AI 后端 40 项通过。教材 Worker 测试在 Node 24.24.0 直接运行失败，进程内兼容处理后通过。诊断通过表示复现了基线行为。

## 2026-12-06 修复 Windows CI 旧库备份竞态并合并 PR #51–#53（完成）

- **Windows CI 修复（`305e152`）**：修复 `QuestionBankRepository._backupLegacyFiles()`（`lib/repositories/question_bank_repository.dart`）在 `initializeActiveBank()` 与 `initialize()` 并发启动时竞态拷贝 `user_data.sqlite` 导致的 Windows `PathExistsException (errno = 183)`，引入单飞 `_legacyBackupFuture` 与临时文件原子重命名。
- **合并 PR #51–#53**：
  - **PR #51（`d07c902`）**：桌面端题干/选项区支持左键拖选复制（`SelectionArea` + `MyCustomScrollBehavior` 移出鼠标左键拖动），评论卡片改为右键/触控/键盘激活菜单。
  - **PR #52（`199bf1b`）**：新增 `ShortcutMouseButton` 与 `MouseShortcutRegion`，支持鼠标前进/后退侧键绑定导航、刷题翻题、每日复习及全局快捷键。
  - **PR #53（`6d3d614`）**：Windows 新增「侧轮换题」（一格一题 / 平滑滚动）及 `wheelPixelsPerNotch` 通道，并统一 `QuestionDetailController` / 跨章切换动画使用 `AppAnimation.duration`。
- **额外缺陷修复（`a28e45f`）**：修复 PR #53 `QuestionWheelPager` 中 `late final AnimationController _blend` 在未滚动卸载时于 `dispose()` 首次延迟初始化触发 `Looking up a deactivated widget's ancestor is unsafe` 导致 23 项测试失败的缺陷，改为按需可空 `_blend`。
- **验证记录**：`dart analyze lib/ test/` 0 issues；全量 `flutter test --no-pub -j 4` **518 PASS / 4 skip / 0 failed**。

## 2026-12-06 合并 PR #42–#50 及 PR #46 目录续扫与 Discussion #36 融合适配（完成）

- **远端与本地合并记录**：
  - 已依次合并 PR #42（`cb5bc5e`）、#43（`6e23be1`）、#45（`6a83e6d`）、#47（`ac7e878`）、#49（`5f73e2b`）、#50（`b89e7ae`），并提交 `bd8e64e` 修复 Windows CI 上 `android_update_fixture_test.dart` 误入 `WindowsUpdateInstaller` 分支的失败；
  - 在用户提交 Discussion #36（`ad7ff4a`）后，完成 PR #44（`56ce122`，失败阶段脱敏诊断）、PR #48（`6deb20e`，跨设备题库路径重解析与流式 ZIP 解压）及 PR #46（`1e80ea3`，目录中断续扫、`UserDBHelper` v26 升级）的合并与推送，并快进本地 `main` 至 `1e80ea3`。
- **PR #46 防阻塞与一致性适配 (`lib/services/ykb_bank_smart_sync_service.dart`, `lib/main.dart`, `test/bank_sync_recovery_test.dart`)**：
  - **保留 Discussion #36 取消边界**：在 `_fetchManifest` 每轮入口、网络读取后与预算出口插入 `SyncCancellation.checkpoint()`，并保留 `main.dart` 的 `SyncCancellation` 调度与生命周期取消逻辑，同时在 `directoryPending` 时按 4 分钟续传；
  - **消除主线程 O(N²) 阻塞**：`_fetchManifest` 不再每步重编码全量章节并写入 `userDb`，改为在循环间让出事件循环、仅每 8 个条目/预算暂停/非取消异常时保存 `manifest_cursor`，并在 `leaves > 100` 时通过 `Isolate.run` 序列化；
  - **兼容暂存安装协议与损坏回退**：目录完成时立即清空游标并保存完整 `pending_json`，同时保留暂存章节在 `batch.isEmpty` 时的安装路径（未恢复旧版早退逻辑）；新增 `_decodePartialLeaves` 在 `manifest_partial_json` 损坏时安全回退从头扫描；`staging.legacy` 清理同步重置目录游标。
- **验证记录**：`dart analyze lib/ test/` 0 issues；全量 `flutter test --no-pub -j 4` **503 PASS / 4 skip**（含新增 `test/bank_sync_recovery_test.dart` 目录中断续扫、损坏回退与 `SyncCancellation` 立即中止回归）。

## 2026-12-05 Discussion #36：同步取消、独立校验及暂存一致性（实现完成，合成数据真机通过；故障用户数据待验收）

- **授权范围**：本轮落地取消机制、独立校验、同步小事务、累计章节增量更新与暂存恢复协议；用户现已明确授权先用中文 commit 保存本轮修复，未授权 push、升级版本或发布。
- **取消边界**：新增 `SyncCancellation`，串联设置、生命周期、医考帮请求、上传队列、做题记录拉取、智能题库同步、多端同步与自动冷备。关闭开关/进入后台后停止自动后续批次；可重放读取可关闭 Client，已发非幂等写等待 ACK，事务完成/回滚后才让出数据库。自动队列有 2 秒调度预算，禁用类型不再消费历史义务，恢复开关/前台会唤醒队列。
- **独立校验**：Android 新增 `BankValidator.kt` + MethodChannel，使用专用 executor 和独立只读 Android SQLite 连接执行完整性、外键及统计校验，不占 sqflite 的前台 worker；最终产物完整校验保留，取消每批 stage 全库校验。同哈希复制产物复用校验结果；缓存检查预期 bank_id，文件指纹使用微秒。
- **小事务**：`YkbPullService` 与云端拉取每批最多 100 条、估算约 128KiB（单条超限不可拆），批次间让出事件循环并检查取消。云端页增加 `CloudPullPage`，页内容/本地位置持久化，每片内容和位置同事务，完整页完成才推进服务器游标；恢复时先续本地页。云同步不再无条件整库重算已有投影。私有题库 staging 按章事务、章内 SQL 分片；取消回滚当前章，保留此前已提交章。
- **一致性协议**：`BankSyncStaging` 将基线哈希、账号/科目范围与每章内容日志放入同一个暂存 SQLite；完整网络队列预先保存，正式安装前不写 fetched 章的用户库完成状态/斩题。最终安装同一用户库事务提交全部暂存章状态、斩题、剩余队列及累计章节投影。任意后续批次失败保留 stage；stage 丢失/损坏/基线或范围不匹配时安全重放；可识别的 2.2.6 `.basehash` 旧暂存强制重新核验。
- **换库恢复**：新增 `.install.json` 写前日志；重启按用户库正式 content_hash 判定提交是否发生，未提交恢复原文件，已提交保留新文件；已提交事务不会因缓存落盘失败而回滚正式题库。按需初始化与后台扫描共用恢复/单库初始化 Future，修复并发创建目录记录的主键冲突。
- **验证记录**：`dart analyze lib/ test/` 0 issues；全量 `flutter test --no-pub` 486 PASS / 3 默认联网 skip；Android Debug APK 在隔离 Flutter 3.50 构建通过。新增故障注入覆盖暂存缺失/损坏/旧协议、后续章 SQL 失败、关闭开关、空目录、累计投影、安装三个崩溃窗口、云页中断与百条做题记录事务恢复；用户原有答案与本地待上传修改均保留。
- **真机补充**：Android 13 / SQLite 3.32.2、20 万题约 150MiB 的隔离 Profile 探针通过，覆盖 sqflite_android 2.4.0/2.4.6、取消、百条事务、累计安装及真实强杀恢复。发现并修复 stage 只读打开无法恢复热日志（错误 776）、误丢已提交暂存的缺陷；新增合成夹具回归。独立校验期间前台轻量 SQL P95 约 2–3ms，云百条事务时仍约 190ms。完整数字与证据见 [测试策略](../../antigravity/TESTING_STRATEGY.md)。
- **提交前复核**：本轮五项修复与热日志补修已验证，但所有潜在阻塞点尚未全部消除。按用户后续指令先提交现有修复，未完成缺陷、指标缺口与未实施重构已集中列入 [技术债清单](TECHNICAL_DEBT.md#discussion-36本次提交保留的未完成项)。
- **边界**：本机不是用户故障设备，未复现故障用户的日常使用 ANR；首次全量投影及自动备份 SHA/GZip 主 Isolate 计算仍属于后续工作，不能以本轮自动化通过宣称所有卡死已根治。

## 2026-12-03 版本发布：v2.2.6+216 与发布 Skill 沉淀（完成）

- **版本与清单升级**：`pubspec.yaml` 递增至 `2.2.6+216`，`yibubang_update.json` 同步升级至 `v2.2.6` 全平台资产链接与发布说明；
- **规范化 Release Notes**：新增 `docs/release-notes/v2.2.6.md`（采用 `What's Changed` 分类 + `Contributors` + `Full Changelog` 对比链接），并更新 `docs/release-notes/README.md`；
- **发布流程沉淀为项目级 Skill**：新增 `.agents/skills/release/SKILL.md`，固化版本发布文件清单、Release Notes 模板、质量门禁及 Tag 推送规范；
- **Git 标记与触发构建**：执行全量静态分析与自动化测试后，提交发布 commit、打附注 Tag `v2.2.6` 并推送 `origin/main` 触发四平台 CI/CD Release 流水线。

## 2026-12-03 Discussion #36 Android 卡死 P0+P1+P2 性能优化（完成）

1. **P0：大幅缩短题库安装临界区、去重整库校验、CPU 计算移入后台 Isolate 与调度修复 (`lib/repositories/question_bank_repository.dart`, `lib/services/ykb_bank_sync_service.dart`, `lib/services/ykb_bank_smart_sync_service.dart`, `lib/main.dart`)**：
   - `_installValidatedFile` 将目录准备、OS 级文件拷贝（不再主线程 `readAsBytes()` 全文件载入内存）、后台 `Isolate.run` 流式 SHA-256 及校验全部移出 `UserDatabaseCoordinator.instance.run` 临界区，且对同哈希已校验文件免去重复整库 `integrity_check`；
   - `YkbBankSyncService.fetchChapterQuestionsResult` 的 DES 解密/JSON 解析与 `YkbBankSmartSyncService` 的 `_chapterHash` 大章哈希移入 `Isolate.run`，消除主线程掉帧；
   - `YkbBankSmartSyncResult` 补齐 `retryAfterMs` 与 `permanentStop`，`main.dart` 的 `_silentBankSmartSync` 改为单实例 Timer、尊重退避时长且应用切后台时不触发续传。
2. **P1：网络批次与整库安装解耦 + 局部章节投影增量刷新 (`lib/services/ykb_bank_smart_sync_service.dart`, `lib/db/question_projection.dart`, `lib/db/data_transfer.dart`)**：
   - 后台静默同步（`deferInstallIfMore: true`）复用同目录持久化暂存库 `${bankId}.delta-pending.sqlite`（配合 `.basehash` 校验），多批增量合并写入暂存库，待全部批次完成或手动触发时仅执行 1 次原子换库；
   - 新增 `QuestionProjection.refreshChapters` 与 `rebuildAttachedQuestionCount(..., affectedChapterIds: ...)`，单批增量安装仅增量刷新受影响章节的 `QuestionRelations` 与对错统计，避免每次删除并全量重建整库投影。
3. **P2：消除其余后台性能放大项 (`lib/db/database_helper.dart`, `lib/db/cloud_outbox.dart`, `lib/screens/question_grid_page.dart`, `test/cloud_outbox_extensions_test.dart`)**：
   - `_repairCoreIndexes` 新增 `idx_activity_qid_title ON Activities(question_id,title)`，消除 `YkbPullService` 40 次全表扫描；
   - `CloudOutbox` 新增 `CloudOutboxBackfill` 一次性回填标记，修复 `bind` 每次冷启动重复将已 ACK 的笔记/归纳评论重新塞回队列的缺陷；
   - `QuestionGridPage` 改听 `CloudSyncService.instance.dataRevision` 而非宽泛状态通知，避免同步开始/进行中反复重查整章题目。
4. **质量门禁**：
   - `dart analyze lib/ test/`：0 issues；
   - 核心回归测试（`ykb_smart_sync_test`、`user_database_coordinator_test`、`cloud_outbox_extensions_test`、`cloud_outbox_test`、`home_data_refresh_test`、`official_sync_queue_test`）：60/60 PASS。

## 2026-12-03 Issue #37 / #38 / #39 缺陷修复与首页快捷继续学习（完成）

1. **Issue #37：前后端彻底对齐 `SpacedReviewItem` / `ReviewPlans` 表结构并部署线上 Worker (`backend/schema.sql`, `backend/src/sync_v2.ts`, `backend/test/sync_v2_extensions_test.mjs`, `lib/db/cloud_outbox.dart`, `test/cloud_outbox_extensions_test.dart`)**：
   - 根因：后端 `sync_spaced_items` 原先凭空多建 `step`/`difficulty`/`stability`/`updated_at` 且缺少 `interval`/`ease_factor`/`last_rating`，并把 `item_type` 用 `Number()` 强转成 `0` 破坏了闪卡类型；`sync_review_plans` 缺少 `target_type`/`identity_id`/`subject_id`/`is_active`；
   - 修复：在 `backend/schema.sql` 与 `backend/src/sync_v2.ts` 对齐客户端真实生产表结构，增加运行时幂等 `ALTER TABLE` 迁移（无损升级线上存量 D1）、`normalizeSpacedItemType` 规范化、精确下发客户端列（不再下发 `step` 等 4 列，同时造福未升级老客户端）；客户端保留 `PRAGMA table_info` 防御性列过滤并增加闪卡 `item_type` 自愈逻辑；已提交 `c46b8d0`、`21afde0` 并完成 `wrangler deploy` 上线（Version `f8d16a05-7142-4397-a197-0d85feb0e6a2`）。
2. **Issue #38：评论一键制作闪卡自动带入评论图片 (`lib/models/comment.dart`, `lib/screens/comment_page.dart`, `lib/screens/my_saved_comments_page.dart`, `test/comment_features_test.dart`)**：
   - 新增 `buildCommentFlashcardBack` 与 `Comment.flashcardBackContent` / `SavedComment.flashcardBackContent`，将 `imgWatermark`（及 `imgs` 兜底）以 `![评论图片](url)` 自动附带到闪卡背面 Markdown 内容中；已提交 `ff3ef2a`。
3. **Issue #39：macOS 首页快捷键 1-4 切页、按 3 自动聚焦 AI 输入框、AI 提交快捷键可配置与空格键一键继续上次学习 (`lib/widgets/navigation_shortcuts.dart`, `lib/screens/home_page.dart`, `lib/screens/ai_search_page.dart`, `lib/common/shortcut_config.dart`, `lib/screens/shortcut_settings_page.dart`, `lib/screens/choosed_subjects_page.dart`, `lib/screens/question_detail_page.dart`, `test/navigation_shortcuts_test.dart`)**：
   - `HomeTabShortcuts` 改为使用 `HardwareKeyboard.instance.addHandler`（配合 `ModalRoute.of(context)?.isCurrent == true` 与 `!isShortcutTextInputFocused()`），修复 macOS 因局部 `Focus` 节点失焦导致 1-4 切页失效，且切换主标签时自动释放隐藏页输入框焦点；
   - 新增 `_aiSearchFocusSignal`，按 `3` 切入 AI 搜索页后自动将焦点转到输入框；
   - `ShortcutAction` 新增 `aiSearchSubmit`（默认 `Shift + Enter`）与 `resumeLastStudy`（默认 `Space`），接入「设置 - 快捷键」并提取共享 `resumeLastStudyQuestion` 供首页空格键一键继续上次学习；已分两笔提交关联 `#39`。
4. **合并 PR #40 与 PR #41 (`b81fa93`, `ba8698a`)**：
   - 合并 PR #40：保留本地 `flashcardBackContent`（含 `imgs` 兜底），吸收 PR 的 `Uri.tryParse` 校验、`<url>` 尖括号目标、`FlashcardEditDialog` 原题关联提示 `Flexible` 换行修复及完整测试；
   - 合并 PR #41：冲突优先保留本地 `Shift + Enter`（可配置）及 macOS `HardwareKeyboard` 修复，吸收 PR 的 README 文档说明与 `home_startup_tabs_test.dart` 端到端测试，并借此修复 `AiSearchPage` 首次挂载时 `ai.loading == true` 禁用输入框导致按 `3` 后延迟聚焦失效的边界问题（`_pendingFocusRequest`）。

## 2026-12-01 评论递归赞踩隔离、反对高亮修复及取消点赞/反对/取消反对同步闭环（完成）

1. **递归评论赞踩状态隔离与反对高亮 Bug 修复 (`lib/screens/comment_page.dart`, `lib/screens/comment_reply_page.dart`, `lib/screens/question_comments_page.dart`, `lib/models/comment.dart`)**：
   - 定位递归评论赞数一致及联动点赞根因：`CommentItem` 将单一 `_praiseCount`/`_opposeCount`/`_isPraised` 存在外层 `_CommentItemState` 中，`_getReplyComment` 递归渲染引用评论时 `_commentPraise` 未读取入参 `comment` 的计数与状态；
   - 定位反对莫名高亮根因：原 UI 缺少 `Comment.isOppose` 字段，错误以 `_opposeCount > _praiseCount` 决定反对图标高亮；
   - 抽离独立 `_CommentActionBar`（按 `ValueKey('comment_action_${targetComment.id}')` 隔离每条评论与引用评论的状态与计数），并在 `Comment` 模型补齐 `isOppose`（`is_oppose`）字段及 `copyWith`。
2. **取消点赞、反对与取消反对同步闭环 (`lib/services/comment_service.dart`, `lib/models/comment.dart`)**：
   - `SavedCommentCategory` 新增 `oppose('oppose', '我的反对')`，`harvestFromCommentList` 同步采集 `isOppose == '1'`；
   - `CommentService` 提取 `_submitReaction` 统一处理 `/Comment/Main/praise` 与 `/Comment/Main/oppose`（`type=1` 启用、`type=0` 取消），成功时落库/墓碑删除 `SavedComments` 触发 `CloudOutbox` 云同步与 `notifyCommentChanged()`，并维护本会话 `CommentReactionOverride` 防止列表缓存回弹；
   - `CommentPage`、`CommentReplyPage` 与 `QuestionCommentsPage` 均同步加载与透传 `initiallyPraised` / `initiallyOpposed` / `praisedIds` / `opposedIds`。
3. **质量门禁**：
   - `dart analyze lib/ test/`：0 issues；
   - `flutter test --no-pub test/comment_features_test.dart`：12/12 PASS。

## 2026-11-27 考点还原/解析教材图片失效回退云端教材（完成）

1. **PR #28 核心机制集成与问题定位**：
   - 集成 PR #28 的真实配图优先解析（`lib/models/analysis_image.dart`）、图片状态分级加载（`lib/services/analysis_image_loader.dart`，区分 404/410 永久缺失与临时网络失败）以及 Windows 本地教材回退（`lib/services/local_textbook_service.dart`）；
   - 实测核验题目 `id=1236056`（`BK16111XZ002`）与 `id=1473582`（`BK16RWLXC004`）：两题在题库 SQLite 中 `restore_img` 均为空，客户端拼接的 `.../question/restore/40/BK16111XZ002P29-1.jpg` 在阿里云 OSS（`ykb-app-files.oss-cn-beijing.aliyuncs.com`）返回 HTTP 404 `NoSuchKey`（对象已被删除或未上传），而 `BK16RWLXC004P13-1.jpg` 返回 HTTP 200。
2. **云端教材模糊匹配、文本检索与跨版本页码对齐 (`lib/services/cloud_textbook_fallback_service.dart`)**：
   - 自动抽取当前点击教材引用后面的原书文本并剥离 `（A对）` / `（B错）` 等答题标注、引号与省略号，避免 8/9/10 版教材页码漂移导致定位错页；
   - 按引用自带书名或题目所属科目（只读查询题库 `Subject` / `IdentityQuestion` 表）模糊匹配云端 70 本教材目录（如 `诊断学` 匹配 `《诊断学》` 与 `《口腔颌面医学影像诊断学》`），单书直搜、多书全库检索后按匹配集合过滤并在未命中时回退至主匹配教材。
3. **双入口全屏图库与教材浏览器联动 (`lib/widgets/image_view.dart`, `lib/screens/question_detail/analysis_text_with_images.dart`, `lib/screens/question_detail/question_explain_view.dart`, `lib/screens/textbook_reader_page.dart`, `lib/screens/textbook_search_page.dart`)**：
   - 图片正常加载时，在 `FullScreenImageView` 右上角菜单隐藏「在医不帮云端教材中查看」入口；
   - 图片加载失败时，展示失败页并在失败信息正下方展示「在医不帮云端教材中查看」按钮及「重新加载」；点击云端教材入口时全屏居中展示加载遮罩；
   - 点击后直接跳转复用 `TextbookReaderPage` 打开检索命中的首条教材页面，支持左右滑动翻页与缩放，多条命中时可在右上角切换结果；打开画廊不再阻塞等待同题其他引用图片预载。
4. **未登录评论区与单题列表切章边界修复 (`lib/screens/comment_page.dart`, `lib/screens/question_detail_page.dart`, `lib/common/question_navigation.dart` 等)**：
   - 未登录状态下评论区隐藏「最热、最新、我的点赞、我的评论」标签栏并直接展示登录引导；
   - `QuestionDetailPage` 新增 `enableChapterSwitch`（默认 `true`），对从「我的错题 / 我的收藏 / 每日复习 / 搜索 / 做题记录」等非章节刷题入口进入的单题或过滤列表设为 `false`，禁用误触「返回上一章 / 进入下一章」及桌面端上/下一题按钮。

## 2026-11-24 做题记录全量数据导入导出加固与 macOS 自动更新替换重启（完成）

1. **做题记录与个人数据导出导入全量闭环 ([lib/db/record_sync_service.dart](../../../lib/db/record_sync_service.dart) / [lib/screens/settings_page.dart](../../../lib/screens/settings_page.dart))**：
   - **导出 WAL 截断**：`exportRecords()` 在读取前强制触发 `PRAGMA wal_checkpoint(TRUNCATE)`，确保内存与 WAL sidecar 中的最新笔记、闪卡、点赞、评论 100% 合并入主数据库文件后再打包；
   - **导入合并扩充**：`importMerge` 突破原先仅支持 `Question` 与 `Activities` 的局限，全面扩充对 `Notes`、`SavedComments`、`CustomFlashcards`、`SpacedReviewItem` 与 `QuestionTestTime` 的智能合并，采用 `_sanitizeRow` 进行动态字段过滤与默认值保护（避免历史/跨版本数据库 NOT NULL 约束报错）；
   - **原生 SQLite 魔数直读**：`_extractSqlite` 支持通过 `SQLite format 3\0` 魔数识别未压缩的原始 `.sqlite` 文件，并在文件选择器中开放 `['zip', 'sqlite', 'db']`，使用户无论是导出的 zip 还是直接提取的 `user_data.sqlite` 都能直接导入恢复。
2. **macOS 端更新包自动替换与平滑重启 ([lib/services/app_update_service.dart](../../../lib/services/app_update_service.dart))**：
   - 提取 `findRunningMacOSAppPath()` 精确判定当前正在运行的 `.app` 包路径（非 `.app` 运行则回退默认目标 `/Applications/yibubang.app`）；
   - 使用 macOS 系统级原生 `/usr/bin/ditto -xk` 解压更新 zip，完整保留符号链接与系统代码签名；
   - 启动独立 detached 后台 Shell 脚本：等待旧进程退出 -> 原地原子备份移动 -> 移入新应用 -> 递归清除 `com.apple.quarantine` 隔离属性 -> `open -n` 自动拉起新版本，主进程优雅 `exit(0)`，实现无感知静默替换与平滑重启；
   - 异常情况下自动平滑回退，保留原有安全机制。

## 2026-11-24 Android 官方发布签名统一与 v2.2.5 Assets 救火重签（完成）

1. **白盒排查与问题根因**：
   - 本地下载并使用 `apksigner` 实测比对确认历史 `v2.2.3`、`v2.2.4`、`v2.2.5` 的 APK 签名各不相同，根因为 `android/app/build.gradle` 硬编码使用 `signingConfigs.debug`，在 GitHub Actions 临时空白虚拟机中每次动态随机生成不同的 debug.keystore。
2. **官方正式签名密钥库闭环**：
   - 确立有效期至 2076 年（50年）的官方发布密钥 `yibubang-release.jks`（SHA256: `BF:97:10:BE:87:90:11:93:25:26:55:55:BB:4B:6C:12:28:27:70:00:35:37:7F:89:D8:5A:75:96:69:E8:36:58`）；
   - 在 `.gitignore` 中完善全局防护，严禁密钥库与凭据泄露；
   - 改造 `android/app/build.gradle`，支持同时从 `key.properties` 和系统环境变量注入 `release` 签名，无密钥时平滑回退 `debug`；
   - 改造 `.github/workflows/release.yml` 与 `android.yml`，在 CI 构建时自动从 GitHub Secrets 解码并注入签名配置。
3. **v2.2.5 现存 Assets 救火重签与覆盖更新**：
   - 本地使用官方正式密钥库对 `v2.2.5` 的 4 个 APK（Universal、arm64、armeabi-v7a、x86_64）进行完整重新签名，并通过 `apksigner` 确认证书指纹已 100% 切换为官方签名；
   - 通过 `gh release upload v2.2.5 *.apk --clobber` 成功替换 GitHub Release 资产；
   - 更新 `docs/release-notes/v2.2.5.md` 并同步至网页端 Release 说明，指导旧版用户在升级时先通过「设置 - 数据与备份」导出数据，再全新安装并导入恢复。

## 2026-11-23 版本发布：v2.2.5+215（已完成）

- **版本号升级**：`pubspec.yaml` 正式递增至 `2.2.5+215`。
- **更新清单同步**：更新 `yibubang_update.json`，写入 v2.2.5 各平台资产直链（Android 通用与分 ABI、Windows、macOS、Linux）与结构化版本更新说明，保证客户端在线更新能够正确检出与解析。
- **发布说明归档**：建立 `docs/release-notes/v2.2.5.md`，汇总自 v2.2.4 以来的四大核心变更（医考帮双向同步全链路加固、我的点赞与评论归纳云同步、四维排序看板、卡片池范围精确对齐与导航优化）。
- **文档与索引更新**：同步更新 `README.md`、`README_EN.md`、`docs/CURRENT_STATUS.md`、`docs/release-notes/README.md` 与知识库索引。
- **自动化门禁与 Tag 标记**：全量测试与静态分析通过后，正式执行 Release commit 并打上带附注的 Git tag `v2.2.5`。

## 2026-11-23 医考帮点赞评论后台同步全局状态机、防并发互斥与跨页面生命周期保持（完成）

1. **全局后台批量同步状态机与并发互斥保护 ([lib/services/comment_service.dart](../../../lib/services/comment_service.dart))**：
   - 提取全局响应式状态模型 `CommentBatchSyncState`，在单例 `CommentService` 中维护全局状态 `batchSyncNotifier` 与互斥判断属性 `isBatchSyncing`；
   - `syncFromTouchedQuestions` 强制校验全局运行状态，杜绝任何并发拉起第二个同步任务的可能（抛出 `StateError`）；
   - 在 `finally` 块中确保重置 `isRunning: false`，杜绝任何网络或逻辑异常导致状态卡死；
   - 提供单例级 `cancelBatchSync()`，实现跨页面随时一键安全终止后台任务。
2. **UI 跨页面生命周期保持与无缝恢复 ([lib/screens/my_saved_comments_page.dart](../../../lib/screens/my_saved_comments_page.dart))**：
   - `MySavedCommentsPage` 在 `initState` 中直接恢复当前分类的后台同步状态与进度展示（`15/120`），退出再进入依然无缝显示同步进度；
   - 监听 `batchSyncNotifier` 变化，后台完成时自动刷新列表 `_loadData()` 并重置 AppBar 状态；
   - AppBar 同步按钮点击时先判断全局运行状态：若正在同步当前分类则秒开进度控制浮窗，若正在同步其他分类则友好提示，杜绝重复并发；
   - 控制浮窗直接绑定 `batchSyncNotifier`，进度条实时流动跳动，并提供「终止同步」按钮一键全局中断。
3. **每日复习计划卡片池与详情列表数量 100% 精确对齐 ([lib/services/daily_review_service.dart](../../../lib/services/daily_review_service.dart) / [lib/screens/user_questions_list_page.dart](../../../lib/screens/user_questions_list_page.dart) / [lib/screens/my_notes_page.dart](../../../lib/screens/my_notes_page.dart) / [lib/screens/daily_plan_page.dart](../../../lib/screens/daily_plan_page.dart))**：
   - 在 `DailyReviewService` 实现 `getScopedPoolQuestionIds(poolType)`，严格复用 `_scopePoolCounts` 相同的题库、科目筛选及已斩题排除 SQL，确保取出的题目 ID 集合与卡片池数字分毫不差；
   - `UserQuestionsListPage` 与 `MyNotesPage` 新增 `scopedQuestionIds` 模式，点进列表默认仅展示计划范围内的题目/笔记，标题与徽章数字精准对齐；
   - 页面顶部增加轻量优雅的范围提示条（Scope Banner），展示“已按每日计划范围筛选 (共 X 题/条)”，并支持一键切换“查看全部”与“切回计划范围”，兼顾数量精确与全局查阅。

## 2026-11-23 医考帮我的点赞/我的评论归纳同步、评论四维排序页、卡片池联动及闪卡导航修复（完成）

1. **医考帮「我的点赞」与「我的评论」拉取、本地归纳保存及云同步 ([lib/models/comment.dart](../../../lib/models/comment.dart) / [lib/services/comment_service.dart](../../../lib/services/comment_service.dart) / [lib/screens/my_saved_comments_page.dart](../../../lib/screens/my_saved_comments_page.dart) / [lib/screens/my_page.dart](../../../lib/screens/my_page.dart))**：
   - 新增 `SavedComment` 数据模型与 `user_data.sqlite` 的 `SavedComments` / `CloudDeletedSavedComments` 表（按 `category` 区分 `'praise'` 我的点赞与 `'my_comment'` 我的评论）；
   - 实现与 `NoteService` 完全一致的流程：在题目详情页打开评论区时，自动后台调用 `CommentService.instance.syncCommentsForQuestion` 请求 `POST /Comment/Main/list`（`func=mypraise` 与 `func=mycomment`）拉取并合并落库；在浏览普通评论或四维排序评论时，自动采集 `is_praise == '1'` 与本人评论归档入库；
   - 点赞评论（`POST /Comment/Main/praise`）或发表评论（`POST /Comment/Main/publish`）成功后实时落入 `SavedComments`；
   - 在「我的」页新增「我的点赞」与「我的评论」两大卡片入口，进入 `MySavedCommentsPage` 支持关键词高亮搜索、按所在课程筛选、右侧时间轴快速拖动、一键转笔记、一键制闪卡、复制、移除、查看详情（`SavedCommentDetailPage`）与跳转原题，并支持一键批量扫描已做/收藏题库同步；
   - 接入 `CloudOutbox` 与 Cloudflare D1（`sync_saved_comments` / `sync_deleted_saved_comments`），支持跨设备增量同步与删除防复活。
2. **独立题目评论四维排序看板页面 ([lib/screens/question_comments_page.dart](../../../lib/screens/question_comments_page.dart) / [lib/screens/comment_page.dart](../../../lib/screens/comment_page.dart))**：
   - 对接 `POST /comment/main/hot` 接口，通过 4 个 Tab 分别展示：`最多点赞` (`type=''`)、`最高热度` (`type='recommend'`)、`最多回复` (`type='replies'`)、`最新发布` (`type='newst'`)；
   - 题目详情页评论区顶部新增「写评论」与「四维排序」入口，底部提供进入四维排序看板的快捷按钮，且评论区内联支持直接切换查看本题「最热 / 最新 / 我的点赞 / 我的评论」。
3. **关于医不帮页面新增 Telegram 群入口 ([lib/screens/about_page.dart](../../../lib/screens/about_page.dart))**：
   - 在官方网站下方新增「Telegram 交流群」（`t.me/yibubang`）外链卡片。
4. **修复闪卡详情点击编辑后返回两级的问题 ([lib/widgets/flashcard_deck_dialog.dart](../../../lib/widgets/flashcard_deck_dialog.dart))**：
   - 根因：原 `_viewCardDetails` 的 `onEdit` / `onToggleMastered` / `onDelete` 回调在打开编辑弹窗前先执行了 `Navigator.of(ctx).pop()` 把 `_FlashcardDetailView` 弹出，导致编辑结束返回时直接退回卡包管理页；
   - 修复：将 `_FlashcardDetailView` 升级为 `StatefulWidget`，在详情页内直接弹出 `FlashcardEditDialog`，保存或取消后仅返回一级回到「闪卡详情」并实时刷新卡片内容，仅在确认删除后才退出详情页。
5. **每日复习计划「卡片池」五板块全部可点击跳转 ([lib/screens/daily_plan_page.dart](../../../lib/screens/daily_plan_page.dart))**：
   - 「错题攻克」、「星标收藏」、「速记笔记」、「自制闪卡」、「熟练斩题」五个统计胶囊全部绑定点击事件，直接复用「我的」页的 `UserQuestionsListPage`、`MyNotesPage` 与 `FlashcardDeckPage`，返回后自动刷新卡片池统计。

## 2026-11-23 医不帮 ↔ 医考帮官方双向同步深度审计与全链路修复（完成）

1. **新建笔记 `pushNote` 空 `data: {}` 闭环与防重认领 ([lib/services/note_service.dart](../../../lib/services/note_service.dart))**：
   - 修复医考帮 `POST /allQuestion/Note/pushNote` 返回 `{"code":"200","data":{}}` 不含笔记 ID 时被误判为 `protocol_error` 导致队列永久 `paused` 的 P0 缺陷：上传成功后自动回查 `getNote` 按正文与首图精确绑定远端分配的 `remote_id`；
   - `syncNotesForQuestion` 拉取合并时支持认领本地尚未绑定 `remote_id` 但正文一致的笔记，杜绝产生双份重复笔记；
   - `uploadImage` 补齐 `code == '309'` 登录失效守护与重登弹窗通知。
2. **离线队列错误分级与重登自动唤醒 ([lib/db/durable_sync_queue.dart](../../../lib/db/durable_sync_queue.dart) / [lib/common/request.dart](../../../lib/common/request.dart) / [lib/services/auth_service.dart](../../../lib/services/auth_service.dart))**：
   - 区分客户端发包前/无网异常（`SocketException`、`HandshakeException`、`309_TOKEN_EXPIRED`）与服务端结果未明的 `uncertain` 异常，离线做题或写笔记不再被首次网络失败直接锁死为 `paused`；
   - 新增 `DurableSyncQueue.wakeOnLogin`，登录成功后立即清零当前账号 `pending` 任务的退避等待时间并拉起 `YkbSyncService` 与 `NoteService` 队列。
3. **统一题目同步元数据解析与消除胶水代码 ([lib/services/ykb_sync_service.dart](../../../lib/services/ykb_sync_service.dart) / [lib/screens/question_detail/question_note_view.dart](../../../lib/screens/question_detail/question_note_view.dart))**：
   - 封装 `YkbSyncService.resolveQuestionMeta`，统一按「显式参数 → 章节/题目实体 → 用户库 `QuestionRelations` 投影 → 题库 `Question`/`IdentityQuestion` → 全局偏好」解析 `subjectId`、`chapterId`、`identityId` 与 `appId`，解决从「我的笔记 / 笔记详情 / 已斩题目 / 每日复习」操作时缺失科目与身份 ID 的问题；
   - 移除 `YkbSyncService.syncRedoChapter` 死代码与 `_markError` 双重递增 `retry_count`；合并 `QuestionNoteView` 中重复的 250 行笔记编辑器弹窗至共享组件 `showNoteEditorSheet`。
4. **斩题、做题、重做与拉取双向链路补齐 ([lib/repositories/question_search_repository.dart](../../../lib/repositories/question_search_repository.dart) / [lib/services/daily_review_service.dart](../../../lib/services/daily_review_service.dart) / [lib/models/question.dart](../../../lib/models/question.dart) / [lib/services/ykb_pull_service.dart](../../../lib/services/ykb_pull_service.dart) / [lib/services/ykb_bank_smart_sync_service.dart](../../../lib/services/ykb_bank_smart_sync_service.dart))**：
   - 补齐「我的 - 已斩题目」取消斩题与「每日复习」熟练斩题/带选项作答向医考帮的同步调用；
   - `syncAnswer` 自动对多选题答案字母排序，并过滤非选择题/主观题自评（避免向官方选择题接口发送“已掌握”）；
   - `syncCutQuestion` / `syncAnswer` 入队时自动折叠同题未发送的旧 `pending` 任务；`resetQuestionAnswers` 全章节重做时自动清理该章节未发送的旧 `answer` 任务；
   - `YkbPullService` 重构为预取题库映射 + 单事务 `Batch` 批量合并（消除逐题 N+1 查询），支持解析远端时间戳、耗时与斩题状态；`YkbBankSmartSyncService` 增量同步题库时将远端已斩状态（`cut_question == '1'`）安全合并入用户库 `Question` 表。
5. **开发者模式「同步队列」监控对齐 ([lib/screens/developer_page.dart](../../../lib/screens/developer_page.dart))**：
   - `YkbSyncQueue` 与 `NoteSyncQueue` 补齐 `SELECT COUNT(*)` 真实总数统计，列表直观展示 `queue_state`（`pending`/`sending`/`paused`）、下次重试时间与归属账号；
   - `SyncResponseCache` 支持按 `type:itemId` 复合键精确索引，消除同题不同操作响应码串扰；
   - 修复 `_showOutboxEntityDialog` 查询 `SpacedReviewItem` 的主键列名（`item_id`），并在 `Activities` 流水中新增 `YkbPull` 与 `ReviewAnswer` 专属类型徽章。
6. **笔记与主观题自评纳入 Cloudflare D1 增量同步及每日复习医考帮同步独立开关 ([backend/schema.sql](../../../backend/schema.sql) / [backend/src/sync_v2.ts](../../../backend/src/sync_v2.ts) / [lib/db/cloud_outbox.dart](../../../lib/db/cloud_outbox.dart) / [lib/screens/settings_page.dart](../../../lib/screens/settings_page.dart))**：
   - 服务端 `schema.sql` 与 `sync_v2.ts` 新增 `sync_notes`、`sync_deleted_notes` 及 `ensureNotesSchema` 自动建表，支持 `note` / `note_delete` 的批量 `pushMutations` 与 `pullChanges`；
   - 客户端 `CloudOutbox` 新增 `cloud_note_insert/update/delete`、`cloud_note_no_resurrection` 触发器与 `CloudDeletedNotes` 墓碑，支持历史笔记自动回填与远端笔记 LWW 合并；
   - 主观题自评（`'已掌握'` / `'未掌握'`）严格保留在本地与 Cloudflare D1 同步，绝不发往医考帮官方接口；
   - 「设置 - 医考帮」新增「每日复习做题同步到医考帮」与「每日复习熟练斩题同步到医考帮」两个独立开关；
   - `NoteService` 在笔记编辑移除图片或删除笔记时自动清理沙盒 `note_images` 孤儿图片。
7. **质量门禁**：
   - `dart analyze lib/ test/`：0 issues；
   - 后端测试：`tsc --noEmit` 0 errors，14/14 项全部 PASS；
   - `flutter test`：380 passed, 3 skipped (联网用例), 0 failed。

## 2026-11-23 Windows 专属字体打包与证书/CI 排查闭环（完成）

1. **Windows Gitee 题库下载 TLS 报错定位与文档化 (`README.md` / `README_EN.md`)**：
   - 定位 `unable to get local issuer certificate` 根因为 Gitee 证书链（`TrustAsia TLS RSA Root CA` ← `Certum Trusted Network CA`）与 Windows 根证书懒加载 + Dart BoringSSL 仅读已落盘存储区之间的差异；
   - 用户 Windows 实测执行 `Invoke-WebRequest -Uri "https://gitee.com" -Method Head` 后恢复下载，已将排查方法写入中英文 README。
2. **Windows 专属 Noto Sans SC 字体按平台打包与动态加载 (`windows/fonts/` / `windows/CMakeLists.txt` / `lib/main.dart`)**：
   - 避免在 `pubspec.yaml` 全局声明 30 MB 字体导致 Android APK 体积膨胀，改为仅在 Windows 构建时通过 CMake 复制 `NotoSansSC-{Regular,Medium,Bold}.ttf` 至 `data/fonts/`；
   - `lib/main.dart` 新增 `_loadWindowsFonts()`，仅在 Windows 启动时通过 `FontLoader` 动态注册，缺失时回退 `'Microsoft YaHei UI'`；其他平台保持 0 字节增量；
   - `dart analyze lib/main.dart` 0 issues，`flutter test test/app_markdown_test.dart` 4/4 PASS；已提交 `f6e780d` 并与 `f661407` 一并推送至 `origin/main`。
3. **GitHub Actions `flutter analyze --no-fatal-infos` 失败排查闭环**：
   - 定位 CI 失败原因为 `pubspec.yaml` 残留已清空的 `assets/images/` 声明（本地因 `.DS_Store` 存在而未复现，CI 触发 `asset_directory_does_not_exist` warning），已在 `f661407` 清理。

## 2026-11-18 口腔教材并入知识库（70 本）与 24 小时会话级页图签名上线（完成）

1. **17 本口腔教材提取与语料入库 (`scripts/knowledge_base/textbooks.py` / `config.json`)**：
   - 适配 `J01：` 前缀、`-第X版` 版次拆解与 macOS `._*` 过滤，提取 `/Volumes/My PSSD/书籍/口腔教科书全套/` 共 17 本 / 4,967 页，与原 53 本合并为 **70 本 / 25,636 页**；
   - `build.py` / `validate.py` 通过：全库 **175,084** 文档、**177,020** 检索块（新增 **5,557** 条口腔教材块），并完成 Google AI Search `yibubang-medical-v1` 增量导入。
2. **口腔页图压缩与 Cloudflare R2 全量上传**：
   - 将 17 本口腔教材页图压缩为长边 `2000px` / WebP `quality=75`（1.214 GB），70 本合计 51,272 对象（25,636 页图 + 25,636 缩略图），总计 **9.034 GB (8.414 GiB)**，控制在 R2 10 GB 免费额度内。
3. **24 小时会话级页图签名与静默续签 (`textbook_worker/worker.js` / `ai_backend/` / `lib/`)**：
   - `ai_backend` 新增 `GET /v1/textbooks/session`（部署版本 `yibubang-ai-search-00019-mdm`，含 70 本书目录）；
   - `worker.js` 支持 `scope=session` 24 小时鉴权；Flutter `TextbookClient` 持久化会话令牌至 `SharedPreferences`，翻页与缩略图直连 `textbooks.melonhu.com`，遇 403 自动静默续签重试。

## 2026-11-16 P1 修复推进与架构重构第二阶段（完成）

用户指示推进 P1 级剩余项修复与专项重构，完成测试后中文 commit。
1. **[M04 剩余项] `_countDueItems` 轻量化计数 (`lib/services/daily_review_service.dart`)**：
   - 彻底消除了复习概览接口在计算 `remainingDue` 时调用 `_fetchDueReviewQueue` 反序列化完整 `Question`（大文本题干、选项、解析）与笔记的内存及磁盘开销；
   - 新增 `_countDueItems`、`_countFilteredDuePage` 与 `_checkQuestionIdsExist`，概览纯走轻量 ID 校验，彻底不加载大实体。
2. **[M03 剩余项] 启动期多题库按需懒加载 (`lib/repositories/question_bank_repository.dart` / `lib/screens/home_page.dart`)**：
   - 抽象 `_initSingleBank`，新增 `initializeActiveBank({String? bankId})`；
   - 首屏启动时仅优先就绪当前活跃题库（耗时从 300ms+ 降至 20~50ms），其余题库在后台静默完成扫描与校验；
   - 用户切换题库或进入题库管理时平滑无缝。
3. **[M10 / A14] 统一 SQLite >999 变量分片执行器 (`lib/db/chunked_query_executor.dart`)**：
   - 封装通用安全的 `ChunkedQueryExecutor`（`runChunked`, `runChunkedVoid`, `queryIn`, `deleteIn`，默认分片 500），统一替代散落在 `question_search_repository.dart`、`spaced_review_repository.dart`、`daily_review_service.dart` 中的手动 `sublist` 分片与参数拼接；
   - 新增 `test/chunked_query_executor_test.dart` 全面验证 1250+ 项的分片切分、平铺聚合、附加条件与删除行为。
4. **AI 搜索多轮上下文 20 轮滑动窗口控制 (`lib/models/ai_search_options.dart` / `lib/services/ai_search_client.dart` / `lib/widgets/ai_search_settings.dart`)**：
   - 废除原先硬编码的 3 轮截断，建立默认 20 轮上下文滑动窗口控制（支持在设置中 5~50 轮自定义调节），防止 Token 消耗不可控；
   - 保持 60KB UTF-8 长度兜底防护，形成轮数与字节数的双重防御。
5. **升级 Android 编译工具链与统一 CI Flutter SDK (`android/settings.gradle` / `gradle-wrapper.properties` / `.github/workflows/*.yml`)**：
   - Android Gradle 插件 (AGP) 升级至 `9.1.1`，Gradle Wrapper 升级至 `gradle-9.5.0-all.zip`；
   - 消除 CI 工作流中为了规避编译报错而钉死在 `3.44.6` 的版本分裂，统一对齐为 `channel: 'stable'`。
6. **质量门禁**：
   - Flutter 自动化测试：367 项全部 PASS（3 联网 skip，无 failure）；
   - `dart analyze lib/` 与 `dart analyze test/`：0 errors, 0 warnings, 0 issues；
   - 后端测试：11/11 项全部 PASS，`tsc --noEmit` 0 errors。

## 2026-11-16 P1 级架构优化与性能重构（完成）

用户指示推进 P1 级 issue 修复与部分代码重构，完成测试后中文 commit。
1. **[M04] 每日复习概览纯 SQL EXISTS 聚合优化与请求去重 (`lib/services/daily_review_service.dart`)**：
   - 彻底优化了 `_scopePoolCounts` 逻辑：当 `QuestionRelations` 投影有效时，直接基于用户库走纯 SQL `EXISTS` 范围统计，消除了每次查询将十万道题 ID 拷贝入 `temp.review_pool_ids` 的巨大磁盘与内存开销；
   - 十万题合成数据库概览耗时实测从 **228ms 骤降至 8ms**（降低 96.5%）；
   - 为 `getTodaySummary` 增加了 in-flight Future 自动请求去重，避免页面首帧多个卡片与 Tab 并发重复查询数据库。
2. **[M05] 消除纯流水云同步时的无意义全库章节重算 (`lib/services/cloud_sync_service.dart`)**：
   - 修复了云同步拉取到任意记录（包含纯流水）即无条件遍历所有题库执行 `rebuildQuestionCount` 的性能缺陷；改为仅在真正拉取到 `pulledQuestions > 0` 时重算受影响题库，大幅减轻后台同步对主写锁的占用。
3. **[M04] 章节合并由 $O(C^2)$ 线性扫描优化为 $O(C)$ Map 映射 (`lib/models/chapter.dart`)**：
   - 将 `getChaptersBySubject` 中主数据与用户数据合并时的 `userRows.firstWhere` 替换为 Map 键值查找，并安全处理了空值兜底。
4. **交卷逻辑空指针安全保护 (`lib/screens/question_detail/question_detail_controller.dart`)**：
   - 统一优化交卷前未保存题目的查找逻辑，防止 `firstWhere` 在弱网或异常退出时因题目未命中抛出 `StateError: Bad state: No element`。
5. **质量门禁**：
   - Flutter 自动化测试：359 项全部 PASS（3 联网 skip）；
   - `dart analyze lib/`：0 errors, 0 warnings, 0 issues；
   - 后端测试：11/11 项全部 PASS，`tsc --noEmit` 0 errors。

## 2026-11-16 P0 级缺陷修复与云同步 Worker 批处理性能优化（完成）

用户明确指示立即修复 P0 级 issue 并在测试通过后中文 commit。
1. **[M13] 每日计划卡片入口算法配置修复 (`lib/widgets/daily_review_card.dart` / `lib/services/daily_review_service.dart`)**：
   - 修复了 `DailyReviewCard` 默认使用未配置 SM-2 算法服务进入 `DailyReviewPage` 的隐性缺陷，增加 `_ensureConfiguredService()` 动态加载与校验引擎机制；
   - `DailyReviewService` 新增 `createConfigured(...)` 静态异步工厂方法，统一根据用户偏好（轻量化 FSRS / SM-2）构造服务；
   - 更新 `post_a20_current_state_probe_test.dart` 断言与 `test/daily_review_ui_test.dart`（覆盖配置 FSRS 后从卡片直接进入复习的场景）。
2. **云同步 Worker `pushMutations` 批量操作聚合 (`backend/src/sync_v2.ts`)**：
   - 将原先对最多 500 个 mutation 的逐条串行 SELECT 检查与独立 D1 batch 写入，优化为按 25 条切片批量查询已存在变动（`seenMap`）并在单个 D1 batch 事务中聚合提交；
   - 将单次 500 条突发上传的网络往返次数从 1000 次急剧降至 40 次以内，彻底消除了 Cloudflare Worker CPU 耗尽与子请求（subrequests）超限风险。
3. **后端环境与测试规范标准化 (`backend/package.json`)**：
   - 明确声明 `"engines": { "node": ">=22.11.0" }`，增加 `"test"` 与 `"typecheck"` 脚本，统一测试运行标准。
4. **质量门禁**：
   - Flutter 测试：全量 359 项 100% PASS（3 联网 skip）；
   - `dart analyze lib/`：0 errors, 0 warnings, 0 issues；
   - 后端测试：`sync_v2_test.mjs` / `deployment_test.mjs` 11 项全部 PASS，`tsc --noEmit` 0 errors。

## 2026-11-15 云同步协议 v2 正式发布（完成）

用户明确授权云服务升级；起始main@468e72b/干净。正式D1已增量迁移并保留17账号/31设备/18313题状态/20584流水，补齐38897变更序号；Worker b482e035-765f-4563-b964-32b9a863cb8f/100%。健康明确protocol2，生产HTTP500+1分页/重试去重/删除跨设备及实际CloudSyncService临时SQLite链路通过；后端11/11、tsc/dry-run、Flutter相关18/18，联网1/1。迁移计费77813行写入，免费额度仍需预算。详见[发布记录](../../operations/SYNC_V2_DEPLOYMENT.md)。未改App/AI/教材，未commit/push；测试账号清理后原数据数量和完整性检查保持。

## 2026-11-15 版本发布：v2.2.4+214

- **版本号升级**：`pubspec.yaml` 正式递增至 `2.2.4+214`。
- **更新清单同步**：更新 `yibubang_update.json`，写入 v2.2.4 各平台资产直链与结构化版本更新说明，保证客户端在线更新能够正确检出与解析。
- **发布说明归档**：建立 `docs/release-notes/v2.2.4.md`，汇总自 v2.2.3 以来的四大核心变更（AI 搜索与 53 本教材知识库上线、UI Material 3 动效与交互打磨、A01~A20 白盒深度缺陷修复、跨平台 CI 与工具链稳定性加固）。
- **质量门禁**：全量 358 项自动化测试全部通过，`flutter analyze` 零 issues。

## 2026-11-14 AI 搜索全模块 UI 重构与细节体验升级

针对用户对 AI 搜索、教材检索与设置界面的全面体验反馈，完成整体重构与细节打磨：
1. **设置-AI搜索与全局设置提示统一 (`lib/widgets/info_hint_banner.dart` / `lib/widgets/ai_search_settings.dart` / `lib/screens/settings_page.dart` / `lib/screens/shortcut_settings_page.dart` / `lib/widgets/bank_subscription_settings.dart`)**：
   - 模型选择改为自适应居中卡片 / 底部抽屉，内置推荐稳定版与预览版徽章，支持无感离线切换与单项高亮；
   - 检索条目与比例设置：将独立的双色彩带与下方滑块直接融为一体（`SliderTheme` 轨道自身展示 primary 教材色与 tertiary 题目色），去除多余图例行，彻底消除了小屏 320px 宽度下的 29px 布局溢出；
   - 设置页中的所有说明提示（记忆算法弹窗、导入模式弹窗、快捷键单选/多选提示、底栏设置提示、AI 搜索说明、题库自动检查更新说明）全部统一替换为标准化 `InfoHintBanner` 组件。
2. **底栏-AI搜索页面 (`lib/screens/ai_search_page.dart`)**：
   - 增加进入页面的平滑淡入与位移动画（FadeTransition + SlideTransition）；
   - 欢迎界面卡片式排版，内置 30+ 医学高质量精选问题库，每次随机抽选 3 个问题展示；
   - 聊天视图区分用户气泡与 AI 卡片，流式输出时平滑锁定当前提问顶部不强制跳滚；
   - 参考资料折叠状态本地持久化（`SharedPreferences`），下次进入自动保持用户选择；
   - 参考资料课本标题精简化（去除冗长前缀后缀，只保留书名），页码精炼为右上角微型角标（如 `P299`），整洁美观且通过 `Tooltip` 完整保留原引用来源说明。
3. **AI搜索-教材检索页面与直接查页 (`lib/screens/textbook_search_page.dart`)**：
   - 废除原生的 `DropdownButtonFormField`，改为多选模态卡片，移除多余的书本图标避免与打勾图标重叠；
   - 右上角落地「直接查页」功能，支持选择课本、输入 PDF 页码快速验证并调阅真实高清页图。
4. **自制闪卡体验优化 (`lib/widgets/flashcard_deck_dialog.dart`)**：
   - 展开 AppBar 搜索框时自动获取焦点（`autofocus`），光标即刻就绪。
5. **底栏设置安全兜底 (`lib/screens/bottom_nav_settings_page.dart` / `lib/models/bottom_nav_config.dart`)**：
   - 限制「我的」页面不可取消勾选，保证系统设置入口始终可达。
6. **全量与静态检查**：
   - `test/ai_search_ui_test.dart`、`test/ai_search_settings_test.dart`、`test/textbook_search_test.dart`、`test/bank_subscription_test.dart` 100% PASS；
   - `dart analyze lib/` 0 issues。


## 2026-11-16 Cloudflare D1+R2 混合冷热同步架构与开发者同步队列接入

- **D1 同步真空补齐**：卡片（`CustomFlashcards`）、记忆曲线（`SpacedReviewItem`）、复习计划（`ReviewPlans`）全面纳入 Cloudflare D1 增量同步流水线，支持批量推送、拉取合并与防复活墓碑控制。
- **D1 增量 + R2 冷备快照**：
  - Cloudflare Worker 绑定 R2 Bucket `BACKUP_BUCKET` 并提供备份上传、列表、下载与自动修剪接口；
  - 客户端实现 `CloudBackupService`，支持 WAL checkpoint 截断、GZip 压缩、SHA-256 校验和、双端点主备容灾轮询、防损回滚与自动周期调度（默认关、7天/10份可调）；
  - `CloudSyncPage` 提供完整的冷备快照管理面板与抽屉还原交互。
- **官方图床接入**：自制闪卡（正面与背面）支持直接调用医考帮官方图床上传接口，在光标处插入 Markdown 图片语法。
- **开发者模式同步队列升级**：
  - `DeveloperPage` 接入「Cloudflare D1 增量变动队列 (CloudOutbox)」与「Cloudflare R2 冷备快照」卡片，支持实时监控、实体详情穿透查阅与单项移出；
  - 修复 `Activities` 渲染将闪卡/记忆项自评误判为做题提交的展示 bug；
  - 补齐数据库统计中缺失的 6 张核心数据表计数。
- **全量回归验证**：
  - `dart analyze lib/`：0 issues；
  - 后端测试：`tsc --noEmit` 0 errors，13/13 项全量通过；
  - `flutter test`：371 passed，100% 全部通过。

## 2026-11-13 Windows复习测试超时修复

起始main@2b80da1与origin一致/干净。Windows Actions43432164278与43436136566均在daily_review_service_test的数据准备阶段超30秒：502题+502复习项逐条自动提交，timeout后tearDown关闭库，未完成insert报database_closed；尚未调用buildDailySession。

仅该用例改为题目Batch和现有repo.batchSaveItems两批事务；保留501条不在覆盖范围的到期题与最后q_4，增加首批500条均为outside的断言，继续通过真实服务验证翻页找到q_4。保留默认30秒门禁，不改生产服务/SQLite配置/CI并发或SDK。

Flutter3.44.6与Windows CI同版3.50.0的该文件均11 PASS；3.50全量357 PASS/3联网默认skip。dart analyze与CI分析均exit0、0 errors/warnings、119弃用info，单文件格式/diff及62份文档547链接通过。本机为macOS，Windows runner修复后仍需push重跑；上一提交2b80da1的Android/macOS/Linux远程已成功。

## 2026-11-13 Android Release工具链修复

起始main@4deacbb/工作区干净。该提交的Android Actions已通过Analyze/Tests，但release构建报ApplicationExtension.getDefaultConfig不存在；Flutter3.50.0要求AGP>=9.1.1，项目AGP8.11.1/Gradle8.14不兼容，本机同SDK复现原报错。

Android日常与Release build-android固定Flutter3.44.6，保留现有Gradle/AGP/Kotlin配置，移除跳过依赖检查参数。隔离工作树Java17实际release通用80.1MB、armeabi-v7a28.5MB、arm64-v8a30.4MB、x86_64 32.1MB均exit0；APK签名/包名/版本/ABI检查通过。同SDK dart analyze和CI分析均No issues/exit0，全量357 PASS/3联网默认skip。YAML解析、本地545链接与diff检查通过。

其他平台和Release verify继续stable。新修复尚未推送或触发Release，未改App业务代码/README或云资源；旧4deacbb的Linux/macOS已成功，Windows独立测试timeout待处理，见问题账本。

## 2026-11-13 README恢复与新版CI分析修复

用户选择仅撤销814a20d对README的精简改写，保留1–25检索/选择修复与docs整理。当前父基线082f205（用户已合并/同步远端），不reset或改写共享历史；恢复ec0fdf6的品牌页/徽章/章节/截图并补最新App功能，英文同步恢复。

四平台Actions在Analyze阶段因Flutter自动更新至3.50.0而失败，本地此前3.44.6静态0不能代替该SDK。修复note_service.syncNotesForQuestion中try内返回Future缺await；3.50.0/Dart3.14.0独立工作树实际dart analyze与CI的flutter analyze --no-fatal-infos均exit0、0 errors/warnings、119弃用info。新版全量首次暴露设置测试触发后台网络的Timer，fixture补最近检查时间，避免无关网络；定向6 PASS，旧SDK笔记/队列27 PASS。同版SDK最终全量357 PASS/3联网默认skip，修改后两种分析命令再次exit0。

不升级现有本机SDK、不修改CI warning阻断规则、不迁移全项目Material导入；3.50源码/缓存/隔离工作树/日志仅在ai_backend/.local。没有云重新部署或数据上传，远程Actions尚未重新运行。

恢复后62份文档/544个本地链接检查通过，git diff --check通过；用原analysis_options的同版dart analyze仍exit0/119 infos。主工作区未引入SDK自动迁移或依赖配置变化。

更新：2026-11-13；main；本轮修正提交父基线082f205，上一轮814a20d父基线ec0fdf6。用户已授权恢复README并保留功能修复和docs整理；本次不push或发布Release。准确HEAD以`git log -1`为准。

[当前进度](../../CURRENT_STATUS.md)是完整状态入口，[交接](../../antigravity/SESSION_HANDOFF.md)列下一步。此前各阶段记录已完整保留在[历史状态](../development-history/DEVELOPMENT_STATUS.md)，其中“未提交/未实现/旧模型”等描述仅属于对应阶段。

## 已完成

- A01–A20源码修复独立提交；M01精准刷新、M02投影真实路径、M03隐藏Tab延迟挂载切片完成，后续维护范围没有顺手扩大。
- 149472题块+21991教材块已导入原Google Store；53本/20669页复用OCR，原PDF留本地；全部页图/小图在私有R2，自定义域和鉴权缓存完成。
- 独立Cloud Run内置Answer/streamAnswer、模型本机目录回退、200额度/1–2–3规则、本地session、教材引用/缩放/缓存/键盘和默认Tab完成。
- 最新证据数量可调1–25/默认12，来源比例随总数变化；后台二源独立检索、严格扣额前校验、预算保留。25条默认17教材/8题；增加条数不保证模型全部使用。
- lastSelectionResult段落选择断言精确复现并修复，正文选择/引用点击仍可用。
- 项目说明移至docs/project、AI手册至docs/ai-search、数据手册至docs/knowledge-base；旧入口原文归档，链接与Release说明路径更新；文档纳入Git，私有本地资料继续忽略。

## 验证与部署

当前Cloud Run00018-q7c/100%。Flutter357 PASS/3联网默认skip、最终相关8 PASS、后端39 PASS、analyze0、Android/macOS Debug构建通过；App真实25条17:8→内置回答→SQLite→引用2联网PASS，非法输入400且额度不变。[详细记录](../../ai-search/VALIDATION.md)。文档整理后再检查链接、静态分析和Git范围，不无理由重复付费生成或数据上传。

文档整理复核：62份Markdown/HTML引用共520个本地链接通过，无失效或指向未版本化私有文件的链接；静态分析0。旧审计凭据示例已脱敏；最终暂存范围只含本轮源码/测试、文档及必要的忽略/Release说明路径调整。

## 独立待完成

同步服务真实用户/目标网络及全天配额验收（v2/schema已发布）；M03目录阶段化、M04/M05、M13算法入口等维护；375页医学符号/公式与版次ISBN、167题答案冲突；Android/Windows/Linux/iOS实机、目标地区网络、Release发布；专项赠金SKU/Advanced实际账单；真正Embedding/向量库迁移。[问题账本](../../antigravity/KNOWN_ISSUES.md)和[技术债](../../antigravity/TECHNICAL_DEBT.md)保留边界。
