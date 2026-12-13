# docs/fixtures —— 协议样本（脱敏）

> 本目录有**两类**样本，用途不同：
> - **真实网关抓包**（`captures/`）：2026-12-07 对真实网关（本机 127.0.0.1:6322，AstrBot 插件 v7.5.2）
>   实测所得，**已脱敏**。配对令牌由用户当场提供，未写入仓库任何文件。这是端点行为的证据来源。
> - **spec 推导样本**（本目录根下 9 个 JSON）：按 [spec/01-protocol-and-data.md](../spec/01-protocol-and-data.md)
>   与 [04-protocol.md](../04-protocol.md) 的文字/结构描述**推导**而来，不是抓包。保留为回归基线。
>
> 两类冲突时**以真实抓包为准**，并按 [04 §7](../04-protocol.md) 走协议变更流程。
> ⚠ 本次真实抓包给出 20 条与 spec 推导样本/现有 DTO 不符的点，逐条见 §4；其中 3 条会让当前 DTO **解不出**真实报文。

## 1. 两类样本

| 类 | 路径 | 文件数 | 状态 |
|---|---|---|---|
| 真实抓包 | `captures/<域>/<端点>-<场景>.json`（约定见 [08-testing.md §2](../08-testing.md)） | 2 | 已脱敏、**尚未接入自动测试**（见 §3 末段） |
| spec 推导 | 本目录根下 9 个 JSON | 9 | 已接入 `ContractTests.allFixturesDecode` |

本次真实抓包清单：

| 文件 | 端点 | 抓包条件 |
|---|---|---|
| `captures/pairing/pair-success.json` | `POST /pair` | 200 成功；请求体由客户端构造（device_name/device_id/user_id） |
| `captures/status/status-success.json` | `GET /status` | 200 成功；配对后约 5 秒 |

未抓到：失败信封（4xx/5xx 的 `{ok:false,message,code}`）、`uncertain:true`、`/health`、`/ws` 帧、
`/room/*`、位置/设备/遥测/屏幕的**有数据**形态（本次各段均为 `available:false`）。

## 2. 脱敏口径（硬规则，提交前 grep 复核）

**真实抓包（captures/）**：按「同长度、同字符集形态」替换，结构（键名/嵌套/类型/数组长度/null 位置/数值类型）
保持与抓包一致，仅替换值：

| 字段 | 真实值特征 | 脱敏值 | 规则 |
|---|---|---|---|
| `session_token` | 43 字符、`[A-Za-z0-9]`（base64 无 padding 形态） | `FAKEDEMOSESSIONTOKEN` + 23×`0`（43 字符） | 同长度、同字符集，明显假 |
| `user_id` | 9 位数字串 | `100000001` | 同长度，明显假 |
| `connections.devices[0].device_name` | 18 字符真实设备名 | `iPhone Demo Device`（18 字符） | 假设备名 |
| `reality.mobile.host` | 7 字符服务端 bind 地址（IP 字面量） | `gw-demo`（7 字符） | 仓库内不出现 IP 字面量 |

保真处理（**不替换**，均非个人隐私，替换反而破坏引用一致性）：

- `connections.owner`（`astrbot_plugin_private_companion`）与 `reality.owner`（`companion_v2`）是
  服务端公开插件标识/模块名，已见 [04-protocol.md:24](../04-protocol.md) 与 spec/00；保留可证明「owner 字段到底是什么」。
- `reality.audio.devices[0]` 是服务端伪设备（`id = mode = system_default`，`name = label = 跟随系统默认输出`，
  `backend = not_scanned`），不是宿主硬件；保留以维持 `devices[].id ↔ selected_device_id ↔ mode` 的引用一致性。
- 时间戳（`paired_at` / `last_seen_at` / `session_expires_at`）保留真实抓包值：不具身份性，
  且 `session_expires_at` 的**小数秒**是本次要固化的类型证据（见 §4-4）。

**spec 推导样本（根下 9 个）**：沿用旧口径（固定假前缀 + 序号，如 `sess_demo_FAKE_DO_NOT_USE_0001`、
`ios-demo0001`、`user_demo_0001`）。注意该口径的 token **长度/字符集与真实值不同**，不可用于校验
「同长度」类断言；真实抓包一律按上表。

通用红线：任何真实 session_token、user_id、device_name、配对令牌、内网 IP、主机名都不得进入仓库。

## 3. 文件 → DTO → 测试 对照

| 文件 | 载荷 | Swift 类型 | 覆盖测试 |
|---|---|---|---|
| `captures/pairing/pair-success.json` | **真实** POST /pair 200（15 键 data） | `GatewayEnvelope<PairResponse>` | **待接入** `pairRealGatewaySuccessDecodes`（现在即可解，见 §4-6） |
| `captures/status/status-success.json` | **真实** GET /status 200（13 键 data） | `GatewayEnvelope<StatusData>` | **待接入** `statusRealGatewaySuccessDecodes`；⚠ 前置：先修 `GamesStatus.games`（§4-11），否则 `data == nil` |
| `envelope-success.json` | 成功信封 + /status 全字段 + 未知字段 | `GatewayEnvelope<StatusData>` | envelopeSuccess / unknownFieldsIgnored / allFixturesDecode / statusSuccessDecodesAndCarriesDualAuthHeaders |
| `envelope-failure-code.json` | 失败信封（带 code） | `GatewayEnvelope<StatusData>` | envelopeFailureWithCode |
| `envelope-uncertain.json` | `uncertain:true` | `GatewayEnvelope<JSONValue>` | envelopeUncertain |
| `pair-response.json` | spec 推导的 POST /pair 响应 | `GatewayEnvelope<PairResponse>` | snakeCaseVerbatim / allFixturesDecode / healthAndPairDoNotCarryAccessToken |
| `status.json` | spec 推导的 GET /status（含 unknown 段） | `GatewayEnvelope<StatusData>` | statusDecode / unknownFieldsIgnored |
| `timeline-page.json` | 本地时光流分页（非网关端点） | `TimelinePage` | timelinePageDecode / allFixturesDecode |
| `call-frame.json` | 房间 WS `call_frame`（1×1 JPEG） | `CallFrame` | callFrameBase64RoundTrip |
| `ws-event.json` | `/events/ws` 事件帧 | `WSEvent` | wsEventIdempotency |
| `unavailable-404.json` | 404 降级响应体（HTTP 404） | `GatewayEnvelope<StatusData>` | endpointUnavailable / notFoundAndMethodNotAllowedDegradeSilently |

`allFixturesDecode` 用**非递归** `contentsOfDirectory` 且断言 `count == 9`（[ContractTests.swift:125-145]），
所以 `captures/` 下的新文件不会被它扫到——**现有测试保持绿，但新样本也无人解码**。若把真实样本挪到本目录根下，
必须同步改 `ContractTests.swift` 的 count 与 switch 分支（协议变更，走 04 §7）。

## 4. 真实抓包 vs spec 推导样本：差异点清单

> 行内 `→` 左侧为 spec 推导样本/现有 DTO 的假设，右侧为真实网关行为。带 ⚠ 的是**会改变实现**的。

### 4.1 信封

1. ⚠ **真实信封只有 `ok` + `data` 两个键**；`message` / `code` / `uncertain` **键根本不存在**
   （不是 null）。spec 样本 4 个键齐全（如 `pair-response.json` 末 3 行）。当前 `GatewayEnvelope` 用
   `decodeIfPresent`，真实报文可解；但**客户端不能假设服务端一定会回 code**。
2. 本次未抓到失败/不确定信封，`code`/`uncertain` 的真实形态仍无证据（spec 里的
   `mobile_together_request_conflict`、`mobile_together_result_unknown` 继续保持「推导」标记）。

### 4.2 POST /pair

3. ⚠ `device_id` / `role_name` / `refresh_token` **真实响应里没有这些键**（spec 样本 3 个都有；
   `AuthSessionData` 也建模了它们）。实测 `PairResponse.deviceID == nil`、`roleName == nil`、
   `refreshToken == nil`：客户端只能沿用**请求时**自己生成的 `device_id`。
4. ⚠ `session_expires_at` 真实是**带小数秒的 double**（如 `1797217552.108314`），spec 样本写整数
   `1799999999`。`Double` 建模正确；任何 `Int`/`Date(timeIntervalSince1970: Int(...))` 的写法要改。
5. `/pair` 的 data 是**完整 status 快照 + 2 个会话键**（15 键 = /status 的 13 键 + `session_token` +
   `session_expires_at`）。spec 只说「status 同构」但样本只给了 together/games/capabilities 三段；
   真实还带 `connections/reality/location/device/activity/telemetry/screen` 七段。
   `PairResponse` 目前只建模其中的 4 段，**另 7 段被静默丢弃**。
6. ⚠ **配对响应不能当能力位真源**：抓包时 `/pair` 的 `capabilities` 12 位全 `false`、
   `together.modes == []`、`games.games == []`；约 5 秒后 `/status` 已全部 `true`（modes 4 个、games 7 个）。
   → 配对后必须再拉 `/status` 刷能力位，不能用 /pair 的返回值做 UI 灰化判断。

### 4.3 GET /status 段形状

7. ⚠ `connections`：真实 = `{owner, execution_path, active_sessions, devices:[{device_name, paired_at, last_seen_at, age_seconds, online, reports:{}}]}`（本机有 1 台已配对设备）。spec 样本里
   `connections` 是 `{ws:"idle"}` 或干脆没有；`StatusData` **完全没建模该段**。当前客户端拿不到
   「有几台设备在线/最后见到时间」。
8. ⚠ `reality`：真实 13 键（available/enabled/camera_enabled/home_enabled/home_available/health_enabled/
   owner/execution_path/managed_by_v2/users/audio/camera/mobile），其中 audio 14 键、camera 15 键、
   mobile 18 键（含 `session_ttl_hours=168`、`location_ttl_seconds=900`、`telemetry_ttl_seconds=3600`、
   `activity_ttl_seconds=900`、`camera.min_interval_seconds=60` 等全部 TTL/限流参数）。spec 完全没有该段，
   `StatusData` 未建模 → 整段丢弃。**这是本次最大的实现缺口**（客户端 TTL 现在只能写死）。
9. ⚠ `location` / `device` / `activity` / `telemetry`：真实形态是 `{available:false, reason:"no_recent_*"}`
   （本次无上报）。spec 样本给的是「有数据」形态（sharing/lat/lng/label、device_name/battery_percent…）。
   现有 DTO 没有 `available` / `reason`，**无法区分「服务端没收到上报」与「字段缺失」**，只能当 null。
10. ⚠ `screen`：真实 = `{available, streaming, online, last_report_at:null, age_seconds:null, reason}`；
    spec 样本只有 `{streaming:false}`；`StatusData` 未建模该段。
11. ⚠⚠ **`games` 是对象数组，不是字符串数组**：真实 = `{available, enabled, running, ready, blockers:[], games:[{game_type,label,description,enabled,mode}] × 7}`，`game_type` 形如 `native_v2:tictactoe`；
    spec 样本是 `games:["tictactoe",...]` 且无 `enabled`/`running`。`GamesStatus.games: [String]?`
    解码真实报文**抛 DecodingError**，被信封的 `try?` 吞掉后 `data == nil`（`isSuccess == false`）。
    实测：删掉 `games` 段后 `StatusData` 可正常解出——**这是 status-real 不能进测试的唯一硬阻塞**。
    修法（供 DTO owner）：`games: [GameDescriptor]?`（`game_type/label/description/enabled/mode` 全可选），
    或在 `GamesStatus` 自定义 `init(from:)` 同时兼容 `[String]` 与 `[GameDescriptor]`（真实 v7.5.2 只发对象）。
12. `together.blockers` / `games.blockers` 真实是**中文人话**（`“V2 内置一起的房间服务尚未启用”`、
    `“连接完成后同步游戏状态”`），不是 spec 假设的 machine code（`not_configured`）。
    类型仍是 `[String]` 兼容，但客户端**不能按相等值分支**，只能展示或按「非空=有阻塞」判断。
13. `together.modes` 真实顺序 `["call","novel","watch","work"]`；spec 样本 `["call","watch","novel","work"]`
    （[ContractTests.swift:27] 还断言了该顺序）。真实顺序不受控，测试不要按字面顺序断言。
14. `/status` 顶层 data 13 键；`StatusData` 未建模的 4 段：`connections`、`reality`、`screen`、
    `telemetry`（`map` 真实未返回，与 spec 一致）。

### 4.4 鉴权 / 版本判定

15. 真实 `/pair` 只回 `session_token` + `session_expires_at`，**无 refresh_token** → 与 04 §2.2
    「v7.5.2 无 /auth/refresh」一致，不必尝试刷新；到期只能重新配对。
16. 真实 `session_expires_at − paired_at = 604800s = 168h`，与 `reality.mobile.session_ttl_hours=168` 互证；
    04 §2.2 的 300s 预刷新窗口可按真实 TTL 复核。
17. ⚠ `api_version` 真实是 `1.0`，但响应带 `reality.managed_by_v2=true`、`connections.execution_path=v2_native`、`together.execution=v2_native`。→ **不能用 `api_version` 前缀判代际**（`HealthResponse.isProtocolV2` 的 `2.` 分支在真实机上永不命中）；V2 判据应改为 `reality.managed_by_v2` / `*_path == v2_native`（当前 DTO 没建模这些字段）。
18. `reality.mobile.host = "0.0.0.0"` 是服务端 bind 地址，客户端无用途（已脱敏为 `gw-demo`）。

### 4.5 与脱敏/测试相关的操作性结论

19. 真实 token 是 43 字符 base64url 形态（本次无 `-`/`_`/padding）；旧 spec 样本的
    `sess_demo_FAKE...` **长度只有 30**，不能用来测长度校验/Keychain 容量边界。
20. `captures/` 采用 [08-testing.md §2](../08-testing.md) 约定的 `<域>/<端点>-<场景>.json` 归档路径，
    与根下 spec 样本分开，保证 `allFixturesDecode` 的 `count == 9` 断言不破。

## 5. spec 推导样本的已知偏差（有意为之，部分已被真实抓包证实/修正）

1. **WS `event_id`**：spec/01 §4.1 的帧只有 `{type, data}`，没有 `event_id`。样本里的顶层
   `event_id` 是 **iOS 侧去重键**的示意形态；`WSEvent.eventID` 还兼容 payload 内 `event_id`，
   都没有时用 `type + payload canonical 串` 兜底。**真实 WS 帧本次未抓**，仍待确认。
2. **timeline 分页**：公开服务端 v7.5.2 **没有** timeline 端点（`GatewayApiClient.kt` 全文无 timeline path），
   该样本对应本地 Room v5 `diary_entries` 表的聚合分页，不是网关响应。
3. **/status 内层字段**：spec/01 只固化了外层键（`location/device/activity/together/games/map/capabilities`）；
   真实抓包显示服务端实际还有 `connections/reality/screen/telemetry`，且 location/device/activity/telemetry
   是 `{available, reason}` 包装——见 §4-7~§4-14，本轮已按真实形态新增样本。
4. **`call-frame.json` 的 JPEG** 是一个 1×1 像素的最小合法 JPEG，仅用于验证 base64 往返，不含真实画面。

## 6. 待办（本次未做，受写域限制）

- [ ] `GamesStatus` 改为对象模型并补解码测试（§4-11）——DTO 归 CompanionKit owner。
- [ ] 两条真实样本接入 `ContractTests`（需支持 `captures/` 相对路径的 fixture 读取）；注意 `allFixturesDecode`
      仍只扫根目录，建议单独加 `realGatewayFixturesDecode`。
- [ ] `docs/04-protocol.md` §2/§3 按 §4 更新（/pair 响应键、/status 段清单、V2 判据）——**协议变更流程要求**。
- [ ] `docs/08-testing.md` §2 的「现有 9 个全部按 spec 推导」「真机抓包后按 captures/ 归档」现状句需更新。
