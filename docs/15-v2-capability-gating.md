---
title: 15 V2 能力位门控与优雅降级（M35–M36）
status: active
owner: Lead
last_reviewed: 2026-12-07
related:
  - 04-protocol.md
  - 05-feature-matrix.md
  - 12-server-contract-verified.md
  - 13-healthkit-bridge.md
  - 02-code-map.md
---

# 15 V2-only 端点：客户端预设 + 能力位探测 + 优雅降级（M35–M36）

**一句话**：`/moment`、`/travel/event`、`/travel/plan`（POST/GET/DELETE）、`/device/life-signals`、
`/companion/presence` 在公开服务端 7.5.7 / 7.5.8 / 7.5.9（最新 main `9202f84`，2026-12-07 已核）上**不存在**。所以本里程碑做的不是「等 V2 host」，
而是客户端**先按能力位预设、运行时用 404/405 探测、失败即静默降级**——绝不报错、绝不伪装成功。

> 铁律：本文件与代码里**不得**出现「已同步」「服务端已支持」这类说法。服务端没有端点时，
> 用户看到的是「仅本地留存 / 未同步」，不是成功。

## 1. 上游取证（Android 客户端，只读参考 `/tmp/companion_android`）

### 1.1 能力位缓存（逐字语义来源）

| 机制 | Android 位置 | 做法 |
|---|---|---|
| 能力快照结构 | `core/preferences/ServerCapabilities.kt:21-31` | 8 个能力位 + `statusProbed`；默认 **乐观**：`lifeSignals/travelEvents/travelPlan/moment/qrPairing/presence` 全 `true`，`mapAvailable` 才是 `false` |
| 按 serverUrl 隔离 | `ServerCapabilities.kt:43-55` | `ConcurrentHashMap<String, ServerCapabilities>`，key = `normalizeBaseUrl(url).lowercase()`；切服务器自动隔离，不继承旧降级标记 |
| 生效快照发布 | `ServerCapabilities.kt:68-82, 258-272` | `setActiveServer` 切 key 时清旧 active 状态；`updateServer` 只在 `activeServerKey` 为空或等于目标 key 时发布 |
| v1-pure blanket（**已删除**，M38） | 最新 main `ServerCapabilities.kt:118-136`（`/tmp/ca-latest`；旧快照 `/tmp/companion_android`:110-115 仍有） | 上游已删 `explicitV1Pure`：**不得**因 `api_version` 前缀关任何位。CEP v1 网关在 `1.0` 下同样暴露 `/moment` 等，乐观默认 + 运行时 404/405 才是唯一降级信号 |
| `isV2` 的真实定义 | `core/model/GatewayModels.kt:41-42` | `apiVersion.startsWith("2.") || features.presence || features.refreshToken`（**只此三条件**，与 `execution_path` 无关） |
| updateFromHealth | `ServerCapabilities.kt:118-136` | 位为 true ⇒ true；否则保留旧值（**无** `explicitV1Pure` 分支，不覆盖「已探测到支持」） |
| updateFromStatus | `ServerCapabilities.kt:138-201` | 读 `capabilities` + 顶层 `features` + `games` 三块；显式值（含 false）覆盖，缺键保留；末尾置 `statusProbed = true` |
| games 三流推断 | `ServerCapabilities.kt:144-166` | `gamesAvailable = (games.ready || games.available) && 非空 enabled&&resolvedId`；`gameProviders` = 声明 providers（trim）+ 每局 `engine` → `resolvedId` 前缀 `native_v2:` → 否则 `external_plugin` |
| mark* | `ServerCapabilities.kt:206-256` | 12 个 mark 方法（Unsupported/Supported 成对），只翻对应位 |
| 404 集合 | `core/network/GatewayApiClient.kt:2259-2272` | `V2_ONLY_404_PATHS` 12 条；命中时不换旧前缀重试（`GatewayApiClient.kt:1350`） |

### 1.2 五个端点的降级实现

| 端点 | Android file:line | 降级行为 |
|---|---|---|
| `GET /companion/presence` | `GatewayApiClient.kt:407-431` | 能力位否 ⇒ 直接 `synthesizeV1Presence`（不发请求）；404/405 ⇒ `markPresenceUnsupported` + 合成 V1 presence |
| `POST /device/life-signals` | `GatewayApiClient.kt:615-640` | 能力位否 ⇒ `accepted=false, count=0, serverUnsupported=true`；404/405 ⇒ 同样降级 + mark |
| `POST /travel/event` | `GatewayApiClient.kt:687-720` | 404/405 ⇒ `accepted=false, eventId=请求回显, serverUnsupported=true` + mark |
| `GET/POST/DELETE /travel/plan` | `GatewayApiClient.kt:751-866` | GET ⇒ `nil`；POST ⇒ 回显本地 plan；DELETE ⇒ `true`；均先 mark 再返回 |
| `POST /moment` | `GatewayApiClient.kt:889-905` | 404/405 ⇒ `MomentUploadResult.savedLocalOnly(kind:)`（`serverUnsupported=true, savedLocalOnly=true, mapPinReason="saved_local_only"`）+ mark |
| 请求前先查能力位 | 上述各行开头 | 全部 `if (!capabilityCache.get(baseUrl).xxxSupported) { 降级 }` |

### 1.3 Android 的 /moment 日记 outbox（是否复刻）

Android **没有**把 `/moment` 放进通用 offline_outbox；它用**日记表的待同步标记**：
`core/sync/OfflineOutboxSyncWorker.kt:49` 注释与 `core/database/Daos.kt:92-110` 的
`markSynced / markPendingSync / pendingSyncEntries`，即 `diary_entries.sync_moment_id = 'pending'` 表示待上报，
worker 扫描该集合调 `uploadMoment`，成功后写 `moment_history`（`OfflineOutboxSyncWorker.kt:165-180`）。

iOS 现状：`TimelineModels.swift` 只有 DTO，**没有本地日记表/Store**（没有等价 `diary_entries`）。
因此 M35 **不新造存储层**，也不移植「日记表 pending 标记」这套领域队列：
- 瞬时失败（离线/5xx）走已有的 `Network/Outbox.swift` + `OutboxFileStore`（`MomentUploadQueue` 适配，
  path 常量取自 `Endpoints.moment`，幂等键字段由 `Endpoints.idempotencyKeyField` 决定）；
- `endpointUnavailable` 按 `OutboxEnqueuePolicy` **不入队**（`.drop(reason:"endpointUnavailable")`），
  只返回 `savedLocalOnly`；
- 领域级「日记待同步」状态**未移植**：等 iOS 有本地日记表（Store 里程碑）再接，理由=缺表，不是缺端点。

## 2. 服务端现状（实测口径，证据见 docs/12）

| 事实 | 证据 |
|---|---|
| 上游插件 7.5.7（`1ef8506`）、7.5.8（`a948db0`）与**最新 main 7.5.9（`9202f84`，vendor 已改锁此版）** 都**没有**这 5 条路由 | `vendor/.../native_extensions/reality/mobile_gateway.py:2699`（7.5.9 行号；旧 7.5.7 = 2683）的 `canonical_routes` 19 条 + `:2692` `/snapshot` 均不含；`:2695` 的 9 条固定通配代理前缀也不含 |
| 移动网关 API 版本 | `mobile_gateway.py:42` `MOBILE_API_VERSION = '1.0'` |
| `/health` 只回能力位，不发 features | docs/12 §2 表 #1（7.5.7 实测 `api_version="1.0"`、`execution_path="v2_native"`、无 `features` 键） |
| 结论 | 这些端点的 404/405 是**稳定预期**，不是故障；客户端必须能长期在「无 V2」下工作 |

## 3. iOS 判定口径（本仓唯一口径）

1. **能力位只看两个来源**：`/health.features`（V2 服务端才会发）+ **运行时 404/405 探测结果**。
2. **禁止**用 `api_version` 前缀判「协议代际」：7.5.7 实测 `api_version="1.0"` 却 `execution_path="v2_native"`，
   代际判定走 `StatusModels.swift:62-68` 的 `isProtocolV2`（execution_path / managed_by_v2 / 两个 V2 features 位）。
3. **已删除的旧例外（M38 反转）**：曾用 `explicitV1Pure`（`api_version.startsWith("1.")` + 四个 features 位
   全 false）一次性关掉五个能力位；上游最新 main 已删该启发式（`ServerCapabilities.kt:118-136`；理由：CEP v1
   网关在 `1.0` 下同样暴露 `/moment` 与扩展路由）。**现行行为**：7.5.7 样本不再关任何位，保持乐观默认，
   真正不支持只由运行时 404/405 或 `/status` 的显式 `false` 证明。
4. 缓存 key = 归一化 serverURL（小写、去空白、去尾 `/`），**按服务器隔离**；切服务器不继承旧降级。
5. 端点路径常量一律来自 `Endpoints.*`（`availableOnV752: false` 的 5 条已登记），禁止硬编码字符串。

## 4. 五条路径的契约（请求 / 响应 / 幂等键）

> 全部 snake_case 逐字（R6，显式 `CodingKeys`）；未知字段忽略、缺失字段 `decodeIfPresent`。
> Android DTO 来源：`core/model/GatewayModels.kt`（行号见 §1.2）。

### 4.1 `POST /moment`

请求：`kind`（text|image|audio|...）、`caption`、`media_base64?`、`mime_type?`、`duration_ms`、
`captured_at`（epoch 秒）、`location{latitude,longitude,coord_system,label}?`、`weather_hint`、
`pin_to_map`、**`idempotency_key`**（`Endpoints.idempotencyKeyField(forPath:"/moment") == "idempotency_key"`）。
响应 data：`moment_id`、`kind`、`delivered_to_chat`、`pinned_to_map`、`map_pin_id?`、`map_pin_reason?`、`received_at`。
降级返回（本地构造，**不是服务端响应**）：`unsupportedOnServer=true, savedLocalOnly=true, mapPinReason="saved_local_only"`。

### 4.2 `POST /travel/event`

请求：`schema="companion.user-travel-event.v1"`、**`event_id`（幂等键）**、`event_type`、`type`（=event_type 冗余字段）、
`occurred_at`、`mode`、`from_place/to_place{name,kind,city}?`、`lat/lng?`（六位小数）、`coord_system="wgs84"`、
`altitude_m?`、`speed_mps?`、`distance_km?`、`duration_min`、`offline_gap_min`、`confidence`、`trip_plan_id?`、
`reaction_mode`、`proactive_travel_mode?`、`source?`、`trail_points`（最多保留最后 64 个点，每点 `[lat,lng]`）。
响应 data：`accepted`、`deduplicated`、`event_id`、`phase`。
降级返回：`accepted=false, eventId=请求的 event_id（回显）, serverUnsupported=true`。**幂等键不走独立字段**。

### 4.3 `POST /travel/plan`（新建/更新）

请求：`TripPlan` 全字段（`plan_id`、`title`、`mode`、`flight_no`、`origin_city`、`dest_city`、`origin_lat/lng?`、
`dest_lat/lng?`、`departure_at?`、`eta_at?`、`status`、`carriage_seat`、`gate_platform`、`delay_minutes?`、`source`）
+ **`idempotency_key`**（同 §4.1 的字段名，路径 `/travel/plan` 命中默认分支）。
响应 data：`plan{...}` 或裸 plan（`TravelPlanPayload` 两种包裹都容忍）；降级返回**本地 plan 原样回显**。

### 4.4 `GET /travel/plan` · `DELETE /travel/plan`

GET 无请求体、无幂等键；响应 `data.plan` / `data` 裸结构 / `data.trip_plan` 三种取一；无计划或降级 ⇒ `nil`。
DELETE 用 **query `?plan_id=<urlencoded>`**（无请求体、无幂等键）；降级 ⇒ `true`（本地清空由调用方负责）。

### 4.5 `POST /device/life-signals`

请求：`schema="companion.life-signal.v1"`、`captured_at`、`detail_level`、`proactive_travel_mode`、
`cards[LifeSignalCardPayload]`、`removed_card_keys`、`system_context?`。**无独立幂等字段**（批量快照语义，Android 同口径）。
响应 data：`accepted`、`count`。降级返回：`accepted=false, count=0, serverUnsupported=true`。

### 4.6 `GET /companion/presence`

无请求体、无幂等键。响应 data：`role_name`、`avatar_url`、`mood`、`mood_label`、`mood_emoji`、`local_city`、
`timezone`、`local_time_iso`、`local_time_display`、`weather{condition,label,icon,temperature_c,is_night}`、`room`、
`activity`、`short_quote`、`companion_coords{latitude,longitude}?`、`user_city`、`distance_km?`、`map_available`、
`world_mode`、`world_name`、`place_name`、`updated_at`、`source`。
降级返回：本地合成 `CompanionPresence`（`source="fallback"`，字段用 Android 默认值）。

## 5. 降级矩阵（服务端有 / 无 时用户看到什么）

| 能力 | 服务端**有**端点 | 服务端**无**端点（7.5.7–7.5.9 现状） |
|---|---|---|
| 瞬间 `/moment` | 按响应显示「已投递给伙伴 / 已钉到地图」（只有 `delivered_to_chat/pinned_to_map` 为 true 才显示） | 「仅存本机 · 未同步」（`savedLocalOnly`）；不出现错误弹窗、不重试 |
| 旅途事件 `/travel/event` | 显示已受理（`accepted=true`），去重时提示「已合并」 | 「记录在本机（未同步）」；`accepted=false` + 本地 eventId 回显 |
| 行程计划 `/travel/plan` | 计划从服务端读回/落库 | 计划只在本机生效：GET 返回 nil ⇒ UI 显示「本机行程（未同步）」；POST 回显本地 plan；DELETE 本地成功 |
| 生活信号 `/device/life-signals` | 显示已上报 | 静默丢弃（`accepted=false`），设置页能力状态显示「服务端不支持 · 未同步」 |
| 伙伴在场 `/companion/presence` | 用 V2 presence 渲染 | 用 V1 合成 presence（`source=fallback`），文案取自本地/默认值 |
| 任何请求网络失败（非 404） | — | 按既有分层：可重试（离线/5xx）入 Outbox；永久 4xx 冒泡为错误，**不得**伪装成功 |

## 6. 测试策略（`CompanionKit/Tests/CompanionKitTests/V2CapabilityGating.Tests.swift`）

| # | 用例 | 断言要点 |
|---|---|---|
| 1 | 7.5.7 `/health` 样本（`api_version=1.0`、无 features） | **M38 反转**：不再整块置 false；五个能力位保持乐观 true（请求会真发，由 404/405 兜底降级） |
| 2 | 一次 404 后同实例再调 | 第二次不发网络请求（`recordedRequests().count` 不变） |
| 3 | 两个不同 serverURL | 能力位不串（A 已降级、B 仍乐观） |
| 4 | moment 降级 | `savedLocalOnly/unsupportedOnServer` 语义；`momentId` 不被伪造为服务端 id |
| 5 | travel plan 四条方法 | GET/POST/DELETE 的 method、query、`idempotency_key` 字段、回显 |
| 6 | companion presence 成功/降级 | 成功解码各字段；404 ⇒ `source=="fallback"` |

测试风格：`ScriptedHTTPTransport` 脚本化假 transport（**不真连网**），沿用 `ScriptedTransport.swift` 的既有断言方式。

## 7 M36（2026-12-07）：/health 与 /status 的能力位接线

### 7.1 能力位来源优先级（唯一口径）

1. **`/health`（先，只做提升）**：某位显式 true ⇒ true；`features` 缺位 ⇒ 保留旧值；**没有任何整块置 false 的分支**
   （`updateFromHealth`，`ServerCapabilities.kt:118-136`；v1 样本不再关位）。
2. **`/status`（后，覆盖）**：读 `capabilities`（`map`/`moment`/`presence`/`life_signals`/`travel`/`qr_*`/`refresh_token`）
   + 顶层 `features`（与 `/health` 同一组 11 键，`GatewayModels.kt:116`）+ `games`（`providers`/`ready`/`available`/`games[]`）。
   显式值覆盖（含 `false`），缺键保留；`map = status.map.available || caps.map || features.map_proxy`；
   games 三流推断见 §1.1；末尾置 `statusProbed = true`（`updateFromStatus`，`ServerCapabilities.kt:138-201`）。
3. **运行时 404/405（最后）**：命中 `V2_ONLY_404_PATHS`（`GatewayApiClient.kt:2259-2272`）的 `mark*Unsupported`
   翻转对应位并按 serverURL 缓存，同一服务器第二次不再发请求（`ServerCapabilities.kt:206-256`）。

三者顺序不可交换：`/status` 的显式 `false` 必须能盖掉 `/health` 的乐观 true；404 实测又必须能盖掉前两者
（端点真不存在才是最终事实）。`/status` 的 `map` 是唯一「总是覆盖」的位
（`status.map.available || caps.map`），因为它同时受地图代理可用性影响。

### 7.2 App 层共享缓存的位置

`CompanionApp/Shared/AppCapabilities.swift` 持有全 App **唯一**一份 `ServerCapabilityCache`（actor）与
`ServerCapabilityCoordinator`（纯逻辑装配层在 `CompanionKit/Network/ServerCapabilityCoordinator.swift`，
放包里才能被 `swift test` 覆盖，与 M34 `HealthUploadCoordinator` 同一先例）。

- 注入点：`HomeModel` / `SettingsModel` 构造 `GatewayClient` 时传 `capabilityCache:`，两处读的是同一个 actor；
- 喂入时机：两处 `refresh()` 都是「先 `activate(serverURL)` → `/health` 成功后 `ingest(health:)` →
  `/status` 成功后 `ingest(status:)`」；**请求失败不写能力位**（网络故障 ≠ 服务端不支持，否则一次断网会把全站标成降级）；
- 隔离：key = 归一化 serverURL（小写、去空白、去尾 `/`），切地址自动换桶，不继承旧服务器的降级位；
- App 层没有新增网络层：全部复用 `GatewayClient.health()` / `status()`。

### 7.3 用户可见文案（逐字，唯一映射点 `ServerCapabilityText`）

| 能力位 | 不支持时的文案 |
|---|---|
| 瞬间 `/moment`、旅行事件 `/travel/event`、行程计划 `/travel/plan`、生活信号 `/device/life-signals` | `仅存本机 · 未同步` |
| 伙伴在场 `/companion/presence` | `本地合成 · 未同步` |
| 扫码配对 `/auth/qr-redeem` | `仅沿用 V1 配对 · 未接入扫码` |
| 地图代理 `/map` | `地图代理不可用 · 用本机面板` |

落点（均为既有界面，未新造页面）：

- 首页「服务端能力位」卡片底部：逐行「能力名 + 文案」（`HomeView.capabilitiesCard`）；
- 设置 → 高级调试 / 连接诊断 →「V2 能力（未同步，仅本机）」小节（`SettingsView.diagnosticsSheet`）。

铁律：**只在能力位被明确标为不支持时出现**；乐观默认 true 不渲染任何成功态；禁止出现「已同步」「服务端已支持」。

### 7.4 哪些「服务端缺字段」算不支持

- `/status.capabilities` **缺键本身不算不支持**：`decodeIfPresent` ⇒ `nil`，`updateFromStatus` 保留旧值
  （这是 M36 的关键语义：缺字段是「没声明」，不是「否」，否则一次只发 12 键的旧服务端会把新位全打成降级）。
- 算不支持的**只有两类**明确信号（M38 起）：`/status` 的显式 `false`（含顶层 `features` 的声明）、运行时 404/405。
  `/health` 只能**提升**能力，不能整块降级。
- `map` 例外：`mapAvailable` 上游默认就是 `false`（`GatewayModels.kt:142-164`），故单独一条文案。

### 7.5 UI 接线点未定（如实记录，不硬塞）

| 端点 | 本仓 App 层现状 | 未接线原因 |
|---|---|---|
| `POST /moment` | 无撰写界面（`TimelineModels.swift` 只有 DTO；`MomentUploadQueue` 只服务 Outbox） | 缺页面不是缺端点；文案只落在能力卡片与诊断页 |
| `POST /travel/plan` | 无行程计划编辑界面（只有 DTO 与 `GatewayClient` 方法） | 同上；docs/05 的「旅行计划 sheet」指上游 Android `TravelPlanSheet` |
| `POST /device/life-signals` | 无上报入口 | iOS 无 `core/signals` 等价数据源（docs/05 §6 不可迁移子集） |
| `GET /companion/presence` | `HomePresenceView` 是本地节奏脉冲（M27 A8），不是服务端 presence | 需 V2 presence 端点；当前只显示能力位文案 |

### 7.6 测试

`Tests/CompanionKitTests/M36StatusCapabilityWiring.Tests.swift` 9 条 / 1 套件：

| # | 用例 | 断言要点 |
|---|---|---|
| 1 | /status 五键 | 显式值驱动对应位 + `statusProbed` |
| 2 | 缺键 | 不覆盖已有值；显式 `false` 覆盖 |
| 3 | status 侧 v1 样本 | **M38 反转**：不再整块置 false（原 `isV1Pure` 断言已删）；显式 `false` 才覆盖 |
| 4 | `isV2` | 三条判据（`2.` 前缀 / presence / refresh_token），`execution_path` 不参与 |
| 5 | serverURL 隔离 | A 降级不影响 B；切回 A 仍降级 |
| 6 | 共享 cache 注入 | 首个客户端 404 后第二个客户端零额外请求（同一 actor） |
| 7 | 文案逐字 | 四条文案与「可用时 nil」 |
| 8 | `map` 灵活解码 | 裸布尔 / `{available}` 对象 / 缺失（nil） |
| 9 | `map` 来源 | `status.map.available` 或 `capabilities.map` 任一为 true 即可用 |

累计 **999 条 / 108 套件（M45 +43/+5）（M44 +11/+3）（M43 +20/+2）**（M42 首页氛围条轮询与深链 rematch 恢复追加 `M42LeftoverWiring.Tests.swift` 13 条 / 2 套件：60s 基础间隔与失败退避封顶 300s、页面消失即停、深链按持久化 `companion.game.lastRoomMemory.v1` 恢复 rematch、无 room_id 中文禁用、404/405 回落仍生效；M18 三块只读面板接真实数据源追加 `M18PanelDataSource.Tests.swift` 26 条 / 1 套件：`sync_fields.nodes` + presence 雷达自绘、`user_live_context.user_trail` ≤120 点保留最近抽样、隐私只读无保存、DTO 容错与中文空态；M12c 真实室内数据源追加 26 条 / 4 套件；M41 追加 23 条 / 5 套件；M40 时 837 / 86；M39 时 794 / 78；M38 时 768 / 75；M36 时 745 / 73）。

## 7.7 M37（2026-12-08）：`POST /health/snapshot` 进能力位门控

- 端点登记：`Endpoints.healthSnapshot = GatewayEndpoint("/health/snapshot", availableOnV752: false)`（V2-only；7.5.7/7.5.8/7.5.9 均无该路由，404/405 属稳定预期）。
- 能力位：`ServerCapabilities.healthSnapshotSupported`（默认**乐观 true**，与其余 V2 位一致）+ `ServerCapabilityKind.healthSnapshot` + `markHealthSnapshotUnsupported/Supported`。
- 喂入规则（M38 订正）：`healthSnapshotSupported` **只由运行时探测决定** —— 404/405 ⇒ false 并按 serverURL 缓存（同一次会话/同一服务器不再重复探测）；路由存在（200，或 401/403/422）⇒ true；网络错误不写能力位（不可达 ≠ 不支持）。**不再**由 `/health`/`/status` 推断（旧 `explicitV1Pure`/`isV1Pure` 分支已随 M38 删除）。真实网关是否真支持该路由仍未验证 ⇒ UI 一律不得宣称「已同步」。
- 消费者：`HealthEndpointProbe`（注入 `AppCapabilities.cache` + `serverURL`）→ `HealthUploadCoordinator`：`.available` 才入 Outbox；`.unsupportedEndpoint`/`.unreachable` 只本机留存（`HealthSnapshotFileStore`），文案 `仅存本机 · 未同步`，禁止出现「已同步/服务端已支持」。
- 测试：`Tests/CompanionKitTests/HealthUploadContract.Tests.swift` 11 条 / 1 套件（DTO 编码、8 份期望回包解码、探测判定、能力位去重与 per-server 隔离）。

## 7.8 M38（2026-12-08）：协议与能力位对齐（**行为反转批**）

上游取证：最新 main（`/tmp/ca-latest`）`core/preferences/ServerCapabilities.kt:118-201`、`core/model/GatewayModels.kt:43/116/191-209/680-700/724-740`。旧快照 `/tmp/companion_android` 仍有 `explicitV1Pure`，本批以最新 main 为准。

| 项 | 现行口径 | 落点 |
|---|---|---|
| v1-pure blanket | **删除**；`/health` 只提升不降级；`/status` 显式值覆盖、缺键保留；不支持只由显式 `false` 或运行时 404/405 证明 | `ServerCapabilityCache.swift`（`update(fromHealth:)` / `update(fromStatus:)`；`isExplicitV1Pure`/`isV1Pure` 全部移除） |
| `/status` 顶层 features | 与 `/health.features` 同一 `GatewayFeatures` 11 键；缺省 nil 不覆盖 | `StatusModels.swift`（`GatewayFeatures`，`typealias HealthFeatures` 兼容旧名） |
| games 三流 | `gamesAvailable`/`availableGames`/`gameProviders` 按 §1.1 推断；`providers` 声明项 trim 后并入 | `StatusCapabilityFlags` + `ServerCapabilities` |
| GameDescriptor | 上游 17 键全建模 + `resolvedID`/`resolvedTitle`；缺键不影响解码 | `StatusModels.swift` |
| RoomCreateResult | 7 字段全可选 + `resolvedUrl`；`GameRoomRematchRequest` DTO 已备（端点/编排未接，属 M40） | `WritePathModels.swift` |
| MomentUploadResult | 契约键优先，兼容 `pinned`/`pin_id` 别名 | `V2CapabilityModels.swift` |
| `isV2` | 未改（`2.` 前缀 / presence / refresh_token 三判据） | `ServerCapabilityCache.swift` |

回归重点（原断言已反转）：7.5.7 `/health` 样本（`api_version=1.0`、无 features）**不再**关任何能力位；`/status` v1 样本同样不关；`healthSnapshotSupported` 只由 `HealthEndpointProbe` 运行时应答改写。新测试 `Tests/CompanionKitTests/M38ProtocolAlignment.Tests.swift` 12 条 / 1 套件；累计 **768 条 / 75 套件**。

## 7.9 M40（2026-12-08）：游戏入口三态、rematch 回落、能力雷达

- **游戏入口三态**：`GameFeatureMode`（auto/hidden/enabled，默认 auto）→ `GameFeatureGate.decision(mode:capabilities:serverReportedGames:)`。
  auto 只在 `statusProbed && gamesAvailable`（或大厅已拿到真实条目）时显示；未探测前隐藏并给原因；enabled 显示但 `serverBacked=false`，
  入口内必须显示「未接入」降级，**不得**用内置 19 条伪造可玩条目。App 接线：`GameLobbyModel.loadGames()` 判定后隐藏空大厅。
- **原生 rematch**：`POST /game/room/{room_id}/rematch`（V2-only，`Endpoints.gameRoomRematch`；动态路径不进 `Endpoints.all`，
  单列 `dynamicEndpoints`）。`GatewayClient.gameRoomRematch(roomID:request:)` 回 `RoomCreateResponse`；404/405 →
  `.endpointUnavailable` → `GameRematchPolicy.shouldFallback` → 回落 `gameRoomCreate`，不弹错、不阻塞。500/传输错误**不**回落。
- **能力雷达**：`ServerCapabilityRadar` 固定 6 项（网关/实时事件/语音/游戏/此刻/地图）。未探测 = 「未接入（未探测）」；
  实时事件没有 ServerCapabilities 位，即使探测过也如实「未接入」。设置页诊断 Sheet 直接渲染同一份缓存。
- **天气**：`CompanionWeather.weatherCode`（`weather_code`）优先于文本，`WMOWeatherCode` 9 段映射 + unknown 不臆测。
- **错误码**：`UserFacingErrorMapper.businessFailure` 先按 `error_code` 家族，再按 message 关键词兜底，陌生码仍走 M14 通用文案。

## 8. M39 增量：地图聚合端点与 401 自愈的能力门控

| 能力 | V2 判定 | 旧后端（7.5.7）行为 |
|---|---|---|
| `/map/api/mobile-bundle` | V2-only（`availableOnV752: false`） | 404/405/501 或 2xx 无哨兵键 → **自动并发降级** `/map/api/scene`+`/state`+`/bootstrap`，不写能力位、不弹错 |
| `/map/api/bootstrap` + `/map/api/state`（室内平面图） | V2-only（`availableOnV752: false`；M12c 直接读 `indoor_spaces`） | 404/405/网络失败/无 indoor_spaces → 室内面板中文空态「暂无室内平面图数据」，不伪造房间、不弹错、不写能力位 |
| `/map/api/bootstrap` + `/map/api/state`（M18 三块只读面板：`sync_fields.nodes` / `presence` / `user_live_context.user_trail` / `.privacy`） | V2-only（`availableOnV752: false`；复用 M12c 同一请求） | 404/405/网络失败或对应键缺失 → 雷达/今日足迹/隐私面板中文空态（不画假点、不伪造轨迹、隐私无保存按钮），不弹错、不写能力位 |
| 长驻地图页 401 | 与协议代际无关 | 滑动窗口熔断（60s/2 次/15s 冷却）→ 重新预置 cookie 并重载；达阈值提示重新配对 |
| `/auth/refresh` 403/404/405/410 | 与协议代际无关 | 一律 AUTH_EXPIRED 终态（不可重试）；404/405/410 保留令牌 |

> 聚合包缓存/不支持主机标记按服务器基地址隔离，`MapBundleService.reset()` 在换服务器与退出配对时调用（等价上游 `clearMapBundleCache`）。

## 7.11 M42（2026-12-08）：presence 轮询与深链棋盘 rematch 的降级口径

- `GET /companion/presence` 仍属 V2-only（7.5.7/7.5.8 无该路由）：首页氛围条改为页面可见期间轮询（默认 60s，失败退让 2×/4×/8× 封顶 300s），**失败不弹错、保留上一次天气、不缩短间隔**；404/405 继续按本文件 §1.2/§5 走 fallback presence（无 weather 不清空已渲染主题），不写能力位。
- 深链进棋盘页的「再来一局」复用 `POST /game/room/{room_id}/rematch`（V2-only，M40）：本机无持久化 room_id 时如实禁用并给中文说明，有 room_id 时 404/405 仍回落 `POST /game/room/create`，与 §7.9 口径一致。
- 测试增量：`M42LeftoverWiring.Tests.swift` 13 条 / 2 套件；累计 **999 条 / 108 套件（M45 +43/+5）（M44 +11/+3）（M43 +20/+2）**。

## P1 beta.5 补充（2026-12-10）：/health.capabilities 并集与 presence_update 回写

- /health 与 /status 的 capabilities 现在是**同一类型**；updateFromHealth 的覆盖规约从「只看 features」扩为 **features ∪ capabilities 并集**（任一侧 true ⇒ true，缺键保留旧值，不因缺键清零）。
- isV2 的判据同步扩为：api_version 2. 前缀 / features.presence|refresh_token / capabilities.presence|refresh_token。
- presence_update 的地图回写：仅在该 serverURL **尚未 statusProbed** 时按 effectiveMapAvailable = gating && serverHasMap 写 mapAvailable；已探测过不覆盖（与上游 CompanionRepositoryImpl.kt:262-278 一致）；事件缺 map 键不动该位。
- **未接**：App 层无 /events/ws 事件泵（7.5.7 无该路由），本批只落 Kit 纯逻辑入口与单测。
