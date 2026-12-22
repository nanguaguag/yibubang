# 当前架构与调用链

2026-12-22 核对，用户库 schema26、题库 schema1。[旧详细架构](../archive/development-history/ARCHITECTURE.md)保留历史字段/行号，当前核查以源码为准。

## 本地内容与用户行为

[database_helper.dart](../../lib/db/database_helper.dart)管理用户库升级；题库正式文件物理只读，安装/合并使用暂存替换。Question.id跨库共享，作答/Activities/笔记留用户库；[data_transfer.dart](../../lib/db/data_transfer.dart)执行ATTACH聚合。桌面/移动文件选择和Dialog/抽屉须保持原适配。

首页M02真实路径指纹、M01精准revision刷新与M03隐藏Tab延迟挂载切片已完成；未把目录检查、迁移和所有调度阶段整体重构。云同步协议v2及ACK/outbox已完成；2026-11-18 完成 D1+R2 冷热混合同步上线及万题大批量性能重构（GZip 请求体压缩 + `push_only` 跳过中间拉取 + 并发查重 + 多行 `ON CONFLICT DO UPDATE` 批量写入 + 客户端自适应退避），线上 `yibubang-sync-server` Worker 与 `yibubang-user-backups` R2 存储桶已部署上线。

## 云同步协议 v2 与混合冷热架构

- **增量同步链路（Cloudflare D1）**：[cloud_outbox.dart](../../lib/db/cloud_outbox.dart) 本地触发器实时捕获 `Question`、`Activities`、`CustomFlashcards`、`SpacedReviewItem`、`ReviewPlans` 变更，经 [cloud_sync_service.dart](../../lib/services/cloud_sync_service.dart) 分片上传至 Worker `/api/sync`。
- **万题高速传输优化**：
  1. 当待发送 JSON 字节 > 16KB 时自动 GZip 压缩（`Content-Encoding: gzip`），Worker 使用 `DecompressionStream('gzip')` 解压；
  2. 中间分片附带 `push_only: true`，跳过 `pullChanges` 全表扫描，最后分片统一拉取合并；
  3. 服务端 [pushMutations](../../backend/src/sync_v2.ts#L127) 并发查重并按事件组合业务写入，超过 200 条语句时沿完整事件边界拆分。每个事务覆盖事件和对应投影，旧版本历史错标另行对账。
  4. 若遇极端情况返回 500/超时，客户端自动将批次由 500 降级为 150/50 断点续传。
- **整库冷备链路（Cloudflare R2）**　[encodeUserSnapshot](../../lib/services/cloud_backup_service.dart#L44) 在协调区确认 WAL 已合并，复制快照后在独立 Isolate 计算哈希并压缩。恢复使用 [replaceDatabaseBytes](../../lib/db/record_sync_service.dart#L102) 的校验、写前日志和回滚。
- 2026-12-22 的[修复记录](audits/DISCUSSION_36_REPAIR.md)对应 `1a69af4`，服务端发布范围见[运维回执](../operations/SYNC_2026-12-22.md)。
- **通用 Markdown 与图片预览**：[app_markdown.dart](../../lib/widgets/app_markdown.dart) 统一承载 AI 搜索、闪卡、每日复习的 GFM/LaTeX/图片渲染（图片统一居中、固定占位防闪跳、点击直达 `FullScreenImageView`）。

## AI与教材

```mermaid
flowchart LR
    Page[AI搜索/教材检索] --> Client[AiSearchClient]
    Page <--> Store[AiSearchController / AiSearchStore]
    Store --> SQLite[(user_data.sqlite)]
    Client --> Run[Cloud Run:认证/额度]
    Run --> Search[教材/题目独立Search]
    Search --> Answer[显式证据列表:内置Answer/streamAnswer]
    Answer --> Run
    Run --> Client
    Run --> Firestore[(限额/身份/租约)]
    Run --> Link[短时页图签名]
    Link --> Client
    Client --> Worker[textbooks.melonhu.com Worker]
    Worker --> R2[(私有R2:页图/缩略图)]
```

[页面](../../lib/screens/ai_search_page.dart)→[控制器](../../lib/services/ai_search_controller.dart)→[客户端](../../lib/services/ai_search_client.dart)→[后端](../../ai_backend/app.py)。每轮本机[选项](../../lib/models/ai_search_options.dart)送模型/改写/流式/总数/教材数；后端扣额度前校验，Firestore事务执行服务端日期/并发/重放与1/2/3权重。

[retrieval.py](../../ai_backend/retrieval.py)并行两类过滤Search，按各自排序/去重选片段，默认8:4、总数1–25，单源跳过请求；[builtin_answer.py](../../ai_backend/builtin_answer.py)通过searchResultList发送内置证据，非maxReturnResults自动检索。流式增量SSE与最终全文分离，UTF-8引用校正；非流式收到完整答案后本地渐入。

[AiSearchStore](../../lib/db/ai_search_store.dart)只写本地AI表；异常未完成回合恢复为interrupted。引用题目用全局id查只读安装库；教材用book_id/source_version/pdf_page定位，历史保存稳定身份而非过期URL。

图片仅经签名→Worker→R2，不经Google生成或Cloud Run字节代理。鉴权先于缓存，App稳定键缓存160页/缩略图；Google/后端模型目录有本机快照与后台有界刷新，客户端不直连Google模型官网。

## 数据管线和生命周期

[知识库脚本](../../scripts/knowledge_base/build.py)从内容SQLite/PDF构建本地规范副本、JSONL及差异，Google只增量导清洗文本。[教材工具](../../scripts/knowledge_base/textbooks.py)复用文字层/几何坐标去重并制WebP；成功ID/hash账本和外置盘主副本是续传/迁移依据，不可当临时垃圾删除。

网络返回后检查mounted/取消；route pop后不用旧context；停止/修改/切换会话按既有互斥规则，已受理生成失败不保证退App额度。[部署/限额](../ai-search/README.md) · [数据库](database_current.md)。
