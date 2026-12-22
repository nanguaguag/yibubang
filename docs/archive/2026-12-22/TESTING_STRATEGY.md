> 2026-12-22 整理前快照。下文的版本、交接和待办属于各自记录日期。请查阅[现行基线](../../antigravity/DEVELOPMENT_STATUS.md)和[复核台账](../../antigravity/TECHNICAL_DEBT.md)。

# 当前测试与验证策略

## 2026-12-22 Discussion #36 修复复验

按[修复报告的离线命令](../../antigravity/audits/DISCUSSION_36_REPAIR.md#下一步与复验命令)执行。Flutter 539 通过、4 跳过，探针串行 14 通过（含已纳入全量的 13 项），Dart 分析无问题。同步 Worker 类型检查、18 项测试及五组跨批恢复验收通过，Python 40 项、教材 Worker 通过。主机 20 万关系、5 万已答时，首次投影仍有 307–622ms 排队样本。100MiB 后台哈希压缩最后一轮最大计时器间隔 7ms，未计快照复制和上传。下节为历史实机记录。

## 2026-12-05 Discussion #36 Android 合成数据实机验证

- **设备与隔离**：`192.168.31.180:5554`，23078RKD5C / Android 13 / SQLite 3.32.2；隔离 Profile 应用 `com.melonhu.yibubang.audit36` 调用本轮生产模块，只使用合成账号/数据和 MockClient，不访问正式应用用户数据或生产账号接口。正式版仍为 2.2.6 / 2216，安装时间前后核对不变。
- **规模与版本**：20 万题，SQLite 文件 157,122,560 字节；使用 Flutter 3.50，分别验证 `sqflite_android` 2.4.0 与 2.4.6。后者只在隔离构建副本调整解析结果，根仓库依赖未改。

| 检查 | sqflite_android 2.4.0 | sqflite_android 2.4.6 |
| --- | --- | --- |
| sqflite 长 SQL 仍运行时，独立完整校验返回 | 通过 | 802ms 返回，长 SQL 共 2840ms |
| 独立校验期间前台轻量 SQL | 134 次，P95 2.034ms，最大 2.660ms | 122 次，P95 3.023ms，最大 4.604ms |
| 共享 worker 完整性扫描对照 | 一次前台 SQL 等待 665.756ms | 一次前台 SQL 等待 633.154ms |
| 5000 条云页合并，中断/恢复 | 第 300 条暂停，cursor 保持 0；续传到 5000，保留本地答案 B | 同样通过；恢复 47 批，前台 SQL P95 188.695ms、最大 216.433ms |
| 云合并期间简易 UI / Dart 事件循环 | 帧总耗时 P95 3.685ms；事件循环最大间隔 20.736ms | 帧总耗时 P95 3.508ms、最大 16.426ms；事件循环最大间隔 19.429ms |
| 读取取消 / 非幂等 ACK | 通过 | 100ms 发取消，整段等待 101ms；已发 1 条等 ACK，下一条保留 pending |
| 大事务强杀 + 7,927,328 字节热回滚日志 | 修复后通过 | 修复后通过；保留 2 个已提交章，回滚未提交章，最终累计安装 3 章 |

- **实机新发现并修复**：`BankSyncStaging.recover` 原先用只读连接打开私有 stage。小事务强杀可通过，但大事务 spill 后，恢复热日志需要写权限；Android 明确记录错误 776 `SQLITE_READONLY_ROLLBACK`，此前有效的 r1/r3 暂存被误判损坏并丢弃。现只对私有 stage 允许读写恢复，正式题库仍只读。对应 `bank_sync_recovery_test.dart` 新增 63,795 字节合成热日志夹具，修前断言实际章节集合为空，修后保留 r1/r3、回滚 r2 和内容。夹具生成器只用于再生成，不是 CI 的 Python 运行依赖。
- **最终一致性断言**：对正式 `QuestionRelations` 设置禁止 DELETE 的触发器仍可安装，证明没有落回全量删除重建；最终 4999 正确 / 1 错误，本地答案 B 保留，3 个完成状态同安装提交，安装日志清理。
- **本地门禁**：`dart analyze lib/ test/` 0 issues；全量 `flutter test --no-pub` 486 PASS / 3 默认联网 skip。隔离 Profile APK 构建与实机运行通过。
- **证据位置**：忽略目录 `ai_backend/.local/discussion36-device/` 中 `round2-after-restart.json`、`logcat-hot-before-fix.log` 保存修前失败，`round3-after-restart.json` / `plugin246-after-restart.json` 保存修后通过；`hot-test-before-fix.log` / `hot-test-after-fix.log`、`full-test.log`、`probe.dart` 与构建日志可复核。
- **边界**：这些是简易 UI、轻量 SQL 与实际同步模块的合成压力测试；没有复现故障用户日常使用 ANR，也不能代替真实页面/历史数据验收。共享 worker 对照只有一次查询，不能当成其 P95。百条事务仍可使前台 SQL 等待约 0.2 秒，首次全量投影和整库换库仍有长临界区；备份 SHA/GZip 主 Isolate 待优化。首次导入整体约 6 秒包含校验/拷贝/投影，不可直接当作锁持有时长。

未达成/未验收指标与后续重构的明确清单见 [技术债记录](TECHNICAL_DEBT.md#discussion-36本次提交保留的未完成项)。上述通过数字不覆盖该清单中的未测项目。

## 2026-11-15 同步服务发布验证

后端 `node --test test/*.mjs` 11/11、tsc/dry-run；真实线上v1 DDL夹具验证无损升级/幂等及20850条历史分页。Flutter同步/outbox/刷新18/18；生产独立账号HTTP501边界及实际CloudSyncService临时库联网1/1。未改Flutter产品，未重复全量358项；测试账号清理、D1完整性和历史数量复核通过，[发布记录](../../operations/SYNC_V2_DEPLOYMENT.md)记录配额和实机边界。

更新2026-11-13；[历史测试盘点](../development-history/TESTING_STRATEGY.md)。当前357项Flutter通过、3联网默认skip、39后端通过、静态0，Android/macOS Debug构建通过；具体日志在本地.local，[AI记录](../../ai-search/VALIDATION.md)含最新线上证据。

SDK复核：此前本地为Flutter3.44.6/Dart3.12.2，静态0不等同于新CI SDK结果。2026-11-13四平台Actions自动使用3.50.0，在note_service.dart的try中直接返回Future触发1个warning；补await后使用独立干净工作树/Flutter3.50.0/Dart3.14.0实测dart analyze与CI同一flutter analyze --no-fatal-infos均exit0，0 errors/warnings、119个弃用info。CI允许info但保留warning阻断，未改规则或大规模迁移Material导入。

同SDK全量最终357 PASS/3联网默认skip；设置交互fixture增加最近检查时间，避免自动更新的无关网络timeout Timer。定向6 PASS，旧SDK笔记/队列27 PASS。修改后两种分析命令再次通过；这是本机同版复核，远程四平台尚未重跑，历史Debug构建也不是本轮新SDK构建结果。

## 常规门禁

从仓库根目录执行，先针对变更运行相关测试；新失败/风险才扩大或重复，不为文档移动重复付费生成或处理医学数据。

Android构建使用Flutter3.44.6/Dart3.12.2，匹配AGP8.11.1/Gradle8.14/Kotlin2.2.20/Java17；android.yml和release.yml的build-android均固定此版本。其他平台和Release verify仍使用stable。Flutter3.50的Android插件需要AGP>=9.1.1，`--android-skip-build-dependency-validation`不能解决二进制API不匹配。修改Android构建配置须实际运行`flutter build apk --release`；Release分ABI还需`flutter build apk --release --split-per-abi`。保持依赖验证开启，APK成功与正式发布/真机验收分别记录。

上一轮固定SDK实际复核：上述两种构建均exit0，通用80.1MB及3分ABI APK产出，签名/版本/ABI检查通过；dart analyze与CI分析No issues/exit0，全量357 PASS/3联网默认skip。日志.local/android-3.44-*；原Flutter3.50失败复现.local/android-3.50-release-before.log。2b80da1的Android/macOS/Linux远程已成功。

Windows fixture复核：daily_review_service_test准备502题/502复习项改两批事务，使用现有batchSaveItems；首批500条均被排除，真实buildDailySession继续翻页获取q_4。保留默认30秒timeout/并发与501排除规模。3.44/3.50该文件各11 PASS，3.50全量357 PASS/3联网默认skip；同版dart analyze/CI分析均exit0、0 errors/warnings、119 infos。本机macOS，Windows修复后仍须原生CI重跑；日志.local/windows-daily-*。

```sh
dart analyze
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub --reporter expanded
ai_backend/.venv/bin/python -m unittest discover -s ai_backend -p 'test_*.py' -v
```

知识库/Worker更改时再运行其专用套件：scripts/knowledge_base/test_*.py、textbook_worker鉴权/缓存测试与真实产物校验。仅文档整理检查本地链接/路径、Git忽略边界和Release说明读取路径；不重新创建云资源。

## 最新有效回归

- [daily_review_service_test.dart](../../../test/daily_review_service_test.dart)：批量fixture、首批500条无可用题仍继续翻页取得q_4；跨库范围、999参数预算、斩题/笔记/超额复习回归共11项。
- [ai_selection_test.dart](../../../test/ai_selection_test.dart)：精确SelectParagraphSelectionEvent段尾断言，修前失败/修后通过；正文选中、鼠标三击和引用点击。
- [ai_search_settings_test.dart](../../../test/ai_search_settings_test.dart)：旧设置、总数1–25、比例联动、保存/取消/重开、模型回退、每轮payload与最终引用校正。
- [test_retrieval.py](../../../ai_backend/test_retrieval.py) / [test_builtin_answer.py](../../../ai_backend/test_builtin_answer.py)：严格类型/越界、来源预算/单源/25条编号和显式列表。
- [ai_model_live_test.dart](../../../test/ai_model_live_test.dart)：主动设置AI_MODEL_LIVE_TEST=1、AI_RESULT_COUNT=25、AI_TEXTBOOK_COUNT=17才调用生产生成；最近2 PASS。使用既有专用设备，每次默认扣3App额度，禁止打印secret/重置真实用户计数。

## 历史探针和实机边界

早期v2_2_3_reproduction_test.dart刻意断言旧缺陷，不能当当前CI门禁；后续修复以正常行为测试和[逐项日志](../../antigravity/audits/A01_A20_REPAIR_LOG.md)为准。M01/M02/M03切片已有独立回归/生产SQL样本，不能外推其他设备启动耗时。

Widget截图/模拟Android手势、FFI数据库和Debug构建不能替代原生真机、旧SQLite3.22、Windows锁恢复、国内网络、断电和医学人工复核。Googleimport成功还需GET/Search验证新字段；25输入证据不等于模型使用25。赠金/费用通过账单SKU核验，不用净余额不变作免费证据。
