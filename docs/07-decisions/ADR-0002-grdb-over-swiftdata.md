---
title: ADR-0002 本地持久层采用 GRDB.swift（否决 SwiftData/CoreData 与手写 JSON 文件库）
status: accepted
owner: Lead
last_reviewed: 2026-12-10
related:
  - README.md
  - ../01-architecture.md
  - ../02-code-map.md
---

# ADR-0002：iOS 本地持久层选型（草案）

> 注：该决策的「用 GRDB 作为实现」部分已被 ADR-0003 部分取代（Supersedes partially），其余结论仍然有效。

- 状态：accepted（2026-12-08 Lead 采纳；已归档到 `docs/07-decisions/ADR-0002-grdb-over-swiftdata.md`，README 索引已登记）。**实施门禁**：首批 P1 落地前必须先验证 SPM 能解析到 GRDB.swift（本会话离线，未验证）；取包失败时的退路见 §5。
- 日期：2026-12-08｜决策者：Lead｜Supersedes：无
- 待清理冲突：`CompanionApp/Map/SavedPlacesPanelView.swift:4-5` 注释称「ADR：不引入 GRDB 本地持久层」，但 `docs/07-decisions/` 只有 ADR-0001，无该 ADR 实体 → 该注释须随本 ADR 一并修正。

## 1. 结论

**推荐：在 `CompanionKit` 内新增 `Store/`（GRDB.swift + 系统 libsqlite3），十表一表一 Record + `DatabaseMigrator` 1:1 对齐 Room v5；已有 4 处 JSON 文件存储保持不动。**
**最关键否决理由（对手为 SwiftData/CoreData）：** Room v5 的四段迁移含 `ALTER TABLE ... DEFAULT`、唯一索引与 **UPDATE 数据归一化循环**（`CompanionDatabase.kt:88-150`，GCJ02/BD09→WGS84），SwiftData `MigrationPlan` 只能表达结构变更、表达不了数据重写，映射成本最高；且二者不在 `docs/01` 的 import 白名单内（`01-architecture.md:57`）。

### 1.1 事实底稿（全部为本次实测，禁联网，未查证项标「无证据」）

- `CompanionKit/Package.swift:7-18` **无 `dependencies:` 段**（零外部依赖）；平台 `.iOS(.v27), .macOS(.v14)`（:9）。
- `vendor/` 是**上游 Python 服务端源码**（`vendor/README.md:1-21`，AGPL，`.gitignore:31` 已挡），**不含 GRDB/SQLite Swift 源码**（`grep -rln GRDB vendor` 0 命中）。
- App 工程**无 CoreData/SwiftData 模型**：`find . -name '*.xcdatamodeld'` 0 命中；`grep -rn 'import CoreData|import SwiftData|@Model' --include=*.swift` 0 命中。
- 已有 FileManager 持久化 **5 处**（不是「几乎全无」）：`OutboxFileStore.swift:28-197`（Kit，actor，versioned JSON v1 + 原子写 + `.corrupt` 兜底）、`GameDiaryDraft.swift:46-74`（Kit，草稿 actor）、`HealthSnapshotFileStore.swift:4-102`（App）、`SettingsModel.swift:156-158`（custom_media）、`CompanionApp.swift:28-39`（Outbox 目录装配）。
- 已有 UserDefaults 持久化：`GameRoomMemoryStore`（`GameLobbyModel.swift:577-595`，**room_id 已持久化**，键 `companion.game.lastRoomMemory.v1`）、`SettingsModels.swift:78-84`、`GatewayConfig.swift:28-59`。
- 架构文档已预先选型：`01-architecture.md:36`（Store/ GRDB 10 表+迁移）、`:57`（D4 允许 import Foundation/Compression/**GRDB**/CryptoKit）、`:72/:119/:142/:173`（GRDB DatabaseQueue、单写+并发读、选型表写「见 ADR 待定」）；`02-code-map.md:59-71` 已规定 `Store/Models|Database.swift|Records/*.swift|Daos/*.swift`，`:80` 规定 `Diagnostics/CrashStore.swift`（环形缓冲）——**CrashStore 目前不存在**（grep 0 命中）。

### 1.2 上游 Room 十表（`Entities.kt:17-400`，版本 5，4 段迁移）与 iOS 现状

| 表 | 主键 | 用途 | 迁移（1→5） | iOS 侧现状（证据） |
|---|---|---|---|---|
| saved_places | id auto | 常用地点（半径 150m / 别名≤8 / 父地点 / coord_system） | 1→2 加 parent_name；4→5 加 coord_system | 有 UI 无库：模型 `SavedPlacesPanel.swift:52`；`SavedPlacesPanelView.swift:9-12` 恒 `dataSourceAvailable=false` |
| location_trail | id | 轨迹点（provider/accuracy/motion_state） | 4→5 加 first_recorded_at_ms + 归一化循环 | 无：`MapPanelSources.swift:128`「iOS 也没有本地轨迹库」；`MapPanelLiveData.swift:469` |
| diary_entries | id | 手记 15 列（isDraft/synced_at/sync_moment_id） | 2→3 加 10 列 | 无（`GameDiaryDraft` 是游戏草稿，非此表） |
| anniversaries | id | 纪念日 | 无 | 有模型无库：`PresencePulse.swift:12`「iOS 暂无本地存储」 |
| game_stats | game_type | 胜/负/和 + last_played | 无 | 无 |
| watch_resume | media_url | 续播进度 | 无 | 无（只有服务端帧 `resumeTimeSeconds`：`TogetherModels.swift:133`） |
| local_books | id | 本地书 + 阅读进度 | 4→5 索引 | 无（EPUB 仅解析：`EPUB/EPUBBook.swift`） |
| moment_history | id | 已发时光历史 | 无 | 无 |
| geofence_events | id | 围栏进出事件 | 1→2 建表+索引 | 无 |
| pending_travel_events | id（unique event_id） | 离线上行（retry_count/last_attempt） | 3→4 建表+唯一索引 | 有通用文件队列 `OutboxFileStore`，但无 travel 生产者（`02-code-map.md:36`） |

**需要持久化但仍缺的清单（逐项证据）**：① SavedPlaces（`SavedPlacesPanelView.swift:12` + `HomeView.swift:316-317`「本机无 saved_places 数据源」）；② 轨迹点（`MapPanelSources.swift:128`）；③ 日记/纪念日/游戏战绩/续播/本地书/时光历史/围栏（1.2 表）；④ 诊断/崩溃（`02-code-map.md:80` 规划、文件不存在；`01-architecture.md:162` 只要求「环形缓冲」，未规定落盘）；⑤ 头像磁盘缓存（`AuthedImageLoader.swift:23,47,53-54` 只有进程内 `NSCache` 64 张/32MB，冷启动全丢）。
**已解决、不必再做的**：Outbox 离线上行（`CompanionApp.swift:28-39` + `HomeModel.swift:72` 已接通）、健康上报队列（`HealthSnapshotFileStore.swift:4-11`）、游戏 room_id（`GameLobbyModel.swift:577-595`）、手记草稿（`NativeGameBoardView.swift:685-697`）、壁纸/头像文件（`SettingsModel.swift:156-158`）。

## 2. 三候选对比

| 维度 | A 原始 JSON + FileManager | B CoreData / SwiftData | C GRDB.swift via SPM |
|---|---|---|---|
| Kit 层可用性 | ✅ 纯 Foundation，已被 `OutboxFileStore` 证明；R4/D4 零冲突 | ⚠️ 编进 App 后 Apple 平台可用，但**不在 D4 白名单**（`01:57`）；CoreData 还需 `.xcdatamodeld` 资源（`Package.swift:13-17` 无 resources 声明） | ✅ 纯 Swift + 系统 libsqlite3，不碰 UI 框架；D4 已白名单，`02:66` 已规划落点；Linux 兼容性**无证据**（禁联网） |
| 迁移演进 | ❌ 手写 version 信封+整表重写（现有做法 `OutboxFileStore.swift:9-11`）；ALTER/UPDATE/索引无法表达 | ⚠️ mapping model / VersionedSchema 能加列，4→5 的 UPDATE 归一化要写 custom stage | ✅ `DatabaseMigrator` 可写 raw SQL，1:1 照抄 4 段迁移（`CompanionDatabase.kt:45-150`） |
| 并发安全 | ⚠️ actor 串行 + 原子写；无事务、无 WAL，跨表原子性不可得 | ✅ 成熟（background context），但 Swift 6 严格并发下 NSManagedObject 跨 actor 要重设计 | ✅ `DatabaseQueue` 单写 + WAL 读并发，与 `01:142` 口径一致 |
| 测试性 | ✅ 临时目录即可，最快 | ⚠️ in-memory store 可测，但形态偏 Xcode 单测 | ✅ `DatabaseQueue()` 内存库，`swift test` 无模拟器可跑（R4 初衷） |
| 二进制体积 | ✅ 0 | ✅ 系统框架 0 | ⚠️ 未实测；不内嵌 SQLite 本体（链接系统 libsqlite3），量级应远小于 1MB |
| 外部依赖风险 | ✅ 0（无 SPM 解析、无网络） | ✅ 0 | ⚠️ **最大风险**：首次 `swift build` 需联网解析 GRDB（本机禁联网），须先证实可解析并提交 `Package.resolved`，或 vendored 源码（GRDB MIT，可 vendor） |
| 十表映射成本 | ⚠️ 中高：10 文件易写，但 ORDER BY/唯一索引/FTS/事务全靠内存模拟，随数据量线性劣化 | ❌ 最高：无 ORDER BY/索引/FTS 的 1:1 对应，查询需重新建模 | ✅ 低：`Entities.kt` 逐字段照抄，Dao 查询直译 |

## 3. 推荐方案的分层与注入点

- **Kit 纯层（无 GRDB 类型外泄）**：`Store/Models/LocalModels.swift` 十个 `Codable, Sendable` 结构体（字段照 `Entities.kt:17-400`；上游 ms → `Date(timeIntervalSince1970: ms/1000)`）；仓储协议 `SavedPlaceRepository` / `DiaryRepository` / `TrailRepository` / `GameStatsRepository` …，方法全 `async throws`，**不暴露 `DatabaseQueue`/`Row`**；现有纯逻辑（`SavedPlacesPanel` 排序与距离 `SavedPlacesPanel.swift:110-192`、`GameRematchPolicy`）保持原状、不读库。
- **Kit 实现层（`Sources/CompanionKit/Store/`）**：`Database.swift`（`DatabaseQueue` 包装 + 打开失败降级）、`Migrations.swift`（`DatabaseMigrator`，版本号与 Room 对齐 1..5）、`Records/*.swift`（10 个 GRDB Record）、`Daos/*.swift`（查询集中，`02-code-map.md:68`）。放 Kit 的理由：`swift test` 必须能跑迁移与 DAO（R4 的全部意义），且 `01:36`/`02:66` 已经这么写。
- **App 层只做装配与平台策略**：目录 `Application Support/Companion/companion.sqlite`、`isExcludedFromBackup`、Data Protection 等级、在 `RootView.swift:139/:203` 既有的「后台引导」通道里打开库（`init` 不做 IO 是 M14c 硬约束）。
- **注入点（沿用已验证模式）**：照 `OutboxStorage`（`OutboxFileStore.swift:35-65`）与 `HealthSnapshotStoring`（`HealthSnapshotFileStore.swift:18-37`）：协议在 Kit、目录由 App `init(directoryURL:)` 注入、Kit 提供 `InMemorySavedPlaceRepository` 供测试。`AppContainer` 增 `let savedPlaces: any SavedPlaceRepository`；`swift test` 中 `AppDatabase(path: nil)` 走内存库，同一批契约测试对「内存 fake + 真 SQLite」各跑一遍。
- **明确不迁**：`OutboxFileStore`、`HealthSnapshotFileStore`、`GameDiaryDraftStore`、`custom_media`、`GameRoomMemory`（UserDefaults，非敏感、已在跑）——单实现纪律（`01-architecture.md:195`）指「同一能力一套」，不是「一个 App 只能一种存储」。

## 4. 分阶段落地（先 saved_places，退出标准可验收）

- **P0 骨架（0.5–1 pd）**：`Package.swift` 加 GRDB 依赖并提交 `Package.resolved`；`Store/Database.swift` + `Migrations.swift`（v1 仅 saved_places）+ 协议 + 内存实现。退出：`./Scripts/swift-test.sh` 全绿；迁移 0→1 有测试（空库建表、重复迁移幂等、坏库文件降级不崩）；`Scripts` 的 R4 grep 仍为 0。
- **P1 saved_places 端到端（1–2 pd）**：App 装配真实库（备份排除 + 文件保护）；`SavedPlacesPanelView` 接 `items` 并把 `dataSourceAvailable` 置真（`SavedPlacesPanelView.swift:9-12`）；清掉 `HomeView.swift:316-317`、`MapPanels.swift:190-196` 两处「本机无数据源」文案。退出：杀进程重启后条目仍在；三态（空/有数据/库打不开降级中文说明）各一条手动用例；`docs/05-feature-matrix.md` T-A10 行更新。
- **P2 写作域（2–3 pd）**：diary_entries + game_stats；草稿仍留文件（不联网语义见 `GameDiaryDraft.swift:24-25`），「一键存手记」写一行 isDraft=1。退出：草稿→条目、重复 request_id 幂等、排序按 updated_at 均有测试。
- **P3 位置域（3–5 pd，须与定位权限/隐私评审同批）**：location_trail + geofence_events + pending_travel_events；改掉 `MapPanelSources.swift:128`/`MapPanelLiveData.swift:469` 的「无本地轨迹库」文案。退出：≤120 点环形裁剪、GCJ02/BD09→WGS84 归一化（对齐 4→5）、上行失败重放各一条测试。
- **P4 剩余四表**：watch_resume / local_books / moment_history / anniversaries。退出：每表一条 repository 契约测试 + 一条重启恢复用例。
- 每阶段收尾同步：`docs/01-architecture.md:36/142/173`（去掉「ADR 待定」）、`docs/02-code-map.md` 对应行、`docs/10-maintenance.md` 变更矩阵（新增表/迁移一类）。

## 5. 风险与不可逆点；选 GRDB 的改动面

1. **不可逆**：库一落盘就是用户数据。v1 之后每次字段变更都要迁移；选型推翻 = 十表 repository 重写 + 用户数据导出/迁移，比现在多花数周。
2. **依赖与离线**：SPM 首次解析需网络（本会话禁联网，未验证本机是否已有 GRDB 缓存）。缓解顺序：先验证可解析并提交 `Package.resolved` → 不行则 vendored GRDB 源码 → 退路「拆 `CompanionKitStore` 独立 target」或「P1 只落 saved_places 时用现有 JSON 模式」（此时仅 1 个文件 + 1 个 actor，成本最低）。
3. **合规缺口（必须与 P1 同批做）**：Android 把库排除云备份/D2D（`CompanionDatabase.kt:10-12`）；iOS 对应要 `isExcludedFromBackup` + 文件保护等级。R7 只覆盖令牌，`location_trail`/`diary_entries` 是敏感数据，需新增一条规则（建议 R9：本地库不入 iCloud 备份、不进日志）。
4. **主线程与冷启动**：`01-architecture.md:142` 禁止主线程同步 DB 读；库打开必须走 `RootView.swift:139/:203` 的后台引导，否则冷启动退化。
5. **并发**：先用单 `DatabaseQueue`（写）+ 需要时再上 `DatabasePool`（读），不要一开始就 Pool。
6. **若选 GRDB，需改动的文件**：`CompanionKit/Package.swift`、新增 `CompanionKit/Sources/CompanionKit/Store/{Database.swift,Migrations.swift,Records/×10,Daos/*,Models/LocalModels.swift}`、`CompanionKit/Sources/CompanionKit/Diagnostics/CrashStore.swift`（补 `02:80` 的缺口，可复用同一库）、`Package.resolved`（新文件）、App 装配（`CompanionApp/RootView.swift` 容器 + 新 `AppContainer`）、`CompanionApp/Map/SavedPlacesPanelView.swift`、`CompanionApp/Home/HomeView.swift:316`、`CompanionApp/Map/MapPanels.swift:190`、`docs/01-architecture.md`、`docs/02-code-map.md`、`docs/07-decisions/README.md` + 本 ADR、`docs/10-maintenance.md`。测试面：`CompanionKit/Tests/CompanionKitTests/Store.Tests.swift`（迁移/DAO/降级）与 `Scripts/.verify-*.sh` 里加 R4 与 DB 文件不进仓库的检查。
