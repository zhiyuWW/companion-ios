---
title: 健康数据桥接设计（Apple HealthKit → 陪伴插件）
status: proposal
owner: iOS 主程
last_reviewed: 2026-12-07
related:
  - 05-feature-matrix.md
  - 09-release.md
  - ../AGENTS.md
---

# 健康数据桥接设计（HealthKit → 陪伴插件）

健康摘要页按当前投递开关说明是否会尝试发送每日摘要；读取成功不代表已发送。首页速览在非可读状态隐藏所有数值和运动记录，即使内存中仍有上次快照。可读取时，「最近运动」按整个读取窗口中最新的运动开始时间选择，不要求今天也有运动。「昨晚睡眠」按醒来日归属，只使用本地今日的睡眠记录，不用旧夜数据填补空缺。

只读查询不得以写入授权状态判断用户是否允许读取。请求完成不代表已获准；有样本则展示，无样本时通过系统授权请求状态判断是否提示授权，不据空结果推断拒绝。

> 现状：陪伴插件（`astrbot_plugin_private_companion`，锁 `9202f84` / 7.5.9；线上网关实测仍为 7.5.7）的健康感知只接**华为运动健康**（账号密码登录 / Cookie 导入，见插件「运动健康」页：睡眠、静息心率、HRV、运动记录；摘要只在私聊用，不参与群聊）。
> 目标：让插件同时能读 **iPhone 原生「健康」App** 的数据。插件侧由作者实现，本文是给作者的**契约 + 设计提案**，iOS 侧按此实现采集端。

## 1. 总体结构

```
Apple Health (HealthKit)
   │  只读授权（read-only）
   ▼
CompanionApp/Health/HealthKitReader.swift      ← 平台层（App 内，R4 允许）
   │  HealthSnapshot（纯值类型，归一化）
   ▼
CompanionKit/Health/HealthSnapshotModels.swift ← 协议层（纯 Foundation，可单测）
   │  POST {prefix}/health/snapshot   （新端点，幂等 request_id）
   ▼
陪伴插件 health provider = "apple_health"    ← 作者实现：存储 + 摘要 + 注入
```

关键点：**不新增写回能力**。iOS 端对 HealthKit 只申请**读**权限（write 权限 0 项），不修改用户健康数据，也不回写「健康账号」概念。

## 2. 数据映射（HealthKit type → 插件字段）

| 插件摘要需要 | HealthKit 类型（HKQuantityTypeIdentifier / 其它） | 聚合 |
|---|---|---|
| 睡眠时长/阶段 | `sleepAnalysis`（分类样本，取值 `asleepCore/Deep/REM/awake/inBed`） | 按夜聚合：入睡时刻、总睡眠、深睡、REM、醒来次数 |
| 静息心率 | `restingHeartRate` | 日均 / 最新值 |
| HRV | `heartRateVariabilitySDNN` | 日均、7 日均 |
| 运动记录 | `HKWorkout`（activityType、duration、totalEnergyBurned、totalDistance） | 列表（最近 N 条） |
| 步数（可选） | `stepCount` | 日均 |
| 活动能量（可选） | `activeEnergyBurned` | 日均 |
| 血氧（可选） | `oxygenSaturation` | 日均、最低 |

只做插件**已经在用**的四类（睡眠 / 静息心率 / HRV / 运动）为 P0，其余列为可选字段，服务端按未知字段忽略（与现有协议 R6 一致）。

## 3. 端点契约（服务端新增，建议）

`POST {mobile_gateway_prefix}/health/snapshot`

```json
{
  "request_id": "<幂等键>",
  "source": "apple_health",
  "captured_at": 1765000000,
  "timezone": "Asia/Shanghai",
  "days": [
    {
      "date": "2026-12-07",
      "sleep": {"in_bed_min": 470, "asleep_min": 431, "deep_min": 92, "rem_min": 78, "awake_count": 3, "bedtime": 1764931200, "waketime": 1764960000},
      "resting_hr": 57,
      "hrv_sdnn_ms": 42.5,
      "steps": 8213,
      "active_energy_kcal": 512,
      "workouts": [
        {"type": "running", "start": 1764940000, "duration_min": 32, "energy_kcal": 310, "distance_m": 5200}
      ]
    }
  ]
}
```

响应沿用现有信封 `{ok, data, message, code, uncertain}`。建议：
- `request_id` 幂等（重复提交同键返回同结果，不重复写库）；
- 服务端按 `(user_id, source, date)` **upsert**，不做累加；
- 只收最近 30 天，更早的由客户端不再上传；
- 失败分类沿用现有写端点约定（4xx 永久 / 5xx、超时、断网可重试），iOS 侧复用 `Outbox` 幂等重放。

## 4. 插件侧改动清单（给作者）

1. **provider 抽象**：现有「华为运动健康」拉取逻辑抽成 `HealthProvider`（`pull() -> HealthDay[]`）；新增 `AppleHealthProvider`，数据来源改为上面的端点入库表。
2. **新增存储表**（或复用现有健康表加 `source` 列）：`health_daily(user_id, source, date, payload_json, updated_at)`，唯一键 `(user_id, source, date)`。
3. **摘要构建保持不变**：现有「健康摘要」prompt 只消费归一化后的 `HealthDay`，因此接入苹果源后**无需改 prompt 文案**；若同时有华为与苹果两个源，按 `source` 优先级取一（建议：数据更新时间更近者），不要叠加。
4. **权限开关沿用现有两项**：「健康摘要进入当前私聊」「允许健康事件参与主动联系」——iOS 源同样受这两项控制。
5. **健康事件**（睡眠结束 / 运动完成）：服务端若要做主动联系，需要能从 `workouts[].start+duration` 与 `sleep.waketime` 推出事件时刻；iOS 侧可额外上报 `events[]`（可选二期）。

## 5. iOS 侧实现要点与限制（如实登记）

- **能力门槛**：HealthKit 需要 `com.apple.developer.healthkit` entitlement + `NSHealthShareUsageDescription` / `NSHealthUpdateUsageDescription`；**免费 Apple ID 通常无法启用该 capability**（需付费账号 / TestFlight 分发）⇒ 必须允许「无健康能力」编译配置，缺 entitlement 时页面显示「当前签名不支持健康读取」而不是崩溃。
- **只读**：只申请读；不写健康数据；不把原始样本落盘（内存聚合后即丢）。
- **后台**：`HKObserverQuery` + `enableBackgroundDelivery(for:frequency:)` 仅在取得 entitlement 且用户开启时启用；拿不到就退化为「App 前台时补拉最近 30 天」。
- **隐私口径**：数据仅上报到用户自己的陪伴插件（自建服务端），不接第三方；`PrivacyInfo.xcprivacy` 需追加 Health 数据类别（Linked、AppFunctionality、非 Tracking）；App Store 文案需写清「健康数据只用于私聊陪伴摘要」。
- **降级**：未授权 / 无数据 / 网络失败时，设置页显示三态（未授权、无数据、上次同步时间），不阻塞其他功能。

## 6. 建议里程碑（M23，待插件端端点就绪后启动）

1. **M23a（已完成）**：iOS 侧 HealthKit 读取 + 本地摘要卡片 + 权限三态（当时纯本地展示；M34 起日聚合经 Outbox 上报）。
2. **M23b（等服务端）**：接 `POST /health/snapshot` + Outbox 幂等重放 + 真机验证。
3. 验收：真机授权弹窗 → 拉取 7/30 天数据 → 私聊里插件健康摘要出现苹果源数据；拒绝授权不影响其他功能；飞行模式写入恢复后按序重放。

## 7. 明确不做

- 不做华为账号在 iOS 上的代登录（插件已有网页端，重复无收益）。
- 不做 HealthKit 写入 / 反向同步。
- 不在 iOS 端生成摘要文案（摘要仍由插件生成，避免两端文案漂移）。

## 8. M23a 实施记录（2026-12-07）

状态：**iOS 本地只读部分已落地，未接任何网络上传**。

| 项 | 落点 |
|---|---|
| 纯逻辑（可单测） | `CompanionKit/Sources/CompanionKit/Health/HealthSnapshotModels.swift`：`HealthAvailability`（5 态中文）、`HealthSleepSummary`/`HealthWorkoutSummary`/`HealthDay`、`HealthAggregator`（原始样本→按日本地 0 点切分；睡眠按夜聚合、跨夜归醒来日、无 inBed 时用会话跨度兜底）、`HealthSummaryComposer`（近 7 天中文摘要；空数据明确「暂无数据」，不拼 0） |
| 平台层 | `CompanionApp/Health/HealthKitReader.swift`：`requestAuthorization(toShare: [], read:)`（写权限恒空集）+ 最近 30 天查询；原始样本只在内存转 `Raw*` 后即丢，不落盘；`isHealthDataAvailable()==false` / 缺 `NSHealthShareUsageDescription` / 缺 entitlement / 查询报错 → 返回对应 `HealthAvailability` + 中文原因 |
| 页面 | `CompanionApp/Health/HealthModel.swift`（@Observable，生产路径调用 Reader 授权与读取）+ `HealthSummaryView.swift`（顶部「本页只做读取与展示；日聚合经 Outbox 上报」；未授权/拒绝/不可用三态 + 摘要卡 + 每日明细 + 上次读取时间）；入口在 `SettingsView` 生活与健康感知分区 |
| 测试 | `CompanionKit/Tests/CompanionKitTests/Health.Tests.swift` 20 条 / 1 套件（可用性文案、跨夜聚合、缺失字段、HRV 区间、运动合计、7 天均值、空数据、0 点边界、顺序稳定）；`./Scripts/swift-test.sh test` 516/45 全绿 |
| 未做/未验 | entitlement 与真机授权弹窗（免费 Apple ID 无法启用 HealthKit capability；代码已按无能力降级）、HKObserverQuery/后台交付（M23b）、`POST /health/snapshot` 上报与 Outbox（M23b）。后续启用：加 `com.apple.developer.healthkit` entitlement + Lead 补 `NSHealthShareUsageDescription`，本模块代码无需改动 |


## 9. M23b 离线半边（M33，2026-12-07）与契约差异

**已落地（本机可测，无需服务端/真机）**：HealthSnapshotBuilder（HealthDay → §3 请求体：空日裁剪、倒序、同日去重、30 天、本地时区 YYYY-MM-DD、Unix 秒）、HealthEndpointProbe（空 days 探测路由，404/405 → unsupportedEndpoint）、HealthUploadCoordinator（端点可用 → 入 Outbox 且 request_id 作幂等键；不可用/不可达 → 只本地留存 HealthPendingSnapshot；重放复用同一 request_id；四态结论）。Endpoints.healthSnapshot 已登记为 V2-only（availableOnV752: false）。

**证据：7.5.7 上端点不存在** —— vendor/astrbot_plugin_private_companion/astrbot_host/native_extensions/reality/mobile_gateway.py:2699（7.5.9 行号）的 canonical_routes 19 条无 /health/snapshot；/tmp/companion_android 全仓 grep health/snapshot|health_snapshot|health_daily **0 命中**；Android 现行健康上报走 /telemetry（data/repository/impl/HealthTelemetryRepositoryImpl.kt:200-225）。

**未做/未验（如实列出）**：① 服务端端点（等插件端合入；最新 main 7.5.9 `9202f84` 仍无）；② HealthKit entitlement 与真机授权弹窗（同 §8，免费 Apple ID 无法启用 capability）；③ App 层健康上报入口/定时触发器（本批只做 CompanionKit 全链路，未接 HealthKitReader 到 coordinator）；④ 待发快照的文件持久化（当前 InMemoryHealthSnapshotStore，重启即丢；OutboxFileStore 同思路可替换）；⑤ 真机/真实网关抓包验证。

**与 vendor 草案的三处冲突（须先定，否则联调必返工）**：APPLE_HEALTH_BRIDGE_20261207.md 要求 source 白名单 ["healthkit"]、workout duration_sec、顶层必填 schema_version:1；本文 §3 为 apple_health、duration_min、无 schema_version。M33 **按本文实现**；若采信 vendor，改动集中在 HealthSnapshotRequest.appleHealthSource、HealthSnapshotWorkout.CodingKeys（各一行）与新增 schemaVersion 字段。

> 口径：本批**不能说「健康已同步到服务端」**——只能报「客户端全链路 + 降级已就绪，等插件端端点」。

## 10. M34 App 层入口与触发（2026-12-07）

- 入口装配：HealthModel.init 调 HealthUploadService.shared.activate()（App 前台/首次进入已配对首页时生效；只注册通知，不阻塞首帧）。
- 触发（上游取证 → iOS 落地）：

| 上游 | file:line | iOS 对应 |
|---|---|---|
| WorkManager 30 分钟周期（PeriodicWorkRequestBuilder(30, MINUTES)、NetworkType.NOT_REQUIRED、KEEP、指数退避 1 分钟） | core/health/HealthTelemetryWorker.kt:43-62 | 降级：Info.plist 冻结无法声明 BGTaskSchedulerPermittedIdentifiers → 不做后台周期；改为「App 前台 + 30 分钟节流」（节流周期对齐上游） |
| 健康开关变化时排程 | data/repository/impl/HealthTelemetryRepositoryImpl.kt:75-88 | 无独立开关（上游 UI 不在本批写域）；前台即尝试 |
| 开机恢复排程 | core/location/BootRecoveryReceiver.kt:54 | iOS 无等价（开机自启不可行，docs/02 §1.7 既有口径） |
| 前台页面/手动触发 | MainActivity.kt:230、HomeViewModel.kt:370/407/620、SettingsViewModel.kt:689 | App 前台触发；不新增 UI 按钮（本批不发明上游没有的按钮） |

- 流程：HealthKitReader.readSnapshot()（只读，30 天）→ HealthUploadCoordinator.upload(days:) → HealthEndpointProbe 探测 POST /health/snapshot（空 days 探针，404/405 → .unsupportedEndpoint）→ 仅 .available 入既有 Outbox（request_id 幂等）；其余只落 HealthSnapshotFileStore（Application Support/CompanionHealth/health_pending.json，版本化 JSON + 原子写 + 损坏改后缀，最多 3 份）。
- 文案口径（硬性）：UI 只显示「上报：服务端未开通健康快照端点（7.5.7），数据仅留在本机」等如实状态；.enqueued 也写明「等待发送，不代表服务端已收到」。不得出现「健康已同步到服务端」。
- 未做/未验：HealthKit entitlement 未接（§8）；真机授权弹窗、真实后台节流、真实网关 /health/snapshot（7.5.7 无此路由）均未验；/telemetry 端点（上游健康数据实际走的通道）与 iOS 的 /health/snapshot 契约不同，未用 /telemetry 冒充上报（docs/04 §3.2 按 docs/13 契约实现）。

## 11. M37（2026-12-08）：按插件契约订正 + mock 端到端取证

状态：**客户端契约已对齐、对契约 mock（端口 6398）可证；真实服务端仍未验证**。本批不得宣称「健康已同步到服务端」。

- DTO（docs/14 §9 的 3 改 + 2 补）：`source` `apple_health`→`healthkit`；workout `duration_min`→`duration_sec`（整数秒 1–86400，由本地分钟 ×60 夹取，0 分钟下限 1 秒）；新增 `schema_version: 1`；补齐必填 `timezone`（`TimeZone.current.identifier`）与 `captured_at`（epoch 秒）。响应侧订正：`days_rejected` 是对象数组（date+reason）、`deduplicated` 是布尔（M33 的 Int? 形状会让真实回包整包解码失败）。
- 端点探测（`Health/HealthEndpointProbe.swift`）：404/405（非 JSON）→`.unsupportedEndpoint`；401/403/422→`.available`；200→`.available` 并记诊断（只记 accepted/days_written 计数，不含健康数值）；网络错误→未知、不改判。探针载荷改为 1 天最小合法 body（对齐插件 `fixtures/apple_health/request-minimal.json`），不再用空 `days`。
- 能力位门控：`ServerCapabilityCache` 新增 `.healthSnapshot`（复用 M35 语义：per-server 隔离、404 去重；**M38 订正：healthSnapshot 只由运行时探测决定** —— 404/405 ⇒ false，路由存在（200/401/403/422）⇒ true，网络错误不改判；不再由 `/health`/`/status` 推断，旧 `explicitV1Pure`/`isV1Pure` 分支已删），App 层 `HealthUploadService` 注入 `AppCapabilities.cache`，同一会话同一服务器不重复探测。
- mock 取证（6398，`--frozen-now 1796603880`，token 仅本地）：① 首次 7 天 `accepted:true days_written:7`；② 同 payload 重放 `deduplicated:true` 且 `days_written:7`（行数不变）；③ `request-stale.json` → `accepted:false` + 两条 `stale_captured_at`；④ 同 `request_id` 最小载荷重放 → `deduplicated:true`、`days_written:1`；⑤ 未知路径 404 为非 JSON（`text/plain`，与旧服务端 aiohttp 默认体同形）→ 客户端判 `.unsupportedEndpoint`、不弹窗。
- 未做/未验：真机 HealthKit 授权与 entitlement、真实网关 ≥7.5.8 上是否真有 `/health/snapshot`、BGTaskScheduler 后台交付、App 层「探测→Outbox 真实 drain→mock」整链真网络联调（本批证据在契约/决策层与 mock 回包层）。

## 9. App 内健康投递开关（2026-12-10 追加）

- 存储：`AppSettings.healthUploadEnabled`（`CompanionKit/Sources/CompanionKit/Settings/SettingsModels.swift`），默认 **true**；旧设置缺键也按 true 补齐（`HealthUploadPolicy.defaultEnabled`）。
- 判定：纯函数在 `CompanionKit/Sources/CompanionKit/Health/HealthUploadPolicy.swift`（`shouldSync` / `shouldDiscardPending`）。
- UI：设置 › 生活与健康感知 ›「健康数据投递到网关」系统 Toggle（`CompanionApp/Settings/SettingsView.swift`）；副标题如实说明关闭后只在本机读取展示、不再投递、已排队快照会丢弃。
- 行为：关闭 → `HealthUploadService.syncOnForeground` 不读 HealthKit、不探测端点、不入队；`setEnabled(false)` 清空 `HealthSnapshotFileStore` 与 Outbox 中 `/health/snapshot` 未发送条目（`Outbox.discardPending(path:)`）。打开 → 恢复原有 30 分钟节流 + 端点探测行为。
- 文案口径：`Info.plist` 的 `NSHealthShareUsageDescription` 已补「可在 App 设置中关闭投递」；状态文案不得写「已同步/已上传」。
- 未验：真机 HealthKit 授权流仍未验。
