# 当前测试与验证策略

## 2026-12-22 Discussion #36 修复复验

按[修复报告的离线命令](audits/DISCUSSION_36_REPAIR.md#下一步与复验命令)执行。Flutter 539 通过、4 跳过，探针串行 14 通过（含已纳入全量的 13 项），Dart 分析无问题。同步 Worker 类型检查、18 项测试及五组跨批恢复验收通过，Python 40 项、教材 Worker 通过。主机 20 万关系、5 万已答时，首次投影仍有 307–622ms 排队样本。100MiB 后台哈希压缩最后一轮最大计时器间隔 7ms，未计快照复制和上传。

## 常规门禁

从仓库根目录执行。Android 日常与发布构建使用 Flutter stable，见[日常流程](../../.github/workflows/android.yml)和[发布流程](../../.github/workflows/release.yml)。后端仍需单独运行。

```sh
dart analyze lib test
flutter test --no-pub -j 4
(cd backend && npm run typecheck && npm test)
(cd ai_backend && .venv/bin/python -m unittest discover)
node textbook_worker/test_worker.mjs
python3 scripts/check_docs.py
```

- [白盒复核](audits/DEBT_RECHECK_2026-12-22.md)包含独立审计命令。普通探针 3 项通过，启用额外断言后 M12 两个日期、M13 一个入口未通过。内存 SQLite 后端探针 2 项通过。
- [部署检查](../operations/SYNC_2026-12-22.md)覆盖服务与鉴权入口，没有生产业务写入。
- [Android 升级夹具](../operations/android-update-fixture.md)区分主机模拟与覆盖安装。[Android 合成实机、历史 CI 和协议验收](../archive/2026-12-22/TESTING_STRATEGY.md)保留各次环境、测量值与限制。
- [完整验证缺口](TECHNICAL_DEBT.md#单独验证)包括原故障设备、低端机时延、平台恢复和实际网络。

## 其他专项回归

- [daily_review_service_test.dart](../../test/daily_review_service_test.dart)：批量fixture、首批500条无可用题仍继续翻页取得q_4，还覆盖跨库范围、会话参数预算、斩题、笔记和超额复习。
- [ai_selection_test.dart](../../test/ai_selection_test.dart)：精确SelectParagraphSelectionEvent段尾断言，修前失败/修后通过；正文选中、鼠标三击和引用点击。
- [ai_search_settings_test.dart](../../test/ai_search_settings_test.dart)：旧设置、总数1–25、比例联动、保存/取消/重开、模型回退、每轮payload与最终引用校正。
- [test_retrieval.py](../../ai_backend/test_retrieval.py) / [test_builtin_answer.py](../../ai_backend/test_builtin_answer.py)：严格类型/越界、来源预算/单源/25条编号和显式列表。
- [ai_model_live_test.dart](../../test/ai_model_live_test.dart)：主动设置AI_MODEL_LIVE_TEST=1、AI_RESULT_COUNT=25、AI_TEXTBOOK_COUNT=17才调用生产生成。使用既有专用设备，每次默认扣3App额度，禁止打印secret/重置真实用户计数。

## 历史探针和实机边界

早期v2_2_3_reproduction_test.dart刻意断言旧缺陷，不能当当前CI门禁；后续修复以正常行为测试和[逐项日志](audits/A01_A20_REPAIR_LOG.md)为准。M01/M02/M03切片已有独立回归/生产SQL样本，不能外推其他设备启动耗时。

Widget截图/模拟Android手势、FFI数据库和Debug构建不能替代原生真机、旧SQLite3.22、Windows锁恢复、国内网络、断电和医学人工复核。Googleimport成功还需GET/Search验证新字段；25输入证据不等于模型使用25。赠金/费用通过账单SKU核验，不用净余额不变作免费证据。
