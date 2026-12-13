---
title: 07 决策记录（ADR）索引
status: active
owner: 决策提出者（默认 Lead 归档）
last_reviewed: 2026-12-10
related:
  - ../README.md
  - ../10-maintenance.md
  - ../spec/00-PLAN.md
---

# 07 决策记录（ADR）

**ADR 是唯一的「为什么」档案**。`docs/spec/` 记录的是上游论证（快照），ADR 记录的是**我们后来做的、改变方向的决定**。

## 什么时候必须写 ADR

| 触发 | 例 |
|---|---|
| 不可逆或迁移成本高的选型 | GRDB vs SwiftData；SPM vs CocoaPods |
| 推翻 `docs/spec/` 的结论 | 不做扫码配对 / 砍掉某功能 |
| 影响排期 ≥1 周 | 引入 CallKit、服务端改 HLS |
| 架构规则变更 | 新增一层、允许 Feature 互引（应尽量避免） |
| 安全/合规决定 | ATS 放行范围、令牌存储方式 |

不需要 ADR 的：实现细节、局部重构、样式微调（走 `templates/design-change.md`）。

## 索引

| 编号 | 标题 | 状态 | 日期 | 摘要 |
|---|---|---|---|---|
| [ADR-0001](ADR-0001-record-architecture-decisions.md) | 采用 SwiftUI 原生而非 KMP 作为 iOS 实现路线 | accepted | 2026-12-07 | 协议最贵且最易错，独立 Swift Package + 原生 UI，避免 30–50pd 的 KMP 重构 |
| [ADR-0002](ADR-0002-grdb-over-swiftdata.md) | 本地持久层采用 GRDB.swift，否决 SwiftData/CoreData 与手写 JSON 文件库 | accepted | 2026-12-08 | Room v5 十表 1:1 映射；迁移含 GCJ02/BD09→WGS84 的 UPDATE 数据归一化，SwiftData `MigrationPlan` 表达不了；GRDB 已在 `01-architecture.md:57` 的 import 白名单 |
| [ADR-0003](ADR-0003-sqlite3-instead-of-grdb.md) | 本地持久层实现改用系统 SQLite3 模块（部分取代 ADR-0002 的 GRDB 实现选型） | accepted | 2026-12-10 | 用系统 SQLite3 替代 GRDB；SPM 经 git 协议取 GRDB 在本机不可行，SQLite3 是平台自带模块、零外部依赖零网络；ADR-0002 的其余结论（否决 SwiftData/CoreData 与 JSON 文件库、表结构、迁移版本、备份排除、P1–P4 顺序）仍有效 |
| [ADR-0004](ADR-0004-appstore-compliance-baseline.md) | 移植与实现一律遵循 App Store 审核规范（合规基线） | accepted | 2026-12-10 | 权限/后台模式/隐私清单/ATS/虚假状态文案的合规硬线 + 提交前 checklist |
| [ADR-0005](ADR-0005-ios-widget-widgetkit-app-group.md) | iOS 小组件采用系统 WidgetKit + App Group 只读快照 | accepted | 2026-12-10 | 系统 WidgetKit（零第三方 SDK）；`group.com.companion.space` 共享脱敏只读快照；扩展不发网络/不读 HealthKit/不做定位；免费账号无 App Group 时恒空态降级不伪造 |
| [ADR-0006](ADR-0006-game-diary-drafts-into-sqlite.md) | 游戏手记草稿迁入本机 SQLite `diary_entries`（对齐 Room v5 16 列） | accepted | 2026-12-10 | v4 建 16 列 + 两索引；`GameDiaryDraft` 映射 `title/content/时间`，`gameType`/`outcome`/草稿 id 复用 `tags_csv` 的 `game:`/`outcome:`/`draft:` 段（不加列）；可空列 NULL 而非 `''`/0 哨兵，`synced_at_ms=NULL` 不造假；旧 JSON 一次性导入并按 id 去重 + 改名 `.migrated.bak` |

> 新增 ADR 后必须来此表加行；**索引与目录条数不一致**是 `10-maintenance.md` §3 每月核对的检查项。

## 约定

| 项 | 规则 |
|---|---|
| 文件名 | `ADR-NNNN-kebab-title.md`，四位编号从 0001 起，不复用 |
| 状态 | `proposed` / `accepted` / `superseded` / `rejected` |
| 取代 | 新 ADR 头部写 `Supersedes: ADR-00XX`；旧 ADR 状态改 `superseded` 并在正文首行指向新号 |
| 不可改内容 | 已 accepted 的 ADR **只追加、不改写**（补「后续影响」节可以，改结论不行） |
| 模板 | [../templates/adr.md](../templates/adr.md) |
| 与 spec 的关系 | spec 是「当初查到的证据」，ADR 是「我们的选择」；两者冲突以 ADR 为准并说明理由 |