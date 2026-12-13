---
title: 04 协议速查
status: active
owner: 网络层负责人
last_reviewed: 2026-12-10
related:
  - 01-architecture.md
  - 02-code-map.md
  - 08-testing.md
  - spec/01-protocol-and-data.md
---

# 04 协议速查（一页）

一起看：解析服务端 speaking / companion_speaking / tts_state、status（speaking/listening/idle）及 stop_audio 控制帧，用于可选的本机影片降音。普通文字提醒不触发。tts_fallback 取 text 或非空 display_text，language 指定系统语音；stop_audio 独立中断朗读，idle 只更新房间状态。audio / audio_chunk / tts_audio / companion_audio 从 data 字符串或 audio_base64、audio、data_base64 解码（Base64 文本最多 4 MiB）；默认 audio/wav，观影时裸 PCM 只触发降音，其他受支持的音频在内存播放。音频可带 display_text 或 text；独立 comment/companion_comment 与伙伴回复也可生成文字点评，chat 的 user 消息不作为伙伴点评。观影点评上行 user_text 带 text、source=ios_native、client_local_time、client_timezone 及播放器 state，不附截图。

**权威细节**：[spec/01-protocol-and-data.md](spec/01-protocol-and-data.md)（593 行，每条都带 Android 源码行号证据）。
本文件只做**开工时的速查**与**变更流程**；两者冲突时以 spec/01 为准，并回头改本文件。

## 0. 一屏速查

| 项 | 值 |
|---|---|
| 传输 | 纯 HTTP(S) + 两条 WebSocket。**没有 WebRTC / ICE / SDP** |
| 端口 | 默认 **6322**（服务端 `mobile.port`，客户端不假设） |
| 路径前缀 | **裸路径是一等公民**（官方检查脚本只用 `base + /health`）；插件前缀为 `/{PLUGIN_NAME}/mobile`，`PLUGIN_NAME = astrbot_plugin_private_companion.reality`（**带 `.reality`**）⇒ `/astrbot_plugin_private_companion.reality/mobile`；旧前缀 `/astrbot_plugin_reality_companion/mobile` 兜底。`/astrbot_plugin_private_companion/mobile` **未注册**（docs/12 §1） |
| 鉴权 | `Authorization: Bearer <t>` 必需；客户端仍双发 `X-Companion-Mobile-Token: <t>`，但 v7.5.7 实测 `/pair`、`/status` 只需前者（§2.3） |
| 会话寿命 | `mobile.session_ttl_hours` 默认 **168h = 7 天**；**v7.5.2 无 refresh token、无 `/auth/*`** |
| 信封 | `{ok: Bool, data: {...}, message?: String, code?: String, uncertain?: Bool}` |
| 端点 | 客户端 37 个 path / 38 个 suspend 方法；v7.5.2 原生 18 个 + 代理若干 |
| 超时 | 普通 connect 15s / read 30s；长请求（建房/LLM/上传）read **90s**；`/health` 快探 connect 4s / read 5s；WS ping 25s |
| 本地库 | Room v5，**10 张表**；DataStore 键清单见 spec/01 §5.2 |
| 版本基调 | 客户端是"V2 未来协议"，公开服务端 v7.5.2 是 V1 → **必须能力探测 + 静默降级** |

## 1. 寻址与 ATS

| 步骤 | 规则 |
|---|---|
| 归一化 | trim → 去尾 `/` → 无 scheme 补 `http://` |
| 校验 | scheme ∈ {http,https,ws,wss}；能抠 host；**畸形 IPv4 字面量直接拒**（如 `192.168.1.256`） |
| 拼接 | `base + path`，path 以 `/` 开头；**客户端不自己加前缀**（前缀由用户/二维码给，或 404 时试旧前缀一次） |
| 明文白名单 | 回环、RFC1918、`100.64/10`（Tailscale）、`169.254/16`、IPv6 ULA/link-local、`.ts.net/.local/.lan/.home/.internal`、单标签主机名、用户显式 trust 的公网 host |
| 多端点漫游 | 存主地址 + fallback 列表；`/health`（4s）逐个探，第一个通者升为主 |
| iOS ATS | 按主机精确放行 + `NSAllowsLocalNetworking`；**推荐 Tailscale MagicDNS 主机名**以减少 ATS 与本地网络弹窗 |
| WS 推导 | `http→ws`、`https→wss`；事件通道路径固定 `/events/ws` |

> 不变量：**只对已配对网关 origin 注入凭据**（图片/媒体/WebView 亦然），绝不外泄给第三方 CDN。

## 2. 鉴权

### 2.1 配对（v7.5.2 唯一可用路径）

```
GET  /health                      → 判断 V1/V2（**execution_path == "v2_native"** 或 features.presence/refresh_token；api_version 恒 "1.0"，前缀 "2." 不是判据，docs/12 §4）
POST /pair   （鉴权 = 主 pairing_token；v7.5.7 实测只需 Authorization: Bearer，见 §2.3）
     body {"user_id": <可为空串>, "device_name": ≤100}（客户端另带 device_id，服务端不强制）
     → 200 {ok:true, data:{api_version, paired, user_id, session_token, session_expires_at, ...}}
     → 401 配对令牌无效（v7.5.7 实测） / 429 配对过于频繁（同 IP 60s 窗口） / 403 用户不符 / 400 未配目标用户 / 503 上下文校验失败

客户端分支（`PairError`，依据 = HTTP 状态码；message/code 原样透传，不猜测业务原因）：

| HTTP | `PairError` | 客户端行为 |
|---|---|---|
| 429 | `.rateLimited` | 提示稍后再试，不自动重试 |
| 403 | `.userMismatch` | 提示用户不符，回配对页 |
| 400 | `.missingTargetUser` | 提示服务端未配置目标用户 |
| 503 | `.contextValidationFailed` | 提示服务端上下文校验失败 |
| 401 | `.invalidPairingToken` | 提示「配对令牌无效」，留在配对页；**不进** `AuthCoordinator`（此时没有可刷新的会话） |
| 404/405/其它 | `GatewayError` | 404/405 按 §6 分层：V1 端点先换旧前缀重试一次，仍失败 → `configurationMismatch` |
```

- `device_id` **首次生成后永久不变**（Keychain 持久化）；服务端按 device 管理会话。
- V2 服务端才有 `POST /auth/pair`；404/405 **才**回退 `/pair`。
- 二维码内容：`companion://pair?url=<base>&code=<一次性码>&v=2&name=<角色名提示>&urls=<逗号分隔备选>`（明文 URI，非 base64）。
- ⚠ v7.5.2 **不生成也不校验 QR**，扫码流程只能对 V2 服务端生效。

### 2.2 令牌生命周期

| 事件 | 行为 |
|---|---|
| 预刷新 | 仅当会话带 `refresh_token`（V2）时，`session_expires_at` 前 **300s** 触发；v7.5.7 `/pair` 不返回 `refresh_token`（§2.3）→ **不预刷新** |
| 刷新失败 | V2：`/auth/refresh` 404 → `refreshUnsupported`，**保留**现有令牌（不误清）并回退 `/pair`；无 refresh_token → `notPaired`，清令牌提示重新配对。**v7.5.7 实况：/pair 不返回 refresh_token 且无任何 /auth/* ⇒ 实际路径恒为 `notPaired` → 回配对页；会话到期只能重新配对** |
| 401 | 不设拦截器自动重试；`GatewayClient` 把 401 归为 `httpStatus(401)`，业务层经 `AuthCoordinator.withAutoAuthRetry` 单飞刷新后**重试一次**；并发 401 只刷 1 次（in-flight Task 复用 + access token 变化二次判定）；`store.read/合并/save` 全在刷新 Task body 内执行（`defer inFlight = nil`），等待者 await 返回时读到的已是**新 access**（否则旧 access 重试 → 二次 401 → 误清令牌）；刷新失败清空令牌抛 `unauthorized` → 上层回锁屏/配对页 |
| 存储 | **Keychain** `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`；写失败保留旧密文；瞬时错误不删 |
| 退出 | `POST /session/close {revoke_refresh}` + 清 vault |

连接状态机（8 态，必须与 Android 对齐）：`UNPAIRED / CONNECTING / CONNECTED_V1 / CONNECTED_V2 / RECONNECTING / OFFLINE / AUTH_EXPIRED / KEYSTORE_RETRY`。

### 2.3 实测契约（gateway_version 7.5.7）

> 取证：2026-12-07 在本机真实网关 `127.0.0.1:6322`（`gateway_version = 7.5.7`）实测，客户端实现见 `CompanionKit/Sources/CompanionKit/Network/GatewayClient.swift`。**本节与 §2.1/§2.2 冲突时以本节为准**；令牌一律写占位符，禁止落明文。

| 项 | 实测结果 |
|---|---|
| `POST /pair` 鉴权 | 只需 `Authorization: Bearer <pairing_token>`；`X-Companion-Mobile-Token` **非必需** |
| `POST /pair` 请求体 | `{"user_id": <可为空串>, "device_name": <名称>}`；`device_id` 非必需。**`user_id` 留空**：服务端会回填 `mobile.allowed_user_id`；填错值直接 **HTTP 403**「请求绑定的用户与网关配置不一致」（客户端映射 `PairError.userMismatch` → 「用户不符」） |
| `GET /health` 的 `owner` | **是服务标识**（实测 `"astrbot_plugin_private_companion"`），**不是用户 ID**；客户端**禁止**拿它当 `/pair` 的 `user_id`（这是真机首配失败的根因） |
| `POST /pair` 坏/缺令牌 | **HTTP 401**、`ok=false`、`message = "配对令牌无效"`（**不是 403**；客户端映射 `PairError.invalidPairingToken`） |
| `POST /pair` 成功 data 键 | `api_version` `paired` `user_id` `session_token`（43 字符） `session_expires_at` `device` `connections` `capabilities` `together` `games` `reality` `screen` `activity` `location` `telemetry` |
| **不存在**的 data 键 | `refresh_token` / `refresh_expires_at` / `device_id` / `role_name` —— DTO 一律 `decodeIfPresent`，不得据此判失败 |
| V2 代际判据 | `connections.execution_path == v2_native` 或 `reality.managed_by_v2 == true`；`api_version` 恒 `"1.0"`，**不看**前缀 |
| `/status` 顶层块 | 13 键：`api_version paired user_id connections reality location device activity telemetry screen together games capabilities`；客户端不建模 `map`（7.5.7 不发）。M38 起额外建模**可选**顶层 `features`（与 `/health.features` 同一 `GatewayFeatures` 11 键）与 `games.providers`（缺省 nil，不据此判失败） |
| `GET /status` 鉴权 | 只需 `Authorization: Bearer <session_token>` → 200；data 与 `/pair` 同构，但**无** `session_token` |
| `/status.capabilities` V2 键（M36） | `map`（裸布尔或 `{available\|enabled}` 对象）/`moment`/`presence`/`life_signals`/`travel{event,plan}`/`qr_pairing`/`qr_redeem`/`refresh_token` 全部可选，`decodeIfPresent`；**7.5.7/7.5.8 不发这些键** ⇒ 客户端保持乐观默认（**M38 起不再因 `api_version=1.0` 整块置 false**），只在显式 `false` 或运行时 404/405 降级，不因缺键判失败（见 docs/15 §7.4/§7.8） |
| 写请求幂等 | 服务端 `stable_retry` 校验 **url + `request_id` 稳定**（上游 `vendor/astrbot_plugin_private_companion/tools/check_mobile_native_connection.py`）；键必须在**请求体**里，见 §6 |

对既有章节的修正：§2.1 的 400/403/503 分支是 V2/旧版本语义，v7.5.7 未触发但保留；§2.2 的刷新链在 7.5.7 无 `/auth/*` 时不可用，401 只提示重配。

## 3. 端点分组

> **路径常量唯一真源**：`CompanionKit/Sources/CompanionKit/Endpoints.swift`（已落地）。新增/改端点：先改本节表 → 再改常量文件 → 再改 `GatewayClient` → 补解码测试。
> **降级判定**：`GatewayError.isEndpointUnavailable` 只认 404/405；400/500 不降级。测试 `endpointUnavailable404And405` 守着这条。

### 3.1 v7.5.2 有（V1 一等公民，必须实现）

| 组 | 端点 |
|---|---|
| 健康/身份 | `GET /health`、`POST /pair`、`GET /status`、`GET /snapshot`（可选增强）、`GET|POST /persona` |
| 房间 | `POST /room/create`、`/room/invite`、`/room/join`、`/room/prepare`、`POST /game/room/create`、`GET /room/{token}` |
| 位置 | `POST /location`、`/location/heartbeat`、`/location/revoke` |
| 设备/遥测 | `POST /device/status`、`/device/activity`、`/telemetry`、`/screen/heartbeat` |
| 会话 | `POST /session/close` |
| 代理 | `* /join/*`、`GET /media/*`、`/avatar`、`* /api/novels/*`、`* /assets/*`、`GET /native-assets/*`、`* /api/room/*`、`* /api/native/*`、`GET /ws` |

### 3.2 仅 V2 有（客户端调用了，v7.5.2 全 404，必须降级）

| 端点 | 用途 | iOS 降级行为 |
|---|---|---|
| `/auth/pair` `/auth/refresh` | 别名配对 / 滑动续期 | 404/405 → `/pair` |
| `/auth/qr-redeem` | 扫码配对（7.5.10+ 原生可用；PR #1323 支持 `platform:"ios"`） | 7.5.10+ 走 `GatewayClient.qrRedeem`（免鉴权头，返回 `session_token` + `refresh_token`）；旧版 404/405 标记 `qrPairingUnsupported` 并提示手动配对 |
| `/auth/devices` `/auth/revoke` | 设备管理（7.5.10+ PR #1323 返回 `platform`） | 404 → 空列表；revoke 报"服务端不支持" |
| `POST /health/snapshot` | 跨平台每日健康快照（7.5.10+ PR #1324；`/health` 与 `/status` 声明 `health_snapshot:true`） | 404/405 → 本机文件留存待发快照，静默降级不重试 |
| `GET /companion/presence` | 主动在线态 | 本地合成（`synthesizeV1Presence` 语义） |
| `POST /moment` | 动态/照片 | `serverUnsupported`，转本地 outbox（不重试） |
| `POST /device/life-signals` | 生活信号 | `serverUnsupported`，本地保留 |
| `/travel/event`、`/travel/plan` | 行程 | `serverUnsupported` + 本地队列 |
| `/map/*`（health/scene/bootstrap/state/chat/presence/action） | 地图走网关代理 | 404 时直连地图服务 base；`/map/health` 失败文案"插件未安装" |
| `/events/ws` | 实时事件推送 | **7.5.7 不存在**（M 路由表无此路径，全仓 0 命中）；客户端**不启动**，仅作 V2 预留 |
| `/api/novels/*` | 小说云章节 | 代理存在；失败回落本机导入 |

**铁律（v7.5.7 起分层，见 §6）**：V2-only 端点的 404/405 一律**静默降级**（不弹错、不重试、写能力位）；V1 端点换旧前缀后仍 404/405 是**前缀配置错误** → 必须暴露（`configurationMismatch`），否则写操作会被静默丢掉。

客户端实现（P1）：`GatewayClient` 对 V2-only 端点 404/405 抛 `GatewayError.endpointUnavailable`（`isEndpointUnavailable` 为真、`isRetryable` 为假）；对 V1 端点先换旧前缀重试一次，仍失败抛 `configurationMismatch(path:)`。`Outbox` 分别落 `.unsupported`（不重试）/ `.failed`（保留条目）。

### 3.3 写路径端点（2026-12-07 落地；13 条全部是 7.5.7 原生路由，`availableOnV752 = true`）

> 实现：DTO 在 `CompanionKit/Sources/CompanionKit/WritePathModels.swift`，方法在 `Network/GatewayClient.swift`；请求字段逐条取自 vendor `astrbot_host/native_extensions/reality/mobile_gateway.py`（简写 M）与 `astrbot_host/mobile_together.py`（简写 T）行号；响应字段缺失一律按可选处理（R6）。

| 方法 | 路径 | 请求体关键键 | 成功 data 关键字段 | 幂等键（请求体） | vendor 证据 |
|---|---|---|---|---|---|
| `location(_:)` | POST /location | latitude, longitude, captured_at, accuracy_m, altitude_m, speed_mps, bearing, label, place | location 快照（available/latitude/longitude/place/captured_at/age_seconds/source） | 无（服务端不读） | M:2160-2221、M:933-954 |
| `locationHeartbeat(_:)` | POST /location/heartbeat | latitude, longitude, captured_at, accuracy_m, label | location 快照；失联 409 + `mobile_location_reacquire_required` | 无 | M:2546-2566 |
| `locationRevoke()` | POST /location/revoke | — | `{revoked:true}` | 无 | M:2568-2582 |
| `deviceStatus(_:)` | POST /device/status | device_name, platform, app_state, battery_percent, charging, captured_at | device 快照 | 无 | M:2266-2295、M:1145-1157 |
| `deviceActivity(_:)` | POST /device/activity | consent（必须 true）、app_id、app_label、display_title、category、privacy_mode、music_playing、music_source、app_state、captured_at | activity 快照 | 无 | M:2297-2346、M:969-990 |
| `telemetry(_:)` | POST /telemetry | captured_at、measurements[{type,value,unit,captured_at,label}]、events[]、activity{}、source | telemetry 快照 | 无 | M:2511-2525、M:1159-1205 |
| `screenHeartbeat(_:)` | POST /screen/heartbeat | streaming、client_id | screen 状态（available/streaming/online/client_id/age_seconds） | 无 | M:2527-2544、M:1101-1114 |
| `sessionClose()` | POST /session/close | —（服务端不读 revoke_refresh） | `{closed:true}` | 无 | M:2584-2593 |
| `roomPrepare()` | POST /room/prepare | — | `{ready:bool}` | 无（服务端不读 request_id，M:1871-1890） | M:1871-1890 |
| `roomCreate(_:)` | POST /room/create | mode∈{call,watch,work,novel}（非法值静默降级为 call）、client、**request_id** | url/mode/expires_at/request_id/execution_path/capability/state/effect/operation_id/receipt_ref | `request_id` | M:1526-1597、T:260-313 |
| `roomInvite(_:)` | POST /room/invite | **request_id**、expires_in_seconds（60–3600） | 透传 invitation + request_id | `request_id`（必填） | M:1599-1647、T:260-263 |
| `roomJoin(_:)` | POST /room/join | invitation_id、**request_id**、client | 透传 joined + request_id | `request_id`（必填） | M:1649-1704、T:260-263 |
| `gameRoomCreate(_:)` | POST /game/room/create | **request_id**、game_type | 原生结果透传；M38 补全 7 字段（`url`/`room_url`/`room_id`/`game_type`/`engine`/`reused_room`/`switched_game`/`uncertain`，全可选，`resolvedUrl` 优先 `url`） | `request_id`（必填） | M:1761-1817、T:52/260-263 |

> 幂等语义（与 §6 一致）：服务端 `stable_retry` 以**同 request_id + 同 arguments** 复用同一 ExternalToolInvocation，响应里的 `operation_id`/`receipt_ref` 是**服务端生成的回执**，客户端不发送（T:303-313；官方检查脚本 C:135-144 用 `request_id` + `operation_id` 判断「是否同一次调用」）。`request_id` 正则 `[A-Za-z0-9][A-Za-z0-9._:-]{0,127}`（T:25、T:262）。

## 3.4 原生对局子服务（vendor native_extensions/game/server.py；M7 登记）

这不是移动网关路由，而是游戏插件自带的**原生对局子服务**（与移动网关同 origin、走 /api/native/*）。iOS 侧 DTO 在 `CompanionKit/Sources/CompanionKit/NativeGame*.swift`，传输在 `Network/NativeGameClient.swift`。

| 方法 | 路径 | Origin 校验 | 用途 | 证据 |
|---|---|---|---|---|
| GET | `/api/native/{ticket}/state` | 不校验 | 状态轮询（1.8s，网页 native.js:1377） | server.py:97、:189-193 |
| POST | `/api/native/{ticket}/action` | **校验** | 用户行动（键集精确匹配，多一键即 400） | server.py:98、:195-201；provider.py:1788-1908 |
| POST | `/api/native/{ticket}/rematch` | **校验** | 再来一局（同步返回新 ticket） | server.py:99、:203-219；provider.py:2023-2170 |
| GET | `/api/native/{ticket}/avatar` | 不校验 | 对方头像原始字节 | server.py:100、:221-241 |

**信封**：`{"status":"ok","data":…}` / `{"status":"error","message":"<错误码>"}` + 非 2xx（server.py:749-751、:651-689）。**不是**网关的 `{ok,data,message,code,uncertain}`，故 iOS 用独立 `NativeGameEnvelope<T>`，不复用 `Envelope<T>`。失败时 message 就是错误码（`NativeGameError` 一律 HTTP 400），客户端按 message 分支（`NativeGameError` 类型）；404/405 仍走 `GatewayError.endpointUnavailable`，410 走 `httpStatus`。

**ticket**：`secrets.token_urlsafe(32)` = 43 字符 URL-safe；服务端只存 sha256（provider.py:1659-1662、:1702）。新局/rematch 都换 ticket，旧 ticket 就地重绑（provider.py:2137-2141）。

### 3.4.1 各棋种 action（provider.py:1793-1807 映射；键集精确）

| game_type | action 与参数 | 说明/证据 |
|---|---|---|
| `tictactoe` | `move{row:0-2,column:0-2}` | provider.py:1818-1836；M4 已实现 |
| `gomoku` | `move{row:0-14,column:0-14}` | provider.py:1818-1825；棋盘 15×15、黑=1 白=2（gomoku.py:8-11） |
| `pig_dice` | `roll{method?:"table"\|"cup"}`、`hold` | provider.py:1872-1877；缺省 method=table |
| `blackjack` | `hit`、`stand` | provider.py:1905-1906；无参数 |
| `turtle_soup` | `hint`、`give_up` | provider.py:1798、:1905-1906；追加/提问走聊天 Bot 工具 |
| `draw_guess` | `strokes{strokes}`/`undo`/`clear`/`bot_guess{image_data_url}`（仅 drawer）、`guess{guess}`（仅 guesser）、`give_up` | provider.py:1812-1816、:1885-1904；笔画 {color:#rrggbb,width:1..32,points:[[x,y]] 0..1} |
| `xiangqi` | `move{from_row,from_column,to_row,to_column}` | **不做**：引擎不可用返回 `game_xiangqi_engine_unavailable`（provider.py:1770-1774） |

### 3.4.2 rematch

- body 可为 `{}`，可选 `force`/`difficulty`(easy|normal|hard)/`human_side`(gomoku black|white)（provider.py:2033-2063）；其它键忽略。
- 返回 `{rematched, previous_game_id, ticket, room_url, game, result, partner, expires_at}`（provider.py:2149-2158）；用返回的 **新 ticket** 重建 `GameRoomLink`（`replacingCode`）继续轮询。
- 旧局仍在 active 且未 force → 400 `game_still_active`；旧局同时被置 closed。
- **没有 rematch_pending**：native v2 的 game.status 只有 active/finished/closed（provider.py:1158/1218/1273），rematch_pending 属旧房流程（§4.3 见 `docs/12`）。

### 3.4.3 错误码（message 字符串，HTTP 400）

`invalid_game_arguments` / `game_illegal_move` / `game_not_active` / `game_still_active` / `game_turn_limit` / `game_drawer_only` / `game_guesser_only` / `game_<kind>_disabled` / `game_web_link_expired` / `game_web_link_invalid` / `game_xiangqi_engine_unavailable` / `game_not_found`。403「房间来源校验失败」与 404「对局链接无效」是中文文案，不是错误码。

## 4. WebSocket（7.5.7 只有房间 WS）

| 项 | 房间通道 | 事件通道 |
|---|---|---|
| 路径 | `GET /ws?ticket=<ticket>`；ticket 从 `/room/create` 返回 roomUrl 的 `/join/<ticket>` 段提取（`/room/`、`/native/`、`/join/` 前缀均映射到 `/ws`） | **7.5.7 不存在**（只有 `GET /ws`；事件通道仅 V2 预留，不建立） |
| 握手头 | `Origin`、`X-Together-Native-Client: ios-v1` | 双鉴权头 |
| 首帧 | 等 `ready` 帧（**10s 超时**），取 `room.id` / `resume_token` | — |
| 续接 | 断线用 `?resume=<resume_token>` | 无续接，重连后重新订阅 |
| 心跳 | 业务 ping **25s** | 同上 |
| 退避 | 上层状态机重建连接 | 2s 起指数退避至 **30s**，±25% 抖动 |
| 承载 | `audio_utterance`、`call_frame`、播放同步、房间事件 | presence、服务端推送 |
| 背压 | 发送队列上限 32 帧，超限丢**最旧音频帧**并记诊断 | 不排队，立即重连 |

## 4.1 一起看 / 一起读 帧（M11 首段，2026-12-07）

> 出处（D8）：Android `core/network/TogetherSocketClient.kt`（`buildPlayerStatePayload` :1018-1045、下行 :880-889、`sendNovelProgress` :486-501、`sendNovelChapterRequest` :470-484）、`core/network/NovelProtocolModels.kt` :36-120；vendor `astrbot_host/native_extensions/together/rooms_methods.py:396-397`。iOS 落点 `CompanionKit/Sources/CompanionKit/Together/`（纯 Foundation，R4）。

| 方向 | type | 关键字段 | 说明 |
|---|---|---|---|
| ↑ | `player_state` | `event` ∈ play/pause/seeked/ended/loaded；`state{paused,currentTimeSeconds,durationSeconds,title,source,playbackRate}` | 一起看本端上报（毫秒→秒在客户端换算） |
| ↓ | `playback_sync` / `sync` / `watch_sync` | `is_playing`+`position_ms` 或 `paused`+`currentTimeSeconds`；`durationSeconds`/`duration_ms`；`title`/`media_title` | 远端播放态；<2s 漂移只改播放态不 seek |
| ↓ | `novel_library` | `books[{id,title,author,chapter_count}]` | 一起读书库 |
| ↓ | `novel_chapter` | `book{id,title}`、`chapter{title,chapter_index,paragraphs[]}`、`chapters[]`、`state{}` | 单章正文 + 目录 + 进度；目录可混排标题字符串与章节对象，字符串的索引取数组位置；总章数至少为目录长度，无目录时仍读取 book.chapter_count |
| ↑ | `novel_library_request` | 仅 `type` | 共读握手成功、重连成功或手动刷新时请求在线书库 |
| ↑ | `novel_open` | `book_id`、`chapter_index`、可选 `navigation_sequence` | 选择在线书（包括从续读章节打开）；断线时保留当前书 |
| ↑ | `novel_chapter_request` | `book_id`、`chapter_index`、可选 `navigation_sequence` | 请求章节 |
| ↑↓ | `novel_progress` / `novel_state` | `book_id`、`chapter_index`、`paragraph_index`；上行可选 `progress_sequence` | 一起读进度同步；下行缺少合法章号时不移动读者，缺少段号时取章节开头 |
| ↑ | `set_mode` / `ping` / `interrupt` | `mode` | 与通话共用控制帧 |
| ↓ | `media_ready` | `url`、`audio_url`、`title`、`duration`、`source`、`resume_time`、`quality_label` | 媒体就绪帧（M25 补登）：字段逐字对齐 Android `TogetherSocketClient.kt:800-837`，缺字段取空/0 不丢帧；`quality_label` 是服务端原样下发的标签（vendor `together/media_methods.py:261`、`rooms_methods.py:405`，文案源 `together/media.py:138 BILIBILI_QUALITY_LABELS`），**客户端不做本地映射**；同帧还会派生一条 `playback_sync`（`resume_time*1000` → `position_ms`） |
| ↓ | `mode` / `notice` / `media_error` / `pong` / `hangup` | `mode`、`message`、`code`、`ts` | 通用房间事件；未知 type 静默忽略（R6） |

`mode=work` 不承载上述业务帧：建房返回的 room URL 直接在 `WKWebView` 同源打开（工作协同页由服务端前端渲染），iOS 只做加载/失败态与关闭清理；Android `WorkRoomWebEnhancer.kt` 是视觉补丁脚本（CSS + 角色名替换），不属于房间协议，本轮不复刻（D8）。

## 4.2 地图页与 JS 桥（M12a 登记 + M12b 原生面板）

> 证据来自取证文档 .dsh-switchman/research/m12-map-contracts.md（下称取证）；Android 侧行号是它的复现结果。网页源码（PC map_companion 插件）不在任一仓内，页面侧真实调用集与分支条件**未确认**（取证末节 1-3）。

| 项 | 契约（逐字） | 证据 |
|---|---|---|
| 页面 URL | {base}/map/?token=<urlencoded>&embed=android&theme=<light|dark>；base 去尾斜杠；查询串只有 token/embed/theme；base 或 token 缺失即不加载 | SafeWebViewResourceInterceptor.kt:183-192；CompanionRepositoryImpl.kt:462-471 |
| 同源限制 | trustedOrigin = extractOrigin(finalUrl)，非 http(s)/非同源跳转一律拦截 | RetainedMapWebViewHost.kt:599-600, 1099-1112 |
| 加载前 cookie 预置 | 对 $base/map/?token=... 发 HEAD，带 Authorization: Bearer <session token> 与 X-Companion-Mobile-Token: <token>；405 回退 GET /map/health；无 Set-Cookie 时合成 mc_map_sid=<token>（beta.5 改名；URL 拼接对 /map 幂等，base 已含 /map 时不会再拼出 /map/map/）; Path=/map; SameSite=Lax[/; Secure] | CompanionRepositoryImpl.kt:473-518 |
| 桥方法名（13） | onMapReady / onViewChanged / onCoBuildEvent / onRoomUpdated / triggerHaptic / saveOrSharePostcard / savePostcardPng / openNativePrivacy / openNativeRadar / openNativeSubView / requestLocationSync / openQuickChat / openExternalNavigation；Android 14 个 @JavascriptInterface，onMapReady 两个重载合并为 1 个名字 | CompanionAndroidBridge.kt:257-423 |
| 消息通道 | WebMessageListener 通道名 CompanionAndroidChannel（action：map_ready/view_changed/open_sub_view/request_location_sync/cobuild_event/haptic） | RetainedMapWebViewHost.kt:815-879, 1224 |
| 返回值语义 | 全部 void，无回执；原生切主线程处理 | CompanionAndroidBridge.kt:259-388 |
| native→web | __MC_SWITCH_VIEW__ / __MC_SWITCH_RENDER_MODE__(2d|3d|voxel) / __MC_ON_NATIVE_EVENT__(type,data)+CustomEvent mc:native-push；type 正则 ^[a-z0-9_]{1,48}$；生命周期 __MC_PAUSE_WEBGL__/__MC_RESUME_WEBGL__/__MC_TRIM_GPU_CACHE__；就绪探针 __MC_READY__===true | RetainedMapWebViewHost.kt:409-437, 201-207 |
| M12b 明信片（saveOrSharePostcard / savePostcardPng） | 入参 dataUrl + title；解码 data URL（上限 12,000,000 个 base64 字符；jpeg/jpg→jpg、webp→webp、其余按 png）→ 存相册 `Pictures/CompanionSpace`；失败回退 cache 分享（保留最近 4 个文件）；savePostcardPng 是纯别名；反馈文案「明信片图片格式暂不支持保存」/「明信片已保存到相册「CompanionSpace」」/「保存明信片失败，请检查存储空间」；文件名 = 清洗(title) 截 40 → 兜底 companion_postcard → `{title}_{毫秒}.{ext}` | CompanionAndroidBridge.kt:42-67, 186-193, 317-353 |
| M12b 子面板（openNativePrivacy / openNativeRadar / openNativeSubView） | target 白名单（大小写不敏感）：PRIVACY_PLACES / INDOOR_STAGE / LOCAL_RADAR / TODAY_TRAIL，未知 target 忽略；PRIVACY_PLACES → 隐私面板「位置隐私与常用地点」；INDOOR_STAGE → 切室内；LOCAL_RADAR / TODAY_TRAIL → 原生双城卡片子视图「附近地点雷达」/「今日足迹与进出记录」 | CompanionAndroidBridge.kt:77-85, 355-369；MapStageViewModel.kt:513-543；MapStageScreen.kt:748-813；LocalCompanionRadarCard.kt:267-278；DualCityFallbackCanvas.kt:747 |
| M12c 室内 2D 数据来源 | **不走 JS 桥**：13 个桥方法 + CompanionAndroidChannel 均无室内布局入参；室内布局由 HTTP 端点 /map/api/bootstrap（indoor_spaces/floors/furniture/world）与 /map/api/state（indoor_floors）取回，写入 state.indoorSpaces。iOS 已接真实数据源（M12c）：`IndoorSpaceModels.swift` 解析 bootstrap/state 的 `indoor_spaces`（space_id/viewbox/backdrop_mode/render_mode/layout_rev/floors/rooms；rooms 含 x/y/w/h/bounds/door/doorways/windows/furniture/role_anchor/user_anchor/anchor）。口径陷阱：`anchor` 固定按 640x440 归一化，viewbox ≠ 640x440 时**不得**当百分比，必须用 x/y/w/h ÷ viewbox；`viewbox` 是字符串（"minX minY width height" 或两数）。mobile-bundle 的 `indoor_summary` 恒 null，**不得**用作数据源；无数据 → 空态「暂无室内平面图数据」，不伪造房间 | GatewayApiClient.kt:1080-1096、1701-1740、1870-2050；MapStageViewModel.kt:673,707；IndoorFloorplanCanvas.kt:83-154 |
| M18 三块只读面板数据源（雷达 / 今日足迹 / 隐私） | **无新端点、无新写调用**：① 雷达——服务端不存在 radar 端点，App 侧用 bootstrap/state 的 `sync_fields.nodes[]`（`x_pct/y_pct/fog_state/is_home/is_current/lat/lng`）+ `presence.current_lat/lng` 作中心，喂既有 MapRadarMath（距离/方位/量程/刻度不改；nodes 无半径字段 ⇒ `isInside` 恒 false，不显示「在范围内」）；② 今日足迹——唯一数据 = state 的 `user_live_context.user_trail`（owner-private 环形缓冲 ≤120 点；回包超 120 点按 ts 升序保留最近 120 点），点字段 `{lat,lng,ts,coord_system,[mode],[accuracy_m],[motion_state]}`，上游已逐点归一 wgs84；③ 隐私——唯一数据 = `user_live_context.privacy`（`scope`=`owner_private_only` / `strip_in_group` / `address_precision`），**全仓无隐私写 API** ⇒ 只读展示、不做保存按钮、不显示「已保存」。端点 V2-only（7.5.7 404/405 → 中文空态，不弹错、不写能力位）；空数组/nil 一律空态，不画假点/假轨迹 | core/services/state_snapshot.py:344-463,689,790；core/world_models.py:1276-1277；core/services/user_device_sync.py:597,657,665,1212,1419,1423-1427,1464-1486 |
| M12b 快捷聊天（openQuickChat） | 入参 context JSON（place_name/landmark_name/name/title→截 64；landmark_id/place_id/id→截 64；kind/source/type 默认 landmark→截 32；prompt/message/text/hint/summary→截 200；sync_to_qq/push_to_qq/syncToQq 布尔；原串保留前 1024）；Android 打开原生场景聊天气泡并走 /map/api/scene/chat | CompanionAndroidBridge.kt:126-148, 379-383；MapStageViewModel.kt:323-349；MapStageScreen.kt:826-897 |
| M12b native→web 真实调用点 | 顶部「地图/场景/室内」三段主动调 `__MC_SWITCH_VIEW__(map|scene|indoor)`；网页 onViewChanged → 归一化视图名后回写原生选中段；normalize 只认 map/scene/indoor（别名/大小写） | MapStageScreen.kt:329-343；MapStageViewModel.kt:480-489；RetainedMapWebViewHost.kt:413-421 |
| iOS 落点 | CompanionKit/Sources/CompanionKit/Map/MapProtocol.swift（URL/13 方法/入站解析/cookie 预置/JS 脚本）+ Map/MapNativePanels.swift（M12b：子面板 target 白名单/视图名归一/明信片解码与文件名/快捷聊天参数）+ CompanionApp/Map/（WKWebView 宿主 + MapPanels.swift 子面板容器/相册写入与系统分享） | 本仓 M12a + M12b |

协议侧与 Android 的差异（如实登记，不写「已对齐」）：

- iOS 用 WKScriptMessageHandler 单通道 + JS shim 把 13 个方法打包为 {method,args}（本仓自建形态，Android 没有）；同时接受 CompanionAndroidChannel 的 {action} 原文。
- cookie 预置由 App 层用 URLSession 执行 HEAD，解析 Set-Cookie 后写入 WKWebsiteDataStore.default().httpCookieStore；SameSite=Lax 在 WKWebView 是否被接受未验证（取证未确认 10）。
- 地图页是否按 UA / embed=android / theme 分支未确认（取证未确认 3）；iOS 使用系统 WKWebView 默认 UA（不覆盖）。
- 子面板（地点/隐私/雷达）与室内 2D 是原生界面，不在网页内（证据：`MapStageScreen.kt:748-813`、`MapStageViewModel.kt:513-543`）。M12b 已落全部 bridge 入口与子面板容器，但 iOS 侧有**如实差异**（不写「已对齐」）：
  - 相册写入只申请 add-only（`NSPhotoLibraryAddUsageDescription`），无法创建 Android 的 `Pictures/CompanionSpace` 自定义相簿；
  - `UIActivityViewController` 没有公开 subject API，Android 的 `EXTRA_TITLE` 不传；
  - 快捷聊天端点**存在**（服务端 `map/transport/http_router.py:127` 注册 `_r("/scene/chat","POST","scene_chat")`），iOS 侧无等价页面、尚未接入，只解析参数并弹只读面板（面板明写「无等价实现，仅记录参数」）；
  - 室内 2D 原生画布（`IndoorFloorplanCanvas.kt`）未移植，`INDOOR_STAGE` 只请求网页切 indoor；
  - 隐私 / 雷达 / 今日足迹面板当前是容器占位（内容标「占位，M12b 后续填充」与「未接入」），未接上游数据源，不虚构数据。

## 5. 音频帧格式（不是 WebRTC）

> 2026-12-07 M10 按 vendor + Android 实测修正（此前 `audio_utterance` 的键名快照写的是 `audio`/`mime_type`/`sample_rate`，实测不符）。`docs/spec/` 快照不改，本节以 vendor/实测为准。

```
上行：AVAudioEngine 采集 → AVAudioConverter 转 16kHz/mono/Int16（40ms = 640 样本）
      → 加 44 字节 WAV 头 → Base64
      → {"type":"audio_utterance","data":"<b64 wav>","mime":"audio/wav",
         "utterance_id":"...","client_local_time":"...","client_timezone":"..."}
      → 可选附同一对象的 "frame":"data:image/jpeg;base64,..."（相机快照，data URL）
下行：{"type":"audio","data":"<b64>","mime":"audio/wav|audio/mpeg|...",
      "text":"...","display_text":"...","source":"..."}
      （别名 audio_chunk / tts_audio / companion_audio；
        另有 tts_fallback{text,display_text,language} 与 stop_audio；language 用于本地 TTS 兜底选语言）
      → 裸 PCM 走 AVAudioPlayerNode（默认 24kHz）；压缩音频走 AVAudioPlayer
视频：相机抓帧 → JPEG（长边 720，质量 0.72；5s 周期 call_frame，2s 缓存帧另随 audio_utterance.frame 上行）
      → {"type":"call_frame","active":true,"image":"data:image/jpeg;base64,<b64>"}
      → 服务端只做多模态理解，**不是连续视频流**
```

证据：vendor `astrbot_host/native_extensions/together/rooms_methods.py:781-807`（上行）与 `:533-579`（call_state/call_frame/activity/idle）；下行 `activity_methods.py:1082`、`:1054`（tts_fallback）；Android `TogetherSocketClient.kt:955-985`、`:686-720`。iOS 落点 `CompanionKit/Sources/CompanionKit/CallModels.swift`。

- 会话：`AVAudioSession` `.playAndRecord` + mode `.voiceChat`（系统 AEC/AGC），`allowsBluetooth`。
- 打断（barge-in）：`AVAudioPlayerNode.stop()/reset()` 立即截断。
- 后台：`UIBackgroundModes: audio`；锁屏继续；WS 可能被挂起 → 需降级策略（见 05）。

## 6. 幂等键（重试必须复用，不可每次新生成）

| 键 | 用于 | 生成时机 |
|---|---|---|
| `request_id` | 建房、游戏房间 | outbox 入队时 |
| `event_id` | 行程事件 | 入队时 |
| `idempotency_key` | 动态/照片 | 入队时 |
| `device_id` | 全生命周期 | 首次配对，永久 |

客户端语义（P1）：

- **载体**：`OutboxItem.idempotencyKey` 在**入队时**生成一次，重试全程复用（`let` 字段；测试 `retryKeepsIdempotencyKeyAndBacksOff`）；发送时写入**请求体的协议字段**，字段名由 `Endpoints.idempotencyKeyField(forPath:)` 决定 —— `request_id`（`/room/prepare` `/room/create` `/room/join` `/game/room/create`）、`event_id`（`/travel/event`）、`idempotency_key`（其它写：动态/照片）。**HTTP 头不是载体**；断言方式见 `08-testing.md` §3.2。
- **重试**：指数退避 30s 起 ×2、±25% 抖动、12 次上限；401 → `AuthCoordinator` 单飞刷新后**同一条目、同一幂等键**重试一次；drain 有重入守卫（并发调用返回 busy，不重复发送）；时钟/抖动可注入，测试不真实等待。
- **404/405 分层**（比「一律静默降级」更细，拼接规则见 §1）：

| 情形 | 行为 |
|---|---|
| V1 端点（`availableOnV752` 且非 `/map/*`）首次 404/405 | 换旧前缀 `/astrbot_plugin_reality_companion/mobile` **重试一次** |
| 换旧前缀后仍 404/405 | `GatewayError.configurationMismatch(path:)` → Outbox 置 **`.failed`** 并**保留条目**（baseURL 前缀配错，不得静默丢写） |
| 仅 V2-only 端点 404/405 | `GatewayError.endpointUnavailable` → 静默降级，Outbox 置 `.unsupported`，不重试 |
| `ok:false` + HTTP **409** + `uncertain:true`（真实形态） | `GatewayError.uncertain`（`isRetryable == true`）→ Outbox **用同一幂等键、同一参数原样重试**（指数退避，不改 request_id/不重建）；不是 `.needsReview` 终态（docs/12 §6；`ok:true+uncertain` 从不出现） |
| 其它非 2xx 带信封 | `GatewayError.httpFailure(httpStatus:failure:)`，同时保留状态码与 code/message/uncertain |

> 测试守着：`v2OnlyEndpointNotFoundDegradesSilently` / `v1NotFoundRetriesLegacyPrefixOnce` / `v1NotFoundAfterLegacyRetryIsConfigurationMismatch` / `uncertainSuccessIsNotSuccess` / `uncertainWriteIsKeptForReview` / `concurrentDrainsDoNotDuplicateSends`。

## 7. 协议变更流程（任何端点/字段/鉴权变化都走这条）

1. **取证**：从服务端源码或真实抓包确认新行为；不凭猜测。证据写进 `spec/`？**不**——spec 是快照，写进 `docs/07-decisions/` 或 `04` 的变更记录。
2. **改 `04`**：本文件 §3 登记端点、§2 登记鉴权、降级矩阵补行。
3. **改 DTO 与测试**：`Protocol/DTOs/` + 解码测试 + 降级测试（404/405/409/429/401）。
4. **同步 UI 影响**：若降级导致某功能不可用，改 `05-feature-matrix.md` 的可行性/状态列。
5. **ADR**：若推翻既有决策（如"必须支持 V2 才能扫码"），写 ADR 并在 `07-decisions/README.md` 登记。

> 反向禁止：**先改代码后补文档**。协议是 iOS 端最大返工源，先改文档能逼出边界情况。

## 8. 变更本文件的触发条件

任何端点增删改、请求/响应字段变化、鉴权头/令牌格式变化、超时/重试参数变化、WS 帧类型变化、服务端版本升级（如 v7.6 补齐 `/auth/*`）。

## §3.2 补充（M33）：POST /health/snapshot

| 项 | 值 |
|---|---|
| 方法 / 路径 | POST /health/snapshot（V2-only：Endpoints.healthSnapshot.availableOnV752 == false） |
| 鉴权 | 与其它写端点一致（Authorization: Bearer + X-Companion-Mobile-Token） |
| 请求体 | {request_id, source: apple_health, captured_at: <Unix 秒>, timezone: "Asia/Shanghai", days:[{date:"YYYY-MM-DD", sleep:{in_bed_min,asleep_min,deep_min,rem_min,awake_count,bedtime,waketime}, resting_hr, hrv_sdnn_ms, steps, active_energy_kcal, workouts:[{type,start,duration_min,energy_kcal,distance_m}]}]}（契约真源 13-healthkit-bridge.md §3） |
| 幂等 | request_id 在**请求体**（§6）；Endpoints.idempotencyKeyField("/health/snapshot") == "request_id" |
| 降级 | 7.5.7 **没有该路由**（vendor/.../reality/mobile_gateway.py:2683 的 canonical_routes 无此路径，全仓 grep 0 命中）→ 404/405 → GatewayError.endpointUnavailable → 静默降级；客户端只本地留存待发快照，不得声称已上报、不永久重试 |
| 响应 | 沿用信封；data 按全可选解码（accepted/days_written/days_rejected/deduplicated/received_at），字段缺失不算失败 |
| 契约冲突（待与插件作者定） | vendor APPLE_HEALTH_BRIDGE_20261207.md 与 docs/13 三处不一致：source 白名单 ["healthkit"] vs apple_health、workout duration_sec vs duration_min、顶层必填 schema_version:1。**本轮按 docs/13 实现**，未擅自采信 vendor 草案 |

## §3.3 补充（M34）：App 层图片鉴权与健康上报触发

| 项 | 结论 | 证据 |
|---|---|---|
| 图片 Bearer 鉴权（客户端行为） | App 层唯一加载器把相对/绝对资源解析为绝对 URL；仅同源（scheme+host+默认端口归一）追加 Authorization: Bearer 与 X-Companion-Mobile-Token；跨源绝不带令牌；缓存键=绝对 URL；401/403、404、408/429/5xx、其它四类失败落中文降级 | GatewayImageAuthInterceptor.kt:8-38、GatewayApiClient.kt:2197-2213、CompanionAvatar.kt:56-85 |
| 健康上报触发 | iOS 无 WorkManager：按上游 30 分钟周期（HealthTelemetryWorker.kt:43-62）降级为「App 前台 + 30 分钟节流」，退后台不联网；无上游证据的 UI 按钮不新增 | HealthTelemetryWorker.kt:43-62、HealthTelemetryRepositoryImpl.kt:75-88、MainActivity.kt:230、HomeViewModel.kt:370/407/620 |
| 上报端点 | 仍按 docs/13 §3 的 POST /health/snapshot（7.5.7 404/405 → 静默降级、仅本地留存）；不用 /telemetry 冒充（两者契约不同） | docs/13 §3/§9；§3.2 上表 |

## §3.2 补充（M35）：V2-only 端点的调用与降级口径

| 端点 | 客户端方法 | 幂等键（请求体字段） | 404/405 降级返回 |
|---|---|---|---|
| `POST /moment` | `GatewayClient.uploadMoment(_:idempotencyKey:)` | `idempotency_key` | `MomentUploadResult.makeSavedLocalOnly`（仅本地留存 · 未同步） |
| `POST /travel/event` | `sendTravelEvent(_:)` | `event_id`（无独立字段） | `accepted=false` + `event_id` 回显 + `serverUnsupported=true` |
| `POST /travel/plan` | `createTravelPlan` / `updateTravelPlan` | `idempotency_key` | 本地 plan 原样回显（未同步） |
| `GET /travel/plan` | `listTravelPlan()` | 无 | `nil` |
| `DELETE /travel/plan` | `deleteTravelPlan(planID:)` | 无（query `plan_id`） | `true` |
| `POST /device/life-signals` | `postDeviceLifeSignals(_:)` | 无（批量快照） | `accepted=false, count=0` |
| `GET /companion/presence` | `fetchCompanionPresence()` | 无 | 本地合成 presence（`source="fallback"`） |

规则：能力位已标不支持时**不发请求**；404/405 ⇒ 写能力位 + 降级成功（不弹错、不重试、不换旧前缀）。
能力位口径与降级矩阵见 [15-v2-capability-gating.md](15-v2-capability-gating.md)。

## §3.2 M37 订正（2026-12-08）：健康快照字段与探测判定

以插件契约为准（docs/14 §6.5），订正 M33 的旧草案口径：

| 项 | M33（已废弃） | M37（现行） |
|---|---|---|
| `source` | `apple_health` | `healthkit`（白名单唯一值，其他 422） |
| workout 时长 | `duration_min`（分钟） | `duration_sec`（整数秒，1–86400） |
| 顶层版本 | 无 | 必填 `schema_version: 1` |
| 必填时间字段 | 缺 | `timezone`（IANA）+ `captured_at`（epoch 秒，`[now-30d, now+10min]`） |
| 响应 | `days_rejected: Int`、`deduplicated: Int` | `days_rejected: [{date, reason}]`、`deduplicated: Bool` |

探测判定（覆盖 §6.4 的旧表述）：404/405 非 JSON ⇒ `.unsupportedEndpoint`；401/403/422 ⇒ `.available`（证明路由在）；200 ⇒ `.available` + 诊断；网络错误 ⇒ 不改判。端点登记 `GatewayEndpoint("/health/snapshot", availableOnV752: false)`，404/405 不换旧前缀、落 `.unsupported`、静默降级（见 docs/15 §7.7）。

## §3.2 补充（M38）：协议与服务端能力位对齐（2026-12-08）

> 上游取证：最新 main `/tmp/ca-latest` `core/preferences/ServerCapabilities.kt:118-201`、`core/model/GatewayModels.kt:43/116/191-209/680-700/724-740`；旧快照 `/tmp/companion_android` 仍有 `explicitV1Pure`。

| 项 | iOS 模型 | 语义 |
|---|---|---|
| `/status` 顶层 `features` | `StatusData.features: GatewayFeatures?` | 11 键与 `/health.features` 共用同一类型（`HealthFeatures` 为 typealias 兼容旧名）；缺省 nil，不覆盖既有能力位 |
| `games.providers` + 三流推断 | `GamesStatus.providers`、`ServerCapabilities.gamesAvailable/availableGames/gameProviders` | `gamesAvailable = (ready || available) && 非空 enabled&&resolvedID`；providers = 声明项（trim）+ 每局 `engine` → `native_v2:` 前缀 → `external_plugin` |
| `GameDescriptor`（`GatewayModels.kt:191-209`） | `StatusModels.swift` | 上游 17 键全建模（原有 5 + 新增 `type`/`id`/`name`/`title`/`icon`/`category`/`tags`/`engine`/`source`/`min_players`/`max_players`/`supports_lite_ui`），另加 `resolvedID`/`resolvedTitle`；缺键不影响解码 |
| `/game/room/create` 响应（`GatewayModels.kt:724`） | `RoomCreateResponse` | 7 字段全可选（`url`/`room_url`/`room_id`/`game_type`/`engine`/`reused_room`/`switched_game`/`uncertain`），`resolvedUrl` 先 `url` 后 `room_url` |
| `POST /game/room/{room_id}/rematch`（`GatewayModels.kt:680` 区域） | `GameRoomRematchRequest` | **仅 DTO**（`game_type` + `request_id`，snake_case 逐字）；端点登记/404 回落/编排属 M40，本批不发请求 |
| `MomentUploadResult` 别名 | `V2CapabilityModels.swift` | 契约键 `pinned_to_map`/`map_pin_id` 优先，兼容上游旧键 `pinned`/`pin_id`（自定义 `init(from:)`） |
| v1-pure blanket | `ServerCapabilityCache.swift` | **删除**（见 docs/15 §7.8）：不再因 `api_version=1.0` 关能力位；只认显式 false / 运行时 404/405 |

## 9. M39 网络与鉴权自愈增量（2026-12-08）

### 9.1 地图聚合端点 `GET /map/api/mobile-bundle`（V2-only）

| 项 | 值 | 降级/失败语义 |
|---|---|---|
| 路径 | `/map/api/mobile-bundle` | 旧 map_companion 后端无此端点 |
| 查询 | `?lite=1`（轻量，不带 bootstrap）/ `?include_bootstrap=1|0` | 有缓存且含 bootstrap → `include_bootstrap=0` |
| 缓存头 | 请求 `If-None-Match: <etag>`；响应 `ETag` 或 body `revision/etag` | ETag 归一：无引号补成 `"rev"` |
| 304 | **零解析**直接返回上次解码的 scene（不计解码次数） | 304 但无缓存条目 → `GatewayError.decoding` |
| 2xx | 单 RTT 取代 `/map/api/scene`+`/map/api/state`+`/map/api/bootstrap` 三次串行 | 2xx 但无聚合哨兵键 → 判旧后端并降级 |
| 404/405/501 | 标记该主机不支持，**并发**降级三条老端点后合并 | scene 必填；state/bootstrap 尽力而为 |
| 401 | 抛 `GatewayError.httpStatus(401)` 交 `AuthCoordinator` 续签 | 不在传输层吞掉 |

实现：`CompanionKit/Sources/CompanionKit/Map/MapBundleModels.swift`（DTO/解码/请求计划/合并）、
`CompanionKit/Sources/CompanionKit/Network/MapBundleService.swift`（actor：ETag 缓存 + 并发降级 + 统计）。
测试锚点：304 命中「请求 2 次 / 解码 1 次」、旧后端「首轮 4 请求（1 聚合 + 3 老）→ 次轮仅 3 老」。

### 9.2 多端点换网竞速（局域网优先）

| 项 | 值 |
|---|---|
| LAN 先行窗口 | `LAN_HEAD_START_DELAY_MS = 150`（`EndpointFailoverPolicy.defaultLanHeadStartDelay`） |
| 公网启动 | 仅当存在局域网候选时延迟 150ms；无 LAN 候选不延迟 |
| 合并 | actor + 共享 in-flight Task（并发换网只跑一次）；成功窗口 1.5s 内复用同一主线路 |
| LAN 判定 | 私网/回环/单标签主机（`LanDiscoveryHostFilter.isPrivateHost`，等价 `PrivateNetworkPolicy.isLanDirectUrl` 可移植子集） |

实现：`CompanionKit/Sources/CompanionKit/Network/EndpointFailover.swift`。

### 9.3 `/auth/refresh` 四码 → AUTH_EXPIRED 终态

| 刷新响应 | 映射 | 令牌 | 用户文案 |
|---|---|---|---|
| 401 / 403 | `AuthCoordinatorError.authExpired(.credentialsRevoked)` | **清空** | 配对凭证已失效或已被电脑端撤销，请重新扫码配对 |
| 404 / 405 / 410 | `.authExpired(.refreshEndpointMissing)` | **保留**（旧网关会话仍可能有效至过期，§2.2） | 配对凭证已失效或电脑端网关版本不匹配，请重新扫码配对 |
| 其它 4xx/5xx/传输 | `.refreshFailed`（可重试分类） | 清空 | — |

终态 `isTerminal == true`：上层回锁屏/配对页，**不得自动重试**（等价上游 `resolveAuthErrorTransition` :539-575）。

### 9.4 长驻地图 WebView 401 自愈 + JS 桥 `onAuthExpired()`

- 滑动窗口熔断：60s 窗口内最多 2 次恢复、两次间隔 ≥15s、单飞；页面就绪 / 显式强制重载 / 静默续签成功即归零（`MapAuthRecoveryTracker`）。
- 达阈值：明确提示「地图登录态反复失效，请退出配对后重新扫码」，不再自动重载。
- 续签：重跑 cookie 预置（Keychain 最新令牌）后重载一次，等价上游静默续签 + 强制重载。
- JS 桥：`window.CompanionAndroidBridge.onAuthExpired()` → native 自愈；地图桥方法 13 → **14**。

## M40 增量（2026-12-08）：原生 rematch / weather_code / error_code

| 端点 / 字段 | 位置 | 说明 |
|---|---|---|
| `POST /game/room/{room_id}/rematch` | `Endpoints.gameRoomRematch`（V2-only）、`GatewayClient.gameRoomRematch(roomID:request:)` | 路径由 `GameRematchPolicy.rematchPath(roomID:)` 拼接（含 URL 安全校验）；body = `game_type` + `request_id`，成功回 `RoomCreateResponse`（`RoomCreateResult`）。404/405 → `.endpointUnavailable` → 调用方回落 `POST /game/room/create`，**不弹错、不阻塞**；500/传输错误不回落。与 `POST /api/native/{ticket}/rematch`（NativeGameRematch）是两条链路。 |
| `weather_code` | `CompanionWeather.weatherCode`（`weather_code`） | WMO 码优先于文本 `condition`/`label`：0 晴 / 1-2 多云 / 3 阴 / 45,48 雾 / 51-57 毛毛雨 / 61-67 雨 / 71-77,85,86 雪 / 80-82 阵雨 / 95-99 雷暴；未知码回落文本，仍未知则「未知」（`WMOWeatherCode`）。 |
| `error_code` 优先 | `UserFacingErrorMapper.businessFailure(_:)` | 先按信封 `code` 家族（auth / rate_limit / unsupported / invalid / timeout / uncertain / not_found）映射，服务端没给码时按 message 关键词兜底；陌生码仍走 M14 通用「请求未被接受」，服务端 message 与 code 继续脱敏透传。 |

## M42 增量（2026-12-08）：presence 轮询节奏 / 深链棋盘 rematch

| 项 | 位置 | 说明 |
|---|---|---|
| `GET /companion/presence` 轮询 | `CompanionKit/Home/AtmospherePolling.swift` + `CompanionApp/Home/HomeView.swift` | **无协议变更、无新端点**：首页氛围条进入取一次，页面可见期间按 `AtmospherePollingPolicy`（默认 60s）复取；页面消失（`.task` 取消）即停，不泄漏 Task。失败静默保留上一次天气（不弹错），连续失败间隔退让 2×/4×/8× 封顶 300s（不缩短间隔 → 无重试风暴）；`/companion/presence` 404/405 仍走 V2 降级（fallback 无 weather → 保留旧值/不渲染），不写能力位。 |
| `POST /game/room/{room_id}/rematch`（深链入口） | `CompanionKit/Games/GameRematchEntry.swift` + `CompanionApp/Game/NativeGameBoardView.swift` | 深链/其他入口直接进棋盘页时没有大厅模型：用本机持久化房间记忆（`companion.game.lastRoomMemory.v1`，`GameRoomMemory`）恢复 rematch 能力，端点/请求体/404/405→建房回落全部复用 M40 口径；**无持久化 room_id 时如实禁用**（「本局不是从大厅进入，无法再来一局。」），不伪造可用。 |
| 测试 | `Tests/CompanionKitTests/M42LeftoverWiring.Tests.swift` | 13 条 / 2 套件；累计 **925 条 / 98 套件**。 |

## P1 beta.5 增量（2026-12-10）：/health.capabilities / 地图 cookie / presence_update / GeoPoint 短键

> 上游取证：/tmp/upstream-sync/android（v1.0.0-beta.5）core/model/GatewayModels.kt:42,279-282、core/preferences/ServerCapabilities.kt:118-137、data/repository/impl/CompanionRepositoryImpl.kt:262-278,631。

| 项 | 结论 | iOS 落点 |
|---|---|---|
| /health.capabilities | beta.5 起 /health 与 /status 一样带 capabilities（同一 GatewayCapabilities 类型）。解码一律 decodeIfPresent，缺失/类型不符只降级 nil，**不清零**已有能力位。 | StatusModels.swift 的 HealthResponse.capabilities: CapabilitySet?（逐键容错 init）+ CapabilitySet.mapProxy |
| 能力位并集 | /health 的 features 与 capabilities 取**并集**：任一侧 true ⇒ true；两侧都缺/都 false ⇒ 保留旧值（上游 updateFromHealth 口径；isV2 的 presence/refresh_token 判据也扩到 capabilities）。 | ServerCapabilityCache.update(fromHealth:) / isV2(_:) |
| 地图兜底 cookie | 合成 cookie 名 旧名 → **mc_map_sid**（Path=/map 不变）。 | MapProtocol.swift MapCookiePriming.synthesizedCookieName |
| 地图 URL 前缀幂等 | beta.4 服务端同时接受 /map/、/map 且可能带 X-Forwarded-Prefix；base 已含 /map 时旧实现会拼出 /map/map/ → 现先剥尾 /map 再拼，最终**最多一层 /map**（mapRootURL）。 | MapProtocol.swift MapPageURL.mapRootURL（build / healthRequest 共用） |
| presence_update 回写 | 收到 presence_update 且该 server **尚未 statusProbed** 时，按 effectiveMapAvailable = gating && serverHasMap 回写 mapAvailable；已探测过不覆盖；事件缺 map 键不动该位；按 serverURL 隔离。 | ServerCapabilityCache.applyPresenceUpdate(serverURL:mapAvailable:gating:) |
| GeoPoint 短键 | 同时接受 latitude/longitude 与 lat/lng（四组合；两套都缺 → nil 不崩）。显式 CodingKeys + 手写 init，**不用** .convertFromSnakeCase（R6）。 | V2CapabilityModels.swift GeoPoint |

> 诚实缺口：**App 层没有 WS 事件泵**（/events/ws 按 04 §3.2 是 V2-only、7.5.7 不存在；Transport/EventsSocket.swift 仍是计划路径），因此 presence_update 目前只有 Kit 层纯逻辑入口 applyPresenceUpdate，没有 App 调用方。接上事件泵时调用该方法即可，语义已在单测固定。

## P2 beta.5 增量（2026-12-10）：地图静默续签页面通知契约（iOS 等价实现）

> 上游取证：/tmp/upstream-sync/android（v1.0.0-beta.5）feature/map/RetainedMapWebViewHost.kt:105-170、418-436、740-755。
> **这是 iOS 等价实现，机制与 Android 不同**；页面侧事件名与上游同名，同一份地图前端无需按平台分支。

| 项 | 结论 | iOS 落点 |
|---|---|---|
| 通知机制 | Android：CookieManager.flush() + WebView.evaluateJavascript。iOS：WKHTTPCookieStore.setCookie（已 await）+ WKWebView.evaluateJavaScript。**不选自定义 scheme**：那需要 navigation 拦截，会与 allowedOrigin 同源策略纠缠，且页面必须配合跳转才生效。 | MapProtocol.swift 的 MapWebScript.authRefreshedScript() / authRefreshFailedScript()；MapStageModel 注入 |
| 成功信号 | 仅当「续签请求未抛错 + 服务端确实下发 Set-Cookie + 至少一个 cookie 通过域/路径/有效期校验」才注入 window.__MC_ON_AUTH_REFRESHED__() 并派发 companion:auth-refreshed，同时 reset 401 熔断计数。 | MapAuthRefreshGate.evaluate → .refreshed；MapAuthRecoveryTracker.onCompleted(resetCounterOnSuccess: true) |
| 失败信号 | 抛异常 / 空 cookie / 仅本地合成兜底 cookie（mc_map_sid=<刚被 401 拒绝的令牌>）/ cookie 域或路径不匹配或已过期 ⇒ 只注入 window.__MC_ON_AUTH_REFRESH_FAILED__() + companion:auth-refresh-failed，**不宣称成功、不 reset 熔断计数**。 | MapAuthRefreshGate.evaluate → .failed(reason:)；onCompleted(resetCounterOnSuccess: false) |
| 「有效 cookie」判据 | 比上游（只判字符串非空）更严：① HTTPCookie(properties:) 可构造（WKHTTPCookieStore 的解析权威）；② domain 覆盖网关 host；③ path 覆盖 /map（/ 或 /map 前缀）；④ 未过期；⑤ value 非空且无 CR/LF。 | CompanionKit/Map/MapAuthRefreshGate.swift 的 MapSessionCookieValidity（纯函数，单测固定） |
| 注入时机 | WKWebView 下最稳时机是主文档 didFinish：成功信号挂起由 .loaded 送达（注入先于 load 会落在旧文档）；失败信号对当前存活文档立即执行（无文档时 evaluateJavaScript 是无害空操作）。 | MapStageModel.pendingAuthNotification / deliverAuthNotification(_:) |

> 不做 Android 特有项：CookieManager.flush()（WKHTTPCookieStore 本身 async）、SafeWebViewResourceInterceptor、no-cache/ETag/Vary 转发细节（WKWebView 自带缓存协商）。
> 诚实缺口：地图前端是否实现 __MC_ON_AUTH_REFRESHED__ 钩子取决于网页资产版本，iOS 侧只保证事件契约与注入门槛；未真机对拍。

## M58 增量（2026-12-12）：上游 Android v1.0.0-beta.4–beta.6 与 CEP v1（7.6.0）全链路对齐

> 上游取证：`companion_android` `v1.0.0-beta.6`（`3f100af`）+ `astrbot_plugin_private_companion` `7.6.0`（`CEP_MOBILE_HUB_PROTOCOL.md`）+ `astrbot_plugin_map_companion` `1.0.0`。

| 项 | 契约与实现 | iOS 落点 |
|---|---|---|
| CEP v1 扩展目录 & 动作 RPC | `GET /extensions`（与 `/status.data.extensions` 同构）发现活跃网关扩展 / 外置游戏 / 媒体解析 / 动作；`POST /ext/{namespace}/{action}`（HTTP）与 `/events/ws` `ext_action` / `ext_action_result`（WS）双向调用 | `Endpoints.extensions` / `Endpoints.extAction`、`StatusModels.CEPExtensionCatalog`、`GatewayClient.fetchExtensions/invokeExtensionAction`、`EventsSocket.sendExtensionAction`、`WSEvent` |
| 7.6.0 外置游戏 `game_items` | 优先解码 `games.game_items`（完整对象数组），回落 `games`，并消费 `engine`/`provider_id` | `StatusModels.GamesStatus` |
| beta.4 弱网续签与精准多边形 | `RefreshRequest.retry_nonce` + `AuthSessionData.grace_retry`；67 顶点中国大陆 + 海南 + 港澳排除多边形（射线法，跨境零误偏） | `AuthModels.swift`、`CoordinateTransform.swift` |
| beta.6 安全边界与防重复计数 | `URLSessionTransport` 跨源重定向剥离 `Authorization`/`X-Companion-Mobile-Token`/`Cookie`；`RemoteEndpointPolicy` 拒绝十六进制/八进制/整型伪装 IPv4；`HealthAggregator` 扫描线重叠睡眠区间合并 | `HTTPTransport.swift`、`RemoteEndpointPolicy.swift`、`HealthSnapshotModels.swift` |
| beta.5/beta.6 地图与语音动态 | 零明文 Token 地图 URL（`MapPageURL.buildCookieAuthenticated`）+ 主 HTML `no-cache`；桥方法新增 `navigateToCottage`/`closeMapView`（16 方法）；实景地球顶栏可折叠定位状态药丸；接入 `POST /map/api/scene/chat`；`MomentUploadRequest` 增语音动态字段 | `MapProtocol.swift`、`MapStageModel.swift`、`MapStageView.swift`、`MapPanels.swift`、`V2CapabilityModels.swift` |

## M62–M66 增量（2026-12-12）：100% 干净 CEP v2 基线 × 独立 iOS 原生深度能力

> 架构红线：`astrbot_plugin_private_companion` 保持 100% 干净 CEP v2 基线（零侵入自定义代码），所有外部生态插件与 iOS 端的联动一律经标准 CEP 协议透传。

| 项 | 契约与实现 | iOS 落点 |
|---|---|---|
| 「与你」统一房间协议 | 复用同一 Together WS：上行支持带图 `user_text(frame)`、`set_mode(work/watch)`、`resolve_media`、`player_state`、`watch_frame`、`set_watch_tts`；下行解码 `media_ready` / `media_resolving` / `playback_sync` / `mode` / `watch_tts` / `work_context` | `CallProtocol.swift`、`WorkRoomModel.swift`、`WorkRoomView.swift` |
| `pc_companion` 实时画面旁路 | 纯 CEP 移动动作 `POST /ext/pc_companion/viewer_lease` + `latest_frame` 与 `/events/ws` 轻量事件 `ext.pc_companion.cua_state` / `frame_ready`（严格双门控、收起停推、敏感窗口隐私遮罩、零额外 LLM Token） | `EventsStreamController.swift`、`WorkRoomModel.swift`、`WorkRoomView.swift` |
| CEP v2 此刻状态原子同步 | `POST /device/life-signals` 使用 CEP v2 `removed_card_keys` 实现状态切换原子替换与一键撤回；同步联动 iOS 专注模式 `SetUserPresenceIntent` 与灵动岛倒计时 | `LivePresencePolicy.swift`、`LifeSignalsController.swift`、`CompanionAppIntents.swift` |
| CEP v2 语音瞬间直录上传 | `POST /moment` 发送 `kind="voice"`、`media_type="audio"`、`mime_type="audio/m4a"`、`audio_base64`、`duration_ms`、`deliver_to_chat=true`（服务端自动 STT 转写并回写私聊/地图钉点） | `V2CapabilityModels.swift`、`NotebookPolicy.swift`、`MomentVoiceRecorder.swift`、`NotebookView.swift` |
| CEP v2 生态扩展动态中心 & `location_enriched` | `GET /extensions` 动态归并 4 类注册源（`gateway_extensions` / `actions` / `media_resolvers` / `game_providers`），支持在线调用 `POST /ext/{ns}/{action}`；`/events/ws` 订阅 `location_enriched` 零耗电回写小组件地点并维护 25 条事件环 | `CEPExtensionHubPolicy.swift`、`CEPExtensionsHubView.swift`、`EventsStreamController.swift` |

## M67 增量（2026-12-12）：苹果美学重构、省电动效联动与「我会牵起你的手」CEP v2 多模态互动

| 项 | 契约与实现 | iOS 落点 |
|---|---|---|
| 陪伴体验降噪通知 | `CompanionNotificationEventMapper.companionshipDirective` 静默过滤 `gatewayConnected/gatewayDisconnected` 底层抖动，仅投递陪伴关键提醒（通话/一起看/纪念日/伙伴问候/牵手互动回复） | `CompanionNotification.swift`、`NotificationModel.swift`、`NotificationSettingsView.swift` |
| 纯浅/深色 iOS 美学与省电模式联动 | `IOSApplePalette`（浅色 Glacier Porcelain / 深色 Deep Obsidian + Apple System Blue）+ `AppPowerProfile` / `AppMotionStyleState` 监听 `isLowPowerModeEnabled` 与减弱动态效果，自动收敛环境光场、液态玻璃描边与轮询节拍 | `PowerMotionPolicy.swift`、`PowerMotionController.swift`、`DesignTokens.swift`、`HomeWallpaperBackground.swift`、`CompanionWidget.swift` |
| 「我会牵起你的手」零侵入 CEP v2 插件 | 独立插件 `astrbot_plugin_touch_companion`（`namespace=touch_companion`），经 `GET /extensions` 动态发现（未安装时「与你」不显示入口）；`POST /ext/touch_companion/{state,lease,portrait,generate_base,touch,dialogue_react,select_portrait}` + `/events/ws` `ext.touch_companion.*` + CEP v2 `put_external_state` / `register_context_provider` / `companion_whisper` / `synthesize_realtime_voice` | `TouchCompanionPolicy.swift`、`WorkRoomModel.swift`、`WorkRoomView.swift`、`HapticEngine.swift`、`LivePresencePolicy.swift` |

## M68 增量（2026-12-14）：CEP 生态插件未安装自动无感隐藏

| 项 | 契约与实现 | iOS 落点 |
|---|---|---|
| 统一 CEP 生态可用性真源 | 融合 `GET /status`（`games` / `map` / `together.modes` / `capabilities` / `extensions`）、`GET /extensions` 与 `/events/ws` `presence_update`，按服务器 URL 隔离缓存并自动收敛 | `CEPEcosystemAvailability.swift`、`CEPEcosystemStore.swift` |
| 全链路未装插件自动隐藏（用户侧无感） | 未安装 `map_companion` 隐藏地图 Tab/设置地图联动/搜索地图项；未安装 `game_companion` 隐藏游戏 Tab/首页游戏预览/搜索小游戏项；未安装 `pc_companion` 隐藏电脑同屏图标与菜单且停发租约；未安装 `touch_companion` 隐藏牵手互动按钮与图标；未安装 `video_watch` 降级或按能力隐藏一起看入口；无任何外部扩展时隐藏「CEP 生态扩展中心」 | `RootView.swift`、`AppRouter.swift`、`HomeView.swift`、`WorkRoomModel.swift`、`WorkRoomView.swift`、`SettingsView.swift`、`SettingsModel.swift`、`SearchCatalog.swift`、`GlobalSearchView.swift`、`CompanionAppIntents.swift` |

