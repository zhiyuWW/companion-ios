---
title: 陪伴插件健康契约：跨仓库协作说明（iOS 作者版）
status: active
owner: iOS 主程
last_reviewed: 2026-12-07
related:
  - 13-healthkit-bridge.md
  - 04-protocol.md
  - 05-feature-matrix.md
  - 09-release.md
  - 12-server-contract-verified.md
---

# 陪伴插件健康契约：跨仓库协作说明（iOS 作者版）

> 给 iOS 作者的**一页协议共识**：插件侧保证什么、iOS 侧必须交付什么、双方各自不能做什么。读完本文不需要读插件源码；需要核对原始条款时，只看插件仓库的契约文档（下称「插件契约」）。
>
> 唯一契约来源：[APPLE_HEALTH_BRIDGE_20261207.md](../../companion-plugin-apple-health/docs/APPLE_HEALTH_BRIDGE_20261207.md)（兄弟目录，与本仓库同级，不在本仓库内：`companion-plugin-apple-health/docs/APPLE_HEALTH_BRIDGE_20261207.md`）。配套：[代码地图](../../companion-plugin-apple-health/docs/APPLE_HEALTH_BRIDGE_CODE_MAP.md)、[设计规范与经验](../../companion-plugin-apple-health/docs/APPLE_HEALTH_BRIDGE_DEV_NOTES.md)。本文与插件契约冲突时，以插件契约为准。

## 1. 双方角色与边界

| 侧 | 负责 | 不负责 |
| --- | --- | --- |
| 插件作者（服务端） | 端点与三入口、鉴权与身份绑定、请求校验、按天幂等存储、健康摘要投影、私聊边界、版本发布与保留期清理 | 采集 HealthKit、生成摘要文案、主动拉取手机数据、写回 HealthKit |
| iOS 作者（客户端） | HealthKit 只读采集、按日聚合、本地上传开关、组装与校验 DTO、Outbox 上传与重试、404 降级、隐私清单与 entitlement | 生成摘要文案、决定摘要口径、伪造用户身份、上传原始样本 |

一句话边界：**服务端只接收聚合后的「每日一行」数据，不反向拉取、不写回 HealthKit、不读手机上的原始样本**。数据始终在手机上，插件能做的只有接收与投影。

## 2. 插件作者的承诺（可验收）

### 2.1 端点与入口

- 方法/路径：`POST /health/snapshot`，`Content-Type: application/json; charset=utf-8`。
- 三入口同时可达（前缀由插件路由循环自动生成）：
  - `/health/snapshot`
  - `/astrbot_plugin_private_companion.reality/mobile/health/snapshot`
  - `/astrbot_plugin_reality_companion/mobile/health/snapshot`
- 端口复用手机通道 `mobile.host:mobile.port`（默认 `0.0.0.0:6322`），不新增端口，也不走 AstrBot Web 服务。
- 请求体上限 262144 字节（256KB）。

### 2.2 鉴权与身份绑定

- 请求头二选一：`X-Companion-Mobile-Token: <session_token>` 或 `Authorization: Bearer <session_token>`。
- 身份**只由令牌绑定的 `allowed_user_id` 决定**；请求体不接受 `user_id` 或任何声明身份的字段，出现即 403。
- `device` 只用于诊断展示，不参与身份判断。

### 2.3 成功/失败信封

- 成功只有一种：`{"ok": true, "data": {...}}`。
- 失败只有一种：`{"ok": false, "message": "..."}`。
- **没有** `code`、`uncertain` 等第二套字段；错误分类完全由 HTTP 状态码承载。Android v2 的五字段信封与 `/companion/presence` 不是本插件契约。

### 2.4 错误码语义表（客户端动作已约定）

| HTTP | 信封 | 触发 | iOS 应做 |
| --- | --- | --- | --- |
| 200 | `{"ok":true,"data":{...}}` | 有写入（`accepted:true`）、幂等重放、或全天被拒（`accepted:false`） | 按 `accepted` / `days_rejected` 记账；`accepted:false` 是正常收讫，不重试 |
| 401 | `{"ok":false,"message":"未授权的移动端请求"}` | 缺令牌、令牌无效/过期、会话与 pairing 不匹配、插件运行时已停止 | 单飞刷新会话后重试一次；仍 401 保留 Outbox 条目，不删数据 |
| 403 | `{"ok":false,"message":"请求身份与令牌绑定不符"}` | 请求体出现 `user_id` 或声明身份的字段 | 丢弃当前批并告警：属客户端缺陷，不自动重试 |
| 404 | aiohttp 默认非 JSON（`404: Not Found`） | 服务端为旧版本（无此路由）或前缀拼错 | `isEndpointUnavailable` → 静默降级、写能力位、不弹错、**不换旧前缀重试** |
| 405 | 同上 | 路径存在但方法不对（客户端缺陷） | 同 404 处理并记告警 |
| 413 | `{"ok":false,"message":"请求体过大"}` | body > 256KB | 裁剪天数、去空日后重试 |
| 422 | `{"ok":false,"message":"请求体无效：<原因>"}` | `schema_version` 错、`source` 越界、`days` 为空或超 30、时区非法、日期/范围/枚举非法 | 不自动重试同一 payload；记日志并上报诊断 |
| 5xx | `{"ok":false,"message":"服务端处理失败"}` | 存储失败、内部异常 | 指数退避重试，复用同一 `request_id` |

### 2.5 幂等与单调守卫

- 幂等键是 `(user_id, source, date)`，`user_id` 由令牌决定，`source` 本期只收 `healthkit`，`date` 是本地日 `YYYY-MM-DD`。同一键永远只有一行。
- 写入规则：新 `captured_at` **严格大于**已存值 → 覆盖整行；相等 → 幂等覆盖（`deduplicated: true`，不报错）；小于 → 拒绝该天（`stale_captured_at`），旧快照不覆盖新快照。
- `request_id` 只作审计回执与日志，**不是幂等键**；复用同一 `request_id` 重放不会触发服务端去重或 409，但也不会造成重复行。

### 2.6 部分天被拒的语义

- 部分天失败仍是 HTTP 200、`accepted:true`（至少写入一天），被拒项逐条列入 `days_rejected`：`{"date": "...", "reason": "..."}`。
- `days_rejected[].reason` 枚举：`invalid_date` / `date_out_of_range` / `no_metrics` / `stale_captured_at` / `invalid_workout`。
- 一天都没写成功（全部 `no_metrics` / `stale_captured_at` / 越界）仍是 **HTTP 200 + `accepted:false`**：按「已成功收讫、无需重试」处理，不要当故障。
- 4xx 只留给结构性错误、身份错误与体积错误；空日不是错误。

### 2.7 保留期与清理

- 只保留每日一行，**90 天滚动**；插件在启动与每日首次写入时 purge，`purged` 计数只写日志、不进响应体。
- 本期不提供按源删除/撤回接口；用户停用上传后，已入库数据最多自然过期 90 天。

### 2.8 健康摘要只进私聊

- 摘要只在「私聊 + 插件侧 `health.enabled` 为真」时注入本轮模型请求；群聊永不注入。
- 摘要不写角色记忆、不写日记素材、不进关系档案，避免把「今天心率高」固化成长期人设判断。
- 摘要口径由插件统一投影（与华为源同一套指令），**不由 iOS 生成文案**。

## 3. iOS 作者需要交付的

### 3.1 字段与单位（细节以契约 §3.2 / §4 为准）

| 字段 | 类型与单位 | 约束 | iOS 落点提醒 |
| --- | --- | --- | --- |
| `schema_version` | int | 必须为 `1` | 常量，不做版本协商 |
| `request_id` | str | 1–64，`[A-Za-z0-9_.:-]`，可选 | 入队时生成，重放全程复用（审计用） |
| `source` | str | 白名单 `["healthkit"]` | 不是 `apple_health`，见 §7 差异说明 |
| `device` | object | `platform` 必须 `"ios"`；`name` ≤64 | 只用于诊断展示 |
| `timezone` | str | IANA 时区名 | 取 `TimeZone.current.identifier`；**模型当前没有该字段，需新增** |
| `captured_at` | number | epoch 秒，在 `[now-30d, now+10min]` | 单调守卫比较字段，同一批重放保持不变 |
| `days` | array | 长度 1–30 | 超 30 天由客户端裁剪，服务端直接 422 |
| `days[].date` | str | `YYYY-MM-DD`，`[today-30d, today+1d]` | 本地日字符串，**不要直接 encode `HealthDay.date: Date`** |
| `sleep.in_bed_min` / `asleep_min` / `deep_min` / `rem_min` | int 分钟 | 0–1440，可选 | 缺一个不影响整天；`inBed` 缺失时可用会话跨度兜底 |
| `sleep.awake_count` | int | 0–96，可选 | 夜醒次数 |
| `sleep.bedtime` / `waketime` | number epoch 秒 | 可选 | 该夜首末样本时间 |
| `resting_hr` | int bpm | 20–250，可选 | 平台日聚合值，不做样本平均 |
| `hrv_sdnn_ms` | number 毫秒 | 0–500，可选 | 保留 1 位小数 |
| `steps` | int | 0–200000，可选 | 当日累计 |
| `active_energy_kcal` | number kcal | 0–20000，可选 | 当日累计 |
| `workouts[].type` | str 枚举 | `running/walking/cycling/swimming/strength/other` | 契约 6 值；模型 5 值 1:1 透传（`walking` 必须保留），HK `swimming` 在模型补齐前归 `other` |
| `workouts[].start` | number epoch 秒 | 必填 | 运动开始 |
| `workouts[].duration_sec` | int 秒 | 1–86400 | **用秒**，不要把分钟取整后的值直接上报 |
| `workouts[].energy_kcal` / `distance_m` | number | kcal 0–20000 / 米 0–100000 | 单次运动消耗与距离 |

### 3.2 DTO 编码规则

- 端点常量：`GatewayEndpoint("/health/snapshot", availableOnV752: false)`；`isV2Only = !availableOnV752`。
- 显式写 `CodingKeys` 逐字 snake_case，不依赖 `.convertFromSnakeCase`；未知字段忽略、缺失字段 `decodeIfPresent`。
- 幂等字段登记：`idempotencyKeyField(forPath:)` 把该路径映射到 `request_id`（与现有建房/入房路径同型）。

### 3.3 降级：V2-only + 404 静默

- 必须登记 `availableOnV752: false`。404/405 一律静默降级：写能力位、落 `.unsupported`、不弹错、**不换旧前缀重试**。
- 若误登记为 V1，404 会先换旧前缀重试，最终判 `configurationMismatch`，用户看到红色配置错误并保留 `.failed` 条目。

### 3.4 上传开关

- 上传开关**默认关**；文案显式说明「只上传聚合日数据，不上传原始样本」。
- 开关只控制入队与重放，不代表删除本地已聚合数据或服务端已入库数据。

### 3.5 隐私清单与 entitlement

- `PrivacyInfo.xcprivacy` 增加健康/健身数据类别：Linked=true、Purpose=AppFunctionality、Tracking=false。
- 新增 `CompanionApp.entitlements`（`com.apple.developer.healthkit = true`）并在工程中登记。
- 写权限保持空集（`shareTypes = []`），因此不需要 `NSHealthUpdateUsageDescription`。
- 免费 Apple ID 通常无法启用 HealthKit capability：缺 entitlement 时必须降级为「当前签名不支持健康读取」，不崩溃。

### 3.6 Outbox 幂等重放

- 入队时生成 `request_id` 并全程复用；401 单飞刷新后重试一次；5xx 与网络错误退避重试并保留条目。
- 4xx 中 403/404/405/422 不自动重试、丢弃并记诊断；404/405 落 `.unsupported` 静默降级。
- 飞行模式下写入照常入队；恢复网络后按序重放，服务端幂等键保证不重复写。

### 3.7 两个窗口与后台交付

- 上报窗口 30 天（`lookbackDays = 30`），卡面摘要窗口 7 天（`windowDays = 7`），两个数字不要混用。
- 本期不做 `HKObserverQuery` / `enableBackgroundDelivery`；上传统一走「打开 App → 读取 → 入 Outbox → 重放」。

## 4. 互相理解对照表（核心）

| iOS 希望 | 插件能给 | 不能给的原因与替代 |
| --- | --- | --- |
| 后台自动同步（观察式查询 + 后台交付） | 本期不提供后台交付服务端配套 | 服务端无法主动拉取，后台交付受 entitlement 与系统调度限制；替代：Open App 时补拉最近 30 天入 Outbox 重放 |
| 服务端清洗床数据、剔除异常样本 | 只做格式/范围校验与 `no_metrics` 剔除 | 服务端看不到原始样本，无法判断哪段是床；替代：客户端按契约 §4 聚合，`in_bed_min` 可缺省 |
| 摘要文案由 iOS 生成 | 摘要只由插件统一投影 | 两端文案会漂移，且用户可见口径必须与华为源一致、可审计；替代：iOS 只给结构化数据 |
| 血压/血氧进本期 | 本期契约不含（`HealthDay` 无字段，契约外字段被忽略） | 模型未扩，写入即返工；替代：P2 再谈，需先扩契约 + 字段三处同改 |
| 实时心率 / 连续监测 | 只收当日静息心率与 HRV 聚合 | 非实时监测产品口径，实时流会改变存储与隐私边界；替代：日级聚合 |
| 华为账号在 iOS 代登录 | 不提供 | 重复无收益，插件已有网页端华为绑定；替代：iOS 只做 HealthKit 源 |
| 服务端主动拉取手机数据 | 不提供 | HealthKit 数据在手机上，服务端无法反向访问；只有客户端 push |
| 更高上传频率（每次打开都传、每小时传） | 日级足够；重复上报被幂等键吸收 | 摘要按天消费，高频只产生重复 upsert 与日志噪声；替代：日级 + 补传窗口 |
| 服务端返回逐字段清洗/错误明细 | 只回 `accepted` / `days_written` / `days_rejected` | 健康数值明细不进响应与日志（隐私边界）；替代：`days_rejected` 的 date + reason 足够定位 |
| 服务端按源删除/撤回数据 | 本期不做删除接口 | 避免多一条删除路径与鉴权面；替代：停用开关 + 90 天滚动自然过期 |
| 服务端给健康建议或诊断 | 不提供；摘要只作感知背景、非诊断 | 产品与合规红线（沿用健康注入指令）；替代：陪伴式非诊断表述 |

## 5. 待 iOS 作者确认的 3 个问题

> 三项都不阻塞 M23a；请在 `13-healthkit-bridge.md` 的 M23b 节或新 ADR 里勾选/回复，默认取法未反对即生效。

- [ ] **① 端点是否登记 V2-only？** —— **默认：是**。`availableOnV752: false`，404/405 不得换旧前缀；若改为 V1，需插件侧先改契约并出 ADR。
- [ ] **② 血压/血氧是否进 M23b？** —— **默认：不进**，留 P2。若进，必须先扩插件契约 §3.2/§4 与 `HealthDay` 字段，双侧测试同 PR。
- [ ] **③ 运动时长用秒还是分钟？** —— **默认：秒**（`duration_sec`）。`HealthSnapshotModels.swift` 里的 `durationMinute` 只用于本地展示，上报必须换算成整数秒。

## 6. 联调与验收清单

### 6.0 不等插件发版：现在就能联调（契约 mock 服务）

插件端 P0 已实现并随仓库提供**契约 mock 服务**，行为与服务端逐条对齐（三入口、全部错误码、内存幂等、`captured_at` 单调守卫）。iOS 侧不必等 ≥7.5.8 发版即可跑通「采集 → 组合 → 上报 → Outbox 重放 → 降级」全链路。

```bash
# 在插件仓库根启动（默认 127.0.0.1:6399，token dev-token，时钟冻结可复现）
python3 tools/apple_health_mock_server.py --port 6399 --frozen-now 1796603880
# 三入口（与真实网关 canonical_routes + legacy_prefixes 展开一致）：
#   /health/snapshot
#   /astrbot_plugin_private_companion.reality/mobile/health/snapshot
#   /astrbot_plugin_reality_companion/mobile/health/snapshot
```

可用夹具（插件仓库 `fixtures/apple_health/`）：`request-7days.json`（7 天，含睡眠与运动）、`request-minimal.json`、`request-stale.json`、`request-invalid-user-id.json`、`request-invalid-schema-v2.json`、`request-invalid-31days.json`，以及 `responses/` 下 10 个**期望响应体**——iOS 侧可直接把这 10 个当契约断言基线（含 401/403/404/405/413/422 与 `accepted:false` 的 stale 场景）。

自检（服务端视角，180 秒内可复现）：

```bash
T='X-Companion-Mobile-Token: dev-token'
curl -s -X POST http://127.0.0.1:6399/health/snapshot -H "$T" -H 'Content-Type: application/json' \
  --data @fixtures/apple_health/request-7days.json
# 期望 一次：accepted=true days_written=7 deduplicated=false
# 期望 重放：accepted=true days_written=7 deduplicated=true（行数不变）
curl -s -X POST http://127.0.0.1:6399/health/snapshot -H "$T" -H 'Content-Type: application/json' \
  --data @fixtures/apple_health/request-stale.json
# 期望 accepted=false days_written=0，两天均 stale_captured_at
```

### 6.1 联调前置条件

- 插件版本 **需含健康端点的那次合入**（`feat/apple-healthkit-snapshot` 分支）；截至 **7.5.9（`9202f84`，2026-12-07 main 最新）** 主分支**仍没有** `/health/snapshot`，故 7.5.7/7.5.8/7.5.9 上 404 均属预期行为。
- **仅在没有 mock 时**才必须等 ≥7.5.8；有 mock 时把客户端 baseURL 指向 `http://127.0.0.1:6399` 即可先联调。
- 通道已启用：`mobile.enabled = true`、`mobile.pairing_token` 已配置、6322 端口可达。
- 配对令牌有效且未过期（`mobile.session_ttl_hours` 默认 168）；换过令牌后旧会话整体失效。
- iOS 上传开关默认关；开启后才会入 Outbox。

### 6.2 联调步骤

1. 真机授权（只读，`shareTypes = []`）→ 页面出现五态可用性之一，拒绝授权不影响其他功能。
2. 拉取最近 7/30 天 → 本地卡面 7 天摘要正常，空数据显示「暂无数据」而不是拼 0。
3. 开启上传 → 私聊发一条消息 → 摘要出现 Apple 源数据（只在本轮感知块，不进群聊）。
4. 开关验证：关插件侧 `health.enabled` → 摘要立即消失；iOS 侧关上传开关 → 不再新增/重放（已入库数据保留 90 天，不等于删除）。
5. 飞行模式写入 → 恢复网络 → Outbox 按序重放，`request_id` 复用，服务端返回 200 且行数不重复。
6. 旧插件版本（或临时移除路由）→ 404 静默降级：不弹错、不换旧前缀、Outbox 落 `.unsupported`。

### 6.3 双方各自判据

| 侧 | 通过判据 |
| --- | --- |
| 插件侧 | 三入口均 200；同一 `(user, source, date)` 重放后仍一行；`captured_at` 单调守卫生效；私聊有、群聊无；华为相关测试全绿且默认路径无 diff；日志不含健康数值明细 |
| iOS 侧 | 拒绝授权不崩；上传开关默认关；404/405 无弹窗；重放不重复写、不丢条目；`PrivacyInfo` 与 entitlement 就绪；页面文案写明不上传原始样本 |

### 6.4 端点探测语义（**会导致误判，务必按此实现**）

`HealthEndpointProbe` 目前用「空 `days` 探针」判断端点是否存在，并把 404/405 判为不支持。在 **≥7.5.8 的新服务端**上，空 `days` 会命中契约校验返回 **422**（`days` 长度必须 1..30），而不是 404——若把 422 当失败，会出现「端点明明存在却永远判为不支持」的静默降级。

判定表（实现口径）：

| 探针响应 | 结论 | 理由 |
| --- | --- | --- |
| **404 / 405**（且非 JSON 信封） | `.unsupportedEndpoint` | 旧服务端或前缀错，唯一可判「无此端点」的信号 |
| **422**（`{"ok":false,"message":"请求体无效：…"}`） | **`.available`** | 路由存在且已过鉴权，只是探针本身不合契约 |
| 401 / 403 | `.available`（并触发一次单飞刷新后重试） | 路由存在，身份问题另行处理 |
| 200 | `.available` | 空 `days` 不应 200，出现即视为实现漂移，记诊断 |
| 网络错误 / 超时 | 保持「未知」，不改判 | 不可达 ≠ 不支持 |

更稳的替代（可选）：探针直接发 `request-minimal.json`（1 天、单指标），既验证路由也验证首次写入，代价是多写一行真实数据。

### 6.5 三处字段差异的裁决（插件侧已定，按此改客户端）

iOS `docs/13-healthkit-bridge.md` §9 列出的三处冲突，**一律以插件契约 `docs/APPLE_HEALTH_BRIDGE_20261207.md` 为准**（该契约已实现并有 16 条服务端测试固化）：

| 项 | iOS 现状（按 13 号文实现） | 契约要求 | 改动点 |
| --- | --- | --- | --- |
| `source` | `"apple_health"` | `"healthkit"`（白名单仅此一值，否则 422） | `HealthSnapshotRequest.appleHealthSource` 常量 |
| 运动时长 | `duration_min`（分钟） | `duration_sec`（整数秒，1–86400） | `HealthSnapshotWorkout.CodingKeys` + 换算（`durationMinute * 60` 取整） |
| 顶层版本 | 无字段 | 必填 `schema_version: 1`（其他值 422） | `HealthSnapshotRequest` 新增 `schemaVersion`，编码为 `schema_version` |

另需补两个契约**必填**项，iOS 现状易漏：`timezone`（IANA 名，如 `Asia/Shanghai`，服务端用 `zoneinfo` 校验，非法即 422）与 `captured_at`（epoch 秒，须在 `[now-30d, now+10min]` 内）。其余口径不变：信封只 `ok/data` 或 `ok/message`，无 `code`/`uncertain`；`request_id` 只作审计，幂等由 `(user, source, date)` + `captured_at` 单调守卫保证。

### 6.6 联调完成的最小证据集

插件侧（作者自留）：16 条单测 + 网关回归 14 条全绿、mock 六场景响应与 `fixtures/*/responses/` 逐字节一致。

iOS 侧（发给插件作者的截图/日志，去掉健康数值明细）：① 首次上报 `accepted:true, days_written=N`；② 同 payload 重放 `deduplicated:true` 且行数不变；③ 旧 `captured_at` 重放得 `accepted:false` 且 UI 不弹错；④ 断网后重放复用同一 `request_id`；⑤ 关掉 mock 后 404 → `.unsupportedEndpoint` 且不弹窗。

## 7. 变更与沟通流程

- **契约唯一来源**：插件仓库 `docs/APPLE_HEALTH_BRIDGE_20261207.md`；代码地图与经验文档只辅助定位，不构成契约。
- **改字段/枚举/单位/错误码** = 同一个变更里改：插件主文档 §3/§4/§6/§10 + 代码地图对应行 + 插件测试；iOS 侧 `13-healthkit-bridge.md` + 新 ADR + 双侧契约测试。禁止单边先改实现再倒逼契约。
- **iOS 侧文档同步顺序**：`13-healthkit-bridge.md` → 新 ADR（在 `docs/07-decisions/README.md` 登记索引）→ `04-protocol.md` → `05-feature-matrix.md` → `02-code-map.md` → `09-release.md` → `12-server-contract-verified.md`；`docs/spec/` 是只读快照，不动。
- **13 号文档的已知差异（M23b 时一并订正，本文不复述错误版本）**：13 号 §3 示例的 `source: "apple_health"` 应为 `"healthkit"`；`duration_min` 应为 `duration_sec`（秒）；响应信封没有 `code`/`uncertain`；`request_id` 不是幂等键（幂等由 `(user, source, date)` + `captured_at` 保证）。
- **争议升级**：先在插件仓库开 Issue，正文附「字段差异表」（字段 / 现行契约 / iOS 希望 / 原因 / 影响面），由插件作者裁决；跨仓库不可逆决策走 iOS ADR，并在插件主文档 §10 登记。
- **版本口径**：插件 ≥7.5.8，具体 tag 由插件发布流程定；iOS 侧不写死插件 commit。

## 8. 明确不做与红线

- 健康摘要**不进群聊**；群聊永不注入健康上下文。
- 不上传原始样本：HealthKit 原始样本只在内存聚合后即丢，落盘与网络只出现日聚合值。
- 不做诊断口吻、不给医疗建议；摘要只是陪伴语境里的感知背景。
- 不跨用户合并：身份只由令牌绑定，数据不会在用户之间共享或拼接。
- 不在客户端伪造 `device` / `user` 身份：请求体出现 `user_id` 即 403。
- 不申请 HealthKit 写权限、不写回健康数据。
- 不依赖插件 `_register_mobile_api` 死代码、不新增第三端口、不复用 `/telemetry`。
- 不把 Android v2 五字段信封或 `/companion/presence` 当契约。
- 不改 `docs/spec/`，也不要把真实健康数据、令牌、内网地址写进 fixtures 或抓包。

> 维护约定：插件契约变更时，本文只更新「iOS 视角」的承诺与清单；条款本身以插件契约为准。
## 9. 给 iOS 会话的执行清单（照此做即可，不需要再等插件侧）

> 适用对象：正在 `companion-ios` 仓库推进 M33/M34 的那条会话。开工先读 `AGENTS.md` R1–R8 与本文 §6，再读本节。
> 总原则：**契约已冻结并已实现**（插件分支 `feat/apple-healthkit-snapshot`，16 条服务端测试固化），iOS 侧按契约改，不要再按 `13-healthkit-bridge.md` 的旧草案改；13 号文的订正随本批一起做。

### 步骤 1：起契约 mock，把链路先跑通（不动任何实现）

```bash
# 插件仓库根（另一台机器/同一台均可）
python3 tools/apple_health_mock_server.py --port 6399 --frozen-now 1796603880
# token: dev-token，三入口与真网关一致
```

把 `Endpoints.healthSnapshot` 的 host 通过**已有的可注入 baseURL / 环境配置**指向 `http://127.0.0.1:6399`（仅本地联调用，不得进提交的默认值、不得写进 fixtures）。App 的 ATS 例外按主机精确放行，不要开 `NSAllowsArbitraryLoads`。

### 步骤 2：按契约改 DTO（3 处改动 + 2 个必填字段）

| # | 文件/符号 | 改法 |
| --- | --- | --- |
| 1 | `HealthSnapshotRequest.appleHealthSource` | 常量值 `"apple_health"` → `"healthkit"` |
| 2 | `HealthSnapshotWorkout`（CodingKeys + 字段） | `duration_min` → `duration_sec`，整数秒（`durationMinute * 60` 取整，1–86400） |
| 3 | `HealthSnapshotRequest` | 新增 `schemaVersion: Int = 1`，CodingKeys 为 `schema_version`；**禁止**用 `.convertFromSnakeCase`（R6） |
| 4 | 同上 | 补必填 `timezone`（IANA 名，例 `Asia/Shanghai`；由 `TimeZone.current.identifier` 取，非法服务端 422） |
| 5 | 同上 | 补必填 `captured_at`（epoch 秒，须在 `[now-30d, now+10min]`，越窗 422） |

其余口径不改：信封只有 `{ok, data}` 或 `{ok, message}`（无 `code`/`uncertain`）；`request_id` 只作审计，幂等由 `(user, source, date)` + `captured_at` 单调守卫保证；workout 6 值枚举（`walking` 保留）；未知字段忽略、缺失字段 `decodeIfPresent`。

**改完先跑** `./Scripts/swift-test.sh`，并给新增/修改的 DTO 补编码断言（`schema_version`/`duration_sec`/`timezone` 必须出现在 JSON 里，且 `apple_health`/`duration_min` 不得出现）。

### 步骤 3：修端点探测判定（**必改，否则静默降级永不生效**）

见 §6.4。现状把 404/405 判为不支持，但新服务端对「空 `days` 探针」返回的是 **422**。判定改为：

| 探针响应 | 结论 |
| --- | --- |
| 404 / 405（非 JSON 信封） | `.unsupportedEndpoint` |
| **422**（`{"ok":false,"message":"请求体无效：…"}`） | **`.available`** |
| 401 / 403 | `.available`（并按既有单飞逻辑刷新一次后重试） |
| 200 | `.available`（异常，记诊断） |
| 网络错误/超时 | 未知，不改判 |

更稳的做法（推荐）：探针直接发 1 天最小合法 payload（对齐 `fixtures/apple_health/request-minimal.json`），既验路由也验首次写入。

### 步骤 4：按 §6.6 逐条取证（5 条，缺一条不算跑通）

1. 首次上报 → `accepted:true`、`days_written == 发出的天数`；
2. 同 payload 立刻重放 → `deduplicated:true`，服务端行数不变；
3. 发 `request-stale.json` → `accepted:false`、两天 `stale_captured_at`，UI 不弹错、不当失败重试；
4. 断网入队 → 恢复后重放复用同一 `request_id`，不重复写、不丢条目；
5. 关掉 mock（或指向 7.5.7）→ 404 → `.unsupportedEndpoint`，静默降级、不弹窗、不换旧前缀。

把插件仓库 `fixtures/apple_health/responses/` 下 10 个期望体当基线：iOS 侧的 Envelope/error 分支解码应能逐条对上（可加一个本地测试读这些 JSON）。

### 步骤 5：回报格式（发回插件作者，用于联合验收）

- 改动清单：`影响文档：docs/13-healthkit-bridge.md、docs/04-protocol.md、docs/02-code-map.md`（按 `10-maintenance.md` 矩阵）+ 测试条数变化；
- 5 条证据各一句话结果（不要贴健康数值明细，日志脱敏）；
- 未验项如实列：真机 HealthKit 授权、真网关（≥7.5.8）、后台交付。

### 红线（违反即打回）

- 不改 `docs/spec/`；不改 `/tmp/companion_android`；不改插件仓库 `vendor/` 下的插件副本。
- 不把 mock 地址、`dev-token`、真实健康数据提交进仓库或 fixtures。
- 不先改实现再倒逼契约：字段/枚举/单位/错误码有异议 → 按 §7 走「字段差异表」升级，不单边改。
- 在真服务端验证通过前，UI 不得出现「健康已同步到服务端」类文案（沿用 `13` 号文 §10 口径）。

### 插件侧同步在做的取证（iOS 可直接依赖）

- 服务端真 HTTP 集成测试（起真实 aiohttp 路由 + 真实 store + 真实鉴权，loopback 打 `POST /health/snapshot`），用于证明「路由/鉴权/信封/落库」在真请求下成立，而不是只跑 handler 单测；
- 合入 ≥7.5.8 后，插件侧出一份「测试 AstrBot 实例 + 真令牌」的连接清单（地址/端口/token 只私下传递，不进仓库）；那份清单到了再切真地址，之前一律用 mock。
