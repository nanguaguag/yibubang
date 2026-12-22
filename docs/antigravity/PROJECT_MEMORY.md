# 长期技术事实与系统契约

[当前状态](../CURRENT_STATUS.md) / [历史记忆](../archive/development-history/PROJECT_MEMORY.md)。稳定契约与会变动的版本/费率分开记录。

- 医不帮是Flutter跨平台医学刷题与复习App。Android/macOS/Windows/Linux为支持目标，iOS适配中；构建SDK以[pubspec](../../pubspec.yaml)为准。
- 所有正式QuestionBank/<bank_id>/<bank_id>.sqlite只能readOnly打开；用户作答、收藏、斩题、duration/Activities、笔记及AI会话进入user_data.sqlite。版本见[数据库契约](database_current.md)。
- Question.id在跨库系统全局唯一且为单列主键，bank_id不拆分共享用户状态。跨库统计用SQLite ATTACH，避免Dart多重循环聚合。
- 题库更新写暂存并校验/原子替换，不向正式内容库执行DML/DDL。路径统一path包；不能丢弃用户未提交Git修改。
- 路由pop后不复用失活context；桌面居中Dialog/NavigationRail，窄屏BottomSheet/NavigationBar；子路由结果须冒泡。
- 本地操作先落盘，再处理联网队列；同步服务版本以[部署回执](../operations/README.md)为准。启动M01/M02/M03切片优化不等于所有设备毫秒冷启动。
- AI凭据只在Cloud Run；使用Discovery Engine内置Answer，教材图片和多端同步分别由不同的 Cloudflare Worker 提供。模型/高级开关/证据数/来源比例保存在本机，每轮请求重读。
- AI 会话不走增量同步，整库冷备含会话，但当前问题/有限历史会提交Google；服务端Firestore只存认证哈希、限额/租约。删除会话或TTL不是重置搜索额度的方法。
- 可迁移知识库的资产是本地规范文字、稳定ID/来源、页号/坐标和图片键；不是Google内部向量。换Embedding模型重算向量但无需重做OCR清洗。
- 原PDF留本地，Google仅导清洗文本/来源，页图另存R2；医学符号/版次和冲突仍需审核。免费资料额度/赠金抵扣不作免扣费保证。
- 版本发布与在线更新契约：客户端检测升级始终读取 `yibubang_update.json`，发布或递增版本时必须同步更新 `pubspec.yaml` 与 `yibubang_update.json`（包含 `latest_app`、`latest_app_url`、`update_info` 及各平台 Release 资产直链），缺一不可。
- 混合冷热云同步契约：D1（`yibubang-sync-db`）负责高频细粒度增量同步（作答、流水、自制闪卡、FSRS 记忆曲线、复习计划），R2（`yibubang-user-backups`）负责按需/每周 SQLite 整库 GZip 冷备快照（两者物理隔离，R2 仅快照本地库，不能替代 D1 增量提交）。
- D1 同步性能与参数限制：Cloudflare D1 单条 SQL 绑定参数硬上限为 **100**（非普通 SQLite 的 999）；大批量上传须使用多行合并 `ON CONFLICT DO UPDATE` + 并发查重 + `push_only` 跳过中间 Pull + GZip（>16KB 自动压缩）；客户端在遇到 500/超时时自动缩减单批上限（500 -> 150 -> 50）。
- 卡片图片与 Markdown 渲染契约：卡片与每日复习统一复用 `AppMarkdown`；Markdown 图片统一居中显示且占位尺寸固定（200×140），防止加载后跳变，点击直达 `FullScreenImageView`；图片上传直连医考帮官方图床。
- 教材页图存储与 24 小时会话签名契约：Cloudflare R2 免费额度（10 GB/月）按**全账号**所有桶合计（含 `yibubang-textbooks` 与 `yibubang-user-backups`），新增教材须先本地核算总容量再上传；`textbooks.melonhu.com` Worker 支持 24 小时会话级 HMAC 令牌（`scope=session`），App 本地持久化后直连下载，遇 403 自动静默续签（仍保留单页签名向后兼容）；未备案域名无法使用国内七牛桶，海外七牛实测慢于 CF 直连。
- Windows 专属 UI 字体打包契约：严禁在 `pubspec.yaml` 中直接声明大型中文字体（会导致 Android/macOS/Linux 安装包体积无谓膨胀）。`Noto Sans SC`（400/500/700）存放在 `windows/fonts/`，由 `windows/CMakeLists.txt` 仅在 Windows 构建时复制到 `data/fonts/`，并在 `lib/main.dart` 的 `_loadWindowsFonts()` 中仅当 `Platform.isWindows` 时通过 `FontLoader` 动态加载（缺失时回退 `'Microsoft YaHei UI'`）；其他平台保持系统原生字体。
- Windows Gitee TLS 证书懒加载踩坑：Gitee 证书链依赖 `TrustAsia TLS RSA Root CA`（由 `Certum Trusted Network CA` 交叉签发）。Windows 采用根证书按需懒加载，而 Dart BoringSSL 仅读取本机已落盘的 Windows 证书存储区；若机器未通过原生应用（Edge/PowerShell）访问过相关站点，下载题库会报 `CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate`。排查指引已写入 `README.md` / `README_EN.md`。
- CI 静态分析空资源目录踩坑：`flutter analyze --no-fatal-infos` 只忽略 `info`、不忽略 `warning`。若 `pubspec.yaml` 声明的资产目录在 Git 中已无已跟踪文件（本地可能因 `.DS_Store` 残留而本地不报错），CI 检出后会因空目录不存在触发 `asset_directory_does_not_exist` warning 并导致构建失败。
- Android 官方永久 Release 签名契约：严禁在发布构建中硬编码回退 `signingConfigs.debug`。官方长期发布密钥库为 `yibubang-release.jks`（别名 `yibubang`，有效期 50 年至 2076 年，证书 SHA-256 为 `BF:97:10:BE:87:90:11:93:25:26:55:55:BB:4B:6C:12:28:27:70:00:35:37:7F:89:D8:5A:75:96:69:E8:36:58`）。CI/CD 通过 GitHub Secrets（`KEYSTORE_BASE64`、`KEYSTORE_PASSWORD`、`KEY_ALIAS`、`KEY_PASSWORD`）解码注入并临时传递环境变量，构建完成后立即安全删除临时密钥文件。本地开发若无密钥凭据，Gradle 自动平滑降级至 `debug` 签名以保证日常调测；严禁将任何 `*.jks`、`*.keystore` 或 `key.properties` 提交入仓库。自 v2.2.5 起全平台 APK 统一锁定该正式签名，未来版本必须保持严格一致以实现 Android 原生覆盖无缝升级。

版本、数量、部署与验证更新[开发状态](DEVELOPMENT_STATUS.md)；代理工作规则见[AGENT_RULES](AGENT_RULES.md)。
