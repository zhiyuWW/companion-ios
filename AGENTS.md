---
title: AGENTS — 本仓库的硬规则（AI 协作者 / 新人入口）
status: active
owner: iOS 主程（待指定）
last_reviewed: 2026-12-10
related:
  - README.md
  - docs/README.md
  - docs/10-maintenance.md
  - docs/02-code-map.md
---

# AGENTS — companion-ios 的唯一入口

先读本文件，再按顺序读文档。本文件是**规则**，不是知识；知识在 `docs/`。

## 开工必读（按顺序，别跳）

1. [docs/01-architecture.md](docs/01-architecture.md) —— 分层表、依赖方向、错误分层。
2. [docs/02-code-map.md](docs/02-code-map.md) —— 先在地图上定位到文件，再读那份文件的片段。**不要整仓通读。**
3. [docs/10-maintenance.md](docs/10-maintenance.md) —— 你的改动属于哪一类，必须同步哪份文档。
4. 只碰 V2-only 端点/能力位/降级：加读 [docs/15-v2-capability-gating.md](docs/15-v2-capability-gating.md)。
5. 只碰协议：加读 [docs/04-protocol.md](docs/04-protocol.md) + [docs/spec/01-protocol-and-data.md](docs/spec/01-protocol-and-data.md)。
   只碰界面：加读 [docs/03-design-system.md](docs/03-design-system.md) + 对应 `docs/templates/feature-spec.md`。
6. 涉及权限、后台模式、上架、付费：加读 [docs/07-decisions/ADR-0004-appstore-compliance-baseline.md](docs/07-decisions/ADR-0004-appstore-compliance-baseline.md)。

> 派工给子智能体时，prompt **第一段固定**写上面 4 条（见文末「派工约定」）。规范只有进派工模板才会被遵守。

## 硬规则（违反即打回，不由作者自判）

| # | 规则 | 判据 |
|---|---|---|
| R1 | **先文档后代码** | 新增页面/端点/表，先在 `02-code-map.md` 或 `05-feature-matrix.md` 落一行，再写实现 |
| R2 | **文档与代码同 PR** | `docs/10-maintenance.md` 的「变更类型 → 必更文档」矩阵是 PR 检查项；缺一即未完成 |
| R3 | **`docs/spec/` 只读** | 四份快照禁止编辑；结论变化写 ADR 并在 `07-decisions/README.md` 登记索引 |
| R4 | **CompanionKit 纯净** | `Sources/CompanionKit/` 内禁止 `import SwiftUI` / `import UIKit` / `import AppKit`；CI 检查 |
| R5 | **依赖方向单向** | `Features` 不得互相 import；`CompanionKit` 不得 import 上层。见 `01-architecture.md` §2 |
| R6 | **协议字段逐字 snake_case** | DTO 显式写 `CodingKeys`，不依赖 `.convertFromSnakeCase`；未知字段忽略、缺失字段 `decodeIfPresent` |
| R7 | **令牌只进 Keychain** | `AfterFirstUnlockThisDeviceOnly`；禁止 UserDefaults / 日志 / iCloud 备份 |
| R8 | **不改 `/tmp/companion_android`** | 上游参考仓库只读；需要证据就 `grep` + 行号引用，不写入 |
| R9 | **App Store 合规先行** | 新功能合入前先过 `docs/07-decisions/ADR-0004-appstore-compliance-baseline.md` 的 10 条硬线；新增权限 / 后台模式 / IAP / 第三方 SDK 必须先改 ADR-0004 再用；做不到就如实登记「未满足」，不得用文案占位 |

## 命名与目录约定

| 对象 | 约定 | 例 |
|---|---|---|
| 目录 | `Features/<模块>/` 每个二级页面一个子目录 | `Features/Together/Call/` |
| 类型文件 | 一文件一主类型，文件名 = 类型名 | `CallAudioEngine.swift` |
| View 模型 | `<页面>Model.swift`（`@Observable`） | `HomeModel.swift` |
| 协议 DTO | `<域>Models.swift`，按域分文件，不学 Android 的 1656 行单文件 | `StatusModels.swift` |
| 协议端点 | 一个端点是 `GatewayClient` 的一个方法，路径常量集中在 `Protocol/Endpoints.swift` | `GatewayClient.fetchStatus()` |
| 测试 | `Tests/CompanionKitTests/<被测绘>.Tests.swift` | `EnvelopeDecodingTests.swift` |
| 文档 | `docs/NN-kebab-name.md`；ADR：`docs/07-decisions/ADR-NNNN-kebab-title.md` | `ADR-0002-grdb-over-swiftdata.md` |
| 分支 | `feat/<阶段>-<短语>`、`fix/...`、`docs/...` | `feat/p1-pairing` |
| 提交 | Conventional Commits；正文写「影响文档：<路径>」 | `feat(pairing): 扫码配对` |

## 提交前检查清单（逐条打勾，缺一不可）

- [ ] `./Scripts/swift-test.sh` 通过（当前 **1129 条测试 / 126 套件（2026-12-10 鉴权过期终态 App 层接线 +1 条 / 0 新套件；2026-12-10 游戏手记草稿迁入本机 SQLite `diary_entries`（v4）追加 `Store.Tests.swift` 7 条 / 0 新套件：`diary_entries` 16 列列序/类型/可空性 + created_at_ms/updated_at_ms 两索引、v3→v4 升级保留旧数据且幂等、16 列往返（含 NULL 列与 R6 snake_case 键）、`tags_csv` 的 gameType/outcome/草稿 id 往返不丢、`is_draft=1`/`synced_at_ms=NULL` 不造假、旧 JSON 一次性导入按 id 去重 + 改名 `.migrated.bak`、损坏 JSON 不删不改按空库；2026-12-10 本机库对齐盘点 +6 条 / 0 新套件：Room v5 10 表逐表核对（实测 2/10 已建、其余 8 张无本机读写方故不建）、迁移版本 1→4 连续无空档、两表列/默认值/`PRAGMA index_list` 索引对齐断言；M46 设置内搜索条目级跳转 +2 条 / 0 新套件：47 条映射清单 15 接真实目标（6 首页功能页 + 设置内健康数据子页 + 首页纪念日/常用地点面板 + 本机可玩 6 棋种→游戏大厅）/ 32 条仍 `.notLinked` 带中文原因、`targetIdentifier` 稳定标识逐条锚定、未移植棋种/置灰象棋仍禁用；2026-12-10 首页氛围条接本机纪念日 + 游戏徽章字形接 `GameEmblemGlyphCatalog` 两个 App 层切片无新增测试、计数不变；P1 两个可见缺口 2026-12-10 追加 `Anniversary.Tests.swift` 14 条 / 2 套件：v3 anniversaries 迁移幂等/旧库升级/DAO+内存实现对等/snake_case 编码/每年同月日倒数（2/29 回落）/最近一条/小组件选取只含标题+日期/老快照缺键向后兼容；M13-③ 前台 `willPresent` 补 banner/list/sound（0 新测试）；（M9d 小组件多尺寸 + 点按回首页追加 Widget.Tests.swift 2 条与 M43DeepLinkRouting.Tests.swift 2 条 / 0 新套件：companion://home 解析（大小写/尾斜杠/URL 入口）、未知目标降级逐字不变、小组件 URL 与通知目标同一 home 字面量、纪念日「尚未接入」中性文案；批次③ P1 缺口收尾追加 `MapPlaces.Tests.swift` 6 条 / 1 套件：常用地点表单校验（空/空白名、越界纬度/经度、±90/±180 边界）与条目↔库模型转换 upsert 无重复行；批次③ P1 本地持久层追加 `Store.Tests.swift` 14 条 / 1 套件：SQLite 封装/迁移幂等/事务回滚/DAO upsert/内存库降级）（M45 追加 `M45LocationFilter.Tests.swift` 21 条 / 2 套件：Kalman 滤波 11 条（静止收敛/匀速不过冲/跳点抑制/重锚/120s 重置/精度夹取）+ 轨迹去重 10 条（30m/10min 窗、标签归一、同自然日、120 点上限裁剪）；`M45Diagnostics.Tests.swift` 12 条 / 2 套件：诊断快照脱敏与导出、崩溃环形缓冲与 6000 字截断；`M45EmblemGlyph.Tests.swift` 10 条 / 1 套件：19 棋种固定字形与中英文/空/emoji 兜底（M44 追加 `M44AppVisibleWiring.Tests.swift` 11 条 / 3 套件：房间地址可载入与同源判定、渲染进程退出退避、头像地址解析与 404 负缓存、壁纸取名与路径校验）（M43 追加 `M43DeepLinkRouting.Tests.swift` 20 条 / 2 套件：companion:// 深链三路由解析、通知点击五目标读回、未知目标给中文原因不崩溃）**（M42 追加 `M42LeftoverWiring.Tests.swift` 13 条 / 2 套件：首页氛围条 60s 轮询启停与失败保留旧值、间隔退让封顶；深链棋盘按持久化 room_id 恢复 rematch、无 room_id 如实禁用、404/405 回落仍生效；M18 三块只读面板接真实数据源追加 `M18PanelDataSource.Tests.swift` 26 条 / 1 套件：`sync_fields.nodes` + presence 雷达自绘、`user_live_context.user_trail` ≤120 点保留最近抽样、隐私只读无保存、DTO 容错与中文空态；M12c 真实室内数据源追加 `M12cIndoorDataSource.Tests.swift` 26 条 / 4 套件：viewbox 四数/两数/异常解析、非 640×440 世界按 x/y/w/h ÷ viewbox 归一化（禁止直接用 anchor）、640×440 与 1280×880 的 anchor 口径差异、缺字段/类型不符容错、空空间不伪造房间；M41 追加 `M41AppWiring.Tests.swift` 23 条 / 5 套件：房间记忆持久化与三处写入、rematch 404/405 回落建房与中文文案、大厅拼音搜索（中文/全拼/首字母）与空态、手记草稿文案逐字（仅本机不宣称已同步）、WMO 码优先的氛围主题与缺失回落；M40 追加 `M40VisibleIncrement.Tests.swift` 43 条 / 8 套件：游戏入口三态、动态目录 19 条兜底与秒搜、rematch 404/405 回落、一键手记草稿 0 网络、能力雷达 6 项、WMO weather_code 优先、error_code 优先、圆角 8/12/16/20/24；M39 追加 `M39NetworkSelfHealing.Tests.swift` 26 条 / 3 套件：mobile-bundle 聚合与 304 零解析、150ms LAN 优先竞速与并发合并、refresh 四码终态与 401 熔断窗口；M38 追加 `M38ProtocolAlignment.Tests.swift` 12 条 / 1 套件：/status features 11 键、GameDescriptor 17 键元数据、RoomCreate 7 字段、moment `pinned`/`pin_id` 别名、v1-pure blanket 删除后的行为反转；M36 追加 `M36StatusCapabilityWiring.Tests.swift` 9 条 / 1 套件：/status 五键解析与缺键不覆盖、`isV2` 三判据、serverURL 隔离、共享 cache 注入、降级文案逐字；M35 追加 `V2CapabilityGating.Tests.swift` 8 条 / 1 套件：能力位门控/404 去重/按服务器隔离/降级语义；（M34 两条 App 层接线〔图片鉴权加载器、健康上报前台入口〕追加 `AppWiringM34.Tests.swift` 5 条 / 1 套件：图片失败四类中文降级文案、相对资源缓存键=绝对 URL、待发快照端点缺失保留/可用重放、同 request_id 去重；M32 两处遗留接线追加 5 条测试 / 1 套件：`HomeQuickSignals.Tests.swift` 常用地点信号接线与降级归属 +2、`WatchTogetherEnhance.Tests.swift`「一起看全屏（M32 补 M25 遗留）」3 条 / 1 套件；M31 局域网 mDNS 自动发现追加 `LanDiscovery.Tests.swift` 26 条 / 1 套件：服务类型与 `_http` 名称过滤、私网主机过滤、host:port 去重与丢失、companion/astrbot/6322 排序、两布尔状态机与 6s 窗口、上游文案；M30 一起工作 Web 视觉增强追加 `WorkRoomEnhancer.Tests.swift` 20 条 / 2 套件：脚本/配色逐字对齐上游、4 个名字元素、slug 判定与 JS 转义、同源注入闸门；M26 游戏大厅追加 `GameLobby.Tests.swift` + `HapticEmotion.Tests.swift` 17 条 / 3 套件：GameCategory 五值标签、19 条内置目录与分类分布、4 档过滤保序、未知棋种回落 PARTY、19 棋种徽章三元色/明暗差异/兜底、7 情绪原语+波形+档位倍率+强度夹取；M25 一起看增强追加 WatchTogetherEnhance.Tests.swift 26 条 / 4 套件：watch 通知映射 7 / 清晰度标签合并 5 / 画中画资格与状态机 9 / media_ready 解码 5；M24 tint 统一追加 `ThemeTintUnification.Tests.swift` 7 条 / 1 套件：7 套静态 8 槽逐字对齐上游硬编码、jade onPrimary/border 字面量、单一决策点 `resolve(preference:isDark:)`、无 seed 三层回落；M22 设置内搜索三区段追加 `SettingsSearchBuckets.Tests.swift` 26 条 / 1 套件：bucket 标签逐字对齐上游四值、14/14/19 归属、groupOrderMap 4/5/6/7/8、47 条全 `.notLinked`、跨 bucket 同分与阈值不变；M21 设计 token 追加 `DesignTokens.Tests.swift` 24 条 / 4 套件）（M20 设置搜索拼音层 / 大白话同义簇 / M19 子页索引追加 13 条 / 3 套件；此前 433/36（M18 地图子面板数据源追加 `MapPanels.Tests.swift` 15 条 / 1 套件；M17 位置共享追加 `LocationShare.Tests.swift` 22 条 / 1 套件）（M16b Outbox 消费端追加 3 条：入队前失败分类、永久失败不入队、瞬时失败入队；M16a 通知业务联动追加 8 条：事件映射/深链 target/撤销 key/节流去重/窗口兜底；M15a 追加 CallMediaPolicy 14 条 + 复审修复 2 条：帧尺寸/编码参数、5s/2s 节流、相机开关状态机、TTS 触发去重；语言解码与 `audio_utterance.frame` 编码已单测；M14c 追加 `PerformanceTrace.Tests.swift` 10 条；M14b 追加 `UserFacingError.Tests.swift` 15 条；M14a 追加 `OutboxPersistence.Tests.swift` 14 条）全绿：`ContractTests` 23（含 `realGatewayFixturesDecode` 5 条真实抓包）+ P1 网络层 32（GatewayClient 14 + Outbox 8 + AuthCoordinator 6 + HTTPTransport 1 + WritePath 3）+ M3 `GameRoomLink` 7 + M4/M5 `NativeGame` 9 + M5 长请求/重试 6 + M7 `NativeGameVariants` 19 + M9 `Settings` 16 + M10/M15a `Call` 33 + M11 `Together` 28 + M11c/M11d `EPUB` 25（M11d 接入一起读追加 4 条）；M12a Map 20 条（地图 URL/13 桥解析/cookie/JS 脚本）+ M12b Map 原生子面板/明信片/快捷聊天 15 条（`MapNativePanels.swift`：子视图 target 白名单、视图名归一、明信片 data URL 解码与文件名清洗、快捷聊天参数解析）；M12c 室内平面图几何 11 条（Map/IndoorFloorplan.swift：脱敏 fixture 布局、effectiveFloors/renderMode 默认、空间/楼层/房间解析优先级、命中测试边界、像素变换/头像锚点/门洞半径、地板色板）；M13a 系统集成第一批 31 条（`System.Tests.swift`：本地通知策略/队列 12、GitHub Releases 更新检查 9、本地搜索索引 10）；M11b/M12b App 层（Together 三模式页面、地图子面板与系统分享）不改包内测试，验证走模拟器 `xcodebuild`；M23a 健康只读（HealthKit）追加 `Health.Tests.swift` 20 条 / 1 套件（五态可用性中文文案、跨夜睡眠聚合、缺失字段容忍、7 天摘要与均值、空数据「暂无数据」）；本机无 Xcode 时的唯一入口，见 `docs/08-testing.md` §4）
- [ ] 新增/修改的公开类型有 doc comment；新增文件已进 `02-code-map.md` 对照表
- [ ] 本次改动按 `10-maintenance.md` 矩阵同步了所有必更文档
- [ ] 新增端点：`04-protocol.md` 速查表 + `spec/01` 不动（快照）；降级行为有测试
- [ ] 新增页面：`05-feature-matrix.md` 一行 + `02-code-map.md` 目录对照 + feature-spec（若 >8 人日）
- [ ] 新增表/迁移：`Store/Migrations` + 迁移测试 + `01-architecture.md` 数据流图无需改则说明无需改
- [ ] 没有把令牌、设备 ID、真实内网 IP、抓包原文提交进仓库（fixtures 必须脱敏）
- [ ] 若改动推翻了某条 ADR：新 ADR 写 `Supersedes`，旧 ADR 标 `superseded`

## 禁止事项（红线）

| 禁止 | 原因 |
|---|---|
| 改协议不更新 `04-protocol.md` 与端点测试 | iOS 端最大的返工源就是协议漂移 |
| 加页面不更新 `02-code-map.md` / `05-feature-matrix.md` | 两栏对照表失效后，"照 Android 抄"这一步就断了 |
| 在 `Features/` 之间直接 import | 会形成环；共享能力下沉到 `DesignSystem` 或 `CompanionKit` |
| 在 `CompanionKit` 里放 UI / 平台 API | 破坏 `swift test` 的可移植性（CI 无模拟器） |
| 引入 WebRTC / FFmpeg / DASH 客户端 | 协议是 base64 PCM + JPEG 帧，不是 RTC；见 `spec/02` C1/C2 |
| 用 `NSAllowsArbitraryLoads` 图省事 | 审核风险；ATS 例外按主机精确放行，见 `09-release.md` |
| 用 UserDefaults 存令牌 | 明文可读；见 R7 |
| 手写 `git init` / 改 `/tmp/companion_android` | 越界操作 |
| 把 `docs/spec/` 当活文档改 | 快照的用途是"当初的证据"，改了就无法回溯 |

## 常用命令

> `CompanionKit` 已落地：前两条**现在就能跑**（本机无完整 Xcode 时走 `./Scripts/swift-test.sh`）；`xcodebuild` 三行已可在 Xcode 27.2（iOS 27.2 SDK）执行。

```bash
# 构建协议包（无需模拟器，包在 CompanionKit/ 子目录）
swift build --package-path CompanionKit
swift test  --package-path CompanionKit            # 契约测试，CI 主力
./Scripts/swift-test.sh                            # 本机 CommandLineTools 下必须用这个
# App 构建 / 单测（Xcode 27.2 / iOS 27.2 SDK）
xcodebuild -scheme CompanionApp -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -scheme CompanionApp -destination 'platform=iOS Simulator,name=iPhone 17' test
# 真机安装（Ad Hoc 阶段）
xcodebuild -scheme CompanionApp -configuration Release -destination 'generic/platform=iOS' archive
# 文档自检（P0 后接入）：检查每份文档 frontmatter 与 `related` 链接是否可达
./Scripts/check-docs.sh
```

## 派工约定（子智能体 prompt 固定段）

任何派工 prompt 的**第一段**必须包含，不得省略：

> 开工先读 `docs/01-architecture.md` + `docs/02-code-map.md` + `docs/10-maintenance.md`（+ 与本次相关的 `04` 或 `03`），再动手；改完按 `10-maintenance.md` 矩阵同步文档，并在回报里列出「影响文档」。

理由：靠 Lead 记忆必漏；把规则写进派工模板，子智能体才会自动执行。