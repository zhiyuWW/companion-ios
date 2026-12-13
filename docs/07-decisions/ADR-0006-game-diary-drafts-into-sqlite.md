---
title: ADR-0006 游戏手记草稿迁入本机 SQLite `diary_entries`（对齐 Room v5 16 列）
status: accepted
owner: iOS 主程
last_reviewed: 2026-12-10
related:
  - README.md
  - ADR-0003-sqlite3-instead-of-grdb.md
  - ADR-0004-appstore-compliance-baseline.md
  - ../01-architecture.md
  - ../02-code-map.md
  - ../05-feature-matrix.md
---

# ADR-0006：游戏手记草稿迁入本机 SQLite `diary_entries`

## 1. 背景与口径

上游 Android Room v5 的 10 张表里有 `diary_entries`（16 列 + `created_at_ms`/`updated_at_ms` 两索引，见 `app/schemas/.../5.json` 的 `createSql`）。iOS 侧此前的「日记类」数据只有游戏结算的「存为手记草稿」：`CompanionKit/Sources/CompanionKit/Games/GameDiaryDraft.swift` 的 `GameDiaryDraftStore`（actor）把 `GameDiaryDraft` 追加进 `Application Support/GameDiary/game-diary-drafts.json`。

它是**全仓唯一有真实读写方的日记类数据**，但不在 Room 表里：JSON 文件没有版本与迁移、没有索引、时间只能存 ISO 字符串、也没有 `is_draft`/`synced_at_ms` 这类语义列。本轮把上游这张表按 16 列建起来（v4 迁移），并让游戏手记草稿成为它的第一个真实读写方；其余仍无读写方的 7 张表继续按「不建死表」不建（`docs/05-feature-matrix.md` 本地库行）。

## 2. 决策

| 项 | 决策 | 理由 |
|---|---|---|
| 存储 | App 主库 `companion.sqlite` 的 `diary_entries`（`StoreMigrator` v4），不另开 SQLite 文件 | 与 `saved_places`/`anniversaries` 共用同一迁移器、文件保护与备份策略；`AppDatabase` 打开即迁移 |
| DAO | 新增 `Store/Daos/DiaryEntryStore.swift`：`DiaryEntryRepository`（all/upsert/delete/count）+ `SQLiteDiaryEntryRepository` | 对齐 `AnniversaryStore.swift` 写法：async offload 到后台任务、`ON CONFLICT(id)` 真 upsert、`ORDER BY id ASC` |
| 模型 | `Store/Models/LocalModels.swift` 增 `DiaryEntry`（16 列，R6 显式 snake_case `CodingKeys`，可空列 nil ↔ NULL） | 一表一模型；与 `SavedPlace`/`Anniversary` 同文件 |
| 调用方 | `GameDiaryDraftStore`（actor）保持对外形状：`save`/`drafts`/`count` 与静态 `fileName` 不变，内部改走 DAO；`GameDiarySupport` 由 `RootModel.bootstrap` 注入主库 | App 调用点零改动（现有调用点本来就在 `await`，因此 `throws` → `async throws` 不破坏源码）；库打不开时回落到目录内自建库 |
| 旧数据 | 首次读写时若旧 JSON 存在：解析 → 按草稿 id 去重插入 → 原文件改名 `game-diary-drafts.json.migrated.bak` | 幂等、不删除用户数据；损坏 JSON 不猜、不改名、按空库处理 |

## 3. 16 列映射（Android / iOS 列 → 游戏草稿来源）

| # | 列（Android Room v5 = iOS） | iOS 类型 | 游戏草稿来源 | 说明 |
|---|---|---|---|---|
| 1 | `id` | INTEGER PK AUTOINCREMENT | 自增行号 | 不是草稿字符串 id（见 §4） |
| 2 | `title` | TEXT NOT NULL | `GameDiaryDraft.title` | |
| 3 | `content` | TEXT NOT NULL | `GameDiaryDraft.body` | |
| 4 | `mood_emoji` | TEXT NULL | NULL | 游戏草稿没有情绪 |
| 5 | `author_role` | TEXT NOT NULL | `"user"` | 本地人写，非伴侣 |
| 6 | `created_at_ms` | INTEGER NOT NULL | `draft.createdAt` 毫秒 | |
| 7 | `updated_at_ms` | INTEGER NOT NULL DEFAULT 0 | `draft.createdAt` 毫秒 | 草稿无独立编辑时间，与创建同值 |
| 8 | `tags_csv` | TEXT NOT NULL DEFAULT '' | `game:<gameType>,outcome:<win|loss|draw>,draft:<id>` | 见 §4 |
| 9 | `weather_label` | TEXT NULL | NULL | |
| 10 | `location_label` | TEXT NULL | NULL | |
| 11 | `image_uri` | TEXT NULL | NULL | |
| 12 | `audio_uri` | TEXT NULL | NULL | |
| 13 | `is_pinned` | INTEGER NOT NULL DEFAULT 0 | 0 | |
| 14 | `is_draft` | INTEGER NOT NULL DEFAULT 0 | 1 | 草稿态 |
| 15 | `synced_at_ms` | INTEGER NULL | NULL | 从未同步，不写 0/1970 |
| 16 | `sync_moment_id` | TEXT NULL | NULL | 没有 moment |

两索引与上游同名：`index_diary_entries_created_at_ms`、`index_diary_entries_updated_at_ms`。

**刻意的可空性偏差**：上游除 `id`/`title`/`content`/`mood_emoji`/`author_role`/`created_at_ms` 外一律 `NOT NULL` + 默认值（`''`/0）。iOS 把 `mood_emoji`/`weather_label`/`location_label`/`image_uri`/`audio_uri`/`synced_at_ms`/`sync_moment_id` 设为可空：本机草稿这些字段「就是没有」，写 `''`/0 会被读成「有值但为空」或「1970 已同步」，与 ADR-0004 §4 的「不得出现已同步类虚假状态」冲突。读写两侧按 nil ↔ NULL 处理；读侧兼容上游 `''`/0 哨兵行（空串/0 按 nil 读）。将来跨端导入时由映射层把 NULL 写回上游默认值。

## 4. `gameType` / `outcome` / 草稿 id 的归宿

`diary_entries` 没有 `game_type` 列，也不允许为此新增列（偏离 Android schema）。决策：**复用 `tags_csv`**（任务建议的 (a) 方案），理由：

1. `tags_csv` 是 16 列里唯一自由文本列、语义就是「标签」；把游戏类型/结果编码成带前缀的标签，不占用任何会被误读为同步状态的列（对比：塞进 `sync_moment_id` 会被当成已关联 moment，触发同一条合规硬线）。
2. `GameDiaryDraft` 的字符串 id（`diary-<uuid>`）也必须持久化才能保持「同 id 覆盖」语义（`id` 是 INTEGER 自增主键，存不了 UUID），因此 `tags_csv` 同时承载第三个段 `draft:<id>`。
3. 三个值都来自固定集合（棋种目录 id / `GameDiaryOutcome` 枚举 / 本机 UUID），**不含逗号**，逗号分隔编码可无损往返；解码只认已知前缀，未知段忽略。

编码：`game:gomoku,outcome:win,draft:diary-<uuid>`；`outcome` 为 nil 时省略 `outcome:` 段，解码回来仍是 nil。`GameDiaryDraftStore.drafts()` 只认同时带 `game:` 与 `draft:` 段的行，未来 V2 `/moment` 手记行不会混进游戏手记列表。

**已知债务**：`tags_csv` 不再是纯「用户自建标签」——未来用户标签需避开 `game:`/`outcome:`/`draft:` 前缀（或届时另定编码），登记在 `docs/05-feature-matrix.md` 本地库行与 §7。

## 5. 旧数据兼容

- 触发点：`GameDiaryDraftStore` 首次 `save`/`drafts`/`count` 打开库之后；旧文件 = `<directory>/game-diary-drafts.json`。
- 解析失败（损坏/空文件）：按空库处理，**不删除、不改名**（不猜数据），下次打开仍会尝试。
- 解析成功：按 `draft:` 段 id 去重插入（表为空时全量导入；表非空时只补缺失 id，重复执行不重复插入）；全部成功后把原文件 `moveItem` 到 `game-diary-drafts.json.migrated.bak`；重名时加 `.migrated-2.bak` 后缀。**不删除任何用户数据。**
- 局限：导入只发生在 `GameDiaryDraftStore` 路径；若真实用户库里旧 JSON 存在但从未打开过手记库，则不会导入（打开时导入）。

## 6. 未来 V2 `/moment` 手记如何复用

同一张表直接复用：`/moment` 编辑页写 `diary_entries` 时 `is_draft=0`、`author_role` 用真实作者、`tags_csv` 用其自己的标签（不带 `game:`/`draft:`），`synced_at_ms`/`sync_moment_id` 在服务端回执后写入、回执前保持 NULL。`GameDiaryDraftStore` 的查询按 tag 段过滤，因此两类手记互不混入；`SQLiteDiaryEntryRepository` 无需改动。

## 7. 后果与诚实缺口

- **未在真机 / 真实老库上验证 v4 迁移与旧 JSON 导入**：本仓无真机，验证只到 `./Scripts/swift-test.sh test`（1128 条 / 126 套件）与 `xcodebuild -destination 'generic/platform=iOS'` 编译（BUILD SUCCEEDED）。
- `updated_at_ms` 暂与 `created_at_ms` 同值（草稿无编辑时间）；若草稿改为可编辑，需要单独的更新时间来源。
- `tags_csv` 承载 gameType/outcome/草稿 id 是复用编码、不是上游语义；跨端同步/导入时需要映射层（§4）。
- 主库打开失败时 `GameDiaryDraftStore` 回落到 `GameDiary/game-diary.sqlite` 自建库（仅降级路径；正常路径仍是单一主库）。

## 8. 修订记录

| 日期 | 修订 | 理由 |
|---|---|---|
| 2026-12-10 | 首版 | 游戏手记草稿从 JSON 文件迁入 v4 `diary_entries`，对齐上游 Room v5 16 列 |
