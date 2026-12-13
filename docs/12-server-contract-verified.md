---
title: 12 服务端契约实测（v7.5.9 / 9202f84）
status: active
owner: 网络层负责人
last_reviewed: 2026-12-07
related:
  - 04-protocol.md
  - 02-code-map.md
  - 08-testing.md
  - 10-maintenance.md
  - ../vendor/README.md
---

# 12 服务端契约实测（v7.5.7）

> **版本锚：`9202f84`（metadata 7.5.9，2026-12-07 origin/main 最新合并提交；`vendor/astrbot_plugin_private_companion` 工作树 = 该提交的 tarball 快照，不带 `.git`）。本文件 `M:` 简写 = `reality/mobile_gateway.py:行`，行号一律指 **9202f84**。**
>
> **相对旧锚 `1ef8506`（7.5.7）的行号偏移 = +16**（`mobile_gateway.py` 2830 行）：`canonical_routes` 2683→**2699**、`/snapshot` 通配注册 2692→**2708**、路由清单表 2797→**2813**。19 条 canonical 路由本身**未变**；7.5.9 仍**没有** `/health/snapshot`、`/moment`、`/travel/*`、`/device/life-signals`、`/companion/presence`（全仓 `.py` grep 均 0 命中）。旧 7.5.7 快照留档在 `/tmp/vendor-backup-1ef8506`。
> **上游 7.5.8（`a948db0`）行号偏移** —— 只影响「拿 7.5.8 对读」；对本文件钉住的 7.5.7 仍全部正确：`M:` ≤70 不变 / 71–2327 **+5** / ≥2329 **+11**；旧 2328 行内容本身被改写（`/device/activity` 加 QQ音乐·腾讯视频白名单 + `category=private` 掩蔽），故 `M:2297-2346` 在 7.5.8 下区间内容也变（→2302–2357）；文件总量 2814→2825 行。另 `rooms_methods.py` 949→955（+5/+5/+6，[04](04-protocol.md) 有 3 条引用）、`settings_methods.py` +3/−3（纯 `asyncio.to_thread` 卸载）、`native_conversation_schema.py` +20（仅新索引）。
> **7.5.8 对移动契约的结论：无破坏性变更** —— 路由表、请求/响应字段、信封 `{ok,data}` / `{ok:false,code,message,[uncertain]}`、Bearer/配对鉴权、错误码全部未变；**无新增移动端点、无新增字段**（7.5.8 的生图提示词、周课表、上下文编辑器均落在插件 Dashboard/画像层，不进移动网关）。取证与逐条失真清单见 `.dsh-switchman/research/upstream-7.5.8-delta.md`。
> **`docs/spec/01` 的版本基底**：该快照自述基于 v7.5.2、无 commit 锚，其 16 条 `mobile_gateway.py:行` 经逐条核对与 `1ef8506` 内容一致、可继续引用；但行号在 7.5.8 下同样按上述偏移失真。按 [AGENTS](../AGENTS.md) R3 该快照不可编辑，偏移口径统一记在本文件。

**用途**：iOS 开发者在写/改协议代码前，查这一份就够——每条结论都带服务端源码行号，不再依赖 Android 快照或上游文档转述。
**口径**：以 **代码为准**；上游 `docs/`、`README.md` 只在代码看不清时交叉验证。文中不出现任何 pairing_token、session_token 明文。

## 0. 取证口径与文件简写

上游固定提交 `9202f8414bddb838c9a060eeffdff8df1e61b025`（7.5.9，2026-12-07；AGPL-3.0-only，只读；经 `api.github.com` 确认 main 最新、经 `codeload.github.com` 取 tarball —— 当时本机到 `github.com:443` 的 git 协议不可达，`api`/`codeload` 可达）。路径简写：

| 简写 | 仓库内路径（相对 `vendor/astrbot_plugin_private_companion/`） |
|---|---|
| **M** | `astrbot_host/native_extensions/reality/mobile_gateway.py`（2814 行，移动网关全部路由与鉴权） |
| **G** | `astrbot_host/native_extensions/game/server.py`（770 行，原生对局子服务：网页对局页 + `/api/native/*`） |
| **T** | `astrbot_host/mobile_together.py`（一起房间的 request_id / 幂等 / 错误码） |
| **C** | `tools/check_mobile_native_connection.py`（上游官方客户端契约检查脚本） |
| **K** | `CompanionKit/Sources/CompanionKit/`（本项目客户端，非 vendor） |

**一句话结论**：7.5.7 的移动端契约是「**裸路径 + 单 token + 无 refresh + 单条房间 WS + request_id 幂等**」，不是 `docs/04-protocol.md` 描述的「插件前缀 + 双 token + 事件 WS」。差异集中在 §1、§3、§4、§7。

## 1. 寻址与路径前缀（与现有文档不一致，**先改这里**）

| 事实 | 证据 |
|---|---|
| 网关是**独立 aiohttp 服务**，默认端口 6322（`mobile.port`），**不是** AstrBot Web 服务器的子路径 | M:2703-2704；C:76 |
| 插件名常量是 `astrbot_plugin_private_companion.reality`（**带 `.reality` 后缀**） | M:41 |
| 业务路由注册了 **3 套**：①裸路径（`/health`、`/pair`…）②`/{PLUGIN_NAME}/mobile/…` ③`/astrbot_plugin_reality_companion/mobile/…` | M:2683-2689 |
| 因此实际可用的规范前缀是 `/astrbot_plugin_private_companion.reality/mobile`；`/astrbot_plugin_private_companion/mobile` **没有被注册** | M:41 + 2684 |
| **裸路径是一等公民**：官方检查脚本全程用 `base + "/health"` 这类裸路径 | C:76-121 |
| `/snapshot` 同样三套（裸 + 两个前缀） | M:2692-2693 |
| 插件级 Web API（AstrBot 面板通道）只注册两套前缀、不注册裸路径 | M:2794-2814 |

> 客户端结论：**base URL 用 `http://host:6322` 直接拼裸路径**；不要拼 `/astrbot_plugin_private_companion/mobile`（404）。旧前缀 `/astrbot_plugin_reality_companion/mobile` 服务端确实注册了，兜底逻辑可以保留。

## 2. 移动端 HTTP 端点全清单（权威表）

**通用**：body 上限 256 KiB（M:42，超限 413，错误体 `{ok:false,message}`，M:2619-2623）；body 必须是 JSON 对象，否则 400（M:2628-2630）；响应头固定 `Cache-Control: no-store`（M:2611）。
**鉴权列**：`pair` = pairing_token；`session` = session_token；`—` = 无。
**请求头**：`X-Companion-Mobile-Token: <token>` 优先，`Authorization: Bearer <token>` 兜底（M:386-399）。

| # | 方法 路径 | 鉴权 | 请求体（服务端实际读取的键） | 响应 `data` 关键字段 | 证据 |
|---|---|---|---|---|---|
| 1 | `GET /health` | — | — | `service`=`reality_companion_mobile`、`api_version`=`"1.0"`、`pairing_required`、`owner`、`execution_path`=`v2_native`、`gateway_version` | M:1335-1339 |
| 2 | `POST /pair` | `pair` | `user_id`（可选，必须等于配置值）、`device_name`（≤100） | **完整 /status 的 data** + `session_token`（43 字符）+ `session_expires_at`（epoch 秒） | M:1354-1401 |
| 3 | `GET /status` | `session` | — | 见 §2.1 | M:1403-1407, 1268-1315 |
| 4 | `GET /snapshot` | `session` | — | V2 原生快照（透传）；失败 409+`code` | M:1341-1352 |
| 5 | `GET /persona` | `session` | — | **顶层** `bot_name` 等（不在 `data` 里） | M:2250 |
| 6 | `POST /persona` | `session` | `bot_name`（字段细节见 M:2252-2264，本轮未逐行核对） | **顶层** `bot_name`、`source`=`v2_mobile_alias` | M:2252-2264 |
| 7 | `POST /room/create` | `session` | `mode` ∈ {call,watch,work,novel}（非法值**静默降级为 call**）、`client`=`android_native`、`request_id` | `url`、`mode`、`expires_at`、`request_id`、`execution_path`、`capability`、`state`、`effect`、`operation_id`、`receipt_ref` | M:1526-1597 |
| 8 | `POST /room/invite` | `session` | `request_id` + 邀请参数 | 透传 `invitation` + `request_id` | M:1599-1647 |
| 9 | `POST /room/join` | `session` | `request_id` + 加入参数 | 透传 `joined` + `request_id` | M:1649-1704 |
| 10 | `POST /game/room/create` | `session` | `request_id`（必填，T:52） | 原生结果透传 | M:1761-1817 |
| 11 | `POST /game/room/{room_id}/rematch` | `session` | `request_id` | 原生结果透传 | M:1819-1869 |
| 12 | `POST /room/prepare` | `session` | 未核对是否读 `request_id` | `ready`(bool) | M:1871-1890 |
| 13 | `POST /location` | `session` | `latitude`、`longitude`（必填且范围校验）、`captured_at`（±10min）、`accuracy_m`、`altitude_m`、`speed_mps`、`bearing`、`label`、`place{matched,name,kind,distance_m,radius_m,confidence,aliases,parent_name}` | location 快照 | M:2160-2221 |
| 14 | `POST /location/heartbeat` | `session` | 同 `/location` 子集 | location 快照；失联 409+`mobile_location_reacquire_required` | M:2546-2566 |
| 15 | `POST /location/revoke` | `session` | — | `revoked`=true | M:2568-2582 |
| 16 | `POST /device/status` | `session` | `device_name`、`platform`、`app_state`、`battery_percent`、`charging`、`captured_at` | device 快照 | M:2266-2295, 1145-1157 |
| 17 | `POST /device/activity` | `session` | 活动字段（M:2297-2346，本轮未逐字段核对） | activity 快照 | M:2297-2346 |
| 18 | `POST /telemetry` | `session` | 测量数组（`type/value/unit/captured_at/label`，上限 32 条） | telemetry 快照 | M:2511-2525 |
| 19 | `POST /screen/heartbeat` | `session` | `streaming`、`client_id` | screen 状态 | M:2527-2544 |
| 20 | `POST /session/close` | `session` | —（不读 `revoke_refresh`） | `closed`=true | M:2584-2593 |

**代理路由**（仅当 `mobile.proxy_rooms` 开启，M:2694-2695）：`/join/{tail}`、`GET /media/{tail}`、`GET /avatar`、`/api/novels/{tail}`、`/assets/{name}`、`GET /native-assets/{name}`、`/api/room/{tail}`、`/api/native/{tail}`、`GET /room/{access_token}`、`GET /native/{access_token}`、`GET /ws`。**原生对局子服务（`/api/native/*` 与 `/native/*`）的逐条契约见 §2.2。**

**不存在**：`/auth/*`、`/events/ws`、`/moment`、`/travel/*`、`/device/life-signals`、`/companion/presence`、`/map/*` 等 V2-only 路径（全仓 grep 无注册；M 路由表 2683-2695 即全集）。这些客户端调用在 7.5.7 上一律 404，只能静默降级。

### 2.1 `/status` 的 `data`（逐字段，M:1315）

```text
api_version, paired, user_id,
connections { owner, execution_path, active_sessions, devices[
  device_name, paired_at, last_seen_at, age_seconds, online,
  reports{<kind>:{accepted_at, age_seconds}} ]},
reality, location, device, activity, telemetry, screen,
together { available, enabled, running, execution, ready, modes, reason, blockers,
           capabilities { chat/work/novel/invite/join:{available} } },
games { available, enabled, running, ready, blockers, games[{game_type,label,description,enabled,mode}] },
capabilities { room, call, watch, novel, work, invite, join, location, telemetry,
               activity, screen_upload, games }
```

location 快照字段：`available, latitude, longitude, accuracy_m, altitude_m, speed_mps, bearing, label, place, captured_at, received_at, arrived_at, stay_seconds, age_seconds, source`（M:933-954）。
device 快照字段：`available, online, device_name, platform, app_state, battery_percent(int), charging, captured_at, last_report_at, age_seconds, stale, source`（M:1157）。
screen 快照字段：`available, streaming, online, client_id, age_seconds, last_report_at, reason`（M:1107-1114）。
connections 快照字段见 M:1116-1134。

### 2.2 原生对局子服务（`/api/native/*`、`/native/*`）

上游不是移动网关，而是 **game 扩展自己起的 aiohttp 服务**（简写 **G**），移动网关只在 `mobile.proxy_rooms` 开启时**按前缀原样转发**，不注入也不校验移动令牌（M:54-58 白名单、M:57 `'game': ('/assets/','/native-assets/','/api/room/','/api/native/','/room/','/native/')`、M:2017 `_mobile_room_proxy`）。因此这 5 条**没有 session 鉴权**，唯一凭据是 URL 里的 `access_token`。

| # | 方法 路径（经代理为 `/…/mobile/api/native/…` 或 `/…/mobile/native/…`） | 鉴权 | 请求体 / 约束 | 响应 | 证据 |
|---|---|---|---|---|---|
| 21 | `GET /api/native/{ticket}/state` | URL ticket | — | `{"status":"ok","data":{…}}`（各 game_type 字段不同，见 docs/04 §3.4） | G:97、189-194、750-751 |
| 22 | `POST /api/native/{ticket}/action` | URL ticket + **Origin** | JSON 对象；**键集必须精确匹配该 game_type/action 的契约，多一个键或类型不符即 400**（校验在 provider `web_action`） | 同信封；失败 = 非 2xx + `{"status":"error","message":"<错误码>"}` | G:98、195-201、701-708、651-689 |
| 23 | `POST /api/native/{ticket}/rematch` | URL ticket + **Origin** | body 可空 / 空对象；非 JSON 或非 dict → 400 | 同信封；**同步**返回并就地重绑 ticket | G:99、203-219 |
| 24 | `GET /api/native/{ticket}/avatar` | URL ticket | — | **原始图片字节**（非 JSON 信封），`Content-Type` 由文件名猜、猜不到默认 `image/jpeg`；ticket 过期 → 410 / 无效 → 404 | G:100、221-246 |
| 25 | `GET /native/{ticket}`（网页对局页，HTML）；`GET /room/{ticket}` 同（G:92-93） | URL ticket | — | HTML + `no-store` 等安全头（G:753-767） | G:92-93 |

**Origin 校验（只作用于 `/action` 与 `/rematch`）**：`Origin` 头必须非空、scheme ∈ {http,https}、且 `scheme://netloc` 等于 `request.scheme://request.host`，或等于插件 `public_base_url` / `external_base_url` / `quick_tunnel.url` 之一；否则 **403「房间来源校验失败」**（G:710-747）。客户端因此必须从**房间 URL 的 origin** 推导 `Origin` 头，不能用 `127.0.0.1` 或空值（否则 403，而不是 400）。

**信封不可复用**：原生对局是 `{status:"ok",data}` / `{status:"error",message:<错误码>}`（G:750-751、651-689），**不是**移动网关的 `{ok,data,message,code,uncertain}`。客户端两套解码必须分开（`CompanionKit/…/Network/NativeGameClient.swift` 用独立信封 + `NativeGameError`）。

**token 规则**：`[A-Za-z0-9_-]{24,80}`（G:21）；不符 → 404「对局链接无效」，与过期/不存在不做区分（避免探测）。

**rematch 与旧 ticket**：同步端点，成功后新 ticket 生效、旧 ticket 就地重绑到新对局（无 `rematch_pending` 概念，那是 legacy Bot 房间的字段）。客户端拿到新 ticket 后要重建房间链接并重启轮询（轮询节奏上游为 1.8s，见 `game/web/native.js:1377`）。
## 3. WebSocket：**只有一条**（与 docs/04 不一致）

| 项 | 实测 | 证据 |
|---|---|---|
| 移动网关上的 WS | 只有 `GET /ws`，且**仅当** `mobile.proxy_rooms` 开启；它是 together 房间服务的**透传代理**，不是独立协议 | M:2105-2123、2695 |
| 鉴权 | 移动网关**不校验**任何头；它把 `X-Together-*` 头与**原样 query string**（`?ticket=` / `?resume=`）转给上游，鉴权由 together 房间服务完成 | M:2116-2123 |
| 上游地址 | `together` 扩展的 `/ws`（注册于 `astrbot_host/native_extensions/together/server.py:187`） | M:2120 |
| 心跳 | aiohttp `heartbeat=20.0`，autoping；单帧上限 16 MiB | M:2111, 2123 |
| `/events/ws` | **7.5.7 不存在**（`grep -rn "events/ws"` 全仓 0 命中；M 路由表无此路径）。docs/04 的「事件 WS + 2s→30s 退避 + 404 永久关闭」在 7.5.7 无实现可验证，只能作 V2 预留 | M:2683-2695 |
| 事件类型 | together 房间真实帧型本轮**未逐条核对**（见 §8）；客户端 `WSEvent.knownTypes` 的 10 个类型在 7.5.7 没有任何证据支撑 | K WSEvent.swift:48-52 |

> 结论：iOS 的 `EventsSocket` 在 7.5.7 上必须**不启动**（直接跳过或首次 404 即永久关闭）；房间 WS 的 ticket 换取语义要在 together 房间服务里另做取证。

## 4. 鉴权与令牌（3 处与 docs/04 不同）

| 项 | 实测 | 证据 |
|---|---|---|
| 请求头优先级 | **先读 `X-Companion-Mobile-Token`，再读 `Authorization: Bearer`**（docs 称「服务端先读后者」，反了；客户端两个都发，故无功能影响） | M:386-399 |
| pairing_token 用法 | 只用于 `POST /pair`（`allow_pairing=True`），用 `hmac.compare_digest` 比较；**不是**长期 Bearer | M:801-810, 1357 |
| pairing 失败节流 | **同一远端 IP 60 秒内 8 次**（不是"60s 窗口"的含糊说法），超限 429 | M:856-869 |
| session_token 形态 | `secrets.token_urlsafe(32)` → **43 字符 URL-safe 字符串**；服务端以 sha256(token) 为键存储 | M:1389, 504-505 |
| 过期 | `expires_at = paired_at + mobile.session_ttl_hours`，默认 **168h**，范围 1–720 | M:1391, 158-160 |
| 过期后 | 惰性清理：任意请求触发 `_mobile_cleanup_sessions`，过期即失效 → 401 `未授权的移动端请求` | M:768, 804-816 |
| **refresh** | **7.5.7 无 `/auth/refresh`、无 `/auth/*` 任何路由**；`/pair` 响应不含 refresh_token。唯一"续期"方式是**用 pairing_token 重新 /pair** | M:2683-2695、1396-1399 |
| 并发 session | 每用户最多 8 条，超出淘汰最旧 | M:876-878 |
| 主动登出 | `POST /session/close` 只删本 token（不读 `revoke_refresh`） | M:2584-2593 |
| device_id | **服务端不读、不存**；设备身份完全由 session 的 `device_name` 体现 | M:1364-1391 |

## 5. 幂等机制（真实规则）

| 键 | 真实校验 | 证据 |
|---|---|---|
| `request_id` | 正则 **`[A-Za-z0-9][A-Za-z0-9._:-]{0,127}`**（fullmatch，1–128 字符，首字符字母数字） | T:25, 262 |
| `request_id` 必填范围 | **除 legacy create 外全部房间操作必填**；`room/create` 允许完全不传（legacy create，为兼容已安装 Android），/invite /join /game 均必填 | T:260-263；C:65-73 |
| "稳定重试" | 同 request_id + 同 arguments → 复用同一 ExternalToolInvocation（`digest(["mobile-together.v1", action, request_id, context.key])`），返回相同 `url/request_id/operation_id` | T:303-313；C:135-144 |
| 冲突 | 同 request_id + **不同 arguments** → `mobile_together_request_conflict`（409），绝不新建 | T:329-333 |
| 未知结果 | 超时/中断 → `mobile_together_result_unknown` + `uncertain:true`，**要求客户端原样重试同一 request_id** | T:322-323；M:1493-1494 |
| `event_id` | **服务端无任何校验/路由**（/travel/* 不存在）；纯客户端概念 | M:2683-2695 |
| `idempotency_key` | 同上，服务端不收 | M:2683-2695 |

## 6. 错误语义与 `code` 清单

| 语义 | 实测 |
|---|---|
| 信封 | 成功 `{ok:true,data:…}`；失败 `{ok:false,message}`（**多数不含 code**，M:885-887） |
| 404 | aiohttp 默认 404（**不是 JSON 信封**）——客户端只能按状态码降级，不能依赖解析 |
| 405 | 方法不匹配时 aiohttp 默认 405；同样无信封 |
| `ok:true + uncertain:true` | **从不出现**。`uncertain` 只出现在 **`ok:false` + HTTP 409** 的信封上（M:1493-1494、1523） |
| 409 的 data | 失败也带 `data{request_id, execution_path, capability, state, operation_id, receipt_ref, effect}`，可能带 `error_code`（M:1488-1524） |
| 401 | `未授权的移动端请求`（M:1343 等） |
| 429 | `配对尝试过于频繁，请稍后再试`（M:1356） |
| 413/400 | body 过大 / 非 JSON 对象（M:2619-2630） |

**code 取值**（客户端应把 `code` 当不透明字符串，只对白名单分支）：
`mobile_request_id_required`、`mobile_together_request_invalid`、`mobile_together_request_conflict`、`mobile_together_result_unknown`、`mobile_together_result_unavailable`、`mobile_together_result_invalid`、`mobile_together_not_authorized`、`mobile_together_disabled`、`mobile_v2_together_start_failed`、`mobile_v2_provider_unavailable`、`mobile_v2_context_changed`、`mobile_v2_together_not_ready`、`mobile_together_create_failed` / `_invite_failed` / `_join_failed`（默认码）、`mobile_reality_snapshot_unavailable`、`mobile_location_reacquire_required`、`native_original_invocation_mismatch`（内部码，转成 conflict 后出现）。

另有 `reason` 值（`status.together.reason`）：`mobile_together_disabled`、`mobile_together_not_authorized`、`mobile_v2_together_start_failed`、`mobile_v2_provider_unavailable`、`mobile_status_pending`、`mobile_v2_unavailable`。

## 7. 与 CompanionKit DTO 的逐条对照（**本文最重要**）

格式：`客户端 file:line ↔ 服务端 file:line`。P0 = 运行时错误/解码失败；P1 = 语义错但不崩；P2 = 端点覆盖/冗余。

### P0 会坏

| # | 结论 | 客户端 | 服务端 |
|---|---|---|---|
| 1 | **前缀常量错**：`currentPrefix` 少了 `.reality`，按它拼的请求全 404 | K Endpoints.swift:74 | M:41, 2684 |
| 2 | **`games.games` 类型不符**：客户端 `[String]?`，服务端是对象数组 → 整个 `games` 解码失败 | K StatusModels.swift:104 | M:1260-1262 |
| 3 | **`/status` 缺 4 个顶层块**：客户端无 `connections/reality/telemetry/screen` | K StatusModels.swift:176-186 | M:1315 |
| 4 | **`location` 字段名错**：客户端要 `sharing`+`updated_at`，服务端给 `available`+`received_at`/`captured_at`/`age_seconds`（无 `sharing/updated_at`） | K StatusModels.swift:112-120 | M:933-954 |
| 5 | **`PairRequest.device_id` 服务端不读**：发了也无用，别把它当设备身份 | K AuthModels.swift:6,11 | M:1364-1391 |
| 6 | **`PairResponse` 期望 4 个服务端永不返回的字段**（`refresh_token`/`refresh_expires_at`/`device_id`/`role_name`）→ 永远 nil，别据此判定配对失败 | K AuthModels.swift:49-53 | M:1396-1399 |
| 7 | **`RefreshRequest`/refresh 流程是死路**：7.5.7 无 `/auth/refresh`；收到的 `refresh_token` 恒 nil | K AuthModels.swift:72-89 | M:2683-2695 |
| 8 | **`idempotencyKeyField` 给 `/room/prepare` 也返回 request_id**；prepare 不读该键 | K Endpoints.swift:86-91 | M:1871-1890 |
| 9 | **`isUncertainSuccess`（ok && uncertain）是死代码**；真实 uncertain 是 `ok:false`+409，必须走失败分支并保留 request_id | K Envelope.swift:40 | M:1493-1494, 1523 |

### P1 语义偏差

| # | 结论 | 客户端 | 服务端 |
|---|---|---|---|
| 10 | `HealthResponse.min_supported_api_version`/`features` 服务端不发（永远 nil）；服务端实际 `api_version`=`"1.0"`、`execution_path`=`v2_native` | K StatusModels.swift:36,41 | M:1337-1339 |
| 11 | docs/04 用 `api_version` 前缀 `"2."` 判 V2——7.5.7 返回 `"1.0"` 却是 `v2_native`；**判 V2 应看 `execution_path`** | docs/04-protocol.md §2.1 | M:1338 |
| 12 | `/persona` 返回 `bot_name` 在**顶层**而非 `data`，任何 `Envelope<PersonaData>` 解码得 nil | （无 persona DTO） | M:2250, 2264 |
| 13 | `room/create` 非法 `mode` **静默变 call**，客户端不能靠错误发现协议错传 | （无 RoomCreateRequest） | M:1531-1533 |
| 14 | `session/close` 不接受 `revoke_refresh`，发了也被忽略 | docs/04-protocol.md §2.2 | M:2584-2593 |
| 15 | `GamesStatus` 客户端只有 4 字段；服务端还有 `enabled/running`，且 `games[]` 每项 `game_type/label/description/enabled/mode` | K StatusModels.swift:101-107 | M:1260-1266 |

### P2 端点覆盖

| # | 结论 | 客户端 | 服务端 |
|---|---|---|---|
| 16 | 客户端**缺** `POST /game/room/{room_id}/rematch` | K Endpoints.swift:20-71 | M:1819, 2683 |
| 17 | 客户端**缺**房间/游戏代理路径：`/room/{access_token}`、`/native/{access_token}`、`/media/{tail}`、`/join/{tail}`、`/api/room/{tail}`、`/api/native/{tail}`、`/assets/{name}`、`/native-assets/{name}` | K Endpoints.swift:41-42 | M:2695 |
| 18 | 客户端把 `/api/novels/import` 当独立端点，服务端对 `/api/novels/*` 是**整段代理**（含 import） | K Endpoints.swift:42 | M:2695 |
| 19 | 客户端多出 17 条 V2-only 路径（`/auth/*`、`/moment`、`/travel/*`、`/map/*`、`/events/ws`、`/companion/presence`、`/device/life-signals`）：7.5.7 全部 404，必须走降级分支 | K Endpoints.swift:45-61 | M:2683-2695 |
| 20 | `shouldRetryWithLegacyPrefix` 只对 `availableOnV752` 生效——与实测一致（旧前缀只挂 V1 路由），**OK** | K Endpoints.swift:80-82 | M:2684-2689 |
| 21 | 双头发送（Authorization + X-Companion-Mobile-Token）与实测一致，**OK** | K AuthHeaders.swift:22-28 | M:386-399 |
| 22 | `Envelope` 的 `ok/data/message/code/uncertain` 与服务端一致，**OK**（但服务端失败体常无 code，必须允许 nil） | K Envelope.swift:7-33 | M:886-887 |
| 23 | `isEndpointUnavailable(404/405)` 与「404/405 无 JSON 信封」的实际形态兼容，**OK** | K Envelope.swift:62-64 | M:2596-2611 |
| 24 | `CapabilitySet` 12 个键与服务端 `capabilities` 完全一致，**OK** | K StatusModels.swift:63-79 | M:1315 |

## 8. 本轮未核对 / 下一轮取证清单

| 缺口 | 原因 | 定位入口 |
|---|---|---|
| together 房间 WS 的 ticket 换取、`ready` 首帧、帧型清单 | 需读 together 扩展房间服务（本轮预算耗尽） | `astrbot_host/native_extensions/together/server.py:187`、`_serve_websocket` |
| `/device/activity`、`/telemetry` 快照的确切字段 | 未逐字段读 | M:2297-2346、M:1159-1245 |
| `/room/invite`、`/room/join` 的 `data` 内部字段 | 只核到透传 + request_id | M:1599-1704 |
| `reality` 状态块结构 | V2 host 侧 | companion_v2 对应 host api |
| 上游 docs/ 与代码不一致的其余项 | 按任务口径以代码为准，未逐条比对 | `vendor/.../docs/` |

## 9. 影响文档（按 10-maintenance.md 矩阵）

| 文档 | 需要的动作 |
|---|---|
| [04-protocol.md](04-protocol.md) | **必改**：§0 前缀/端口、§2 鉴权（refresh 实况）、§3 端点计数（19 原生 + 代理）、§4 WS（删/标注事件 WS）、§6 幂等（event_id/idempotency_key 非服务端概念） |
| [02-code-map.md](02-code-map.md) §1.1 | P1 网络层「health/pair/refreshAuth/status」与实际端点差距；端点 37 的数字要按 §2 改 |
| [08-testing.md](08-testing.md) §1/§3.1 | 补「裸路径可用」「404 无信封」「uncertain 只随 409」三条契约测试 |
| [05-feature-matrix.md](05-feature-matrix.md) | V2-only 功能（moment/travel/map/events）在 7.5.7 的可行性措辞要跟着 §2 改 |
| `docs/12-server-contract-verified.md`（本文件） | 上游升版本时重跑：`git -C vendor/... rev-parse HEAD` + 本文 §0 简写表 |

> 本文件不复制上游代码；所有引用为 `file:line` 事实陈述，符合 AGPL-3.0-only 边界（见 `vendor/README.md`）。
