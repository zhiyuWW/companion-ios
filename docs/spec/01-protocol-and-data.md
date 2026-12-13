# 01 · 网络协议 / 本地数据 / 鉴权 —— iOS 重写规格

> 审计对象（只读，未改任何源码）：
> - Android 客户端：`/tmp/companion_android`（Kotlin + Compose，MIT），包名 `com.companion.space`
> - 服务端：`<upstream>/astrbot_plugin_private_companion`（v7.5.2，AGPL）
> 方法：`grep -n` 定位 + `sed -n` 定向读区间；证据写成 `file:line`（Android 路径省略公共前缀
> `app/src/main/java/com/companion/space/`；服务端路径省略 `astrbot_host/native_extensions/reality/`）。
> 字段名一律为**线缆上的 snake_case**（Kotlin 侧 camelCase 由 `@SerialName` 映射，GatewayModels.kt:31-110 可证）。

---

## 0. 一页结论（先看这个）

1. 传输 = **纯 HTTP(S) + 两条 OkHttp WebSocket**，没有 WebRTC（全仓无 SDP/ICE/RTCPeerConnection，
   TogetherSocketClient.kt:896-940 只是 URL 推导；音视频走 **base64 帧 + WAV/JPEG**）。
2. 网关是**插件自带 aiohttp 服务**，默认 `0.0.0.0:6322`（mobile_gateway.py:150-153），
   路径前缀 `/{PLUGIN_NAME}/mobile`，其中 `PLUGIN_NAME=` + `astrbot_plugin_private_companion`（main.py:141）。
   同一个 app 上**同时**注册裸路径 `/health` 与带前缀路径（mobile_gateway.py:2533-2544），
   所以 base URL 两种形态都可用。
3. 鉴权是**双请求头**：`Authorization: Bearer <token>` **和** `X-Companion-Mobile-Token: <token>`，
   服务端先读后者再读前者（mobile_gateway.py:384-395）。配对用**主 pairing_token**换 session_token；
   v7.5.2 **没有 refresh token / 没有 /auth/* / 没有 QR 兑换** —— 客户端那套是“未来版本协议”，
   必须实现降级（详见 §2.6，这是本次审计最重要的兼容性结论）。
4. 会话寿命：服务端 `mobile.session_ttl_hours` 默认 **168h=7 天**（mobile_gateway.py:156-158，可配 1~720）。
   客户端按“30 天轮换 refreshToken”设计（AuthRepositoryImpl.kt:530-545），两者不同代。
5. 客户端**不调用** `GET /snapshot`（GatewayApiClient.kt 全文无该 path），但服务端有（v7.5.2 提供）。
   也就是说 iOS 要把 /snapshot 当**可选增强**，主状态源是 `GET /status`。
6. 所有业务响应信封统一为 `{ok: bool, data: {...}, message?: string, code?: string, uncertain?: bool}`
   （GatewayApiClient.kt:1367-1395；服务端 `_mobile_json_error` mobile_gateway.py:884）。
7. 位置/上报类端点有**幂等与重试语义**：`409 + code=mobile_location_reacquire_required` 表示心跳过期需重新定位
   （mobile_gateway.py:2503-2512；客户端 GatewayApiClient.kt:517-530 专门解析 `reacquire_location`）。
8. 本地数据 Room **version=5**，10 张表（§5.1），迁移 1→5 全为手写 ALTER/CREATE（CompanionDatabase.kt:45-149）。
9. 安全策略：明文 HTTP 只允许私网/回环/Tailscale/单标签主机名或用户显式信任的公网主机
   （PrivateNetworkPolicy.kt:14-45, 180-210）。iOS 端等价实现见 §1.6。
10. 所有可重试写操作都带 **request_id / event_id / idempotency_key**（§3.3、§5.3），iOS 必须原样保留。

---

## 1. 连接与寻址

### 1.1 base URL 形态

| 形态 | 例子 | 说明 | 证据 |
|---|---|---|---|
| 裸网关 | `http://192.168.1.10:6322` | 直连插件 aiohttp，路径 `/health` | mobile_gateway.py:2533-2545 |
| 带插件前缀 | `http://192.168.1.10:6322/astrbot_plugin_private_companion/mobile` | 同一 app 的带前缀路由 | mobile_gateway.py:2538（prefix=f'/{PLUGIN_NAME}/mobile'） |
| 旧前缀（兼容） | `.../astrbot_plugin_reality_companion/mobile` | 服务端同时注册；客户端 404 时自动重试该前缀 | mobile_gateway.py:2538；GatewayApiClient.kt:1265-1280, 2257 |
| 反向代理到 AstrBot 主 Web | `http://host:6185` + 插件注册的 API 前缀 | `_register_mobile_api` 把同一批 handler 注册到宿主 | mobile_gateway.py:2610-2640 |

- 归一化：`PrivateNetworkPolicy.normalizeBaseUrl` = trim → 去尾部 `/` → 无 scheme 时补 `http://`（PrivateNetworkPolicy.kt:66-71）。
- 拼接：`"$cleanBase$cleanPath"`，path 以 `/` 开头（GatewayApiClient.kt:1251, 1256）；**客户端不自己加前缀**，
  前缀由用户输入/二维码提供，或走 404 回退（GatewayApiClient.kt:1265-1280）。回退只试 **旧** 前缀，不试新前缀。
- 默认端口 **6322**（服务端 config `mobile.port` 默认 6322，mobile_gateway.py:152-153）；客户端仅在校验失败文案里
  硬编码提示 6322（NetworkErrorFormatter.kt:63,84），本身不假设端口。
- 多端点漫游：设置里存 `gatewayBaseUrl` + `gatewayFallbackUrls`，配对成功后把其余候选存为 fallback，
  用 `/health`（fast probe 4s/5s）逐个探测，第一个通的就提升为主地址（AuthRepositoryImpl.kt:395-426）。
- WS 由 base URL 推导：`http→ws`、`https→wss`，**路径固定 `/events/ws`**
  （CompanionEventsSocket.kt:522-528）；Together 房间另算（§4.2）。

### 1.2 超时与重试（逐条列出，iOS 照抄）

| 客户端 | 参数 | 证据 |
|---|---|---|
| 主 OkHttp | connect 15s / read 30s / write 30s / `pingInterval` 25s / `retryOnConnectionFailure(true)` | di/NetworkModule.kt:31-38 |
| 长请求客户端（建房、LLM、上传、地图对话、小说导入） | read **90s**（共享连接池/dispatcher） | GatewayApiClient.kt:118-127 |
| 快速探测（/health） | connect 4s / read 5s | GatewayApiClient.kt:132-136 |
| 更新检查 / 头像 / 地图瓦片 | 各自独立 client（8~timeout 秒级） | AppUpdateChecker.kt:160-164；CompanionAvatarSyncer.kt:33-34；feature/map/DualCityTileLoader.kt:38-39 |

重试策略（**没有通用指数重试**）：
- HTTP 层：OkHttp 自带连接失败重试（`retryOnConnectionFailure`）；
- 404 前缀回退：一次，条件 `shouldRetryWithLegacyPrefix`（排除 `/map/*` 与 V2-only 路径，GatewayApiClient.kt:1348-1354）；
- WS：指数退避 2s→30s，指数上限 5，抖动 ±25%（CompanionEventsSocket.kt:532-543）；
- 后台离线队列：WorkManager 退避 30s EXPONENTIAL，最多 6 次（OfflineOutboxSyncWorker.kt:270-286）；
- token 刷新：`Mutex` 串行，**无重试上限**，失败回退到 `/pair`（AuthRepositoryImpl.kt:281, 325-355）。

### 1.3 IO 主机校验（`IoHostValidator` + `PrivateNetworkPolicy`）

`IoHostValidator.validateUrl`（IoHostValidator.kt:36-76）在 **Dispatchers.IO** 上做：
1) 非空；2) scheme ∈ {http,https,ws,wss}；3) 能抠出 host（含 rawAuthority/带下划线/方括号 IPv6 兜底）；
4) **畸形 IPv4 字面量**（如 `100.0.9.80.4`、`192.168.1.256`）→ `MalformedIpAddressException`；
5) https/wss 直接放行；6) http/ws 只有 `isCleartextHostAllowed(host)` 为真才放行，否则抛
`UntrustedCleartextPublicHostException`（可让用户显式 trust）。

**明文允许清单**（PrivateNetworkPolicy.kt:180-210, 100-140）：
- 回环：`127.0.0.0/8`、`localhost`、`localhost.localdomain`、`::1`、`0.0.0.0`
- RFC1918：`10/8`、`172.16/12`、`192.168/16`
- Tailscale/CGNAT：`100.64.0.0/10`
- 链路本地：`169.254/16`；IPv6 ULA `fc00::/7`、link-local `fe80::/10`、`::ffff:` 映射
- 域名后缀：`.ts.net`、`.local`、`.lan`、`.home`、`.home.arpa`、`.internal`
- 单标签主机名（无点、含字母、仅字母数字/-_，如 `my-desktop`）
- 用户显式信任的公网 host（`trustCleartextHost`，按主机名集合持久化到设置 `trustedCleartextHosts`）

全局强制：每个 OkHttp 请求过 `PrivateCleartextGuardInterceptor`，非 https 且 host 不在白名单 → 抛 IOException（
PrivateCleartextGuardInterceptor.kt:23-46）。**图片/媒体**用 `GatewayImageAuthInterceptor`：
只有 scheme+host+有效端口与已配对网关同源时才加 Bearer，绝不外泄给第三方 CDN（GatewayImageAuthInterceptor.kt:20-45）。

### 1.4 WebView / 资源拦截

`SafeWebViewResourceInterceptor.kt`（14.6KB）只允许白名单 scheme/host/同源、拦截 `file://`/跨源跳转，
用于内置 WebView（地图/小说/房间 H5）。iOS 用 `WKNavigationDelegate` + `URLSchemeHandler` 实现同等策略；
关键不变量是：**只对已配对网关 origin 注入凭据**。

---

## 2. 鉴权全链路

### 2.1 二维码内容格式（客户端视角，权威解析器）

`AuthRepositoryImpl.parseQrPairingUri`（AuthRepositoryImpl.kt:80-117）：
- 必须 `scheme=companion`、`host=pair`（即 `companion://pair?...`）
- query 参数（URL-decode 后）：
  | key | 必需 | 含义 |
  |---|---|---|
  | `url` | 是 | 主网关地址（可为 `http://ip:6322`） |
  | `code` | 是 | 一次性配对码（ephemeral code） |
  | `v` | 否 | 协议版本，默认 2 |
  | `name` | 否 | 角色名提示，配对成功后若 `customRoleAlias` 为空则写入 |
  | `urls` | 否 | 逗号分隔的备选网关（多网卡/Tailscale/LAN），去重去主地址 |
- 解析结果 `ParsedQrPairingUri(baseUrl, ephemeralCode, protocolVersion, roleNameHint, fallbackUrls)`。
- **不是 base64**：明文自定义 URI（Kotlin `URI` 直接解析）。
- 扫描端：`feature/pairing/QrScannerView.kt`（CameraX + MLKit）+ `QrImageDecoder.kt` 支持相册图片解码，
  `QrScanDebounceGate.kt` 去抖。

> ⚠ **服务端 v7.5.2 不生成也不校验该 QR**：全仓 grep `companion://pair`/`qr-redeem` 无命中，路由表也没有
> `/auth/*`。所以 v7.5.2 只能“手动地址 + pairing_token 配对”，QR 需更新版服务端。

### 2.2 配对方式 A：手动地址 + 令牌（v7.5.2 唯一可用）

客户端流程（AuthRepositoryImpl.pairWithToken, :128-171）：
1. `normalizeBaseUrl` → `IoHostValidator.validateUrl`；
2. `GET /health` 判断是否 V2（`api_version` 前缀 `2.` 或 `features.presence/refresh_token` 任一 true，
   GatewayModels.kt:44-47）；
3. `tokenVault.getOrCreateDeviceId()`（`android-<uuid前12位hex>`，ResilientTokenVault.kt:362）；
4. device_name：用户自定义 → 否则 `MANUFACTURER MODEL`，截断 48 字，兜底 "Android 设备"（:567-574）；
5. V2 时先试 `POST /auth/pair`，404/405 再 `POST /pair`；V1 直接 `POST /pair`（GatewayApiClient.kt:160-191）。

### 2.3 服务端 `POST /pair` 确切语义（v7.5.2）

- 鉴权头：`X-Companion-Mobile-Token`/`Authorization: Bearer` = **主 pairing_token**（配置 `mobile.pairing_token`，
  启动要求非空；<24 位仅告警）——mobile_gateway.py:2520-2531, 799-810。
- 限流：同远端 IP 60 秒窗口，超限 `429 {"ok":false,"message":"配对尝试过于频繁，请稍后再试"}`（:862-878, 1347-1348）。
- 请求体：`{"device_name": str(≤100), "device_id": str, "user_id": str}`。
- 校验：`requested_user` 若给且 ≠ 配置的 allowed_user → **403**；未配置目标用户 → **400**；
  V2 上下文校验失败 → **503**；无 V2 身份 → **403**（:1357-1390）。
- 成功：`session_token = secrets.token_urlsafe(32)`，session 记录
  `{user_id, device_name, created_at, last_seen_at, expires_at=now+ttl}`，
  返回 **`{ok:true, data:{...status..., session_token, session_expires_at}}`**（:1381-1394）。
  即 /pair 的响应用的是 status 的同一份 data 结构；`discover_capabilities=False` 时 together/games 给占位。
- 失败：`{"ok":false,"message":"...","code"?}` + 401/403/400/429/503。

### 2.4 客户端 API：/auth/* 全量（这些在 v7.5.2 **全部不存在**）

| 方法 | 路径 | 请求 | 响应/客户端行为 | 证据 |
|---|---|---|---|---|
| POST | `/auth/pair` | 同 /pair；鉴权=pairing_token | 同 /pair；404/405 → 回退 /pair | GatewayApiClient.kt:164-191 |
| POST | `/auth/refresh` | `{refresh_token, device_id, device_name}` | 新 `AuthSessionData`；404/405 且有 pairingToken → 回退 `POST /pair`（v1） | :218-245 |
| POST | `/auth/qr-redeem` | `{code, device_name, device_id, user_id}`，**无鉴权** | 成功→标记 QR 支持；404/405→标记不支持并继续 | :192-217 |
| GET | `/auth/devices` | 鉴权=session_token | `data` 可为数组或 `{devices:[...]}`；404/405 → **返回空列表**（静默降级） | :246-280 |
| POST | `/auth/revoke` | `{device_id}` | `ok` 布尔 | :282-297 |
| POST | `/session/close` | `{revoke_refresh: bool}` | `ok` 布尔；退出登录时调用并清空 vault | :298-317; AuthRepositoryImpl.kt:442-459 |

`AuthSessionData`（线缆字段，GatewayModels.kt:83-101）：
`session_token, session_expires_at(double epoch 秒), refresh_token?, refresh_expires_at?, device_id?, user_id, api_version, role_name?`。

### 2.5 token 生命周期与刷新互斥

- **会话**：服务端 7 天（默认）。客户端 `session_expires_at` 落在 vault，**提前 300 秒**判定“快过期”，
  过期前调用 `refreshOrRecoverSession()`（AuthRepositoryImpl.kt:367-385）。
- **refresh token**：客户端设计为“30 天滑动轮换”（注释 :530-531 “Prefer 30-day rotating refreshToken”），
  `refresh_expires_at` 由服务端下发；v7.5.2 不下发。
- **互斥**：`private val refreshMutex = Mutex()`，整个 `refreshOrRecoverSession()` 在 `withLock` 内，
  并发 401/预刷新只会串行执行一次（:69, :281）。
- **401 处理**：**没有 OkHttp 级 401 拦截器**；靠 `getActiveSessionToken()` 主动预刷新，
  各 repository 在业务失败后自行重试（`OfflineOutboxDrainer.withAutoAuthRetry`，OfflineOutboxSyncWorker.kt:213-228）。
  `handleAuthSuccess` 见到 httpCode==401 → 状态置 `AUTH_EXPIRED`（:517-529）。
- **连接状态机**（AuthRepositoryImpl 使用的 enum，出现于 :71-76, :288-330）：`UNPAIRED / CONNECTING /
  CONNECTED_V1 / CONNECTED_V2 / RECONNECTING / OFFLINE / AUTH_EXPIRED / KEYSTORE_RETRY`。
- **V1 降级**：V1 不存 refreshToken，只存 **主 pairingToken** 并在需要时重新 `POST /pair`（:327-333, :530-536）。

### 2.6 token 本地存储（Android 具体做了什么 → iOS 等价物）

`ResilientTokenVault`（core/security/ResilientTokenVault.kt）：
- 加密：AndroidKeyStore 里 **AES-256-GCM**，alias `companion_space_aes256_gcm_vault_v1`，`AES/GCM/NoPadding`，
  tag 128 位，**不要求屏幕解锁**（无 setUserAuthenticationRequired），随机 IV；
- 打包格式：`[1 byte ivLen][iv][ciphertext+tag]` → Base64 → SharedPreferences
  `companion_space_token_vault_v1` / key `vault_tokens_blob_v1`（:74-79, :163-190）；
- 明文 JSON `VaultTokens`：`{session_token?, refresh_token?, pairing_token?, device_id?, session_expires_at,
  refresh_expires_at}`（:31-40）；
- 重试：读/写统一 120/300/750 ms 三次退避（:200-205, :358）；
- **不变量**：只有 `KeyPermanentlyInvalidatedException` 或显式 `clearAll()` 才删密文；
  瞬时 Keystore/Binder 错误保留密文并返回 `TransientError`（:255-295）。
- **iOS 对应**：Keychain（`kSecClassGenericPassword`，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
  ≈ “不要求解锁且仅本机”），access token/refresh token/device_id 各一条；**不要**用 UserDefaults。

### 2.7 客户端用到但 v7.5.2 路由表没有的端点（版本差异清单）

服务端 v7.5.2 的**完整**规范路由（mobile_gateway.py:2533-2547）只有：
`GET /health`、`POST /pair`、`GET /status`、`GET /snapshot`、`GET|POST /persona`、`POST /room/create`、
`POST /room/invite`、`POST /room/join`、`POST /game/room/create`、`POST /room/prepare`、`POST /location`、
`POST /location/heartbeat`、`POST /location/revoke`、`POST /device/status`、`POST /device/activity`、
`POST /telemetry`、`POST /screen/heartbeat`、`POST /session/close`，
外加代理：`* /join/*`、`GET /media/*`、`GET /avatar`、`* /api/novels/*`、`* /assets/*`、`GET /native-assets/*`、
`* /api/room/*`、`* /api/native/*`、`GET /room/{token}`、`GET /native/{token}`、`GET /ws`。

**缺失（客户端有、服务端无）**：

| 端点 | 客户端用途 | 客户端降级 | 证据 |
|---|---|---|---|
| `POST /auth/pair` | V2 配对别名 | 404/405→`/pair` | GatewayApiClient.kt:164-180 |
| `POST /auth/refresh` | 滑动续期 | 404/405→`/pair`(pairing token) | :224-243 |
| `POST /auth/qr-redeem` | 扫码配对 | 标记 `qrPairingUnsupported`，QR 流程报错 | :192-211 |
| `GET /auth/devices` | 设备管理 | 404/405→空列表 | :246-280 |
| `POST /auth/revoke` | 踢设备 | 无降级（文案报错） | :282-297 |
| `GET /companion/presence` | 主动在线态 | 有 `synthesizeV1Presence()` 本地合成 | :411-480 |
| `POST /moment` | 动态/照片 | `serverUnsupported` 字段，转本地 | :873-904; MomentUploadResult |
| `POST /device/life-signals` | 生命信号 | `serverUnsupported=true`，本地保留 | :599-665; LifeSignalPushResponse |
| `POST /travel/event`、`GET/POST/DELETE /travel/plan` | 行程 | `serverUnsupported` + 本地 outbox 队列 | :666-872 |
| `POST /room/invite`、`POST /room/join` | 邀请/加入房间 | 服务端 v7.5.2 有同名路由（此二项其实存在）；客户端仍按 V2-only 列表处理 | :1017-1041 |
| `GET /releases/latest` | App 更新检查（GitHub API，非网关） | 失败静默 | AppUpdateChecker.kt:160-170 |
| `/map/*`（health/scene/bootstrap/state/scene/chat/presence/action） | 陪伴地图走网关代理 | 404 时直连地图服务的 base（`clean.startsWith("/map/")` 时回退到原 base，GatewayApiClient.kt:2209）；`/map/health` 失败文案“插件未安装” | :1042-1185 |
| `/events/ws` | 实时事件推送 | 首次失败/404 → `disabledForV1` 永久关闭 | CompanionEventsSocket.kt:122, 320-336 |
| `/avatar` | 头像同步 | 服务端有；失败回落本地 | CompanionAvatarSyncer.kt |
| `/api/novels/import` | 小说导入（multipart） | 服务端代理存在 | GatewayApiClient.kt:1186-1234 |

> 结论：**iOS 必须把 “V1 网关（只有 /pair /status /persona /room/* /location* /device/* /telemetry /screen/heartbeat /
> /session/close）” 当作一等公民**，其余端点用能力位（`/health.features` 与 `/status.capabilities`）开关，
> 并复刻 404/405 的静默降级，否则连 v7.5.2 都连不上。

---

## 3. HTTP API 清单

### 3.1 全量端点表（`GatewayApiClient` 全部调用点）

鉴权列：`—`=无；`S`=session token；`P`=pairing token。所有响应都可能是
`{ok:false,message,code}` 信封错误（GatewayApiClient.kt:1367-1395）。

| # | 方法 | 路径 | 用途 | 请求体关键字段 | 响应关键字段 | 鉴权 | 备注 |
|---|---|---|---|---|---|---|---|
| 1 | GET | `/health` | 探活/能力探测 | — | `service, api_version, min_supported_api_version, pairing_required, owner, execution_path, gateway_version, features{presence,refresh_token,qr_redeem,qr_pairing,map_proxy,moment,life_signals,travel,location_preview,activity_v2,events_ws}` | — | 更新能力缓存（:141-158） |
| 2 | POST | `/pair` | 配对换会话 | `device_name, device_id, user_id` | `session_token, session_expires_at, device_id, user_id, api_version, role_name, location, device, activity, together, games, capabilities` | P | 429 限流；v7.5.2 唯一可用配对 |
| 3 | POST | `/auth/pair` | V2 配对别名 | 同上 | 同上 | P | V2 优先试，404/405 回退 |
| 4 | POST | `/auth/qr-redeem` | QR 兑换 | `code, device_name, device_id, user_id` | 同 /pair | — | v7.5.2 无 |
| 5 | POST | `/auth/refresh` | 续期 | `refresh_token, device_id, device_name` | 同 /pair | — | 无则回退 /pair |
| 6 | GET | `/auth/devices` | 已配对设备 | — | `devices:[{device_id,device_name,created_at,last_seen_at,refresh_expires_at,current}]`（或裸数组） | S | 404/405→空 |
| 7 | POST | `/auth/revoke` | 吊销设备 | `device_id` | `ok` | S | — |
| 8 | POST | `/session/close` | 关会话/登出 | `revoke_refresh` | `ok` | S | 登出必调 |
| 9 | GET | `/status` | 主状态聚合 | — | `api_version,paired,user_id,location,device,activity,together,games,map,capabilities` | S | **iOS 的主数据源** |
| 10 | GET | `/snapshot` | V2 原生摘要 | — | 服务端直接透传 V2 `companion_v2_mobile_reality_snapshot` 的 dict | S | **客户端未调用**；v7.5.2 有 |
| 11 | GET | `/persona` | 读角色名 | — | `role_name / bot_name / name`（多候选） | S | 解析见 :336-370 |
| 12 | POST | `/persona` | 改角色名 | `bot_name` | `role_name/bot_name` | S | 失败保留旧值 |
| 13 | GET | `/companion/presence` | 陪伴在线态 | — | presence 对象 | S | 404→本地合成 |
| 14 | POST | `/location` | 上报位置 | `latitude, longitude, provider, coord_system, accuracy_m, altitude_m?, speed_mps, bearing?, captured_at, label, motion_state, geofence_event?, place{}, travel_phase?, travel_mode?, baro_hpa?, airplane_mode?, satellites_used?, avg_cn0_db_hz?, dual_freq_l5?` | `ok, location` | S | :482-501 |
| 15 | POST | `/location/heartbeat` | 位置保活 | `latitude,longitude,captured_at` 等 | `ok`；失败 `code=mobile_location_reacquire_required` 且 `reacquire_location:true` | S | 409 语义（:517-530） |
| 16 | POST | `/location/revoke` | 撤回共享 | — | `ok` | S | — |
| 17 | POST | `/device/status` | 设备态 | `device_name, platform, app_state, battery_percent?, charging, captured_at, screen_on?, local_time?, timezone?, proactive_travel_mode?, wifi_anchor?, wifi_ssid?, audio_route?, bluetooth_device_name?, car_bluetooth_connected?, driving_quiet_shield?, dnd_active?, dnd_filter_mode?, next_alarm_hour_bucket?, next_alarm_epoch_sec?, is_early_rise?, low_battery_alert?, morning_unplug?` | `ok` | S | 24h 后服务端丢弃 |
| 18 | POST | `/device/activity` | 前台活动 | `consent, captured_at, app_id, app_label, display_title, category, app_state, privacy_mode, music_playing, music_source, now_playing{}, routine_signal?` | `ok` | S | 隐私模式必传 |
| 19 | POST | `/telemetry` | 健康遥测 | `source, captured_at, measurements[{...}], events[{...}]` | `ok` | S | TTL 由服务端配 |
| 20 | POST | `/device/life-signals` | 生命信号卡 | `schema, captured_at, detail_level, proactive_travel_mode, cards[], removed_card_keys[], system_context{}` | `accepted,count,serverUnsupported` | S | v7.5.2 无 |
| 21 | POST | `/travel/event` | 行程事件 | `schema,event_id,event_type,type,occurred_at,mode,from_place?,to_place?,lat?,lng?,coord_system,altitude_m?,speed_mps?,distance_km?,duration_min,offline_gap_min,confidence,trip_plan_id?,reaction_mode,proactive_travel_mode?,source?,trail_points[[lat,lng]]` | `accepted,deduplicated,event_id,phase,serverUnsupported` | S | 幂等 by event_id |
| 22 | GET | `/travel/plan` | 读行程 | — | `{plan:{plan_id,title,mode,flight_no,origin_city,dest_city,origin_lat?,origin_lng?,dest_lat?,dest_lng?,departure_at?,eta_at?,status,carriage_seat,gate_platform,delay_minutes?,source}}` | S | 支持 data 或 data.plan（:742-787） |
| 23 | POST | `/travel/plan` | 保存行程 | TripPlan 同字段（不含只读） | `plan` | S | :788-836 |
| 24 | DELETE | `/travel/plan[/{id}]` | 删行程 | — | `ok` | S | 有 id 才拼 path（:837-872） |
| 25 | POST | `/moment` | 发布动态 | `kind, caption, media_base64?, mime_type?, duration_ms, captured_at, location{}, weather_hint, pin_to_map, idempotency_key?` | `moment_id, kind, delivered_to_chat, pinned_to_map, map_pin_id?, map_pin_reason?, received_at, unsupportedOnServer, savedLocalOnly` | S | :873-904 |
| 26 | POST | `/screen/heartbeat` | 屏幕共享保活 | `client_id, streaming` | `ok` | S | 5 分钟无心跳服务端清理 |
| 27 | POST | `/room/prepare` | 预热房间/隧道 | （空） | `ready` | S | 配对成功后 fire-and-forget |
| 28 | POST | `/room/create` | 建房 | `mode, request_id, client` | `url, mode, expires_at?, request_id` | S | **90s 超时** |
| 29 | POST | `/game/room/create` | 建游戏房 | `game_type, request_id` | `url, room_id, game_type, engine` | S | 同上（:950-971） |
| 30 | POST | `/room/invite` | 邀请 | `mode, title, room_url, request_id` | `invitation_id`（客户端仅取 ok/id） | S | 幂等 by request_id |
| 31 | POST | `/room/join` | 加入 | `invitation_id` | `url, ...` | S | :1026-1041 |
| 32 | GET | `/map/health` | 地图插件探活 | — | `ok` | S | 失败=未安装 |
| 33 | GET | `/map/api/scene` | 地图场景 | — | scene 对象（§3.5） | S | 主入口 |
| 34 | GET | `/map/api/bootstrap` | 室内/世界底图 | — | `indoor_spaces/indoor_floors/world/places/edges` | S | 可选，失败忽略 |
| 35 | GET | `/map/api/state` | v2.3.0 世界态 | — | `world_mode, world_map_image_url, nodes, routes, indoor_floors` | S | 可选，合并 |
| 36 | POST | `/map/api/scene/chat` | 场景对话 | `{text, message}`（两份都发） | `reply_message.text / reply / text / message / narrative / scene_snapshot.status_line` | S | 90s 超时 |
| 37 | POST | `/map/api/presence/action` | 地图互动 | `{action, room_id?, place_id?}` | 同 scene 结构 | S | :1164-1185 |
| 38 | POST | `/api/novels/import` | 小说导入 | multipart `file`（epub/txt） | `ok` | S | 额外头 `X-Together-Room`、`X-Together-Resume` |
| 39 | GET | `/avatar` | 头像资源 | — | 二进制/URL | S | 走代理 |
| 40 | GET | `/releases/latest` | 更新检查 | — | GitHub Release JSON | — | 直连 api.github.com，非网关 |

### 3.2 `GET /status` 响应结构（服务端权威，mobile_gateway.py:1260-1326）

```json
{ "ok": true, "data": {
  "api_version": "1.0",
  "paired": true,
  "user_id": "…",
  "connections": { … },
  "reality": { … },
  "location": { … },
  "device": { … },
  "activity": { … },
  "telemetry": { … },
  "screen": { … },
  "together": {
    "available": true, "enabled": true, "running": true, "execution": "v2_native",
    "ready": true, "modes": ["call","watch","novel","work"],
    "reason": null, "blockers": [],
    "capabilities": {"chat":{"available":true},"work":{"available":true},
                     "novel":{"available":true},"invite":{"available":true},"join":{"available":true}}
  },
  "games": {"available":true,"ready":true,"games":["tictactoe",…],"blockers":[]},
  "capabilities": { "room":true,"call":true,"watch":true,"novel":true,"work":true,
                    "invite":true,"join":true,"location":true,"telemetry":true,
                    "activity":true,"screen_upload":true,"games":true }
}}
```
- 客户端只解 `api_version,paired,user_id,location,device,activity,together,games,map,capabilities`（GatewayModels.kt:103-114），
  多余字段被 `ignoreUnknownKeys` 丢弃（NetworkModule.kt:19-25）→ **iOS 也必须容忍未知字段**。
- `map` 在 v7.5.2 的 /status 里**不返回**（客户端 MapServiceStatus 恒为默认值），地图能力靠 `/map/health` 单独探。
- 游戏种类（服务端固定）：`tictactoe, gomoku, pig_dice, blackjack, xiangqi, turtle_soup, draw_guess`（mobile_game.py:12）。

### 3.3 房间（最复杂之一）

- 统一入口：`POST /room/create {mode, request_id, client}` → `{url, mode, expires_at, request_id}`。
  - `request_id` 是**幂等键**，格式服务端正则 `REQUEST_ID`（mobile_together.py:33 附近）；
    服务端按 `invocation_id = 'mobile-' + digest(['mobile-together.v1','together.room.create',request_id,context.key])`
    去重（companion_v2/together/mobile/requests.py:10-22）。iOS 必须生成 UUID 并**在重试间复用**。
  - 重放冲突语义：`mobile_together_request_conflict` / “参数已变化” → 客户端文案“上次开局请求已过期，点重试重新创建”
    （NetworkErrorFormatter.kt:26,120-126）；`mobile_together_result_unknown` → “房间状态暂未同步”（:25,127-132）。
- `url` 是房间 H5/Native 入口，形如 `http://host:port/room/<ticket>` 或 `/native/<ticket>`
  （服务端代理 `GET /room/{token}`、`GET /native/{token}`，mobile_gateway.py:2546；
  game 回执 `base.rstrip('/') + "/native/" + quote(ticket)`，mobile_game.py:70）。
- 邀请/加入：`/room/invite`（生成 invitation_id）→ 对端 `/room/join {invitation_id}` 得 url。
- 房间 WS：`/ws?ticket=<ticket>`（从 url 里 `/join/<ticket>` 或 `/room/<ticket>` 提取；重连用 `?resume=<resume_token>`）。
- 游戏房：`/game/room/create {game_type, request_id}` → `{url, room_id, game_type, engine:"native_v2"}`；
  客户端另有 `closeNativeGameRoom` 走 `DELETE/POST` 到 `/api/room/...`（:972-1009，构造 origin 后调代理）。

### 3.4 行程（travel）

`TripPlan`（GatewayModels.kt:362 起）线缆字段：
`plan_id, title, mode, flight_no, origin_city, dest_city, origin_lat?, origin_lng?, dest_lat?, dest_lng?,
departure_at?, eta_at?, status, carriage_seat, gate_platform, delay_minutes?, source`。
- GET 响应兼容 `data.plan.xxx` 或 `data.xxx`（GatewayApiClient.kt:751-787）。
- 事件上报带 `schema`（版本串）+ `event_id`（幂等）+ `trail_points`（`[[lat,lng],…]` 轨迹抽样）。
- 失败/离线：写 `pending_travel_events` 表（§5.1），由 WorkManager 重放（§5.3），事件 12 小时过期、最多重试 12 次。

### 3.5 地图（map，最复杂之二）

调用链：`GET /map/api/scene` 为主，**并发**补 `/map/api/bootstrap` + `/map/api/state`，三者按
`mergeMapSceneStates(scene, state, bootstrap)` 合并（GatewayApiClient.kt:1067-1118, 1457-1515）。
解析容错极强：所有字段先试 snake_case 再试 camelCase，容器缺失逐层降级（:478-521, 1517-1700）。

`MapSceneState` 关键字段（从 decodeMapScene 读取路径归纳，:1535-1700）：
```
data.scene_snapshot | data.scene | data
  status_line, latitude, longitude, weather{...}, distance_arc{...}, actions:[{type,label,…}]
data.presence{...}
data.world{ vector_map{ backdrop_mode, viewbox, … }, world_map_image_url, nodes[], routes[], edges[] }
data.place{ place_id, name, … }
indoor_spaces[]: { space_id|id, name|title, place_id, subtitle, exterior_label,
                   viewbox, backdrop_mode, floors[{floor_id|id,label|name,level,rooms[]}],
                   rooms[{room_id|id,name|label,kind|type,flooring,description,x,y,w,h|bounds[4],
                          furniture[{type|kind,label|name,x,y,…}], doorways[], windows[], lighting, voxel_layer[]}] }
indoor_floors{...} (v2.3.0 紧凑形态)
```
- `POST /map/api/scene/chat`：**同时**发 `text` 与 `message`（兼容不同插件版本，:1120-1162）。
- `POST /map/api/presence/action`：`{action, room_id?, place_id?}`。
- 404 时回退：`/map/` 开头的路径**不**走旧前缀重试，而是允许直接命中地图服务自身 base（:1351, 2209）。

---

## 4. WebSocket 协议

### 4.1 事件通道 `CompanionEventsSocket` → `GET /events/ws`

- URL：`ws://host:port/events/ws` / `wss://…`（base 的 http/https 直接替换，**不做前缀**，CompanionEventsSocket.kt:522-529）。
- 握手：普通 HTTP Upgrade，**无子协议**；头：
  `Authorization: Bearer <session_token>`、`X-Companion-Mobile-Token: <session_token>`（:259-263）。
- 建连后立即发 `{"type":"request_presence"}`（:275）。
- 信封：`{"type": "<event>", "data": {...}}`；也兼容 `{"event": "<event>"}`；
  `hello` 的时间/版本在外层（`api_version`、`server_time`）（:348-360）。
- 服务端事件枚举（客户端解析清单，:356-478）：
  `hello`、`presence_update`、`location_enriched`、`handoff_offer`、`room_cobuild_delta`、
  `room_proposal_created`、`room_proposal_decided`、`indoor_layout_updated`、`photo_pinned`、`memory_added`。
  未知 type 静默忽略（返回 null）。
- 字段兼容：`canonicalizePayloadKeys` 把 camelCase 归一到 snake_case；`mergeWrappedObject(data,"proposal")`
  兼容 payload 多包一层（:478-521）。payload 里的 id 兼容 `proposal_id|proposalId|id`、`pin_id|pinId|id`、`memory_id|memoryId|id`。
- 背压：`MutableSharedFlow(extraBufferCapacity = 32)`，溢出丢最旧、不阻塞（:115）。
- 重连：指数 `2s * 2^min(n,5)`，上限 30s，抖动 ±25%，即 0.75~1.25 倍（:532-543）；
  Android `ConnectivityManager` 网络恢复回调 → 取消退避、清零重试、立即重连（:140-152, 206-219）；
  手动 `triggerReconnectNow()`（:193）。
- 版本降级：连接失败或服务端明确 404 时置 `disabledForV1`，本次进程内不再尝试（:320-336），
  因为 V1 网关没有该通道（`/health.features.events_ws` 也可作判据）。

### 4.2 房间通道 `TogetherSocketClient` → `GET /ws`

- URL 推导 `deriveTogetherWebSocketUrl`（TogetherSocketClient.kt:897-940）：
  - scheme：`https|wss→wss`，其余 `→ws`；保留端口；
  - path：已是 `/ws` 则原样；含 `/room/`、`/native/`、`/join/` → 替换为 `/ws`；否则 `<path>/ws`；
  - query：从 `/join/<ticket>` 抽 ticket → `?ticket=<urlencoded>`；重连时用 `?resume=<resume_token>`
    （有 resume 时**丢弃**原 ticket/resume）。
- 握手头（:205-217）：
  `Origin: http(s)://host[:port]`、`X-Together-Native-Client: android-v1`（一起看用 `android-watch-v1`），
  有 session token 时再带 `Authorization: Bearer` + `X-Companion-Mobile-Token`。
- 就绪握手：`openAndAwaitReady(timeout=10s)` 等到 `ready` 帧，拿到权威 `room.id`（重连用 `X-Together-Resume`）
  与 `resume_token`（:224-267）。`ready` 失败/超时即报错，**不要**不等待就发消息。
- 入站帧 `type`（解析清单，:604-895；值为小写比较）：
  `ready`、`call_tts`、`call_tts_language`、`audio|audio_chunk|tts_audio|companion_audio`（base64 音频，
  `sample_rate` 默认 24000）、`tts_fallback`、`stop_audio`、`status`（值 `speaking/listening/idle`）、
  `speaking|companion_speaking|tts_state`、`user_text|transcript|asr|user_transcript`、`bot_delta`、
  `bot_text|reply|companion_reply|assistant_text|chat`、`comment|companion_comment`、`media_ready`、
  `media_resolving`、`media_error|error`、`notice`、`novel_library|novel_chapter|novel_state`、`mode`、`pong`、
  `playback_sync|sync|watch_sync`。
- 出站帧（:290-550）：`call_state{active}`、`call_activity`、`call_idle{local_time,timezone}`、
  `audio_utterance{audio(base64), mime_type:"audio/wav", sample_rate}`、`call_frame{active, frame?}`、
  `user_text{text,…}`、`player_state{…}`、`watch_frame{reason∈manual|opening|scene_change|heartbeat|ending,…}`、
  `resolve_media{url}`、`novel_library_request`、`novel_open`、`novel_chapter_request`、`novel_progress`、
  `interrupt`、`ping`、`set_mode{mode}`、`set_call_tts{enabled}`、`set_call_tts_language{language}`、
  `set_watch_tts{enabled}`。
- 音频编码：**不是 WebRTC**。麦克风 16-bit signed LE PCM（默认 16 kHz 单声道）→ 手写 44 字节 RIFF/WAVE 头 →
  Base64 → `audio_utterance`；服务端回包为 base64 音频（`audio_base64|audio`，mime 默认 `audio/wav`，采样率默认 24 kHz）。
  二进制 WS 帧亦按 `audio/pcm`、24000 Hz 处理（:565-578）。`wrapPcm16AsWav` 见 :1104-1139。
- 视频：`call_frame` 携带 **JPEG 缩略帧**（客户端注释 :342 `sendVideoFrame(jpegBytes)`），服务端做多模态理解，
  **不是连续视频流**；没有编解码器协商、没有 SDP/ICE/RTCP、没有 RTP。
- 心跳：业务层 `{"type":"ping"}` → `pong`；传输层 OkHttp `pingInterval=25s`（NetworkModule.kt:37）。
- 背压：`MutableSharedFlow(extraBufferCapacity = 64)`（:151）；发送全部 `webSocket.send(...)` 异步，失败返 false，
  不排队不重发（由上层状态机重建连接）。
- 状态机关键状态名：`call_state(active)` / `call_activity` 心跳 / `call_idle` 结束 / `set_mode` 切场景 /
  `speaking_state` 驱动嘴型与打断；`ready` 为唯一进入点，`stop_audio{interrupted}` 为打断点。

---

## 5. 本地数据

### 5.1 Room 数据库（version = 5，identityHash `39cb5472f5c1d9a594e88b2aed1c2cf0`）

证据：`app/schemas/com.companion.space.core.database.CompanionDatabase/5.json`；建表与迁移 CompanionDatabase.kt:15-149。

| 表 | 主键 | 字段（列名 = snake_case） | 索引 |
|---|---|---|---|
| `saved_places` | id | id, name, kind, latitude, longitude, radius_meters, aliases_csv, parent_name, coord_system | — |
| `location_trail` | id | id, latitude, longitude, coord_system, provider, accuracy_meters, address_label, motion_state, recorded_at_ms, first_recorded_at_ms | recorded_at_ms |
| `diary_entries` | id | id, title, content, mood_emoji, author_role, created_at_ms, updated_at_ms, tags_csv, weather_label, location_label, image_uri, audio_uri, is_pinned, is_draft, synced_at_ms, sync_moment_id | created_at_ms, updated_at_ms |
| `anniversaries` | id | id, title, target_date_iso, emoji, note | — |
| `game_stats` | game_type | game_type, game_title, user_wins, companion_wins, draws, last_played_at_ms | — |
| `watch_resume` | media_url | media_url, title, position_ms, duration_ms, updated_at_ms | — |
| `local_books` | id | id, title, file_name, mime_type, chapter_title, paragraph_index, total_paragraphs, local_path, synced_to_server, updated_at_ms | updated_at_ms |
| `moment_history` | id | id, moment_id, kind, caption, location_label, pinned_to_map, created_at_ms | created_at_ms |
| `geofence_events` | id | id, place_name, place_kind, event_type, latitude, longitude, occurred_at_ms | occurred_at_ms |
| `pending_travel_events` | id | id, event_id, event_kind, event_type, payload_json, occurred_at_ms, created_at_ms, retry_count, last_attempt_at_ms | event_id（唯一）, created_at_ms |

迁移策略（**无 destructive fallback**）：
- 1→2：`saved_places` 加 `parent_name`；建 `geofence_events`（:45-68）
- 2→3：`diary_entries` 加 10 列（updated_at_ms/tags_csv/weather_label/location_label/image_uri/audio_uri/is_pinned/is_draft/synced_at_ms/sync_moment_id）+ 回填 `updated_at_ms=created_at_ms`（:69-87）
- 3→4：建 `pending_travel_events` + `location_trail` 索引（:88-113）
- 4→5：`saved_places.coord_system`、`location_trail.first_recorded_at_ms` 等（:114-149）

DAO 关键查询（Daos.kt）：
- 位置轨迹：`observeSince(sinceMs, limit=200)`、`getRecent(50)`、`getLatest()`、`pruneOlderThan`（:26-60）
- 日记：`observeAll` 按 `is_pinned DESC, updated_at_ms DESC, created_at_ms DESC`；`search(query)` FTS/LIKE；
  `observePendingSync()`（`synced_at_ms=0`）→ 供 outbox 重放（:65-117）
- 本地书：`updateProgress(bookId, chapterTitle, paragraphIndex, …)`、`markSynced`（:163-186）
- 待发行程：`getPending(limit=50)` 按 `occurred_at_ms ASC, id ASC`；`enqueue` 用 `OnConflictStrategy.IGNORE`
  （靠 `event_id` 唯一索引天然去重）；`markAttemptFailed`、`pruneExpired(beforeMs, maxRetries=12)`（:213-240）

### 5.2 DataStore / Preferences 键清单

- 文件：`companion_privacy_settings`（Preferences DataStore，PrivacySettingsStore.kt:34-37）。
- Token vault 独立在 SharedPreferences `companion_space_token_vault_v1`（§2.6）。
- 键（PrivacySettingsStore.kt:150-240 的 `KEY_*` 常量；默认值见 `mapPreferences` :250-400）：

  **连接/身份**：`gateway_base_url`、`gateway_fallback_urls`（\n 分隔）、`trusted_cleartext_hosts`（\n 分隔）、
  `device_name`、`custom_role_alias`
  **隐私开关（默认全 false）**：`health_connect_enabled`、`health_steps_enabled`、`health_sleep_enabled`、
  `health_heart_rate_enabled`、`health_blood_pressure_enabled`、`health_exercise_enabled`、
  `now_playing_enabled`、`gentle_routine_enabled`、`screen_heartbeat_enabled`、
  `location_sharing_enabled`、`foreground_activity_enabled`
  **生命信号**：`life_signals_enabled`、`life_signal_enabled_categories`、`life_signal_custom_packages`、
  `life_signal_detail_level`、`life_signal_transient_ttl_hours`(2~6)、`life_signal_persist_transient`、
  `system_context_signals_enabled`
  **位置/行程**：`location_share_mode`(OFF/CONTINUOUS_BACKGROUND/…)、`location_paused_until_epoch_ms`、
  `location_activity_note`、`activity_privacy_mode`、`coord_system_mode`(AUTO/WGS84/GCJ02/BD09)、
  `travel_reaction_mode`、`proactive_travel_mode`、`unified_travel_mode`、`active_trip_plan_json`
  **WiFi 锚点**：`home_wifi_anchor_hash`、`home_wifi_anchor_label`、`work_wifi_anchor_hash`、
  `work_wifi_anchor_label`、`wifi_anchor_salt`、`wifi_anchor_last_confirmed`、`wifi_anchor_last_left_home_ms`
  **地图/外观**：`map_feature_mode`、`theme_mode`、`accent_palette`、`dynamic_avatar_theme_enabled`、
  `frosted_depth`、`custom_avatar_path`、`day_wallpaper_path`、`night_wallpaper_path`、
  `atmosphere_particles_enabled`、`haptic_intensity`、`live_updates_enabled`
  **通话/一起看/阅读**：`call_talk_mode`、`call_tts_language`(默认 `follow_plugin_tts`)、
  `watch_together_auto_duck_audio`、`reader_font_size_sp`(14~24)、`reader_line_spacing`、
  `reader_font_choice`、`reader_paper_theme`、`reader_eye_care_filter`、`reader_auto_scroll`、
  `reader_volume_key_page_turn`
- 另有 `ServerCapabilityCache`（内存/轻持久，按 baseUrl 记 `/health.features` 与 QR 支持标记，
  GatewayApiClient.kt:155, 204-214）。
- `resetUiPreferencesPreservingConnection()` 明确保留连接元数据与隐私同意位（PrivacySettingsStore.kt:128-165）。

### 5.3 离线队列 / 同步

`OfflineOutboxSyncWorker`（core/sync/OfflineOutboxSyncWorker.kt）：
- 触发器：唯一作业名 `companion_offline_outbox_sync`，`OneTimeWorkRequest` + `NetworkType.CONNECTED` 约束，
  `ExistingWorkPolicy.REPLACE`（:246-296）。
- 退避：`BackoffPolicy.EXPONENTIAL` 起始 **30s**，最多 **6** 次（:270-286），失败超限 → `Result.failure()`。
- 批处理：行程事件每批 40 条（`MAX_TRAVEL_BATCH_SIZE`），队列最老 12 小时（`MAX_TRAVEL_QUEUE_AGE_MS`），
  位置重放最老 9 分钟（`MAX_LOCATION_REPLAY_AGE_MS`）（:229-231, 78-79, 115）。
- 冲突/失败判定：
  - 永久 4xx（除 408/409/429）→ 丢弃，不重试（`isPermanentClientFailure`，:205-209）
  - 网络离线（httpCode==0 或 errorCode 命中离线） → 保留、计 transient，`Result.retry()`（:210-212, 262）
  - 401 → `withAutoAuthRetry` 内部刷新一次 token 再重放（:213-228）
- 日记 → 动态同步：`buildDiaryIdempotencyKey(entity)` 生成幂等键（:238-244），成功后写
  `synced_at_ms` + `sync_moment_id`（Daos.kt:91-99）。
- 冲突解决：**服务端为准 + 幂等键去重**；本地不做字段级 merge，只做“未同步才发、成功即标记”。

---

## 6. 错误与用户体验层（NetworkErrorFormatter，iOS 可直接抄文案）

来源：core/network/NetworkErrorFormatter.kt。三段式 `{title, message, hint}`（:15-23）。

### 6.1 传输层分类（`formatThrowable`，:31-105）

| 判定条件 | title | message | hint |
|---|---|---|---|
| `MalformedIpAddressException` / 含“不是有效的 IP 地址” | 地址格式有误 | 地址格式有误，请检查是否多输或漏输了数字。 | — |
| URL 命中回环正则（127.0.0.1/localhost/::1/0.0.0.0） | 检测到本机回环地址 | 连接地址是电脑本机地址（127.0.0.1 / localhost / ::1），手机无法借此访问电脑上的陪伴小屋。 | 请改用电脑的局域网地址（如 192.168.x.x:6322）或 Tailscale 虚拟网地址（100.x.x.x:6322）。 |
| 含“公网/明文/HTTPS” | 连接安全提示 | 公网连接默认建议使用 HTTPS 加密地址，若这是你信任的自建服务也可选择仍用 HTTP 连接。 | 如支持加密访问，建议改用 https:// 开头。 |
| `SocketTimeoutException` 或 timeout | 连接响应超时 | 电脑端陪伴小屋长时间未回应，可能是服务正在冷启动、网络波动或端口被防火墙拦截。 | 请稍等几秒重试；若持续超时，请检查电脑防火墙是否放行了 6322 端口。 |
| `UnknownHostException` / unable to resolve host | 找不到目标主机地址 | 无法解析电脑端地址，请检查域名拼写或网络状态。 | 若使用 Tailscale 域名，请确认手机端 Tailscale 已开启；也可以直接改用 IP 地址连接。 |
| `NoRouteToHostException` / no route / network unreachable | 当前网络无法到达电脑 | 手机与电脑似乎不在同一个网络环境中。 | 请确认手机与电脑连接同一个 Wi-Fi，或两端都已开启 Tailscale。 |
| `ConnectException` / failed to connect / connection refused | 无法连上电脑端陪伴小屋 | 目标端口拒绝连接或未响应，请确认电脑端陪伴服务已启动且地址端口无误。 | 检查电脑是否处于休眠、网关端口（默认 6322）是否开启，以及电脑防火墙是否已放行。 |
| `SSLException` / ssl / certificate | 加密证书校验失败 | 安全连接握手失败，请检查服务端 HTTPS 证书是否有效。 | 局域网或 Tailscale 私网可直接改用 http:// 地址连接。 |
| 其他 `IOException` | 网络连接中断 | 与电脑端通信时连接意外断开，请检查 Wi-Fi 或移动网络状态后重试。 | 可尝试切换网络或在设置中运行「连接诊断」。 |
| 兜底 | 连接未能完成 | sanitize 后的原文 或 “暂时无法连接电脑端陪伴小屋，请稍后重试。” | 请确认电脑端服务正在运行，或打开「排查步骤」逐项核对。 |

### 6.2 HTTP 层分类（`formatHttpError`，:108-155）

优先级（自上而下）：
1. 错误码/文案含 `request_conflict`、“参数已变化”、“already used with different” →
   **“上次开局请求已过期，点「重试」即可重新创建房间”**（常量 :26）
2. `result_unknown`/`uncertain`/含 `request_id`/“暂不可确认” →
   **“房间状态暂未同步，点「重试」即可安全续接或重新开局”**（常量 :25）
3. 含 `expired` 或 (`qr` 且 400/404/410) → “配对二维码已过期或已使用，请在电脑端重新生成一张新的二维码后再扫。”
4. 401 → “身份验证未通过或令牌已失效，请检查配对令牌或重新扫码配对。”
5. 403 → “当前设备无权访问该接口，请确认配对状态是否有效。”
6. 404/405 → 服务端文案，否则 “电脑端未开启对应功能接口，请确认服务端插件已安装并更新。”
7. 409 → 服务端文案，否则 “当前操作仍在处理中，请稍候片刻再试。”
8. 5xx → 服务端文案，否则 “电脑端服务暂时繁忙或正在启动中（状态码 N），请稍后重试。”
9. 其他 → 服务端文案 / contextHint / “请求暂时未成功（状态码 N），请稍后再试。”

### 6.3 脱敏（`sanitizeRawMessage`，:170-200）

原始异常串一律过滤，禁止直出给用户：
- 含 `request_id`/`mobile_together_result_unknown`/“暂不可确认” → 固定文案（同 6.2-2）
- 回环地址 → “连接地址指向本机回环地址，请改用电脑的局域网或 Tailscale 地址。”
- timeout → “连接电脑端超时，请检查服务是否启动或防火墙是否放行端口。”
- failed to connect/refused → “无法连接到电脑端陪伴小屋，请检查服务是否运行及网络是否互通。”
- unable to resolve → “找不到对应的主机地址，请检查网址或 Tailscale 连接状态。”
- 正则黑名单（:205-208）：`java.net.`、`javax.net.`、`okhttp3.`、`sslhandshake`、`cleartext http traffic`、
  `econnrefused` 等一律不外显。
- **iOS**：等价做成 `NetworkErrorPresenter`，把 `NSURLError*` 映射到上表；过滤 `NSURLErrorDomain`、
  `-1004/-1001/-1003/-1200/-9802` 等原始串。

---

## 7. 「iOS 重写必须实现的协议行为」清单（按优先级）

### P0（做不到就连不上 / 会丢数据）
- [ ] base URL 归一化（补 scheme、去尾斜杠）+ 私网/回环/Tailscale 明文白名单 + 公网 HTTP 需显式信任（§1.1, §1.3）。
- [ ] **双请求头** `Authorization: Bearer` + `X-Companion-Mobile-Token`，每个请求都带（§0-3）。
- [ ] `POST /pair {device_name, device_id, user_id}`，鉴权=主 pairing_token；稳定 `device_id`（`android-` 前缀可改为 `ios-` 但必须持久化不变）。
- [ ] 统一信封解析：`ok/data/message/code/uncertain`；HTTP 非 2xx 与 `ok:false` 都要走错误路径（§3.1）。
- [ ] 404/405 降级：V2 端点缺失时回退 `/pair`、`/auth/devices`→空、地图→直连、WS→关闭（§2.7）。
- [ ] 401/临近过期处理：提前 300s 预刷新 + 刷新互斥 + 失败按 401 登出（§2.5）。
- [ ] token 存 Keychain（AfterFirstUnlockThisDeviceOnly），**绝不**落 UserDefaults/日志；写失败不清旧值（§2.6）。
- [ ] 保留幂等键：`request_id`（建房/游戏）、`event_id`（行程）、`idempotency_key`（动态），重试间**复用**（§3.3, §3.4）。
- [ ] Room v5 → iOS 用 Core Data/SQLite 同构表与迁移（§5.1）；行程离线队列 + 指数退避重放 + 12h/12 次上限（§5.3）。
- [ ] `/status` 解码必须容忍未知字段与部分缺失（服务端版本差异大）。

### P1（核心体验）
- [ ] `/events/ws`：建连后发 `request_presence`，处理 10 类事件，2s 起指数退避（上限 30s，±25% 抖动），网络恢复立即重连（§4.1）。
- [ ] 房间生命周期：`/room/prepare`（配对后预热）→ `/room/create`（90s 超时）→ 拿 `url` → 解析 ticket → `/ws?ticket=`（§3.3, §4.2）。
- [ ] Together WS：`ready` 握手（10s 超时）→ 保存 `room.id` / `resume_token` → 断线 `/ws?resume=`（§4.2）。
- [ ] 音频链路：16-bit PCM 16 kHz → 44 字节 WAV 头 → Base64 `audio_utterance`；播 base64 WAV（24 kHz 兜底）（§4.2）。
- [ ] 视频链路：JPEG 单帧 + `call_frame{active}`，不是 WebRTC（§4.2）。
- [ ] 位置上报 + 心跳 + **409 `mobile_location_reacquire_required` → 重新定位后重传**（§3.1 #15）。
- [ ] 设备态/活动/遥测/生命信号四类上报的字段齐全（字段名逐字对齐，§3.1 #17-20）。
- [ ] `/travel/event` 与 `/travel/plan`（GET/POST/DELETE），`data.plan` 与 `data` 两种包裹都解（§3.4）。
- [ ] 地图三接口合并（scene + bootstrap + state）+ 场景对话双字段 `{text,message}`（§3.5）。
- [ ] 错误文案表照搬（§6），原始异常脱敏。

### P2（增强/可选）
- [ ] QR 配对 `companion://pair?url=&code=&v=2&name=&urls=`（明文 URI，非 base64）+ 相册识别 + 去抖；服务端无该能力时优雅关闭入口（§2.1）。
- [ ] `/auth/devices`、`/auth/revoke` 设备管理（服务端无则隐藏）。
- [ ] `/companion/presence`、`/moment`、`/device/life-signals` 的 `serverUnsupported` 本地兜底。
- [ ] mDNS 局域网发现（`LanMdnsDiscovery`；iOS 用 `NWBrowser` 的 `_http._tcp`/Bonjour，需 `NSLocalNetworkUsageDescription` + `NSBonjourServices`）。
- [ ] 多端点漫游（primary + fallback，`/health` 快探 4s/5s 切换）（§1.1）。
- [ ] 头像/媒体鉴权仅在网关同源时注入（`GatewayImageAuthInterceptor` 语义，§1.3）。
- [ ] App 内更新检查（GitHub Releases，非网关）。

### 移植风险提示（写进实现评审）
1. **协议代差**：客户端是“V2+ 未来协议”，服务端 v7.5.2 只有 V1 集合；若照 Android 代码 1:1 搬，iOS 对 v7.5.2 会大面积 404。必须先做能力探测与降级矩阵（§2.7）。
2. **字段命名**：全部 snake_case（`@SerialName`），不要按 Kotlin 属性名写 JSON；否则服务端静默忽略导致“上报成功但无数据”。
3. **WS 不是 WebRTC**：不要引入 WebRTC 框架；照搬 base64 WAV/JPEG 帧协议，否则与房间服务不兼容。
