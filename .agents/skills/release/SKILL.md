---
name: release
description: >-
  医不帮 (yibubang) 标准化版本发布流程。用于升级版本号、生成规范化的 GitHub Release Notes（含 What's Changed、
  Full Changelog、New Contributors 与 Contributors 列表）、更新分发清单与索引文档、执行静态分析与测试门禁，
  以及提交 Release commit、打附注 Tag 并推送触发 CI/CD 全平台构建发布。当用户要求「发布新版本」「发版」「打 tag」
  或「准备 release」时激活。
---

# 医不帮 (yibubang) 标准化版本发布指南

本 Skill 沉淀了医不帮发布新版本（如 `v2.2.6`）所需的**修改文件清单、规范化 Release Notes 模板、验证门禁与 Git 发布操作**。

---

## 1. 发布前信息采集

执行以下只读命令，确认上一个版本 Tag、期间全部提交、合并的 PR 与贡献者：

```bash
# 1. 检查工作区干净程度与当前分支
git status -s && git branch --show-current

# 2. 找到上一个发布 Tag（例如 v2.2.5）
PREV_TAG=$(git describe --tags --abbrev=0)
echo "Previous tag: $PREV_TAG"

# 3. 列出上一个 Tag 至今的所有提交与作者
git log "${PREV_TAG}..HEAD" --pretty=format:"%h | %an | %ae | %s"

# 4. 列出历史上（PREV_TAG 之前）已出现过的作者，用于精确识别 New Contributors
git log "${PREV_TAG}" --pretty=format:"%an <%ae>" | sort -u

# 5. 查询期间合并的 PR 及作者（用于标注 #PR 与 @github_login）
gh pr list --state merged --limit 30 --json number,title,author,mergedAt
```

**识别规则**：
- **New Contributors**：仅统计在 `PREV_TAG..HEAD` 中有提交/合并 PR，但在 `PREV_TAG` 之前从未出现在仓库提交历史中的外部贡献者（排除 `github-actions[bot]` 等机器人）。若本版本无首次贡献者，则省略 `New Contributors` 小节（避免空章节）。
- **Contributors**：列出本版本 `PREV_TAG..HEAD` 所有参与代码/PR 贡献的真人 GitHub 账号（如 `@nanguaguag`、`@JMK712`），可附简要贡献 PR/方向。

---

## 2. 需要修改的文件清单

每次发版（设目标版本为 `X.Y.Z`，build number 为上个版本 `+1`，Tag 为 `vX.Y.Z`）需更新以下文件：

1. **`pubspec.yaml`**
   - 更新 `version: X.Y.Z+BUILD`（如 `2.2.5+215` → `2.2.6+216`）。
2. **`docs/release-notes/vX.Y.Z.md`**（新建）
   - GitHub Actions `.github/workflows/release.yml` 会自动读取 `refs/tags/vX.Y.Z:docs/release-notes/vX.Y.Z.md` 作为 GitHub Release 正文与更新清单内容。
   - 必须严格遵循下方「第 3 节：规范化 Release Notes 模板」。
3. **`docs/release-notes/README.md`**
   - 在版本列表最顶部新增一行 `- [vX.Y.Z](vX.Y.Z.md)：<一句话亮点摘要>`。
4. **`yibubang_update.json`**
   - 更新 `latest_app` 为 `"X.Y.Z"`；
   - 更新 `latest_app_url` 为 `"https://github.com/nanguaguag/yibubang/releases/tag/vX.Y.Z"`；
   - 更新 `update_info`（以 `【医不帮 vX.Y.Z】：\n\n` 开头，后接 `docs/release-notes/vX.Y.Z.md` 的内容，或与 `scripts/update_manifest.py` 保持一致）；
   - 更新 `assets` 中全部 7 个平台产物下载链接中的版本号为 `vX.Y.Z`（`android`、`android_arm64`、`android_armv7`、`android_x86_64`、`windows`、`macos`、`linux`）；
   - **禁止改动** `question_banks` 题库清单与 `data_for_version` 历史字段（除非本次同时发布了新题库包）。
5. **知识库交接文档**
   - 更新 `docs/antigravity/DEVELOPMENT_STATUS.md`（新增版本发布条目）；
   - 更新 `docs/antigravity/SESSION_HANDOFF.md`（记录发布版本、Tag 与验证结果）。

---

## 3. 规范化 Release Notes 模板（`docs/release-notes/vX.Y.Z.md`）

按以下结构撰写，合并同类提交、突出用户可感知价值、关联 PR 与 Issue 编号：

```markdown
相比 v<PREV>，本版带来了 <一句话核心亮点概述>。

## What's Changed

### 🚀 新功能
- **<功能模块>**：<用户可感知的清晰描述>（by @<author> in #<pr> / #<issue>）
- ...

### 🐛 Bug 修复
- **<修复模块>**：<问题描述与修复效果>（Fixes #<issue> / by @<author> in #<pr>）
- ...

### ⚡ 性能优化
- **<优化模块>**：<优化内容与体验提升>（Refs #<discussion_or_issue>）
- ...

### 📝 文档与工程
- <CI/签名/文档等非业务改动，若无则省略本小节>

## 🎉 New Contributors
<!-- 仅在存在首次贡献者时保留本小节，否则整节省略 -->
- @<login> made their first contribution in #<pr>

## 👥 Contributors
感谢以下贡献者对本版本的付出：
- @nanguaguag
- @<other_contributor>

**Full Changelog**: https://github.com/nanguaguag/yibubang/compare/v<PREV>...v<X.Y.Z>
```

---

## 4. 发布前质量门禁（强制执行）

在创建 Release commit 和 Tag 之前，必须全部通过：

```bash
# 1. Dart 静态分析（与 CI 一致）
flutter analyze --no-fatal-infos

# 2. 全量 Flutter 单元与组件测试
flutter test --no-pub

# 3. 若本次改动涉及 backend/，同步验证后端
cd backend && npm run typecheck && npm test
```

> 若有任一静态分析错误或测试失败，**必须先修复再发版**，禁止带红打 Tag。

---

## 5. Git 提交、打附注 Tag 与推送触发 CI/CD

> 注意：执行 `git commit` 与 `git push` 必须获得用户明确授权。

```bash
# 1. 核对所有待提交文件
git status -s

# 2. 提交发布 commit
git add pubspec.yaml yibubang_update.json docs/release-notes/vX.Y.Z.md docs/release-notes/README.md docs/antigravity/DEVELOPMENT_STATUS.md docs/antigravity/SESSION_HANDOFF.md
git commit -m "chore(release): 发布 vX.Y.Z"

# 3. 创建附注 Tag（与 .github/workflows/release.yml 触发条件 v* 匹配）
git tag -a "vX.Y.Z" -m "Release vX.Y.Z"

# 4. 推送 main 分支与新 Tag（触发四平台构建与 GitHub Release 自动发布）
git push origin main --follow-tags
```

---

## 6. 发布后确认

推送后可通过以下命令确认 GitHub Actions 发布流水线已正常拉起：

```bash
gh run list --workflow=release.yml --limit 3
```

CI 流水线 `.github/workflows/release.yml` 会自动完成：
1. `verify`（静态分析 + 全量测试）
2. `build-android`（官方正式 Release 签名 Universal + 分 ABI APK）、`build-windows`、`build-macos`、`build-linux`
3. `publish-release`（自动读取 `docs/release-notes/vX.Y.Z.md` 发布 GitHub Release、上传全部产物并回写 `yibubang_update.json`）
