---
title: ADR-0004 移植与实现一律遵循 App Store 审核规范（合规基线）
status: accepted
owner: Lead
last_reviewed: 2026-12-10
related:
  - ../01-architecture.md
  - ../12-release-checklist.md
  - ADR-0001-record-architecture-decisions.md
---

# ADR-0004：App Store 合规基线

## 1. 背景与口径
用户 2026-12-09 明确要求：「移植的过程中要遵循苹果商店 App 的开发规范」。
该要求不是一次性检查项，而是**贯穿式约束**：新移植的每个功能在合入前都要先过本 ADR 的硬线，做不到就在文档里如实登记为「未满足」，不得靠文案或占位假装合规。

## 2. 决策
以下 10 条为硬线。任何一条被违反的改动**不进入** Release 分支；任何新增权限、后台模式、付费点、第三方 SDK，都必须**先改本 ADR 再用**。

## 3. 硬线与本项目落点（2026-12-10 实测状态）

| # | 硬线 | 本项目落点 | 状态 |
|---|---|---|---|
| 1 | 本地网络访问须声明用途（iOS 14+ 隐私弹窗） | `CompanionApp/Info.plist` 已有 `NSLocalNetworkUsageDescription`（「用于在本地网络中发现并连接你的陪伴网关。」） | ✅ 已有 |
| 2 | Bonjour/mDNS 服务类型须白名单声明 | `NSBonjourServices` = `_http._tcp`、`_companion._tcp` | ✅ 已有；新增服务类型必须同步加 |
| 3 | ATS 不得全量放开 | 只有 `NSAllowsLocalNetworking = true`；**禁**出现 `NSAllowsArbitraryLoads` | ✅ 守住（红线常量，见 ADR 相关约束） |
| 4 | 隐私清单 `PrivacyInfo.xcprivacy` 须随包提交 | `CompanionApp/PrivacyInfo.xcprivacy` 存在且已进工程（pbxproj 引用 4 处） | ✅ 已接入；2026-12-10 逐项比对完成（见 §4 第 1 条），**新增 Required Reason API 调用时要同步更新清单**；2026-12-10 采集类型补齐 `NSPrivacyCollectedDataTypeHealth`（健康数据经 Outbox 上报） |
| 5 | 权限用途文案须真实、具体、双语 | 相机/麦克风/定位/健康四类 `NS*UsageDescription` 均为具体中文用途描述 | ✅ 已有；**英文本地化待核对** |
| 6 | 健康数据不得用于广告/出售，未授权前不得展示数值 | **口径已定（用户 2026-12-10 裁定）：与 Android 端看齐 —— 读取后经 Outbox 上报到用户自建的陪伴网关**（`HealthUploadService`）。`NSHealthShareUsageDescription` 如实写明「读取并发送到你自建的网关」，不得再写「不上传」；不写入/不修改健康数据；HealthKit 未授权分支必须走空态 | ⚠️ 代码侧逐屏空态复核待做；**未真机验过授权流** |
| 7 | 后台模式最小化，无真实功能不得声明 | `UIBackgroundModes = [audio, location, fetch]` + `BGTaskSchedulerPermittedIdentifiers = [com.companion.space.refresh]` | ✅ `fetch` 已接 `BackgroundRefreshCoordinator`（§10，2026-12-10）；`location` 已补 Always 链路；`audio` 待真机长通话复测 |
| 8 | 定位：后台持续定位须 `Always` 授权文案 | `NSLocationWhenInUseUsageDescription` + `NSLocationAlwaysAndWhenInUseUsageDescription` 两条均在；代码先请求「使用 App 期间」，用户开启共享后再升级「始终」 | ✅ 已整改（2026-12-10，见 §4 第 2 条） |
| 9 | 账号体系须提供 App 内删除入口（5.1.1(v)） | 当前只有网关 token，无自建账号 | ✅ 不适用；一旦引入账号必须先补删除入口 |
| 10 | 数字功能解锁必须走 IAP（3.1.1） | 当前无 App 内付费点 | ✅ 不适用；若将来接网关付费，**不得**在 App 内引导 App 外支付 |

## 4. 实测发现的待整改项（诚实登记）
1. **`PrivacyInfo.xcprivacy` 已逐项比对（2026-12-10 实测）**：全仓 Required Reason API 调用点清点为三类 ——
   - `UserDefaults`（`CA92.1`）：已有声明，覆盖 `AppSettings` / 能力缓存 / 本地索引等；
   - 文件时间戳（`C617.1`）：已有声明，覆盖 `Store/` 的 Application Support 目录与 `isExcludedFromBackup`；
   - **系统启动时间（`35F9.1`）：原先漏声明**，调用点 `CompanionKit/Sources/CompanionKit/PerformanceTrace.swift:117`（`ProcessInfo.processInfo.systemUptime`，用于耗时打点基线）⇒ 已补声明。
   - 磁盘空间（`E174.1`）、活跃键盘（`E174.1` 类）**全仓调用点 0 处** ⇒ 不声明是正确的，原先本 ADR 把它们写成「应声明」属措辞错误，已更正。
   - **采集类型（Data Collection）同步复核（2026-12-10）**：健康数据经 Outbox 上报，`NSPrivacyCollectedDataTypeHealth` 原先漏声明 ⇒ 已补（`Linked=true`、`Tracking=false`、用途 `AppFunctionality`）。清单现 5 类：DeviceID / UserID / AudioData / PreciseLocation / Health。`plutil -lint` = OK。
   提交前仍须以 `grep` 复点一次调用点，防止新增代码引入未声明的类别。
2. **`location` 后台模式与授权文案不匹配（2026-12-10 已整改，方案 A）**：原状是声明了 `location` 后台模式却只有 `NSLocationWhenInUseUsageDescription`。二选一，**选 A = 保留后台共享并补齐 Always 链路**：
   - 理由：M17 起位置是**持续上报** `POST /location`，退到后台后停止上报会让服务端轨迹断裂（与 Android 前台的 `LocationShareService` 行为不一致）；功能真实存在，后台模式就有兜底，符合「后台模式必须有真实功能支撑」。
   - 落点：`CompanionApp/Info.plist` 新增 `NSLocationAlwaysAndWhenInUseUsageDescription`（写明「即使退到后台也会继续上传位置，系统顶部会显示定位指示条」）；`LocationShareController` 先请求 `requestWhenInUseAuthorization()`，用户开启共享且已授权「使用期间」后**再** `requestAlwaysAuthorization()` 升级，避免一上来就弹「始终」被用户拒绝。
   - 仍待真机验证：升级弹窗时序、「仅一次 / 始终」两种选择的降级路径、被拒后不重复弹窗、后台持续共享是否被系统放行。**未验前不得在商店描述里声称「后台始终共享可用」。**
3. **`audio` 后台模式需功能兜底**：只有「30 分钟长通话 / 一起看 PiP」真实可用时才能保留 `audio`；该功能未在真机验收前，提交材料不得声称支持后台通话。
4. **健康数据上报口径（2026-12-10 用户裁定，已落地）**：原 `Info.plist` 的 `NSHealthShareUsageDescription` 写「只读取、不上传」，但 `CompanionApp/Health/HealthUploadService.swift` 实际经 Outbox 上报到陪伴网关 —— **文案与行为不一致，属 5.1.1 真实性问题**。用户裁定「健康数据口径向 Android 端看齐」（Android 端即上报服务端）⇒ 保留上报行为，**改文案为如实描述**（读取步数/睡眠/心率 → 发送到用户自建的陪伴网关 → 供已配对伙伴查看；不用于广告、不写入健康数据）。已在 `Info.plist` 落地并 `plutil -lint` 通过。**2026-12-10 二轮**：新增 App 内投递开关（`AppSettings.healthUploadEnabled`，默认开），关闭 = 只本机读取展示、不再投递，已排队快照丢弃；`Info.plist` 文案补「可在 App 设置中关闭投递」（见 docs/12 §2.1/§2.2、docs/13 §9）。
5. **UGC 与角色扮演内容（Guideline 1.2）—— 已实现最小举报/屏蔽/条款同意/治理声明（2026-12-10），服务端审核仍未接入**：陪伴类含模型生成内容。落点：
   - ① 举报入口：会话/通话界面「举报此内容」（`CompanionApp/Call/CallView.swift`）+ 地图子面板「安全与治理」Section（`CompanionApp/Map/MapPanels.swift`），均走系统 `.confirmationDialog`，不自造导航；理由枚举与归一化在 `CompanionKit/Sources/CompanionKit/Moderation/ContentReport.swift`。
   - ② 屏蔽能力：本机屏蔽名单 `CompanionKit/Sources/CompanionKit/Moderation/BlockList.swift`，App 装配 `CompanionApp/Shared/ModerationStore.swift`；过滤点 = 通话字幕 + 本地通知（`NotificationModel.schedule`）。文案明写「本机屏蔽，不是服务端封禁」。
   - ③ 条款同意前置：`CompanionApp/Pairing/PairingView.swift` 首次进入弹社区准则 sheet，未同意时配对按钮禁用（`Moderation/CommunityGuidelines.swift` 版本判定）。
   - ④ 治理声明：`CompanionApp/System/AboutView.swift`「内容治理（UGC）」卡，如实写「内容是模型生成的、可能有误」、举报与屏蔽如何生效、以及「本机处理，未接入服务端审核」。
   - **仍未接入服务端审核**：服务端没有举报/屏蔽端点，App 只写本机记录，任何界面不得声称「已上报/已提交给平台」；提审说明须如实写该边界（见 `09-release.md` §5）。纯逻辑单测 `Moderation.Tests.swift` 24 条 / 5 套件。
6. **不得出现「已同步到服务端」类虚假状态**：健康、位置、常用地点等，在服务端未真实确认前只能显示本地态（P1 `SavedPlacesPanelView` 的三态即按此实现，含中文降级文案）。这是**内容真实性**要求，不是 UI 细节。

## 5. 提交前 checklist（Release 前逐条勾，缺一不提交）
- [ ] `plutil -lint CompanionApp/Info.plist` = OK
- [ ] `plutil -p` 确认无 `NSAllowsArbitraryLoads`，仅 `NSAllowsLocalNetworking`
- [ ] 每个 `NS*UsageDescription` 与代码里实际请求的权限一一对应，无多余、无缺失
- [ ] `PrivacyInfo.xcprivacy` 的 Required Reason 声明覆盖实际用到的 API；`NSPrivacyTracking` = false，无追踪域
- [ ] `UIBackgroundModes` 每一项都有真实可用功能支撑（当前两项见 §4）
- [ ] 全部权限的**拒绝路径**可用：拒绝相机/麦克风/定位/健康/通知后 App 不崩、不无限重试、有可读说明
- [ ] 无私有 API、无 `UIWebView`、不动态下发可执行代码
- [ ] 截图与商店描述只写已实现功能，不写路线图
- [ ] 无 App Tracking Transparency 需求（本项目零追踪）
- [ ] 双语用途文案齐备（中英）

## 6. 与既有红线的衔接
- `GatewayClient.swift` 的 90 秒长请求超时、`HTTPTransport.swift` 的 120 秒资源超时是**协议红线**，不得为「让审核更顺」而改。
- ATS 只允许 `NSAllowsLocalNetworking=true`，是**红线**；任何功能若需要更宽的 ATS，改用本地网络 + 用户显式配置，不改 ATS。
- 本 ADR 只约束「能不能过审」，不改变功能移植范围与切片顺序。

## 7. 后果
- 新增权限 / 后台模式 / IAP / 第三方 SDK ⇒ 先改本 ADR，再改代码。
- 每次改 `Info.plist` 或多语言文案，跑一次 `plutil -lint`（这条属于「必要的验证」，不在「不必要的测试」之列）。
- 真机/上架相关动作（描述文件、推送、HealthKit 签名、TestFlight）仍须用户明确批准后才做。

## 8. 后续影响（ADR-0005）

> 本节为追加，不改写本 ADR 已 accepted 的任何结论。

- [ADR-0005](ADR-0005-ios-widget-widgetkit-app-group.md) 引入 iOS 小组件（WidgetKit + App Group 只读快照）。它**不新增系统运行时权限**（App Group 是 capability），故 §3 的 10 条硬线不变。
- 但小组件扩展新增一个 Required Reason API 调用面（`UserDefaults` suiteName，reason `CA92.1`）⇒ 扩展必须自带 `CompanionWidget/PrivacyInfo.xcprivacy`，与本 ADR §4 第 1 条「新增 Required Reason API 调用时要同步更新清单」同口径。
- 小组件只显示本地快照，不得出现「已同步服务端」类文案（本 ADR §4 第 6 条），空态必须中性。
- 本 ADR §5 提交前 checklist 追加一项：`plutil -lint` 覆盖 `CompanionWidget/Info.plist` 与两份 `*.entitlements`。

## 9. 付费开发者计划与远程安全通信（2026-12-10 追加）

- 用户已加入付费 Apple Developer Program：正式启用 `CompanionApp/CompanionApp.entitlements` 中的 `com.apple.developer.healthkit = true`（仅读取步数/睡眠/心率/运动，不写入，遵循 §4 第 4 条投递开关与隐私披露口径），与 `group.com.companion.space`（WidgetKit）并存。
- **远程通信（frp / 公网入口）合规约束**：
  1. 公网远程地址强制要求 `https://`（满足默认 ATS 策略，**严禁**放开 `NSAllowsArbitraryLoads`）；局域网仍仅依赖 `NSAllowsLocalNetworking = true`；
  2. 远程令牌仅存 Keychain（`AfterFirstUnlockThisDeviceOnly`），绝不通过公网 URL 查询参数传递主会话令牌；
  3. 本机反代（`Scripts/companion-frp-proxy.py`）仅监听 `127.0.0.1` 给 frp 转发，内部服务令牌（如陪伴地图 `.standalone_auth_token`）只在服务端回环注入、永不出机。

## 10. iOS 等效后台刷新（BGAppRefreshTask，2026-12-10 追加）

- iOS 不提供 Android 式的常驻前台保活服务，但系统原生提供 `BGAppRefreshTask`（后台 App 刷新）作为合规等效机制。
- `CompanionApp/Info.plist` 新增：
  - `UIBackgroundModes` 增加 `fetch`；
  - `BGTaskSchedulerPermittedIdentifiers` 声明 `com.companion.space.refresh`。
- 真实功能支撑（`CompanionApp/System/BackgroundRefreshCoordinator.swift`）：系统按电量与使用习惯唤醒后，在短时间窗内依次尝试刷新 `/status`、排空离线 Outbox、按 30 分钟节流上报 HealthKit 快照并刷新桌面小组件；妥善响应 `expirationHandler`，不违规保活、不滥用静音音频。

## 11. iOS Live Activities（灵动岛 / 锁屏实时活动）与 Core Haptics（2026-12-12 追加）

- 启用 Apple 原生 `ActivityKit`（锁屏实时活动与灵动岛）呈现「与你」实时相伴态（语音/一起看/电脑操作）及「此刻状态」胶囊：
  - `CompanionApp/Info.plist` 新增 `NSSupportsLiveActivities = true`；
  - 零新增运行时隐私权限弹窗、零第三方 SDK、零 APNs 远端追踪，所有状态均由本机前台/活跃连接本地驱动，退出房间或状态过期自动调用 `end(dismissalPolicy: .immediate)` 清理；
  - 严格遵守 R4：`ActivityAttributes` 定义位于 App 与 Widget 扩展共享文件 `CompanionApp/Widget/CompanionLiveActivityAttributes.swift`，纯值格式化逻辑位于 `CompanionKit/Sources/CompanionKit/System/LivePresencePolicy.swift`。
- 启用 Apple 原生 `CoreHaptics`（`CHHapticEngine`）在 `CompanionApp/System/HapticEngine.swift` 播放情感触觉曲线，零额外权限，不支持线性马达的设备自动回退 `UIImpactFeedbackGenerator`。