---
title: 02 代码地图（Android ↔ iOS 对照）
status: active
owner: 各模块作者（按域分工）
last_reviewed: 2026-12-10
related:
  - 01-architecture.md
  - 05-feature-matrix.md
  - 04-protocol.md
  - spec/02-feature-and-platform-mapping.md
---

# 02 代码地图

ReaderSettingsForm 由设置子页和共读弹窗共用；设置子页只访问 ReaderSettingsStore。

SettingsView 中的 RoomMediaPreferencesView 只读写本机偏好，复用 CallPreferencesStore 与观影降音键，不持有房间模型。

TogetherProtocol 解析伙伴说话状态；WatchTogetherModel 只调整当前 AVPlayer 音量，一起读忽略此事件。

**用途**：接到一个改动时，先在这里查到「Android 是哪个文件、多少行、iOS 应该落到哪」，再只读那一小段。不要整仓通读，也不要凭记忆写新文件。

**路径约定**：
- Android 侧一律相对 `/tmp/companion_android/app/src/main/java/com/companion/space/`，写作 `core/network/Xxx.kt`；行数为实测行数。
- iOS 侧标 **[已落地]** 的行是仓库里真实存在的文件。**Xcode 工程已创建**：`CompanionApp.xcodeproj`（部署目标 iOS 27.2，本地包引用 `CompanionKit/`，模拟器 `BUILD SUCCEEDED`，`./Scripts/swift-test.sh` 421/421，M18）。App 层已落地 65 个 Swift 文件（M48 实测，含 `Settings/DiagnosticsExport.swift`、`Together/ReaderSettingsSheet.swift`）+ `Info.plist` + `PrivacyInfo.xcprivacy`（M14a 资源，已进构建产物）（`Security/ Settings/ Shared/ Pairing/ Home/ Game/ Call/ Together/ Map/` + `CompanionApp.swift`/`RootView.swift`，见 §2.1）；`HealthProbe.swift` 已删除（预检改用 `GatewayClient.health()`）；其余业务 Feature 目录仍是计划路径。

## 0. 三条用法

1. **改 Android 已存在的功能** → §1 找到该行 → 先读 Android 源文件相关片段 → 对齐 iOS 目标文件。
2. **加 iOS 新功能（Android 没有）** → 先 §2 判断放哪层 → §4 走「新增页面/能力」指引 → 在 `05-feature-matrix.md` 登记。
3. **改协议/数据** → 见 [04-protocol.md](04-protocol.md) 与 §4 的「新增端点/新增表」。

> 规模基线（用于对账，漂移即说明有人漏登记）：主源 **195** 个 `.kt` / **88,653** 行；`core` 33,171 / `feature` 43,147 / `ui` 5,820 / `data` 3,705 / `widget` 1,758 / `tile` 338 / `di` 233。

## 1. 对照表

### 1.1 网络与协议 → CompanionKit

| Android（行） | iOS 目标 | 拆分/注意 |
|---|---|---|
| OkHttp / `URLSession`（无 Kotlin 单点） | `Sources/CompanionKit/Network/HTTPTransport.swift` **[已落地]** | 传输注入点 `HTTPTransport` + `URLSessionTransport`：`timeoutIntervalForRequest = 10`；`URLError` → `GatewayError.transport`，连不上不吞成空数据 |
| `core/sync/OfflineOutboxSyncWorker.kt` | `Sources/CompanionKit/Network/Outbox.swift` **[已落地]**（actor） | 幂等键入队生成并写入**请求体**、指数退避 30s 起 ±25% / 12 次上限、404/405 分层（V2-only → `.unsupported`；V1 旧前缀仍 404/405 → `.failed` 保留条目）、uncertain → `.needsReview`、401 → 刷新后重试一次、drain 重入返回 busy；**M14a 落盘**：`OutboxFileStore`（versioned JSON v1 + 原子写 + `.corrupt` 兜底 + 启动重放 + 幂等去重 + 200 条 FIFO 上限）；**M16b 端到端接通消费端**：`CompanionApp/Home/HomeModel.swift` 用生产 `GatewayClient`（`OutboxSending`，GatewayClient.swift:526）构造磁盘 `Outbox`，每次 `/status` 成功后 `replayPending()`（等价 Android `CompanionSpaceApp.kt:73-81` 启动重放）；入队分类 `OutboxEnqueuePolicy`（永久 4xx〔401/408/429 除外〕/404/405/配置错**不入队**，对齐 `TravelCompanionCoordinator.kt:487-521`）。**入队调用方仍未接**：Android 入队的 `/travel/event`、`/location`、`/moment` 三类写路径 iOS 尚未实现（docs/05 T15） |

> **[已落地]** `CompanionKit/Package.swift` + `Sources/CompanionKit/` 下 21 个扁平源文件（`Envelope` `Endpoints` `AuthHeaders` `AuthModels` `StatusModels` `TimelineModels` `TravelMapModels` `CallModels` `WSEvent` `GatewayError` `JSONValue` `WritePathModels`（写路径 13 端点的请求/响应 DTO）+ `GameRoomLink` + M7 原生对局 8 个 `NativeGame*`：Models / Error / Gomoku / PigDice / Blackjack / TurtleSoup / DrawGuess / Rematch），纯 Foundation，R4 已用 grep 验空；M9 增 `Settings/`（SettingsModels）；M10 增 `Call/` 子目录（CallProtocol / CallStateMachine / CallSocket，帧编解码在扁平 `CallModels.swift`）；M11 增 `Together/`（TogetherModels / TogetherProtocol / TogetherStateMachine / TogetherSocket / TogetherBook）；M11c 增 `EPUB/`（EPUBBook / EPUBZip / EPUBXML / EPUBXHTMLText / EPUBError，ZIP deflate 走系统 `Compression`）；M11d 把 EPUB 接入一起读（`TogetherBookImporter` 按扩展名分派、`BookFormat.epub`、`EPUBError.userMessage` 中文文案、`META-INF/encryption.xml` 加密检测），`EPUB/` 5 文件现 811 行）。**M48 增 `Together/ReaderSettings.swift`**（一起读阅读体验：字号 14…24 与步进 1.5、行距/字体枚举、4 套纸纹各 5 色、护眼滤镜覆盖色、自动滚屏节奏估算、`ReaderSettingsStore` UserDefaults 仓储；纯 Foundation）。**App 侧已接入**：`CompanionApp.xcodeproj` 通过 `XCLocalSwiftPackageReference(relativePath = "CompanionKit")` 引用本包；骨架页 M1 起 App 侧不再自己拼 URLSession：`CompanionApp/Pairing/PairingModel.swift` 用 `GatewayClient.health()` 预检 + `GatewayClient.pair(_:pairingToken:)`（配对码 = 主 pairing_token 鉴权头），`CompanionApp/Home/HomeModel.swift` 用 `GatewayClient.status()`（主数据源）+ `health()`（网关版本位）；两个 WS actor 仍是计划路径。
>
> **P1 网络层已落地（2026-12-07）**：`Sources/CompanionKit/Network/` 7 个文件（M4 加 `NativeGameClient`；M5 加 `TransportRetry`：只对网关不可达的幂等写请求「恰好自动重试一次」，建房失败后复用同一 `request_id`；M6 的 `GameRoomCreateCoordinator`（投机预热/缓存）已按 D8 删除，因上游无此机制）——`HTTPTransport`（协议 + URLSession 实现，10s 超时）、`GatewayClient`（Sendable struct，health/pair/refreshAuth/status + 13 个写路径方法 location/device/telemetry/screen/session/room/game + 泛型 request/`send`）、`AuthCoordinator`（actor，401 单飞刷新）、`TokenStore`（协议 + 内存实现，Keychain 留 App 层 P2）、`Outbox`（actor，幂等键稳定且写入请求体/指数退避/drain 重入 busy/V2-only 404→`.unsupported`、V1 404→`.failed`、uncertain→`.needsReview`）。测试在 `Tests/CompanionKitTests/`：`ContractTests.swift` + 4 个网络层 `*.Tests.swift` + `WritePath.Tests.swift` + `ScriptedTransport.swift` + `GameRoomLink.Tests.swift` + `NativeGame.Tests.swift` + M5 的 `LongRequest.Tests.swift` + `TransportRetry.Tests.swift`（M12b 现状 **259 条 / 23 套件**，细分见 [08-testing.md](08-testing.md) §4）。M3 另加 `Sources/CompanionKit/GameRoomLink.swift`（纯 Foundation：房间 URL ↔ 房间码，token 规则对齐 vendor `game/server.py:21`）。
| `core/network/GatewayApiClient.kt`（2274） | `Sources/CompanionKit/Network/GatewayClient.swift` **[已落地]** + `Protocol/Endpoints.swift` **[已落地]** + `Protocol/Capabilities.swift`（计划） | P1 已实现 health/pair/refreshAuth/status + 泛型 `request`（一方法一端点）；404/405 降级、401 交 `AuthCoordinator`、pair 的 429/403/400/503 可区分分支 |
| `core/network/TogetherSocketClient.kt`（1139） | `Transport/RoomSocket.swift`（actor） | 房间 WS：ticket → `ready` 握手 → `resume_token` 续接；25s 业务 ping |
| `core/network/CompanionEventsSocket.kt`（562） | `Transport/EventsSocket.swift`（actor） | 指数退避 2s→30s ±25%；404 永久关闭 |
| `core/network/NetworkErrorFormatter.kt` | `Diagnostics/NetworkErrorFormatter.swift` | 文案与 Android 逐字一致（`spec/01` §6） |
| `core/network/IoHostValidator.kt` | `Security/HostValidator.swift` | URL 归一化 + 畸形 IP 拒绝 |
| `core/security/PrivateCleartextGuardInterceptor.kt` | `Security/HostValidator.swift`（同文件） | 明文白名单校验前置到每次请求 |
| `core/network/GatewayImageAuthInterceptor.kt` | `Security/ImageAuthPolicy.swift` | **只对已配对 origin 注入**，绝不外泄给 CDN；**M34** App 层唯一加载器 CompanionApp/Shared/AuthedImageLoader.swift 已接线对局页头像（同源双头 + 缓存键=绝对 URL + 四类失败中文降级） |
| `core/network/SafeWebViewResourceInterceptor.kt` | `Platform/WebView/ResourcePolicy.swift` | WKWebView 无等价拦截器 → 用 `WKNavigationDelegate` 决策 |
| `core/network/NovelProtocolModels.kt` | `Protocol/NovelModels.swift` | 云端章节协议 |
| `core/network/CompanionAvatarSyncer.kt` | `Protocol/AvatarSync.swift` | 失败回落本地 |
| `core/network/AppUpdateChecker.kt`（561） | `Features/Settings/UpdateChecker.swift` | **降级**：只查版本 + 跳商店，删除安装链路 |

### 1.2 模型 → CompanionKit/DTO

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/model/GatewayModels.kt`（1656） | `Protocol/DTOs/{Status,Room,Travel,Map,LifeSignal,Moment}Models.swift` | **禁止 1:1 复制成单文件**；按域拆，单文件 ≤400 行；显式 `CodingKeys` |
| `core/model/CoreContracts.kt` | `Protocol/Contracts.swift` | Repository 与网络的边界类型 |
| `core/model/LocalModels.kt` | `Store/Models/LocalModels.swift` | 只服务本地库 |
| `core/model/PrivacySettings.kt` | `Store/Settings/PrivacySettings.swift` | 与 `spec/01` §5.2 键名对齐 |

### 1.3 本地数据

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/database/CompanionDatabase.kt` | `Store/Database.swift` | GRDB `DatabaseQueue` + `DatabaseMigrator`；迁移与 Room v5 的 1→5 对齐 |
| `core/database/Entities.kt`（约 400） | `Store/Records/*.swift` | 10 张表一表一文件 |
| `core/database/Daos.kt` | `Store/Daos/*.swift` | 查询集中在 Dao，不散落 Repository |
| `core/datastore/PrivacySettingsStore.kt`（465） | `Store/Settings/SettingsStore.swift` | `UserDefaults` + `Codable` 包 `AppSettings` |
| `core/sync/OfflineOutboxSyncWorker.kt` | `Sync/Outbox.swift` + `Sync/OutboxScheduler.swift` | 幂等键**入队时**生成；WorkManager → BGTask 或前台触发 |
| `core/location/GeofenceStateStore.kt` / `core/health/HealthStateStore.kt` | `Store/States/` | — |

### 1.4 安全 / 鉴权

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/security/ResilientTokenVault.kt` | `Sources/CompanionKit/Network/AuthCoordinator.swift`（actor）+ `Network/TokenStore.swift`（P1 内存） | P1 刷新互斥已落地（并发 401 只刷 1 次）；**M1**：`CompanionApp/Security/KeychainTokenStore.swift` **[已落地]**（actor，`AfterFirstUnlockThisDeviceOnly`，R7）；**2026-12-10** 终态展示下沉 `Network/AuthExpiryPresentation.swift`（判定 + 中文文案 + 恢复方式），App 层接全 App 横幅（未真机验） |
| `core/security/PrivateNetworkPolicy.kt` | `Security/PrivateNetworkPolicy.swift` | 私网/回环/CGNAT/单标签主机白名单，逐条照搬 |
| `core/security/AndroidSystemPermissionChecker.kt` | `Platform/Permissions/PermissionChecker.swift` | 权限映射见 `09-release.md` §3 |
| `core/security/CrashReportStore.kt` | `Diagnostics/CrashStore.swift` | 环形缓冲，不含令牌/正文 |

### 1.5 发现 / 连接 / 能力

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/discovery/LanMdnsDiscovery.kt`（181） | `Network/LanDiscovery.swift` **[已落地 M31]** + `CompanionApp/Pairing/LanDiscoveryBrowser.swift` **[已落地 M31]** | 纯逻辑（服务类型/名称过滤/私网主机过滤/host:port 去重/排序/6s 状态/文案）在包内；App 层唯一 `NWBrowser`+`NetService` 胶水实现 `LanGatewayDiscovering`；平台门 `NSBonjourServices` 见 Info.plist:119-123 |
| `core/discovery/NetworkReconnectMonitor.kt` | `Transport/Reachability.swift` | `NWPathMonitor` |
| `core/preferences/ServerCapabilities.kt` | `Protocol/Capabilities.swift` | V1/V2 能力位，与 GatewayClient 共用 |
| `core/preferences/MapFeatureGate.kt` / `MapFeatureMode.kt` | `Features/Map/MapGate.swift` | 地图能力门控 |

### 1.6 音频 / 媒体

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/audio/FullDuplexAudioEngine.kt`（1120） | `CompanionApp/Call/CallAudioEngine.swift` **[M10 已落地]** | AVAudioEngine + `.voiceChat`；16k mono Int16 / 40ms 帧 / 44 字节 WAV 头；上行 base64 WAV `audio_utterance`，下行裸 PCM 走 AVAudioPlayerNode、压缩音频走 AVAudioPlayer |
| `feature/together/CallScreen.kt`（1393，CameraX 采集段 :1104-1393） | `CompanionApp/Call/CallCameraFrameSource.swift` **[M15a 已落地]** | AVCaptureSession + videoDataOutput → JPEG；长边 720 / 质量 0.72 / 5s 周期上行（2s 缓存帧经 latestCachedFrame 随 audio_utterance.frame 上行）；默认关、默认前置；权限拒绝/受限时降级仅音频并给中文文案（不再显示「正在请求」）；未配置用途说明时不触发系统授权；退后台停采。纯逻辑（帧参数/节流/开关状态机）在 `CompanionKit/Sources/CompanionKit/Call/CallMediaPolicy.swift`；**Lead 已补 Info.plist 的 `NSCameraUsageDescription`，可走采集路径（真机未验）** |
| `core/audio/LocalTtsFallbackPlayer.kt`（173） | `CompanionApp/Call/CallSpeechFallback.swift` **[M15a 已落地]** | `AVSpeechSynthesizer`；仅 `tts_fallback`（服务端 TTS 缺失/失败）触发，用户可关；语言归一见 `CallMediaPolicy.swift`（zh-CN 为主）；朗读时压低对端音频（`CallAudioEngine.duckForLocalSpeech`） |
| `core/audio/WatchMediaSourceHelper.kt` | `Platform/Media/WatchSourceResolver.swift` | **只认 HLS/mp4**；DASH 分轨无解，必须服务端合并 |
| `core/audio/AudioDuckingController.kt`（498） | `Platform/Audio/AudioPolicy.swift` | `.playback` + `.duckOthers` |
| `core/audio/LocalBookImporter.kt` | `Platform/Books/BookImporter.swift` | txt（含 GB18030 检测）+ epub（系统 `Compression` 解 deflate + 自写最小 ZIP 中央目录 + OPF spine，零第三方依赖）；**M11d 接入一起读**：`Together/TogetherBook.swift` 的 `TogetherBookImporter` 按扩展名分派（`.epub` → `EPUBBook`，章节复用 `ImportedChapter`），`META-INF/encryption.xml` 存在即报加密，失败文案 `EPUBError.userMessage` |

### 1.7 位置

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/location/AdaptiveLocationEngine.kt`（1048） | `Platform/Location/LocationEngine.swift` | CoreLocation + 采样策略；无 GnssStatus |
| `core/location/LocationKalmanFilter.kt`（433） | `Sources/CompanionKit/Algorithms/KalmanFilter.swift` | **纯数学，放包里可单测**（D4 允许 Foundation） |
| `core/location/MotionGeofenceEngine.kt`（810） | `Platform/Location/GeofenceEngine.swift` | `CLCircularRegion` 上限 20 个，需排队策略 |
| `core/location/LocationTrailDeduplicator.kt` | `CompanionKit/Algorithms/TrailDedup.swift` | 纯函数 |
| `core/location/CoordinateSystemDetector.kt`（505） | `CompanionKit/Map/CoordinateTransform.swift` **[已落地，M46]** | 纯函数：WGS84↔GCJ02 迭代互转、BD09→GCJ02→WGS84、境外/非法原样；provider 探测启发式未迁（见 §M46） |
| `core/location/InertialMotionMonitor.kt` | `Platform/Location/InertialMonitor.swift` | CoreMotion |
| `core/location/ThreeTierReverseGeocoder.kt` | `Platform/Location/ReverseGeocoder.swift` | `CLGeocoder` |
| `core/location/LocationShareService.kt`（518） | `Platform/Location/BackgroundSharing.swift` | **无前台服务**：Background Modes + 系统调度 |
| `core/location/DozeHeartbeatScheduler.kt` / `DozeHeartbeatReceiver.kt` | **删除** | 改 BGTask（尽力）；见 `05-feature-matrix.md` |
| `core/location/BootRecoveryReceiver.kt` | **删除** | 开机自启不可行 |
| `core/location/LocationHeartbeatWorker.kt` | `Platform/Location/HeartbeatTask.swift` | BGAppRefresh |
| `core/location/LocationHudFormatter.kt` | `Features/Map/LocationHud.swift` | 展示逻辑，属 Feature |

> **M17 位置共享已落地（2026-12-07）**：纯逻辑 `CompanionKit/Sources/CompanionKit/System/LocationSharePolicy.swift`（三档采样/功率模式/重复帧/上传闸门/停止条件/上报体，全部带 Android file:line）；平台层 `CompanionApp/System/LocationShareController.swift`（CoreLocation 持续更新 + 既有 `GatewayClient.location()`，App 级单例等价 Android 前台服务生命周期，退出配对即停）；页面 `CompanionApp/System/LocationSettingsView.swift` 改为开关 + 权限三态 + 状态/后台说明。后台：仅 Info.plist `UIBackgroundModes` 含 `location` 时设 `allowsBackgroundLocationUpdates`，未声明即「退后台暂停」（不伪造常驻通知）。Doze 心跳/开机自启/运动唤醒仍删除（§1.7 原口径）。**2026-12-10 补线（清空云端位置 / 隐藏行踪）**：`CompanionApp/System/LocationSettingsView.swift` 位置共享页新增「清空云端位置（隐藏行踪）」破坏性动作（`.confirmationDialog` 二次确认）；`LocationShareController.revokeCloudLocation()` 先调既有 `GatewayClient.locationRevoke()`（POST /location/revoke），**无论成功失败都**复用既有 `stop(reason: .userTurnedOff)` 停止本机上报（与关闭共享开关同一条路径，不留第二个开关）；回执语义判定下沉 Kit `System/LocationRevokePolicy.swift`（只有 `revoked == true` 才说「已清空」）。地图侧隐私面板保持只读口径（M18）不变。详见 §M48。

### 1.8 健康

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/health/HealthConnectBridge.kt` | `CompanionApp/Health/HealthKitReader.swift` **[M23a 已落地]** + `CompanionKit/Sources/CompanionKit/Health/HealthSnapshotModels.swift` | 只读授权（write 空集）+ 最近 30 天 sleepAnalysis/restingHeartRate/HRV/workout（可选 steps/activeEnergy）；原始样本不落盘（日聚合经 Outbox 上报，见 M34 段）；无 entitlement 时 `HealthAvailability.unsupportedCapability` 优雅降级（entitlement 未接，见 13 §8）。**M34**：App 前台触发（30 分钟节流）+ 文件待发快照已接线，端点不可用只本机留存（见本文件末 M34 段）；**M27 首页健康速览**：复用同一读取链路（`HealthQuickSheet.kt:56-64,149-420` → `CompanionApp/Health/` + `CompanionKit/Health/HealthQuickSummary.swift`），本轮补血压读取（`HealthKitReader.queryBloodPressure`）；步数沿用既有 .stepCount |
| `core/health/HardwareStepCounterEngine.kt`（507） | `Platform/Health/Pedometer.swift` | CMPedometer；不需要"零点轮转"技巧 |
| `core/health/HealthFusionEngine.kt` | `Platform/Health/HealthFusion.swift` | 融合逻辑纯计算，可部分下沉 Algorithms |
| `core/health/HealthTelemetryWorker.kt` | `Platform/Health/TelemetryTask.swift` | BGAppRefresh + `enableBackgroundDelivery` |
| `core/health/HealthPermissionIntentHelper.kt` | `Platform/Health/PermissionFlow.swift` | — |
| `core/health/StepMidnightRolloverReceiver.kt` | **删除** | 闹钟不可行 |

> **2026-12-10 健康投递 App 内开关**：`AppSettings.healthUploadEnabled`（默认开，口径向安卓看齐）+ 设置页系统 Toggle（`SettingsView.swift` 生活与健康感知分区）；关闭时 `HealthUploadService` 不读/不探测/不入队，并清空本机待发与 Outbox 已入队健康快照（纯判定 `HealthUploadPolicy` + `Outbox.discardPending(path:)`）；打开恢复 30 分钟节流与探测。
### 1.9 生活信号 / 活动 / 通知

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/signals/LifeSignalPipeline.kt` 等 7 个 | `Platform/Signals/*.swift` | 规则引擎可平移到 `CompanionKit/Signals/`（纯逻辑） |
| `core/signals/LifeCardRuleRegistry.kt`（1036） | `CompanionKit/Signals/LifeCardRules.swift` | 纯规则表，最值得单测 |
| `core/signals/WifiAnchorDetector.kt`（526） | `Platform/Signals/WifiAnchor.swift` | iOS BSSID 受限，精度降级 |
| `core/signals/SystemContextSignalManager.kt`（479） | `Platform/Signals/SystemContext.swift` | 可用子集 |
| `core/activity/AppActivityClassifier.kt` | `Platform/Activity/AppActivity.swift` | 前台时长可做；UsageStats 不可 |
| `core/activity/NowPlayingListenerService.kt` | **删除** | 通知监听不可行 |
| `core/activity/DeviceContextSyncManager.kt`（640） | **大幅裁剪** | 依赖 PackageManager/UsageStats |
| `core/activity/GentleRoutine[Detector|Worker].kt` | `Platform/Activity/GentleRoutine.swift` | BGTask |
| `core/notifications/LiveUpdateNotificationManager.kt`（574） | `Platform/Notifications/LiveActivityManager.swift` | ActivityKit（锁屏 + 灵动岛） |

### 1.10 搜索 / 图标 / 触觉 / 旅行

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/search/CompanionSearchEngine.kt`（620） | `Features/Settings/Search/SearchEngine.swift` | 可下沉 `CompanionKit/Search/` |
| `core/search/SettingSearchRegistry.kt`（1570） | `CompanionKit/Settings/SettingsModels.swift`（**M15b 已落地**） | 设置项注册表，**与设置页强绑定**；M15b 落成、**M20 收口**：`SettingsSearchIndex` 75 条（70 条 Android SETTINGS + 5 条 iOS 独有）+ 五层打分/排序；M20 补 Android L2 拼音层（`Settings/SettingsSearchPinyin.swift` + `Settings/SettingsPinyinTableData.swift`：索引汉字小字表 623 字（测试用「标题/关键词/分区」546 字全集做缺字卡口）、全拼/首字母/混合匹配，**非全字库**）与 L3 大白话同义簇（13 簇，`SettingsColloquialClusters`）；**M22** 拆出 `Settings/SettingsSearchBuckets.swift`（跨页页面入口 14 / 全局动作 14 / 小游戏入口 19，共 47 条，逐条带上游 file:line；`SettingsSearchResultBucket` 逐字对齐上游四值，`SettingsSearchEntry` 增 bucket/section/groupOrder），可搜索条目 75→122 条；**M46（2026-12-10）**把 47 条中 15 条接成真实目标（`SettingsSearchDestination` 新增 `.subpage`/`.appPage`/`.homeQuick` + `SettingsSubpage`/`SettingsAppPage`；其余 32 条保留 `.notLinked` 并逐条中文原因），目标标识经 `targetIdentifier` 稳定导出（单测锚点，不随文案漂移）；测试 595 条 / 57 套件（M27 首页信息层 +29/+4；M26 游戏大厅 +17/+3；M24 tint 统一 +7/+1；M23a 健康只读 +20/+1） |
| `core/search/OfflineRecordsSearchRepository.kt` | `Features/Settings/Search/OfflineSearch.swift` | GRDB FTS 或内存索引 |
| `core/search/CompanionPinyinTable.kt` | `CompanionKit/Algorithms/Pinyin.swift` | 纯表 |
| `core/search/SettingsFocusCoordinator.kt` | `App/Routing.swift` | 深链跳设置项 |
| `core/icon/AppIconManager.kt`（767） | `Features/Settings/AppIconManager.swift` | `setAlternateIconName` |
| `core/icon/InstalledAppIconCache.kt`（639） | **删除** | PackageManager 不可行 |
| `core/haptics/HapticEmotionEngine.kt` | **M26**：纯逻辑 `CompanionKit/System/HapticEmotion.swift`（7 情绪 × 原语/延迟/波形/档位倍率 0.45/0.85、强度夹 0.1–1.0）+ App 唯一入口 `CompanionApp/System/HapticEngine.swift`（`UIImpactFeedbackGenerator` 落地；设置开→STANDARD/关→OFF） | CoreHaptics |
| `core/travel/TravelStateMachine.kt`（1328） | `Features/Travel/TravelStateMachine.swift` | 纯状态机，优先单测 |
| `core/travel/TravelCompanionCoordinator.kt`（839） | `Features/Travel/Coordinator.swift` | — |
| `core/travel/TravelSensors.kt` | `Features/Travel/Sensors.swift` | — |

### 1.11 Feature 八个目录（Android 合计 43,147 行）

| Android 目录（行数） | 主文件（行） | iOS 目标目录 |
|---|---|---|
| `feature/home/`（4,793） | HomeScreen（1587）、HomeViewModel（776）、PresencePulsePill（622）、TodayRhythmCard（537）、TravelPlanSheet（724）、HealthQuickSheet（547） | `CompanionApp/Home/` **[M1 已落地 · P2 面板]**（连接态 / 协议代际 execution_path / 网关版本 / 延迟 / 游戏卡 / 已配对设备 / capabilities 12 键） |
| `feature/together/`（6,351） | CallScreen（1393）、ReadTogetherScreen（1356）、WatchTogetherScreen（830）、TogetherHubScreen（626）+ 4 个 VM、WorkRoomWebEnhancer（316） | `CompanionApp/Call/` **[M10 通话首链已落地]**（建房 mode=call → room WS → base64 PCM 上下行 → 挂断/重连）+ `CompanionApp/Together/` **[M11b App 层已落地]**（`WatchTogetherModel/View`：建房 mode=watch → room WS → AVPlayer + player_state 上行 / playback_sync 下行，2s 漂移阈值；`ReadTogetherModel/View`：`.fileImporter` 导入 txt/markdown/epub → `TogetherBookImporter` 分派（txt/markdown 走 `LocalBookImporter` 切章，epub 走零依赖 `EPUBBook`，M11d）→ novel_chapter_request / novel_progress 上行、novel_state 跟随；`WorkRoomModel/View`：建房 mode=work → 同源 WKWebView，加载态/失败重试/离开；M30 页面加载完成后按严格同源闸门注入 `WorkRoomWebEnhancer` 视觉脚本（纯逻辑在 `CompanionKit/Together/WorkRoomWebEnhancer.swift`））；协议层在 `CompanionKit/Sources/CompanionKit/Together/`（TogetherModels/TogetherProtocol/TogetherStateMachine/TogetherSocket/TogetherBook，纯 Foundation）；**M48** 阅读体验（字号/行距/字体/纸纹/护眼/滚屏）落在 `Together/ReaderSettings.swift`（纯逻辑）+ `Together/ReaderSettingsSheet.swift`（设置 sheet，入口在读者页工具栏），与目录按钮同一条 toolbar，不新开孤立设置页 |
| `feature/map/`（10,296） | MapStageScreen（1567）、RetainedMapWebViewHost（1229）、IndoorFloorplanCanvas（1151）、DualCityFallbackCanvas（926）、MapStageViewModel（958）、PrivacyPreviewPanel（873）、VirtualWorldMapCanvas（681）、LocalCompanionRadarCard（561）、CompanionAndroidBridge（473）、DualCityTileMapMath（468）、PlacesSheet（462）、DualCityTileMapCanvas（440）、MapTouchGestures（327） | `CompanionApp/Map/` **[M12a 宿主+桥骨架已落地]**（MapStageModel/MapStageView：cookie 预置 → 同源 WKWebView 加载 /map/；documentStart 注入 13 方法桥；渲染进程终止重建+1/2/5s 退避；triggerHaptic 已实现，requestLocationSync 只查权限并如实回显；**M12b** 落明信片保存/分享、子面板容器（隐私/雷达/足迹占位、室内走网页切换）、快捷聊天参数面板、顶部三段 native→web 真实调用点；**M12c** 落室内 2D 原生画布（几何/渲染按 Android 复刻；真实数据源已接：bootstrap/state 的 indoor_spaces → `CompanionKit/Map/IndoorSpaceModels.swift` 解析归一化 → App 室内面板渲染真实房间，无数据显示「暂无室内平面图数据」空态；脱敏 fixture 仅单测），纯几何在 CompanionKit/Sources/CompanionKit/Map/IndoorFloorplan.swift、画布在 CompanionApp/Map/IndoorFloorplanView.swift；协议纯逻辑在 `CompanionKit/Sources/CompanionKit/Map/MapProtocol.swift` + `MapNativePanels.swift`；**M18 面板数据源（2026-12-07，421/35；2026-12-08 接真实数据源，912/96）**：纯逻辑 `Map/MapPanelSources.swift`（雷达几何/量程、今日足迹归一、隐私行、面板三态，15 条单测）+ `Map/MapPanelLiveData.swift`（bootstrap/state 的 sync_fields.nodes、presence、user_live_context.user_trail / .privacy 的 DTO 容错与真实数据源接线，26 条单测）+ App `Map/MapPanels.swift` 的 `MapSubPanelView`：雷达用真实 nodes + presence 中心自绘到既有 MapRadarMath 几何/量程，今日足迹喂 user_live_context.user_trail（≤120 点保留最近 120）并折线绘制，隐私只展示 user_live_context.privacy（只读、无保存按钮）；三块无数据一律中文空态、不伪造（M12b 的 M17 `LocationShareController` 运行态作为本机补充区块保留；快捷聊天仍无 iOS 等价——端点 `/map/api/scene/chat` 7.5.7 不提供） |
| `feature/notebook/`（2,900） | NotebookScreen（1029）、NoteEditorScreen（791）、NoteEditorViewModel（415）、NotebookMediaHelper | `Features/Timeline/Notebook/` |
| `feature/moment/`（1,199） | MomentSnapSheet（620）、MomentViewModel（579） | `Features/Timeline/Moment/` |
| `feature/games/`（3,386） | GameEmblemBadge（821）、GamesScreen（736）、GameRoomBridge（674）、GamesViewModel（556）、GameRoomScreen（404）、BuiltInGamesCatalog | `CompanionApp/Game/` **[M3 首链已落地]**（`GameLobbyModel`/`GameLobbyView`：`/status` 游戏清单 → `/game/room/create` 建房 → 房间码/邀请链接 → 房间码加入/恢复；对局页外开；M4 已落地原生井字棋棋盘：`Game/NativeGameBoardModel.swift` + `Game/NativeGameBoardView.swift` 轮询 `GET /api/native/{token}/state`（2s）并 `POST .../action` 落子，终局/离开即停；M5 对齐网页端展示：对方头像（`partner.avatar_url` 相对路径按房间 origin 解析 → AsyncImage，失败回退首字）+ 昵称 + 轮次/结算文案与网页一致，并修首建「地址不可达」（建房 90s 长请求 + 未就绪守卫 + 自动重试一次）；M6 的进场投机预热/预热缓存/徽标/耗时打点已按 D8 回退（上游 Android 无此机制），现与上游同序列：进大厅只读 /status，点「创建房间」才发一次 /game/room/create；`CompanionKit/NativeGameModels.swift` + `Network/NativeGameClient.swift` 承载契约与传输）；`Features/Games/` 为后续拆分目标；**M26（2026-12-07）**：A4 四档分类筛选（`GamesViewModel.kt:41-47,90-95,221,243-248`）落 `CompanionKit/Games/GameLobbyCatalog.swift`（五值 GameCategory、19 条内置目录、canonicalKind、未知→PARTY、过滤保序）+ `GameLobbyModel.selectedCategory/filteredGames/selectCategory`（换档播 TAB_TICK）；A5 徽章落 `CompanionKit/Games/GameEmblemCatalog.swift`（19 棋种 × 明暗三元色、52/16/1）+ `CompanionApp/Game/GameEmblemBadge.swift`（渐变+边框；手绘 Canvas 字形未移植；2026-12-10 补线：字形改由 `Games/GameEmblemGlyph.swift` 的 `GameEmblemGlyphCatalog` 提供，UI 只渲染 token，不再用目录 emoji） |
| `feature/settings/`（11,337） | SettingsScreen（2595）、SettingsSearchOverlay（1134）、AboutScreen（1101）、LifeSignalsSettingsSection（1131）、SettingsViewModel（1042）、AppIconCustomizerSheet（680）、GlobalSearchViewModel（595）、LocalNotificationLabSheet（454）、BackgroundKeepAliveCard（438） | `Features/Settings/`（20+ 分区，一区一文件，禁止单体 View） |
| `feature/settings/`（11,337）→ M9 | SettingsScreen（2,595）、SettingsViewModel（1,042）、DiagnosticsSheet（415）、PrivacyDisclosureSheet（271）、SettingsPureCompanionPolicy（`SettingsHubCategory` :134-154） | `CompanionApp/Settings/SettingsModel.swift` + `SettingsView.swift` **[M9 主链已落地]**（4 张分区卡：小屋连接/视觉与感官/生活与健康感知/隐私与关于；CONNECTION 真做配对状态·伙伴称呼·连接诊断·地图显示·退出配对（/session/close + 清 Keychain）；APPEARANCE 真做主题模式/4 色板/触觉开关，头像壁纸与桌面图标押后；LIFE_HEALTH 只读逐项标「暂未接入」；PRIVACY_ABOUT 隐私说明/诊断/清缓存/版本，设备管理标「服务端缺失」；纯逻辑在 `CompanionKit/Settings/SettingsModels.swift`，测试 `Settings.Tests.swift` 16 条；M15b/M20/M22 搜索接线在 `SettingsModel.updateSearchQuery`/`selectSearchBucket`，M22 按四桶筛选 + 按区段分组/徽标；**M46（2026-12-10）**：`SettingsView` 接 `AppRouter`，搜索条目三类真实目标——`.subpage` 走根 `NavigationStack` push（健康数据等 4 个设置内子页）、`.appPage` 经 `AppRouter.openHomePage` / `apply(.gameLobby)` 切首页 Tab 打开 6 个功能页、`.homeQuick` 打开首页纪念日/常用地点面板；搜索行徽标改显上游分组名，可点条目给「点击打开该入口」无障碍提示；**M47（2026-12-10）**：诊断 Sheet 增「导出诊断包（JSON）→ 系统分享」与「崩溃记录查看/清除」两小节（`CompanionApp/Settings/DiagnosticsExport.swift`；脱敏/文本格式/6000 字截断沿用 Kit M45，崩溃记录落盘 `Application Support/CompanionDiagnostics/crash_records.json`，写盘失败 fail-soft）） |
| `feature/pairing/`（2,885） | QrScannerView（1021）、PairingScreen（886）、PairingViewModel（459） | `CompanionApp/Pairing/` **[已落地 M1/M31]**（手输地址 + 配对码 + 局域网自动发现；扫码仍计划） |

### 1.12 UI 基础设施 / 入口

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `MainActivity.kt`（378） | `App/CompanionApp.swift` + `App/RootTabView.swift` | 单 Activity → `@main App` + Tab 壳 |
| `CompanionSpaceApp.kt` | `App/CompanionApp.swift` | 启动装配 |
| `ui/navigation/CompanionNavHost.kt`（644） | `App/Routing.swift` | 15 目的地；`NavigationStack` + `navigationDestination` |
| `ui/navigation/AppDestination.kt` | `App/Route.swift` | 深链 `companion://pair` 解析 |
| `ui/navigation/GoldenNavIsland.kt` / `ui/components/FloatingNavIsland.kt` | `DesignSystem/Components/FloatingNavIsland.swift` | 不用系统 TabView |
| `ui/navigation/MapExperienceGate.kt` | `Features/Map/MapGate.swift` | — |
| `ui/theme/*.kt`（6 文件） | `DesignSystem/Tokens/*` + `DesignSystem/Motion.swift` | 见 [03-design-system.md](03-design-system.md) |
| `ui/components/*.kt`（11 个） | `DesignSystem/Components/*` | 见 03 §3 |
| `di/*.kt`（4 模块，233 行） | `App/AppContainer.swift` | 手写依赖容器，不引 Dagger 等价物 |
| `data/repository/Repositories.kt` + `impl/*.kt`（10 个，3,705 行） | `App/Repositories/Protocols.swift` + `App/Repositories/*.swift` | Repository 是唯一数据入口 |

### 1.13 小组件 / 磁贴

| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `widget/CompanionMiniWidget.kt` / `CompanionDashboardWidget.kt` / `CompanionDualCityWidget.kt` / `WidgetStateStore.kt`（515）/ `WidgetRefreshAction.kt` / `BotanicalGlanceTheme.kt`（合计 1,758） | **`CompanionWidget/CompanionWidget.swift`**（实际 target 名 `CompanionWidget` 单数；TimelineProvider + `.systemSmall`/`.systemMedium`/`.systemLarge` 三尺寸，整块 `widgetURL` = `companion://home`）+ **`CompanionKit/Sources/CompanionKit/Widget/WidgetSnapshot.swift`**（共享快照纯逻辑）+ **`CompanionKit/Sources/CompanionKit/Widget/WidgetDeepLink.swift`**（点按 URL 单一真源）+ **`CompanionApp/Widget/WidgetSharedStore.swift`**（App 侧写入） | 30 分钟 Timeline；App Group `group.com.companion.space` 只读脱敏快照；`companion://home` 已注册 ⇒ 点按回首页（Tab 0）；DualCity 首版不做；`place_name` 接本机 `saved_places`（`WidgetPlaceSelector` 取最近更新一条，仅名称、不含坐标）；`anniversary_title`/`anniversary_date_iso` 接本机 `anniversaries` 表（v3 迁移 + 每年同月日倒数，无数据时中性空态）；**真机未验** |
| `tile/LocationShareTileService.kt` / `LocationQuickUploadTileService.kt` / `MomentSnapTileService.kt`（338） | `Platform/Controls/ControlWidgets.swift`（iOS 18+）+ App Intents | QS 磁贴无等价物，降级为控制中心控件 |

#### #9 小组件新增文件（ADR-0005）

| 文件 | 行数 | 职责 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Widget/WidgetSnapshot.swift` | 238 | 共享快照 DTO（snake_case，含 `anniversary_date_iso`）+ 展示纯函数（相对日/倒计时/地点/空态/已配对/纪念日「尚未接入」中性文案与「每年同月日」真实倒数）；`WidgetPlaceSelector` 从 `saved_places` 选 `place_name`（`updatedAt` 最新、并列取 id 大者、空名跳过，无数据 nil）；`WidgetAnniversarySelector` 选「下一次最近」的纪念日（只返回标题+日期） |
| `CompanionKit/Sources/CompanionKit/Widget/WidgetDeepLink.swift` | 17 | 小组件整块点按 URL 单一真源：`companion://home`（复用 `DeepLinkRouter.homeHost`，与 `CompanionNotificationTarget.home` 同一字面量，不写第二份 `home`） |
| `CompanionKit/Tests/CompanionKitTests/Widget.Tests.swift` | 180 | 13 条：snake_case、往返、损坏/版本不符→nil、相对日、倒计时、地点、空态、已配对、常量、地点选取（最近更新/并列/空名/无数据 nil）、JSON 不含坐标与令牌键；M9d 追加 2 条：`companion://home` 常量与 `DeepLinkRouter` 解析闭环、纪念日「尚未接入」中性文案 |
| `CompanionKit/Sources/CompanionKit/Store/Daos/AnniversaryStore.swift` | 148 | 纪念日 DAO：`AnniversaryRepository`（all/upsert/delete/count）+ SQLite 实现（后台任务 offload、id>0 按 id upsert 不重复行）+ 内存实现（actor）；上游 `Entities.kt:208-215` 逐列对齐 |
| `CompanionKit/Sources/CompanionKit/Home/AnniversarySchedule.swift` | 61 | 纪念日「每年同月日」倒数纯逻辑：复用 `AnniversaryCountdownMath`（2/29 非闰年回落 2/28、非法日期 nil），提供倒数文案/展示行/最近一条；不做农历与复杂重复规则 |
| `CompanionKit/Sources/CompanionKit/Home/PrivacyPreviewPanel.swift` | 230 | M49 首页位置隐私透明预览的纯逻辑投影（R4，无 SwiftUI/UIKit/CoreLocation）：`PrivacyPreviewInput` → `rows`（配对/共享开关/模式/权限三态/最近定位/最近上报/后台声明 + 如实标注「谁正在查看」未接入）、`visibilityNotes`（配对边界/可随时关/清空云端 ≠ 本机停止/后台声明/未接入字段）、`relativeTime`；字段顺序对齐 Android `PrivacyPreviewPanel.kt` |
| `CompanionKit/Tests/CompanionKitTests/Anniversary.Tests.swift` | 209 | P1 缺口收尾 14 条 / 2 套件：v3 迁移幂等与旧库升级、DAO/内存实现对等、snake_case 编码、每年同月日跨年倒数、2/29 回落、非法日期、最近一条并列、小组件选取只含标题+日期、老快照缺 `anniversary_date_iso` 向后兼容 |
| `CompanionApp/Widget/WidgetSharedStore.swift` | 73 | App 侧唯一写入点：UserDefaults(suiteName:) 读写 + reloadAllTimelines；`publishPairedState`（/status）与 `publishPlaceName`（常用地点增删改后）保留其余字段；App Group 不可用静默跳过 |
| `CompanionApp/CompanionApp.entitlements` | 10 | App 侧 App Group（group.com.companion.space） |
| `CompanionWidget/CompanionWidget.swift` | 236 | Widget 扩展：WidgetBundle @main + TimelineProvider（30 分钟）+ `.systemSmall`/`.systemMedium`/`.systemLarge` 三尺寸共用同一份快照与同一套空态文案（small=状态+最要紧一行；large=最近地点与「尚未接入」分列）；整块 `widgetURL` = `companion://home`（jade 色板 / 圆角 20 / SF Symbols，无图片资源） |
| `CompanionWidget/Info.plist` | 29 | NSExtensionPointIdentifier = com.apple.widgetkit-extension；SKIP_INSTALL=YES |
| `CompanionWidget/PrivacyInfo.xcprivacy` | 23 | 扩展自带隐私清单：UserDefaults CA92.1；无采集类型、无追踪 |
| `CompanionWidget/CompanionWidget.entitlements` | 10 | 扩展侧 App Group，与 App 侧同组 |

> 实际 target 名 **`CompanionWidget`（单数）**，bundle id `com.companion.space.CompanionApp.CompanionWidget`，productType `com.apple.product-type.app-extension`，由 App target 的 Embed Foundation Extensions 阶段嵌入（`dstSubfolderSpec = 13`）。共享通道 = App Group `group.com.companion.space`（`UserDefaults(suiteName:)` 只读快照，无令牌/无健康/无经纬度）。深链 `companion://home` 已注册（M9d）⇒ 整块 `widgetURL` 指向它，点按回 App 首页（Tab 0）；未知深链目标仍走原有中文降级。

> **M9c（2026-12-10）`place_name` 接真实数据源**：数据源 = 本机 SQLite `saved_places`（`Migrations.swift:61`）；「最近更新的一条」= `updatedAt` 最大者、并列取 `id` 最大者（`WidgetPlaceSelector.mostRecentPlaceName(from:)`，Kit 纯函数）。写入点两条既有 App 路径：`HomeModel.refresh()`（/status 成功后只读一次仓储）与 `SavedPlacesPanelModel.save/delete`（写库并 reload 成功且 `failure == nil` 后）。库未装配/读失败保留旧值，不把「读不到」写成 null。
>
> **M9e（2026-12-10）纪念日接本地库**：`Migrations` v3 建 `anniversaries`（id/title/target_date_iso/emoji/note + created_at_ms/updated_at_ms，上游 `Entities.kt:208-215` 逐列对齐）；`WidgetSharedStore.publishAnniversary(title:dateISO:)` **只写显示用字符串**（标题 + "YYYY-MM-DD"）；`HomeModel.refresh()` 与首页纪念日面板写库后发布；小组件有数据时显示「标题 · 还有 N 天」（`Home/AnniversarySchedule.swift` 纯逻辑，2/29 非闰年回落 2/28），无数据仍用 `unwiredAnniversaryText` 中性空态；老快照缺 `anniversary_date_iso` 解码为 nil 不崩。**首页氛围条补线（2026-12-10）**：`HomeModel` 读同一仓储并把最近一条投影成 `AnniversaryItem` → `AnniversaryCountdownMath.resolveNearest`（Kit 已有纯函数，2/29 回落/并列取小同口径），以 `nearestAnniversary` 驱动首页药丸文案（写死的 `nearestAnniversary: nil` 已删除）；`refresh()` 开头先读本机库（不受 /status 成败影响），读失败保留上一状态、空库/非法日期回落既有中性文案；纪念日面板关闭后走 `refreshLocalSignals()` 只回读本机、零网络。

> **M9d（2026-12-10）多尺寸 + 点按回首页**：`supportedFamilies` 由 `.systemMedium` 单值扩为 `.systemSmall`/`.systemMedium`/`.systemLarge` 三值，共用 `CompanionWidgetEntry` 同一快照与 `WidgetSnapshotFormatter` 同一套空态文案；small 只放「状态 + 最要紧一行」，large 把「最近地点」与纪念日（无数据源时逐字「纪念日 · 尚未接入」）分两行如实展示。点按：`DeepLinkRouter.Route` 新增 `.home`，解析 `companion://home`（大小写/尾斜杠容错），`AppRouter.apply` 落到 Tab 0 且**不依赖配对态**（未配对也立即回根页，不参与冷启动暂存）；URL 常量在 `WidgetDeepLink.homeURLString` 单一真源，复用 `DeepLinkRouter.homeHost`（与通知目标 `CompanionNotificationTarget.home` 同一字面量）。未知目标的既有降级路径（中文原因、不崩溃、留在首页）逐字不变。**扩展能力边界未变**：仍零网络、不读 HealthKit/CoreLocation/Keychain、无新权限。

### 1.14 原生对局（M7：井字棋 → 5 种原生对局 + rematch）

Android 侧同能力在 `feature/games/`（3,386 行，19 款，多数是网页房间）；7.5.7 原生对局子服务只支持 7 种 game_type，其中 xiangqi 依赖 Pikafish 不可用。iOS 以服务端契约为准（vendor `native_extensions/game/server.py` + `companion_v2/games/native/provider.py`），**不照搬 Android 单文件**，按棋种一文件一域。

| iOS 文件（新增 M7） | 行数 | 职责 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/NativeGameModels.swift` | ~300 | 信封/快照/game/partner/result + NativeGameKind + 通用轮次/终局/文案/校验 |
| `CompanionKit/Sources/CompanionKit/NativeGameError.swift` | ~28 | 原生错误码（message 字符串）类型与分类 |
| `CompanionKit/Sources/CompanionKit/NativeGameGomoku.swift` | ~65 | 五子棋 state + move + 客户端方法 |
| `CompanionKit/Sources/CompanionKit/NativeGamePigDice.swift` | ~91 | 骰子 state/events + roll/hold |
| `CompanionKit/Sources/CompanionKit/NativeGameBlackjack.swift` | ~82 | 21 点 state（牌/手牌/庄家暗牌）+ hit/stand |
| `CompanionKit/Sources/CompanionKit/NativeGameTurtleSoup.swift` | ~94 | 海龟汤 state（公开题面/条目）+ hint/give_up |
| `CompanionKit/Sources/CompanionKit/NativeGameDrawGuess.swift` | ~141 | 你画我猜 state（笔迹/角色）+ strokes/undo/clear/bot_guess/guess/give_up |
| `CompanionKit/Sources/CompanionKit/NativeGameRematch.swift` | ~56 | rematch 响应 + 客户端 rematch（force/difficulty/human_side） |
| `CompanionKit/Network/NativeGameClient.swift`（改） | 123 → 150 | 泛型 send/sendSnapshot、错误码分支、rematchPath |
| `CompanionKit/GameRoomLink.swift`（改） | 82 → ~98 | `replacingCode`：rematch 新 ticket 重建同源链接 |
| `CompanionApp/Game/NativeGameBoardModel.swift`（改） | 183 → ~354 | 按 game_type 投影与行动、rematch 换链接后重启轮询 |
| `CompanionApp/Game/NativeGameBoardView.swift`（改） | 224 → ~577 | 6 种棋盘/面板 + 结算 + 「再来一局」按钮 |
| `CompanionKit/Tests/CompanionKitTests/NativeGameVariants.Tests.swift`（新增） | ~19 条 | 每棋种 state/action 键集 + rematch + 错误码分支 |

> 未新增 App 层文件（沿用既有两个 `NativeGameBoard*` 文件，避免手写 pbxproj 登记）；`CompanionKit` 新文件由 SwiftPM 自动纳入。M7 不实现 xiangqi（服务端 Pikafish 依赖，见 `05-feature-matrix.md` §7），不做 interact/reply/棋盘拖拽（网页专有交互，D8 明确不做）。
>
> **M42 两处遗留接线（2026-12-08，925/98）**：① 首页氛围条轮询——纯逻辑 `CompanionKit/Sources/CompanionKit/Home/AtmospherePolling.swift`（`AtmospherePollingPolicy` 默认 60s、连续失败 1×/2×/4×/8× 让步封顶 300s；`AtmospherePollState` 幂等启停、失败保留旧值、成功无天气不清空），App 接线 `CompanionApp/Home/HomeView.swift` 的 `AtmosphereBanner`（`.task` 随页面消失取消即停；间隔可注入）；天气→视觉主题映射仍留 App 层（`AtmosphereTheme.resolve`，WMO 码优先，不入 Kit）。② 深链进棋盘页补「再来一局」——纯逻辑 `CompanionKit/Sources/CompanionKit/Games/GameRematchEntry.swift`（`GameRematchEntry.lobby/.deepLink` + `GameDeepLinkRematch.decision`：深链无持久化 room_id 时如实禁用并给中文说明，有则复用 M41 `GameLobbyModel.rematchRoom()` 与 `GameRematchPolicy` 404/405 回落；持久化键 `companion.game.lastRoomMemory.v1`），App 接线 `CompanionApp/Game/NativeGameBoardView.swift`（`init(link:lobby:config:tokenStore:)`，`lobby == nil` 时用自建 `GameLobbyModel` 读本机房间记忆；无配置时如实禁用不伪造）。测试 `Tests/CompanionKitTests/M42LeftoverWiring.Tests.swift` 13 条 / 2 套件。

### 1.15 系统集成（M13a：本地通知 / 关于页 / 全局搜索）
> **2026-12-10 通知前台展示**：`CompanionNotificationDelegate` 补 `willPresent`（前台 `[.banner, .sound, .list]`，iOS 14+ API）；全仓无「前台不打扰/安静时段」既有策略可尊重，未新增权限、未改 Info.plist/entitlements；真机前台 banner 实际展示未验。


| Android（行） | iOS 目标 | 注意 |
|---|---|---|
| `core/notifications/LiveUpdateNotificationManager.kt`（574） | `CompanionApp/System/NotificationCenterAdapter.swift` + `NotificationModel.swift` + `NotificationSettingsView.swift`（新增）；纯逻辑 `CompanionKit/Sources/CompanionKit/System/CompanionNotification.swift` | 普通本地通知（UNUserNotificationCenter + 运行期授权），**不做** Live Activity（D7 押后）；已交付授权流程/开关/自检/去系统设置；**M16a**：事件映射/节流/深链 target 已落地（175→358 行）—— 通话接通投递、结束/对端挂断/恢复失败撤销（文案照 Android 逐字），M13a 的首页连接状态改走同一 mapper；一起看触发点（`WatchTogetherViewModel.kt:258`）不在写域、旅途/位置无数据源，已如实标注未接；`CHANNEL_GENERAL` 类提醒 Android 本身无投递代码，不伪造 |
| `feature/settings/AboutScreen.kt`（1,101）+ `core/network/AppUpdateChecker.kt`（561） | `CompanionApp/System/AboutView.swift`（新增）；纯逻辑 `CompanionKit/Sources/CompanionKit/System/UpdateCheck.swift` | 版本/build 取自 Bundle；更新源显式 `AppUpdateSource.unconfigured`（本仓库零 commit/无远端），**不发网络请求**、不指向 Android APK 仓库；GitHub Releases 解码 + 语义化版本判定已就绪并单测 |
| `core/search/`（3,099）+ SettingsSearchOverlay（1,134） | `CompanionApp/System/GlobalSearchView.swift` + `SearchCatalog.swift`（新增）；纯逻辑 `CompanionKit/Sources/CompanionKit/System/SearchIndex.swift` | 纯本地：页面入口 + `SettingsCatalog` 全量设置项；拼音表/模糊纠错/设置项深链/本地记录未接入（如实标注）；不联网、不新增端点；**M46** 增 `.anniversaries`/`.savedPlaces` 两个首页快捷面板去向，供设置内搜索结果跨页跳转复用 |

> M13a 新文件已登记 pbxproj：`CompanionApp/System/` 6 个 Swift 文件；包内 `System/` 3 个纯 Foundation 文件（SwiftPM 自动纳入）；测试 `Tests/CompanionKitTests/System.Tests.swift` 31 条（通知策略/队列 12、更新检查 9、搜索索引 10）→ **总 259 条 / 23 套件**。

## 2. iOS 目录树与依赖方向

### 2.1 目录树（现状 + 目标形态）

```
companion-ios/                      ← 仓库根
├── CompanionApp.xcodeproj/         ← 【已落地】Xcode 工程（手写 pbxproj，本机无 xcodegen/tuist）
│   ├── project.pbxproj             scheme = CompanionApp；iOS 27.2；bundle id com.companion.space.CompanionApp
│   │                               CompanionKit 依赖 = XCLocalSwiftPackageReference(relativePath = "CompanionKit")
│   └── xcshareddata/xcschemes/     CompanionApp.xcscheme（共享 scheme，xcodebuild -scheme 可直接用）
├── CompanionApp/                   ← 【已落地】App 源码（M1：根分流 + 配对页 + 首页状态；M10 Call/、M11b Together/；尚未按 §1 五层拆 App/Features/Platform）
│   ├── CompanionApp.swift          @main SwiftUI App 入口
│   ├── RootView.swift              根视图：读 Keychain 决定「已配对 → Home / 未配对 → Pairing」；RootModel 只管分流与退出清库；2026-12-10 增 AUTH_EXPIRED 顶部横幅（文案取自 Kit，按钮清 Keychain 回配对页）
│   ├── Security/KeychainTokenStore.swift    TokenStore 的 Keychain 实现（actor；AfterFirstUnlockThisDeviceOnly；R7）
│   ├── Settings/GatewayConfig.swift        非敏感配置：baseURL / deviceID / deviceName（UserDefaults）
│   ├── Settings/SettingsModel.swift          M9 设置页状态机（诊断/本地偏好/退出配对；@Observable @MainActor）；M15b/M22 搜索状态
│   ├── Settings/SettingsView.swift           M9 设置页（4 张可折叠分区卡 + 诊断/隐私 Sheet）；M46 搜索条目跳转（子页 push/首页功能页/快捷面板）；M47 诊断 Sheet 接导出与崩溃记录小节
│   ├── Settings/DiagnosticsExport.swift      M47 诊断导出（本机状态 → Kit DiagnosticSnapshot 脱敏 → JSON 信封 → ShareLink）+ 崩溃记录落盘（NSSetUncaughtExceptionHandler；Application Support/CompanionDiagnostics，写盘失败 fail-soft）
│   ├── Shared/GatewayErrorText.swift       错误 → 中文文案唯一映射（404/405 归「该端点未在服务端启用」）
│   ├── Shared/AuthedImageLoader.swift      M34 App 层唯一图片加载器（ImageAuthPolicy 同源双鉴权头 + NSCache + 同 URL 并发去重 + 四类失败中文降级）
│   ├── Health/HealthUploadService.swift    M34 健康上报 App 入口（App 前台触发 + 30 分钟节流；端点不可用只本机留存，不谎报）
│   ├── Health/HealthSnapshotFileStore.swift M34 待发快照落盘（复用 HealthSnapshotStoring 协议；版本化 JSON + 原子写 + 损坏兜底）
│   ├── Pairing/PairingModel.swift          配对状态机：/health 预检 → /pair（配对码 = 主 pairing_token 鉴权头）→ 写 Keychain
│   ├── Pairing/PairingView.swift           配对页（地址 + 配对码 + 按 GatewayError 分类的中文文案）
│   ├── Home/HomeModel.swift                首页状态机：/status + /health（游戏·设备·能力位投影；404/405 降级不报红；氛围条读本机纪念日最近一条；401 → 经 Kit `AuthExpiryPresentation` 上报终态，不自行判定）
│   ├── Home/HomeView.swift                 首页（状态卡 + 游戏卡 + 设备卡 + 能力位卡 + 重新配对/退出配对；游戏卡有「进入游戏大厅」入口）；M46 消费 AppRouter.pendingHomeOpen 打开设置搜索结果指向的功能页/快捷面板；M49 快捷入口「位置隐私透明预览」接 PrivacyPreviewPanelView
│   ├── Home/PrivacyPreviewPanelView.swift  M49 位置隐私透明预览面板（共享开关/模式/权限三态/最近定位与上报/后台声明/「谁能看到什么」；数据源 = 既有 LocationShareController 单例，不联网；可跳完整位置共享页）
│   ├── Call/CallAudioEngine.swift         M10 音频引擎（AVAudioEngine + .voiceChat；采集→AVAudioConverter 16k/mono/Int16→44 字节 WAV→base64 上行；下行裸 PCM/压缩音频；静音/打断/扬声器）
│   ├── Call/CallModel.swift                M10 通话状态机（/room/create mode=call → room WS → ready 10s → 上下行 → 挂断；断线 2s→30s + resume 重连；@Observable @MainActor）
│   ├── Call/CallView.swift                  M10 通话页（呼叫/接通/计时/静音/扬声器/挂断/字幕；终态「返回」回原页）
│   ├── Together/WatchTogetherModel.swift    M11b 一起看状态机（/room/create mode=watch → room WS → AVPlayer；player_state 上行、playback_sync 下行；2s 漂移阈值 + 15s 播放中补报）
│   ├── Together/WatchTogetherView.swift     M11b 一起看页（无源等待态/播放面/自定义播放控制 + 进度条/同步状态/离开清理）
│   ├── Together/ReadTogetherModel.swift     M11b/M11d 一起读状态机（/room/create mode=novel → room WS → 本地 txt/markdown/epub 导入：`TogetherBookImporter` 分派，epub 走 `EPUBBook`；novel_chapter_request/novel_progress 上行、novel_library/novel_chapter/novel_state 下行；800ms 进度去抖；EPUBError → 中文文案）
│   ├── Together/ReadTogetherView.swift      M11b/M11d/M48 一起读页（.fileImporter 接受 txt/markdown/epub、章节目录、上一章/下一章、在线书库、远端翻章跟随；M48 纸纹背景/字号行距/护眼滤镜/自动滚屏，工具栏进阅读设置）
│   ├── Together/ReaderSettingsSheet.swift   M48 阅读排版与护眼 sheet（字号 A−/A+、行距/字体分段、4 套纸纹色块、护眼暖光与自动滚屏开关）
│   ├── Together/WorkRoomModel.swift         M11b/M30 一起工作状态机（/room/create mode=work → 同源 WKWebView；加载态/失败重试/离开清空；didFinish 后同源注入视觉增强脚本，colorScheme→isDark）
│   ├── Together/WorkRoomView.swift          M11b/M30 一起工作页（WKWebView 宿主 + 加载覆盖层 + 失败重试视图；colorScheme 同步注入开关）
│   ├── Map/MapStageModel.swift              M12a/M12b 地图状态机（URL 构造 → cookie 预置 → WKWebView 加载；13 桥方法分发；进程终止重建+退避；native→web evaluateJavaScript；M12b：selectedView/activeSheet、selectView 真调 __MC_SWITCH_VIEW__、明信片解码+相册 add-only 写入+临时文件分享、子面板 target 路由、快捷聊天参数；M49 增 openIndoorStage() 供室内子面板进画布）
│   ├── Map/MapStageView.swift               M12a/M12b 地图页（WKWebView 宿主 + 加载/失败/离线/重试 + 桥事件提示 + 顶部地图/场景/室内三段 + 子面板/分享 sheet）
│   ├── Map/MapPanels.swift                  M12b 面板层（MapSheet/MapPostcardExporter：PHPhotoLibrary add-only + UIActivityViewController；M18 MapSubPanelView 接 bootstrap/state 真实数据源：雷达 Canvas 自绘 nodes+presence、今日足迹折线（user_trail ≤120 点）、隐私只读行；M49 室内子面板列真实空间/楼层/房间并调 openIndoorStage() 进 2D 画布；MapQuickChatView 只读参数并明写「本机暂不支持快捷聊天（需服务端 /map/api/scene/chat）」）
│   ├── Game/GameLobbyModel.swift           M3 游戏大厅状态机（/status → /game/room/create 建房 → 房间码/邀请链接；失败重试沿用同 request_id；D8 已删除 M6 预热/打点，仅保留普通加载态与失败文案）
│   ├── Game/GameLobbyView.swift            游戏大厅页（建房/邀请分享/房间码加入/房间信息展示；M4 房间卡加「进入原生对局」；D8 已删预热徽标与实测耗时小字，建房中只显示转圈 +「正在创建房间…」）
├── Game/NativeGameBoardModel.swift     M4/M5 棋盘状态机（2s 轮询 state、落子 action、终局停止、离开即取消；M5 暴露对方昵称/头像 URL、网页同款轮次与结算文案）
├── Game/NativeGameBoardView.swift      M4/M5 棋盘页（对方头像+昵称+轮次卡；3x3 棋盘加大点按区；我/对方标记；网页同款胜负/平局结算）
│   ├── Game/GameEmblemBadge.swift          M26 游戏卡徽章（52pt / 16pt 圆角 / 每棋种明暗三元色 / 1pt 边框；字形走 GameEmblemGlyphCatalog，UI 只渲染 token）
│   └── System/HapticEngine.swift           M26 全 App 唯一触觉入口（HapticEmotion 原语→系统档位、设置开关同步、地图 triggerHaptic 收敛）
│   └── Info.plist                  NSLocalNetworkUsageDescription / NSBonjourServices(_http._tcp) / NSPhotoLibraryAddUsageDescription（M12b 明信片写相册）/ ITSAppUsesNonExemptEncryption=NO；ATS 只有 NSAllowsLocalNetworking（无 NSAllowsArbitraryLoads）
│   ├── Widget/WidgetSharedStore.swift      ADR-0005 小组件共享快照写入（App Group UserDefaults + WidgetCenter 刷新；/status 发布配对态、地点增删改后发布 place_name；不可用静默跳过）
├── CompanionWidget/                ← 【已落地】WidgetKit 扩展 target（ADR-0005）
│   ├── CompanionWidget.swift       WidgetBundle + TimelineProvider（30 分钟）+ .systemMedium 单部件
│   ├── Info.plist                  NSExtensionPointIdentifier = com.apple.widgetkit-extension
│   ├── PrivacyInfo.xcprivacy       扩展隐私清单（UserDefaults CA92.1；无采集、无追踪）
│   └── CompanionWidget.entitlements  App Group group.com.companion.space（与 App 侧同组）
├── CompanionKit/                   ← 【已落地】Swift Package，纯 Foundation，可 swift test
│   ├── Package.swift               .iOS(.v18)/.macOS(.v14)；library + ContractChecks + testTarget
│   ├── Sources/CompanionKit/       扁平、一文件一主类型（21 个，M3 加 `GameRoomLink`、M4 加 `NativeGameModels`、M7 加 8 个 `NativeGame*`）+ Network/（7 个，P1 + M4 `NativeGameClient` + M5 `TransportRetry`）+ Settings/（M9：SettingsModels；M20：SettingsSearchPinyin / SettingsPinyinTableData / SettingsColloquialClusters；M22：SettingsSearchBuckets）+ Call/（M10：CallProtocol / CallStateMachine / CallSocket）+ Together/（M11：TogetherModels / TogetherProtocol / TogetherStateMachine / TogetherSocket / TogetherBook；M30：WorkRoomWebEnhancer——工作间 WebView 视觉增强逐字常量，CSS 205 行 / IIFE 40 行、ASCII persona slug 判定、JS 转义、同源注入闸门；M48：ReaderSettings——一起读阅读体验取值域/默认值、4 套纸纹各 5 色、护眼滤镜色、自动滚屏节奏估算、UserDefaults 仓储）+ EPUB/（M11c：EPUBBook / EPUBZip / EPUBXML / EPUBXHTMLText / EPUBError；M11d 后 5 文件 811 行）+ Map/（M12a：MapProtocol；M12b：MapNativePanels——子视图 target 白名单/视图名归一/明信片解码与文件名/快捷聊天参数；M12c：IndoorFloorplan——室内 2D 纯几何/布局/命中测试/兜底 fixture（仅测试）；IndoorSpaceModels——bootstrap/state 的 indoor_spaces DTO 容错解码、viewbox 解析与归一化坐标换算、anchor 640x440 口径警示、空态文案；M18：MapPanelSources——雷达几何/量程/刻度、今日足迹归一、隐私面板行、面板三态与快捷聊天能力判定；MapPanelLiveData——sync_fields.nodes/presence/user_live_context.user_trail/.privacy 的 DTO 容错 + 真实数据源纯逻辑（雷达快照、≤120 点抽样、隐私只读行、折线归一化；M46：CoordinateTransform——GeoPoint、WGS84/GCJ02/BD09 互转（境外/非法原样、5 次迭代反解）））
│   │   └── Network/               HTTPTransport / GatewayClient / AuthCoordinator / AuthExpiryPresentation（终态展示）/ TokenStore / Outbox / OutboxFileStore / NativeGameClient / TransportRetry
│   ├── Sources/ContractChecks/     零依赖断言运行器（CommandLineTools 兜底路径）
│   └── Tests/CompanionKitTests/    ContractTests.swift + 7 个 Network 测试文件（GatewayClient / Outbox / AuthCoordinator / HTTPTransport / WritePath / LongRequest / TransportRetry）+ GameRoomLink.Tests.swift + NativeGame.Tests.swift + NativeGameVariants.Tests.swift + Settings.Tests.swift + Call.Tests.swift + Together.Tests.swift + EPUB.Tests.swift（514 行 / 25 条，含 M11d 接入 4 条）+ TogetherReaderSettings.Tests.swift（M48：28 条 / 4 套件——取值域与步进、枚举逐字、纸纹 4 套 5 色 ARGB、护眼覆盖色、自动滚屏 45ms×2.2pt 与段高估算、持久化往返/损坏/缺字段/未知枚举逐字段回退）+ Map.Tests.swift（M12a：地图 URL/桥解析/cookie 预置/JS 脚本，20 条；M12b：套件「Map 原生子面板 / 明信片 / 快捷聊天」15 条；M12c：套件「Map 室内平面图几何」11 条）+ M12cIndoorDataSource.Tests.swift（M12c 真实数据源 26 条 / 4 套件：viewbox 解析与非 640x440 归一化、anchor 口径差异、缺字段/类型不符容错、空数组不伪造房间、脱敏回包样例）+ ScriptedTransport.swift（259 条 / 23 套件，import Testing）
├── Scripts/
│   ├── swift-test.sh               【本机必需】绕过 CLT 两处 SwiftPM 打包缺陷；test 子命令透传 --filter，可按用例或套件定向验证
│   └── verify.sh                   swiftc 两步编译 + ContractChecks（无 SwiftPM 时兜底）
├── docs/                           文档；docs/fixtures/ = 脱敏报文样本（当前为 spec 推导）
├── vendor/                         【已落地】上游服务端源码 7.5.7（固定提交、AGPL-3.0-only、**只读**、不进版本库）；见 vendor/README.md
└── （以下 P1 目标，尚未创建）
    ├── App/ DesignSystem/ Features/ Platform/   （按 §1 分层从 CompanionApp/ 拆出；拆时改 Xcode target 的分组与本树）
    └── Resources/     Assets.xcassets Localizable.xcstrings PrivacyInfo.xcprivacy
```

> 工程结构事实（2026-12-07 实测，Xcode 27.2）：`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'platform=iOS Simulator,name=iPhone 17' build` → BUILD SUCCEEDED；`./Scripts/swift-test.sh` **228/228** 通过（20 套件：23 契约 + 32 网络层 + `GameRoomLink` 7 + `NativeGame` 9 + 长请求/重试 6 + `NativeGameVariants` 19 + `Settings` 16 + `Call` 17 + M11 `Together` 28 + M11c/M11d `EPUB` 25 + M12a `Map` 20 + M12b Map 原生面板/明信片/快捷聊天 15）；`xcodebuild` 侧的 App 层也在本轮协议对齐后重跑过 BUILD SUCCEEDED（包内公开枚举新增 `GatewayError.uncertain`/`.configurationMismatch` 与 `PairError.invalidPairingToken` 后，`CompanionApp/Shared/GatewayErrorText.swift` 的穷尽 switch 必须同步补分支，否则 App 编译失败）。M1 的 App 层已按 `Security/ Settings/ Shared/ Pairing/ Home/` 分子目录（Xcode 分组与磁盘一致，pbxproj 手写登记）；仍**未**建 `App/ DesignSystem/ Features/ Platform/` 五层，等 P1 拆层时再迁移（**现在不要**按 §1 规划路径找这些新文件，实际路径见上树）。
>
> `HealthProbe.swift`（脚手架期的临时 `/health` 探测）已在 M1 删除，预检统一走 `GatewayClient.health()`；`vendor/`（上游服务端 7.5.7 源码）是只读参考、不进版本库，见 `vendor/README.md`。

**Network/ 是 P1 实际落点**，与 01 理想分层的对应：Transport+Protocol ≈ `HTTPTransport`+`GatewayClient`，Auth ≈ `AuthCoordinator`+`TokenStore`，Sync ≈ `Outbox`（拆目录时按此映射，不重复实现）。

P1 收尾时 `Sources/CompanionKit/` 按 `Transport/ Protocol/(DTOs/) Auth/ Store/ Sync/ Algorithms/ Signals/ Diagnostics/` 拆子目录 —— 那会牵动 §1 全部 iOS 路径，必须同 PR 重写本节。

### 2.2 谁可以 import 谁

| 源 `` | 允许的依赖 | 典型违规 |
|---|---|---|
| `CompanionKit` | Foundation, Compression, GRDB, CryptoKit（`Compression` 仅 `EPUB/` 用） | `import SwiftUI`、`import AVFoundation` |
| `DesignSystem` | SwiftUI（+ CompanionKit 的纯值类型，可选） | 依赖 `Features`、读网络 |
| `Platform` | CompanionKit, 系统框架（AVFoundation/CoreLocation/HealthKit/...） | 依赖 `Features`、`DesignSystem` |
| `Features/X` | DesignSystem, Platform, CompanionKit | `import` 另一个 Feature |
| `App` | 全部 | — |

### 2.3 影响半径（改这里会波及谁）

| 改动点 | 直接波及 | 必查 |
|---|---|---|
| `Protocol/DTOs/*` | 所有 Repository、Features | `04-protocol.md` + 解码测试 + `spec/01` |
| `Protocol/GatewayClient` | 全部网络调用 | 端点数（37）不得静默减少；降级矩阵 |
| `Auth/ConnectionState` | 全局横幅、设置诊断、outbox | 状态枚举与 Android 对齐（8 态） |
| `Store/Records` | 所有 Dao + Repository | 迁移测试 + 10 表核对 |
| `DesignSystem/Tokens` | **所有页面** | 视觉回归点（`03` §4） |
| `Platform/Audio` | 通话页、一起看（ducking） | 音频会话中断/路由变化 |

## 3. 操作指引

### 3.1 新增一个页面（从 Android 搬）

1. 在 `05-feature-matrix.md` 建行（模块/优先级/可行性/状态=进行中）。
2. 在 §1.11 找到 Android 源文件，读它的 `Screen` + `ViewModel`（不要读整个目录）。
3. `Features/<模块>/<页面>/` 建 `XxxView.swift` + `XxxModel.swift`（`@Observable @MainActor`）。
4. 复用 `DesignSystem/Components/`；缺组件先在 `03-design-system.md` 登记再实现。
5. 数据只经 Repository；新增的读路径先落缓存再网络。
6. `App/Routing.swift` 加目的地；深链参数用 `URLQueryItem`。
7. 在 §1.11 该行补 iOS 目标文件路径；`05` 状态改`完成`。
8. 若 >8 人日或含平台能力，补 `docs/templates/feature-spec.md`。

### 3.2 新增一个端点

1. `Protocol/Endpoints.swift` 加路径常量（含 V2 前缀与裸路径两种形态）。
2. `Protocol/GatewayClient.swift` 加 `func xxx() async throws -> T`，返回 `Envelope<T>` 解包后的值。
3. **同时**在 `04-protocol.md` 速查表登记；若 v7.5.2 没有该端点，写清 404/405 降级行为与能力位。
4. 写解码/降级测试（fixtures 来自 P0 抓包）。
5. 更新 `spec/01`？**不**——快照只读；详细证据写进 `04` 或 ADR。
6. Repository 暴露给 UI；不在 View 里直接调用。

### 3.3 新增一张表

1. `Store/Records/` 加 Record 类型（字段与 Room 对齐或说明偏差）。
2. `Store/Migrations/` 加迁移（版本号 +1，永不改历史迁移）。
3. 写迁移测试：旧版本 → 新版本，数据不丢。
4. 加 Dao；`spec/01` §5.1 的 10 表清单在 `04-protocol.md` 引用处补一句"现为 N 张"。
5. 若涉及 iCloud 备份，确认目录 `isExcludedFromBackup`（令牌相关表必须排除）。

### 3.4 新增一个系统能力（相机/健康/定位/...）

1. 判断平台可行性：查 `spec/02` §B 对应行；不可行就登记 `05` 为`砍掉`，写 ADR 说明替代方案。
2. 权限文案进 `09-release.md` §3；Info.plist key 与 `PrivacyInfo.xcprivacy` 同步。
3. `Platform/<域>/` 实现，`Features` 只消费协议接口。
4. 权限被拒路径必须有测试或用例（`08-testing.md` 体验验收）。

## 4. 维护

| 触发 | 动作 |
|---|---|
| 加/删/移动任何源文件 | 改 §1 对应行 + §2.1 目录树 |
| 新增 Feature 模块 | §1.11 加行 + §2.2 依赖表（若需跨层）+ `05` |
| Android 上游升级（换版本） | 重跑 `wc -l` 对账 §0 基线，改行数 |
| P0 建工程 / 包内拆子目录 | **重写 §2.1**，逐个核对 §1 中标 **[已落地]** 与计划路径的行（本节是已知风险点） |

## M36（2026-12-07）：/health 与 /status 的能力位接线

| 文件 | 作用 | 上游来源 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Network/ServerCapabilityCache.swift`（重写） | 新增 `StatusCapabilityFlags`（`StatusData` 的 Sendable 投影）、`update(fromStatus:for:)` 逐字 `ServerCapabilities.kt:153-204`、`isV2` 判据（`isV1Pure` 已于 M38 删除） | `core/preferences/ServerCapabilities.kt:153-204`、`core/model/GatewayModels.kt:41-42` |
| `CompanionKit/Sources/CompanionKit/Network/ServerCapabilityCoordinator.swift`（新，112 行） | App 层纯逻辑装配：唯一 cache 的 `activate/ingest(health:)/ingest(status:)/snapshot`；`ServerCapabilityText` 逐字降级文案与 `degradationRows` | 同上；文案口径见 docs/15 §7.3 |
| `CompanionApp/Shared/AppCapabilities.swift`（新，19 行） | App 全进程唯一 `ServerCapabilityCache` + `ServerCapabilityCoordinator`（首页与设置共用一个 actor） | `ServerCapabilities.kt:43-55,68-82` |
| `CompanionKit/Sources/CompanionKit/StatusModels.swift`（改） | `CapabilitySet` 12 键 → 20 键（新增 `map/moment/presence/life_signals/travel/qr_pairing/qr_redeem/refresh_token`，全 `Bool?`）；容错解码与 `map` 裸布尔 / 对象两形态 | `core/model/GatewayModels.kt:120-139,142-164` |
| `CompanionApp/Home/HomeModel.swift`（改） | 注入共享 cache；`refresh()` 先 `activate`，`/health` `/status` 成功后 `ingest`；`Snapshot.degradationRows` | — |
| `CompanionApp/Home/HomeView.swift`（改） | 「服务端能力位」卡片底部渲染降级行（能力名 + 逐字文案） | — |
| `CompanionApp/Settings/SettingsModel.swift` / `SettingsView.swift`（改） | 同一份 cache；诊断 Sheet 新增「V2 能力（未同步，仅本机）」小节 | — |
| `Tests/CompanionKitTests/M36StatusCapabilityWiring.Tests.swift`（新，181 行） | 9 条 / 1 套件（清单见 [08-testing.md](08-testing.md) M36 追加） | — |

> 能力位优先级、逐字文案、缺失字段判定与 UI 接线点未定的理由见 [15-v2-capability-gating.md](15-v2-capability-gating.md) §7。

## M37（2026-12-08）：健康快照上报契约落地（对 mock 端到端可证）

| 文件 | 作用 | 依据 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Health/HealthUploadModels.swift`（改） | 3 改 + 2 补：`source=healthkit`、`duration_sec`（秒/夹取 1–86400）、`schema_version=1`、`timezone`、`captured_at`；响应 `days_rejected` 对象数组、`deduplicated` 布尔 | docs/14 §6.5/§9 步 2 |
| `CompanionKit/Sources/CompanionKit/Health/HealthEndpointProbe.swift`（重写） | 1 天最小合法探针载荷；404/405→unsupported、401/403/422/200→available（200 记诊断）、网络错误不改判；注入 `ServerCapabilityCache` 做 per-server 404 去重 | docs/14 §6.4/§9 步 3 |
| `CompanionKit/Sources/CompanionKit/Network/ServerCapabilityCache.swift`（改） | 新增 `healthSnapshotSupported` + `.healthSnapshot` kind + mark 方法；`/health`/`/status` 的 v1 整块置 false（**M38 已删**：改为仅运行时应答改写） | docs/15 §7.7 |
| `CompanionKit/Sources/CompanionKit/Network/ServerCapabilityCoordinator.swift`（改） | 新 kind 的 `isSupported` / 降级文案（复用 `仅存本机 · 未同步`） | docs/15 §7.3 |
| `CompanionApp/Health/HealthUploadService.swift`（改） | 探针注入 `AppCapabilities.cache` + baseURL（能力位门控接线） | docs/15 §7.2 |
| `CompanionKit/Tests/CompanionKitTests/HealthUploadContract.Tests.swift`（新，11 条/1 套件） | DTO 编码、8 份期望回包解码、探测判定、能力位去重与 per-server 隔离 | docs/14 §6.6 |
| `docs/fixtures/apple_health/{request-minimal.json,responses/*.json}`（新，脱敏） | 插件仓库 8 份 JSON 期望回包 + 最小合法请求体；404/405 两份为非 JSON（aiohttp 默认体），无 JSON 夹具 | docs/14 §6.6 |

> mock 地址与 dev-token 未进入仓库任何默认值/夹具/Info.plist/文档示例；测试仅用 `gateway.example.test` / `192.0.2.10` 文档地址。测试总数 745/73 → **756/74**。

## M38（2026-12-08）：协议与能力位对齐（含行为反转）

> 上游取证：最新 main `/tmp/ca-latest` `core/preferences/ServerCapabilities.kt:118-201`、`core/model/GatewayModels.kt:43/116/191-209/680-700/724-740`。旧快照 `/tmp/companion_android` 仍有 `explicitV1Pure`，本批以最新 main 为准；口径与反转理由见 docs/15 §7.8。

| 文件 | 作用 | 依据 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Network/ServerCapabilityCache.swift`（改） | **删** `isExplicitV1Pure`/`isV1Pure`（两重载）/`explicitV1Pure` 形参；`update(fromHealth:)` 只做「声明 true ⇒ true，否则保留」；`update(fromStatus:)` 读 `capabilities`+顶层 `features`+`games` 并按上游 `when` 分支覆盖；新增 `gamesAvailable`/`availableGames`/`gameProviders` 与 `inferGameProviders`；`healthSnapshotSupported` 改为仅由运行时探测改写 | `ServerCapabilities.kt:118-201` |
| `CompanionKit/Sources/CompanionKit/StatusModels.swift`（改） | `HealthFeatures` → `GatewayFeatures`（`typealias HealthFeatures` 兼容）；`StatusData.features`；`GamesStatus.providers`；`GameDescriptor` 补至上游 17 键 + `resolvedID`/`resolvedTitle` | `GatewayModels.kt:116/186/191-209` |
| `CompanionKit/Sources/CompanionKit/WritePathModels.swift`（改） | `RoomCreateResponse` 补 7 可选字段 + `resolvedUrl`；新增 `GameRoomRematchRequest`（DTO only，端点属 M40） | `GatewayModels.kt:724-740` |
| `CompanionKit/Sources/CompanionKit/V2CapabilityModels.swift`（改） | `MomentUploadResult` 兼容 `pinned`/`pin_id` 别名（契约键优先） | `GatewayModels.kt:680-700` |
| `CompanionKit/Tests/CompanionKitTests/M38ProtocolAlignment.Tests.swift`（新，12 条 / 1 套件） | 11 键 features 解码、GameDescriptor 元数据、RoomCreate 7 字段、moment 别名、**v1 行为反转回归**、games 三流推断、healthSnapshot 仅运行时应答 | 见 docs/08 M38 追加 |
| 测试改：`V2CapabilityGating.Tests.swift` ①②、`M36StatusCapabilityWiring.Tests.swift` ③④ | 旧 blanket 断言反转为「保持乐观 true / 显式 false 才覆盖」 | docs/15 §6/§7.6 |

测试总数 756/74 → **768/75**（+12 条 / +1 套件）。

## 5. M40 新增文件（用户可见增量）

| 文件 | 作用 | 对应条目 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Games/GameFeatureGate.swift` | 游戏入口三态（auto/hidden/enabled）与 `GameEntryDecision` | 入口门控 |
| `CompanionKit/Sources/CompanionKit/Games/GameCatalog.swift` | 服务端目录优先 + 内置 19 条兜底、分类/图标/引擎/tags、秒搜（拼音钩子） | 动态目录 |
| `CompanionKit/Sources/CompanionKit/Games/GameRematchPolicy.swift` | rematch 路径与 404/405 回落 createGameRoom | 再来一局 |
| `CompanionKit/Sources/CompanionKit/Games/GameDiaryDraft.swift` | 对局 → 本地手记草稿（0 网络）+ 草稿库（v4 起走本机 SQLite `diary_entries` 的 `DiaryEntryRepository`；旧 JSON 首读导入并改名备份） | 一键手记 |
| `CompanionKit/Sources/CompanionKit/Diagnostics/ServerCapabilityRadar.swift` | 诊断能力雷达 6 项 | 能力雷达 |
| `CompanionApp/Game/GameLobbyModel.swift` | 接 `categoryRaw/tags/engine/icon` 与入口三态（M40 改） | 大厅接线 |
| `CompanionApp/Settings/SettingsView.swift` | 诊断 Sheet 的 `CapabilityRadarSection`（M40 改） | 雷达接线 |

## 5. M41 新增文件（M40 能力 App 层接线）

| 文件 | 作用 | 对应条目 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Games/GameLobbySearch.swift` | 大厅拼音秒搜（中文/全拼/首字母）与空态文案，内置目录只做元数据兜底 | 大厅搜索 |
| `CompanionKit/Sources/CompanionKit/Games/GameRoomLifecycle.swift` | room_id 持久化键与生命周期、rematch 决策与 404/405 回落建房 | 再来一局 |
| `CompanionKit/Sources/CompanionKit/Games/GameDiaryCopy.swift` | 手记文案逐字（仅本机、不上传）+ 禁词表 `forbiddenMarketingPhrases` | 一键手记 |
| `CompanionApp/Game/GameLobbyModel.swift` | 大厅搜索接 `GameLobbySearch`、`roomMemory` 持久化（`companion.game.lastRoomMemory.v1`）、`rematchRoom()`（M41 改） | 大厅接线 |
| `CompanionApp/Game/NativeGameBoardView.swift` | 棋盘页「再来一局」（`rematchDisabledReason`）与「存为手记草稿」入口（M41 改） | 棋盘接线 |
| `CompanionApp/Home/HomeView.swift` | 氛围条 `AtmosphereBanner` 与 `AtmosphereTheme.resolve`（WMO 码优先）（M41 改） | 氛围接线 |

## 5. M39 新增文件（网络与鉴权自愈）

| iOS 文件 | 职责 | 上游锚点 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Map/MapBundleModels.swift` | 聚合包 DTO / 解码 / 请求计划 / scene+state+bootstrap 合并 / ETag 归一 | `GatewayApiClient.kt:1125-1163,1639,1707` |
| `CompanionKit/Sources/CompanionKit/Network/MapBundleService.swift` | actor：单 RTT 聚合包 + `If-None-Match`/304 零解析 + 404/405/501 并发降级 + 401 上交 | `:1125-1163,1226,1248,155-162` |
| `CompanionKit/Sources/CompanionKit/Network/EndpointFailover.swift` | 多端点竞速：LAN 先行 150ms / 无 LAN 不延迟 / in-flight 合并 / 1.5s 复用窗口 | `AuthRepositoryImpl.kt:105,450-461,530` |
| `CompanionKit/Sources/CompanionKit/Map/MapAuthRecovery.swift` | 401 滑动窗口熔断（60s/2/15s/单飞/成功归零） | `RetainedMapWebViewHost.kt:117-209` |
| `CompanionKit/Sources/CompanionKit/Map/IndoorSpaceModels.swift` | bootstrap/state 的 indoor_spaces DTO 容错解码（显式 CodingKeys）+ viewbox 字符串解析 + 归一化↔视口坐标纯函数 + anchor 640x440 口径警示 + DTO→IndoorSpace + 空态文案 | 上游 core/services/state_snapshot.py:646,764；core/world_models.py:135-136,577-615,857-889；world_editing.py:103-118 |
| `CompanionKit/Sources/CompanionKit/Map/IndoorFloorplan.swift`（改） | 空楼层不再回落脱敏 fixture（真实数据无房间 → App 空态，不伪造）；fixture 保留仅供单测 | 同上 |
| `CompanionApp/Map/IndoorFloorplanView.swift`（改） | 数据入口改为注入 `spaces: [IndoorSpace]`；无数据显示「暂无室内平面图数据」，去掉 fixture 兜底 | 同上 |
| `CompanionApp/Map/MapStageModel.swift`（改） | 进入「室内」/打开三块只读面板时用既有 GatewayClient 拉 bootstrap/state（一次请求同时取 indoor_spaces 与 panels，不新造网络层/端点）；404/失败 → 空态 | 同上 |
| `CompanionKit/Sources/CompanionKit/Map/MapPanelLiveData.swift`（新，M18） | sync_fields.nodes / presence / user_live_context.user_trail / .privacy 的 DTO 容错解码；雷达中心与快照（喂既有 MapRadarMath，不重写几何/量程）；≤120 点抽样与当日归一；隐私只读行文案；足迹折线归一化 | core/services/state_snapshot.py:344-463,689,790；core/world_models.py:1276-1277；core/services/user_device_sync.py:597-665,1212,1419-1427,1464-1486 |
| `CompanionApp/Map/MapPanels.swift`（改，M18） | MapSubPanelView 接 model：雷达 Canvas（真实 blip）+ 量程选择、今日足迹折线、隐私只读区块与中文空态；不新增保存按钮 | 同上 |
| `CompanionKit/Tests/CompanionKitTests/M18PanelDataSource.Tests.swift`（新） | 26 条单测：字段缺失/类型不符/混合数组容错、空数组空态、非法坐标丢弃、≤120 点保留最近、隐私只读文案、面板三态 | 同上 |
| `CompanionApp/Map/MapStageView.swift`（改） | 子面板 sheet 注入 `model`（@Observable，面板随加载态刷新） | 同上 |
| `CompanionKit/Sources/CompanionKit/Map/MapProtocol.swift`（改） | 地图桥方法 13 → 14，新增 `onAuthExpired()` 入站解析与 documentStart shim | `:578,1614` |
| `CompanionApp/Map/MapStageModel.swift`（改） | 401 自愈接线：导航响应 401 / JS 桥 onAuthExpired → 熔断 → 重预置 cookie 重载；页面就绪/重试归零 | 同上 |
| `CompanionKit/Sources/CompanionKit/Network/AuthCoordinator.swift`（改） | `authExpired(reason:message:)` 终态 + 四码映射 + 中文文案 | `:539-575` |

> `CompanionKit` 内新增 4 文件均只 `import Foundation`（R4 自检：`grep -n '^[[:space:]]*import' ` 仅 Foundation）。

## M43 新增文件（深链与通知路由）

| 文件 | 作用 | 上游/契约来源 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Routing/DeepLinkRouter.swift` **[已落地 M43]** | 深链纯逻辑：`companion://settings` / `companion://games` / `companion://game/room?link=` / 完整房间链接 → `Route` 枚举（gameRoom/gameLobby/settings/unknown(中文原因)）；复用 `GameRoomLink` 不重写 token 解析 | Info.plist:97-105（scheme=companion）；GameRoomLink.swift:25-31（token 24–80） |
| `CompanionKit/Sources/CompanionKit/Routing/NotificationTap.swift` **[已落地 M43]** | 通知 `userInfo` 的 `companion.notification.target` → 纯值目标 + 未识别时中文提示；不伪造跳转 | CompanionNotification.swift:22-31（键名与 5 目标）；Android `live_update_tag` 只写不读的既有事实 |
| `CompanionApp/System/AppRouter.swift` **[已落地 M43]** | App 顶层路由状态：`.onOpenURL`（冷/热启动）与通知点击共用；未配对暂存、配对后补放；深链/通知提示文案；**M46** 增 `pendingHomeOpen` + `openHomePage(_:)`：设置内搜索结果跨页跳转，切首页 Tab 并投递目标 | RootView 启动引导；HomeView/GameLobbyView/SettingsView 消费 |
| `CompanionApp/System/NotificationCenterAdapter.swift`（M43 补 `CompanionNotificationDelegate`） | 唯一 `UNUserNotificationCenterDelegate`：`didReceive` 读回 target → 主线程 `AppRouter.handleNotificationTap` | 发出侧语义不变（只读不写） |
| `CompanionApp/RootView.swift`（M43 改） | `.onOpenURL` 放顶层覆盖冷/热启动；Tab 选择与全局提示由 `AppRouter` 驱动；设置深链仍走 SettingsView:84 既有 `.onOpenURL`（不回归） | — |
| `CompanionApp/Home/HomeView.swift` / `Game/GameLobbyView.swift`（M43 改） | 房间深链：大厅 prefill + 自动加入（复用 `join(code:)`）→ 推棋盘页；棋盘页以 `lobby: nil` 进入，接上 M42 `GameRematchEntry.deepLink` 真实调用方 | GameLobbyModel.swift:251-272（join）；GameRematchEntry.swift:19-59 |
| `CompanionKit/Tests/CompanionKitTests/M43DeepLinkRouting.Tests.swift` **[已落地 M43]** | 2 套件 20 条：深链解析 14（settings/games/房间链接/native+room/缺参/非法/空串/其它 scheme/未知路径/token 规则不被重写）+ 通知点击 6（5 目标/大小写/未知 target/缺 key/重入限制/键名稳定） | — |

> App 层接线（`.onOpenURL`、UN delegate、大厅自动加入、棋盘 deep-link 入口）只做编译验证，未进 `swift test`（App 测试目标不存在）；真机冷/热启动与通知点击未走查，见 M43 回报「未验」清单。

## M44 新增文件（用户可见增量：应用内网页对局 / 伙伴头像 / 首页壁纸）

| 文件 | 作用 | 上游/契约来源 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Games/GameRoomWebPolicy.swift` **[已落地 M44]** | 网页房间地址可载入判定（仅 http/https）、同源判定（scheme+host+port）与渲染进程退出退避 1/2/5s；不含地图几何/桥 | Android `feature/games/GameRoomScreen.kt:382-383`（SafeWebView）；地图宿主既有退避同口径 |
| `CompanionKit/Sources/CompanionKit/System/CompanionAvatarSync.swift` **[已落地 M44]** | 头像地址解析（绝对/相对 `/avatar`）、服务端隔离缓存键、无头像首字母回退、`/avatar` 404 负缓存 | `core/network/CompanionAvatarSyncer.kt:26-31/38-47/109-112` |
| `CompanionKit/Sources/CompanionKit/Settings/HomeWallpaperPolicy.swift` **[已落地 M44]** | 按明暗选壁纸文件名、目录穿越/缺失/0 字节拒绝、可读性遮罩不透明度；无壁纸回退现有渐变 | `SettingsModel.swift:163-184`（custom_media）；`ImageCropSheet.kt:109` 文案 |
| `CompanionApp/Game/GameRoomWebModel.swift` **[已落地 M44]** | 应用内对局页状态机：同源 cookie 预置（复用 `MapCookiePriming`）、加载/失败中文态、渲染进程终止退避重建、关闭返回大厅 | `GameRoomScreen.kt` SafeWebView + `CompanionApp/Map/MapStageModel.swift` 既有宿主经验 |
| `CompanionApp/Game/GameRoomWebView.swift` **[已落地 M44]** | WKWebView 宿主 + 加载/失败/重试 UI + 关闭 + 系统浏览器兜底 Link | 同上 |
| `CompanionApp/Home/HomeCompanionAvatarView.swift` **[已落地 M44]** | 首页 Hero 头像：本机自选头像 > 网关真实 `/avatar` > 首字母占位（不伪造头像） | `CompanionAvatarSyncer.kt`；`AuthedImageLoader.swift:160-184` |
| `CompanionApp/Home/HomeWallpaperBackground.swift` **[已落地 M44]** | 首页背景壁纸层：按明暗渲染 `custom_media/wallpaper_day|night.jpg`；无壁纸/读取失败不渲染，保持现有渐变配色 | `SettingsModel.swift:179-184` |
| `CompanionKit/Tests/CompanionKitTests/M44AppVisibleWiring.Tests.swift` **[已落地 M44]** | 3 套件 11 条：网页房间地址/同源/退避、头像解析/负缓存/首字母、壁纸选择/穿越拒绝/遮罩 | — |

> App 层接线（`GameLobbyView` 的 fullScreenCover、`HomeView` 的 Hero 与背景层）只做 xcodebuild 编译验证，未进 `swift test`（无 App 测试目标）；真机/真实网关网页对局与头像加载未走查。

## M45 新增文件（2026-12-08，批次② CompanionKit 纯逻辑三件）

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionKit/Sources/CompanionKit/Map/LocationKalmanFilter.swift` | 452 | 二维等速卡尔曼滤波（纯 Foundation，时间戳秒，无 Date()/CoreLocation） | 上游 `core/location/LocationKalmanFilter.kt`：主流程 :106-360、异常门限 :228-288、锚点质心 :362-373、重锚 :375-403、常量 :411-432；Haversine 对齐 `CoordinateSystemDetector.kt:464-479` |
| `CompanionKit/Sources/CompanionKit/Map/LocationTrailDeduplicator.swift` | 122 | 轨迹去重（30m/10min/同标签同自然日合并 + <=120 点上限裁剪） | 上游 `core/location/LocationTrailDeduplicator.kt:24-25,27-28,38-65`；120 点契约见 `Map/MapPanelLiveData.swift:427-432`（`user_device_sync.py:665`） |
| `CompanionKit/Sources/CompanionKit/Diagnostics/DiagnosticSnapshot.swift` | 172 | 完整诊断快照字段模型 + 脱敏规则（token/密码/cookie/IPv4/UDID/坐标）+ 导出文本 | 上游 `core/security/CrashReportStore.kt:19-21,61-65`；沿用 `UserFacingError.swift:431-486` 口径 |
| `CompanionKit/Sources/CompanionKit/Diagnostics/CrashRecord.swift` | 75 | 崩溃记录（有界环形缓冲、默认 5 条、单条堆栈 6000 字符截断、导出格式） | 上游 `core/security/CrashReportStore.kt:39-47`（格式）、:17（MAX_STACK_CHARS） |
| `CompanionKit/Sources/CompanionKit/Games/GameEmblemGlyph.swift` | 107 | 徽章字形稳定标识（bespoke 双字缩写 + 符号名 + 首字/双字/兜底推导，去除 emoji 语义依赖） | 上游 `feature/games/GameEmblemBadge.kt:30-57,223-821`（19 个手绘字形）；emoji 目录 `BuiltInGamesCatalog.kt:23-199`（仅作数据源，不再决定字形）；App 层已接（`CompanionApp/Game/GameEmblemBadge.swift` 只渲染 token） |
| `CompanionKit/Tests/CompanionKitTests/M45LocationFilter.Tests.swift` | 346 | 滤波 12 条 + 轨迹去重 10 条，共 2 套件 | — |
| `CompanionKit/Tests/CompanionKitTests/M45Diagnostics.Tests.swift` | 160 | 诊断快照 6 条 + 崩溃记录 6 条，共 2 套件 | — |
| `CompanionKit/Tests/CompanionKitTests/M45EmblemGlyph.Tests.swift` | 119 | 徽章字形 10 条，共 1 套件 | — |

> 本批测试总计 +43 条 / +5 套件（956/103 → 999/108，与 M44 基线相比只增不减）。App 层渲染已接（2026-12-10 补线）：`CompanionApp/Game/GameEmblemBadge.swift` 按 `gameKind` + `displayName` 取 `GameEmblemGlyphCatalog.glyph(...)` 的 token 渲染，布局/背景/边框不变，徽章内不再使用 emoji；`GameLobbyModel.GameItem.emoji` 随唯一消费者消失而删除。诊断/崩溃本批只做内存模型与文本序列化，不落盘（**M47 已接 App 层**：导出走系统分享、崩溃记录落 Application Support，见 §M47）。

## M46 坐标换算（2026-12-10）：GCJ02/BD09 → WGS84 真实换算

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionKit/Sources/CompanionKit/Map/CoordinateTransform.swift`（新） | 171 | `GeoPoint` + WGS84/GCJ02/BD09 换算：GCJ02→WGS84 5 次定点迭代反解、WGS84→GCJ02 正变换、BD09→GCJ02→WGS84 链、`canonicalWgs84(point:from:)`；境外（大陆盒含台湾排除）原样返回、NaN/越界不崩；纯 Foundation | 上游 `core/location/CoordinateSystemDetector.kt`：常量 :148-152、大陆判定 :179-188、正变换 :259-268 + :488-503、迭代反解 :208-220、BD09 :225-241、canonical :247-257 |
| `CompanionKit/Tests/CompanionKitTests/CoordinateTransform.Tests.swift`（新） | 92 | 5 条 / 1 套件：天安门 WGS84→GCJ02（<1e-5°）、东京境外四入口原样、BD09 链式对齐（<1e-12°）与上游期望值、往返残差 <1e-6°（北京/上海/深圳）、NaN/±90/±180/越界不崩 | — |
| `CompanionKit/Sources/CompanionKit/Map/SavedPlacesPanel.swift`（改） | 427 | `SavedPlace.item` 读路径按落库 `coord_system` 归一到 WGS84（与上游 PlacesSheet.kt:143-147 同口径，老库非 wgs84 行懒迁移）；`CurrentLocation` 契约注释改为「来源 CLLocation 即 WGS84」 | `PlacesSheet.kt:143-147` |
| `CompanionApp/Map/SavedPlacesPanelView.swift`（改） | 432 | 保存前过 `CoordinateTransform.canonicalWgs84`，`coord_system` 恒落 wgs84 | `PlacesSheet.kt:432` |
| `CompanionApp/Map/MapPanels.swift`（改） | 540 | 常用地点面板 `CurrentLocation` 构造点注明 CLLocation 直出 WGS84、不换算 | `PlacesSheet.kt:73-77` |
| `CompanionApp/System/LocationShareController.swift`（改） | 365 | 上传样本来源注释：CLLocation 恒 WGS84，禁止再套国内偏移 | N/A |

> **与上游的有意差异（有据）**：① 不做 `roundSixDecimals` 六位取整（上游 :169-173 每次返回取整），与 Android 落库值最大差 5e-7°（≈5.5 cm）；② BD09 境外提前返回（上游 `bd09ToGcj02` :225-233 无条件换算，境外会被平移 ≈0.006°；本实现按「境外原样」在入口判大陆）。精度依据：5 次迭代与 20 次迭代差 <1e-13°；「单次近似反解」与迭代在中国大陆 19–53°N/75–135°E、2° 网格最大差 4.93e-5°（≈5.5 m，最差 51°N/111°E），故用迭代。App 层不造新 UI：表单坐标口径随上游固定 WGS84（PlacesSheet.kt:432），换算发生在读路径与 Kit 入口。

## M47 诊断导出与崩溃记录 App 层接线（2026-12-10）

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionApp/Settings/DiagnosticsExport.swift`（新） | 403 | App 层唯一接线点：本机状态 → Kit `DiagnosticSnapshot`（脱敏）→ 带版本号 JSON 信封 → 临时文件 → `ShareLink` 系统分享；`DiagnosticsCrashStore` 把 Kit `CrashRecord` 环形缓冲（上限复用 `CrashReportRing.defaultMaxRecords`）落盘 `Application Support/CompanionDiagnostics/crash_records.json`（显式 snake_case 键、原子写、损坏文件 `.corrupt` 兜底、写盘失败返回中文提示）；`DiagnosticsCrashCapture.install()` 装 `NSSetUncaughtExceptionHandler` | 上游 `core/security/CrashReportStore.kt`（格式 :39-47、MAX_STACK_CHARS :17、脱敏 :61-65）；脱敏/文本格式/6000 字截断全部复用 M45 Kit 实现，App 不另造第二套 |
| `CompanionApp/Settings/SettingsView.swift`（改） | 995 | 诊断 Sheet 在能力雷达后插 `DiagnosticsExportSection`：生成诊断包 → 分享；崩溃记录逐条查看（时间/异常/堆栈）与清除；空态「暂无崩溃记录」，生成/写盘失败给中文提示 | `DiagnosticsSheet.kt`（上游无导出与崩溃 UI，本项按 M45 Kit 能力补 App 侧入口） |
| `CompanionApp/CompanionApp.swift`（改） | 42 | `@main init()` 装崩溃捕获（`DiagnosticsCrashCapture.install()`，进程内只装一次） | 上游 `CompanionSpaceApp.kt` 的 UncaughtExceptionHandler 注册等价物 |
| `CompanionApp.xcodeproj/project.pbxproj`（改） | — | 新文件登记进 Settings 组与 Sources 构建阶段 | — |

> 无 Kit 公开 API 变更 ⇒ 不新增 Kit 单测（M45 `M45Diagnostics.Tests.swift` 12 条已覆盖脱敏/环形缓冲/截断）；App 层无自动化测试 target（既有事实），验证走 `xcodebuild` 构建。**如实边界**：`NSSetUncaughtExceptionHandler` 捕获不到 Swift 运行时错误与信号崩溃（界面与本文都写明）；崩溃记录只本机留存、不上传；导出/分享面板未跑模拟器或真机交互验证（仅构建通过）。

## P1 本地持久层（saved_places）新增文件

> 2026-12-10 P1 第一条纵向切片：上游 Room `saved_places` 表落到 iOS 本机 SQLite（系统 libsqlite3，零 SPM 依赖；GRDB 因本机网络不可达降级，见 ADR-0003）。App 层装配走 `RootView.bootstrap()` 的后台预读通道（`AppDatabase` 在 `Task.detached` 内打开并迁移，M14c：`init` 不做阻塞 IO）。

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionKit/Sources/CompanionKit/Store/SQLiteDatabase.swift` | 307 | 薄 SQLite 封装：`open(path:)`（nil=内存库）、foreign_keys/WAL、`execute`/`query`/`transaction`（BEGIN IMMEDIATE）、`user_version` 读写；`Row` 按列名取值取不到返回 nil；`final class` + `NSRecursiveLock`（事务闭包内可重入） | 系统 `import SQLite3`；不向上层泄漏 `OpaquePointer` |
| `CompanionKit/Sources/CompanionKit/Store/Migrations.swift` | 163 | `StoreMigrator`：按版本 1..N 每步一事务、成功后写 `user_version`、幂等、失败回滚；v1 建 `saved_places` + name/updated_at 索引；v2 为 UPDATE 型归一演示（非法 `coord_system` → `wgs84`）；v3 建 `anniversaries` + updated_at/target_date_iso 索引；v4 建 `diary_entries` 16 列 + created_at_ms/updated_at_ms 索引（`IF NOT EXISTS` 幂等）；版本 1→2→3→4 连续无空档 | 上游 `core/database/Entities.kt:17-55`/`:208-215`、`app/schemas/.../5.json`（`diary_entries` createSql 16 列/两索引）、`CompanionDatabase.kt:114-150`（4→5 的 UPDATE 归一机制） |
| `CompanionKit/Sources/CompanionKit/Store/Models/LocalModels.swift` | 349 | `SavedPlace`（毫秒时间戳 ↔ `Date`、`aliases` ↔ `aliases_csv`、`CoordSystem` 原始值枚举未知回落 wgs84）、`Anniversary`（id/title/target_date_iso/emoji/note + 时间戳）、`DiaryEntry`（上游 `diary_entries` 16 列，R6 显式 snake_case `CodingKeys`；可空列 nil ↔ NULL，`synced_at_ms` NULL = 从未同步） | 上游 `core/model/LocalModels.kt`、`Entities.kt:30-54`/`:208-215`、`5.json` 的 `diary_entries` |
| `CompanionKit/Sources/CompanionKit/Store/Daos/SavedPlaceStore.swift` | 159 | `SavedPlaceRepository` 协议（async）+ `SQLiteSavedPlaceRepository`（INSERT ... ON CONFLICT 真 upsert）+ `InMemorySavedPlaceRepository`（actor，测试/降级） | 上游 `core/database/Daos.kt:10-15` ORDER BY id ASC |
| `CompanionKit/Sources/CompanionKit/Store/Daos/DiaryEntryStore.swift` | 149 | `DiaryEntryRepository` 协议（all/upsert/delete/count）+ `SQLiteDiaryEntryRepository`：16 列逐列绑定（NULL ↔ nil）、`ON CONFLICT(id)` 真 upsert、后台任务 offload、ORDER BY id ASC | 上游 `core/database/Daos.kt` DiaryDao；列口径见 [ADR-0006](07-decisions/ADR-0006-game-diary-drafts-into-sqlite.md) |
| `CompanionKit/Sources/CompanionKit/Store/AppDatabase.swift` | 77 | `AppDatabase(path:)` 打开 + 迁移；失败返回 `unavailable` 降级态不 crash；`defaultPath()` = Application Support/Companion/companion.sqlite（建目录、排除备份、iOS 文件保护 `.completeUntilFirstUserAuthentication`） | 装配位置 `CompanionApp/RootView.swift` 的 `bootstrap()` 后台预读 |
| `CompanionKit/Tests/CompanionKitTests/Store.Tests.swift` | 505 | `Store` 套件：空库迁移/幂等/失败回滚/CRUD（毫秒精度、中文名、空 aliases）/upsert 去重/delete/UPDATE 归一/内存库全流程/坏库降级/事务回滚/缺列返回 nil；2026-12-10 对齐守护 6 条：迁移版本 1→N 连续、只建已对齐表、列（superset）与默认值、`PRAGMA index_list` 索引存在性；同日 v4 追加 7 条：`diary_entries` 16 列列序/类型/可空性、v3→v4 升级保留旧数据且幂等、16 列往返（含 NULL 列与 R6 snake_case 键）、tags_csv 的 gameType/outcome 往返、`is_draft=1`/`synced_at_ms=NULL` 不造假、旧 JSON 一次性导入并改名备份、损坏 JSON 不删不改按空库 | — |

> **v4 `diary_entries`（2026-12-10）**：游戏手记草稿从 `GameDiaryStore` 的单 JSON 文件迁入本机 SQLite。映射口径见 [ADR-0006](07-decisions/ADR-0006-game-diary-drafts-into-sqlite.md)——`GameDiaryDraft` → `title`/`content`/`created_at_ms`/`updated_at_ms`，`gameType`/`outcome`/本机草稿 id 走 `tags_csv` 的 `game:`/`outcome:`/`draft:` 段（16 列不加列），`author_role="user"`、`is_draft=1`、`synced_at_ms`/`sync_moment_id` 为 NULL；旧 `game-diary-drafts.json` 首次读写时按草稿 id 去重导入并改名 `.migrated.bak`（不删数据）。App 侧 `GameDiarySupport` 由 `RootModel.bootstrap` 注入主库，`GameDiaryDraftStore` 对外形状不变（`save`/`drafts`/`count` 改为 `async throws`，现有调用点本来就在 `await`，源码零改动）。测试：`Store.Tests.swift` +7 条 / 0 新套件，`1128 条 / 126 套件`。
> App 层接线：`CompanionApp/Map/SavedPlacesPanelView.swift` 接真实仓储，三态（有数据列表 / 空库「还没有常用地点」/ 库打不开中文降级）；`HomeView`、`MapStageView`、`MapSubPanels` 透传仓储并在 `RootView` 装配。新增 App 文件 0 个，pbxproj 未改。
> **批次③ P1 缺口收尾（2026-12-10）**：同文件从只读改为可增删改（工具栏「+」/ 行点击 → 系统 Form sheet；滑动删除 + `.confirmationDialog` 二次确认；写失败 alert、校验失败内联）。校验与条目↔库模型转换在 `CompanionKit/Sources/CompanionKit/Map/SavedPlacesPanel.swift`（`SavedPlaceValidation` / `SavedPlace.init(item:createdAt:updatedAt:)` / `SavedPlace.item`），测试在 `MapPlaces.Tests.swift` 新增 6 条 / 1 套件；未新增 App 源文件 ⇒ pbxproj 仍未改。
> **本机库对齐盘点（2026-12-10）**：对上游 Room v5 的 10 张表逐表核对（`spec/01` §5.1 / `5.json`），**实测本机只落 2 张**（`saved_places` v1、`anniversaries` v3；v4 同批补 `diary_entries` 后为 3/10，见上一节；均为上游列的超集，多 `created_at_ms`/`updated_at_ms` 两列与索引、无缺列；`saved_places.kind`/`radius_meters`/`aliases_csv` 的 SQL 默认值与上游 Kotlin 默认值同口径）；其余 7 张表（location_trail / game_stats / watch_resume / local_books / moment_history / geofence_events / pending_travel_events）**无本机读写方**，按「不建死表」不建（理由与未来切片见 `docs/05-feature-matrix.md` 本地库行；`diary_entries` 已于同日晚些的 v4 切片补建）。迁移版本 1→2→3 连续无空档（v4 后 1→4）。`Store.Tests.swift` 同批 +6 条守护（版本连续 / 只建对齐表 / 列与默认值 / 索引存在），**1121 条 / 126 套件**；v4 追加 7 条后 **1128 条 / 126 套件**。

## P1 beta.5 对齐（2026-12-10）：/health.capabilities / 地图 cookie / presence_update / GeoPoint

| 文件 | 作用 | 上游锚点 |
|---|---|---|
| CompanionKit/Sources/CompanionKit/StatusModels.swift（改） | HealthResponse.capabilities: CapabilitySet?（新增，逐键容错 init(from:)）；CapabilitySet.mapProxy；isProtocolV2 不变 | GatewayModels.kt:42、GatewayCapabilities.map_proxy |
| CompanionKit/Sources/CompanionKit/Network/ServerCapabilityCache.swift（改） | update(fromHealth:) 改为 features ∪ capabilities 并集；isV2(_:) 增 capabilities.presence/refresh_token；新增 applyPresenceUpdate(serverURL:mapAvailable:gating:)（未 statusProbed 才回写、已探测不覆盖、缺键不动、按 serverURL 隔离） | ServerCapabilities.kt:118-137、CompanionRepositoryImpl.kt:262-278 |
| CompanionKit/Sources/CompanionKit/Map/MapProtocol.swift（改） | 兜底 cookie 名 mc_map_sid；新增 mapRootURL（URL 最多一层 /map，build / healthRequest 共用） | CompanionRepositoryImpl.kt:631,473-518 |
| CompanionKit/Sources/CompanionKit/V2CapabilityModels.swift（改） | GeoPoint 显式 CodingKeys + 手写 init，接受 latitude/longitude 与 lat/lng 四组合 | GatewayModels.kt:279-282 |
| CompanionKit/Tests/CompanionKitTests/P1Beta5Alignment.Tests.swift（新） | 17 条 / 5 套件：health 并集 5、地图 cookie/前缀 2、presence 回写 5、GeoPoint 4、Moment 幂等 1 | — |
| CompanionKit/Tests/CompanionKitTests/Map.Tests.swift（改） | 兜底 cookie 断言名改 mc_map_sid（2 处，条数不变） | — |

> App 层无 WS 事件泵（/events/ws 为 V2-only、7.5.7 不存在），presence_update 只有 Kit 纯逻辑入口，无 App 调用方；如实登记「未接」。

## P2 beta.5 对齐（2026-12-10）

| 文件 | 说明 | 上游依据 |
|---|---|---|
| CompanionKit/Sources/CompanionKit/Map/MapAuthRefreshGate.swift（新） | 静默续签证据结构（refreshSucceeded / serverIssuedCookieHeaders / cookies）、可验证 cookie 判定 MapSessionCookieValidity（域/路径/有效期/HTTPCookie 构造）、注入门槛 MapAuthRefreshGate、失败原因中文文案 | RetainedMapWebViewHost.kt:105-170,418-436,740-755 |
| CompanionKit/Sources/CompanionKit/Map/MapProtocol.swift（改） | MapWebScript 新增 authRefreshedScript() / authRefreshFailedScript()（JS 事件名与上游同名） | 同上 :418-436 |
| CompanionApp/Map/MapStageModel.swift（改） | primeCookies 改返回 MapSilentRefreshOutcome（证据）；renewMapSession 过注入门槛：有效才注入 REFRESHED + reset 熔断，失败只注入 FAILED；成功信号挂起至 .loaded 送达 | 同上 :740-755 |
| CompanionKit/Tests/CompanionKitTests/P2Beta5Alignment.Tests.swift（新） | 14 条 / 2 套件（注入门槛 10 + Moment 幂等缺口 4） | — |


## UGC 治理（2026-12-10）：App Store Guideline 1.2 四件套

| 文件 | 作用 | 上游来源 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Moderation/ContentReport.swift`（新） | 举报理由/入口枚举（英文 id + 中文标题归一化）、`ContentReport` 记录（标签/补充说明折叠空白与截断）、`ContentReportLog` 去重幂等 + 容量上限 | 无（审核追加项；服务端无举报端点） |
| `CompanionKit/Sources/CompanionKit/Moderation/BlockList.swift`（新） | 本机屏蔽名单：标识归一（空白折叠/大小写不敏感/120 字符上限）、`block`/`unblock` 幂等、`allowsIncoming`/`filterMessages` 过滤点 | 无（审核追加项；不是服务端封禁） |
| `CompanionKit/Sources/CompanionKit/Moderation/CommunityGuidelines.swift`（新） | 社区准则条款文案 + 版本判定（旧版本需重新同意） | 无 |
| `CompanionApp/Shared/ModerationStore.swift`（新） | App 级装配：举报记录、屏蔽名单、条款同意状态全落 UserDefaults；`isCompanionBlocked` 供通知过滤点使用 | — |
| `CompanionApp/Call/CallView.swift`（改） | 举报入口（`confirmationDialog` + 6 理由）、屏蔽/取消屏蔽、字幕过滤点与回执 | — |
| `CompanionApp/Map/MapPanels.swift`（改） | `MapSubPanelView` 增「安全与治理」Section + 举报 `confirmationDialog` | — |
| `CompanionApp/Pairing/PairingView.swift`（改） | 条款同意前置卡片 + `CommunityGuidelinesSheet`；未同意时配对按钮禁用 | — |
| `CompanionApp/System/AboutView.swift`（改） | 「内容治理（UGC）」声明卡（模型生成、举报/屏蔽生效方式、本机处理边界、本机计数） | — |
| `CompanionApp/System/NotificationModel.swift`（改） | 本地通知过滤点：`isCompanionBlocked` 时抑制投递 | — |
| `CompanionKit/Tests/CompanionKitTests/Moderation.Tests.swift`（新） | 24 条 / 5 套件（理由归一、记录去重幂等与容量、屏蔽名单增删过滤、条款版本、空/非法输入） | — |

## 鉴权过期终态（AUTH_EXPIRED）App 层接线（2026-12-10）

| 文件 | 作用 | 依据 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Network/AuthExpiryPresentation.swift`（新） | 终态展示的纯逻辑单点：`resolve(for:)` 判定 + `message`（逐字 `AuthExpiryReason.userMessage`）+ `recovery == .rePairing`；收 401 / `authExpired` / `unauthorized`，**不收**业务 403/404/405/410（那是能力层降级，docs/04 §3 铁律） | `AuthCoordinator.swift:17-47,177-189`；docs/04 §9.3 |
| `CompanionKit/Tests/CompanionKitTests/M39NetworkSelfHealing.Tests.swift`（改） | 既有套件「M39 鉴权终态与地图 401 熔断」+1 条：四码终态原因透传、文案逐字、401/`unauthorized` 收，`notPaired`/`refreshFailed`/404/`endpointUnavailable`/transport 不收 | — |
| `CompanionApp/System/AppRouter.swift`（改） | 新增 `authExpiry` + `markAuthExpired(_:)`；`markPaired()` 清空（配对成功 = 回正常态）。复用既有 `@Observable` 路由通道，不新增全局单例 | M43 既有路由 |
| `CompanionApp/Home/HomeModel.swift`（改） | `/status` 失败分支先 `AuthExpiryPresentation.resolve(for:)`：终态 → 上报 AppRouter，状态卡标题用 Kit 文案；非终态继续走既有 `GatewayErrorText` | docs/01 §5 鉴权层 |
| `CompanionApp/Home/HomeView.swift`（改） | 透传 `onAuthExpired` 闭包（默认空实现，源码兼容） | — |
| `CompanionApp/RootView.swift`（改） | 顶层 `.overlay(alignment: .top)` 全 App 横幅：Kit 中文文案 + 「重新配对」（`RootModel.unpair()` 清 Keychain → 回配对页）；已回配对页时保留说明、隐藏按钮 | R7；`RootModel.unpair()` 既有路径 |

> 未做/未验：① 终态检测只接首页 `/status` 这一个网络入口（设置诊断、地图/游戏宿主等其它调用点尚未上报；横幅本身全 App 可见）；② 无 App 自动化测试 target ⇒ 不新建 target，App 层只做 `xcodebuild` 编译验证；③ **真机未验**：token 过期/撤销后横幅出现、按钮回配对页、重新配对后横幅消失。

## M48 清空云端位置（位置撤销）App 层接线（2026-12-10）

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionKit/Sources/CompanionKit/System/LocationRevokePolicy.swift`（新） | 48 | 回执 → 云端结论纯逻辑单点：`LocationRevokeOutcome.revoked/.notRevoked/.unconfirmed` + `cloudCleared` + `cloudMessage`；`LocationRevokePolicy.outcome(for:)` 把 `LocationRevokeResponse.revoked`（`Bool?`）归一，**缺字段不得当成功** | `WritePathModels.swift:158-161`（DTO；vendor `mobile_gateway.py:2568-2582` 成功回 `{revoked:true}`），`GatewayClient.swift:157-160` |
| `CompanionKit/Tests/CompanionKitTests/LocationShare.Tests.swift`（改） | 418 | 既有套件「Location 共享策略」+1 条（23 条 / 1 套件，0 新套件）：三份回执 JSON（`revoked:true` / `false` / 缺字段与 `null`）→ 结论、`cloudCleared`、文案逐词（true 才含「已确认清空」；缺字段含「以服务端回执为准」） | — |
| `CompanionApp/System/LocationShareController.swift`（改） | 435 | 新增 `LocationRevokeResult`（`cleared`/`notCleared`/`failed`）、`isRevokingCloudLocation`、`lastRevokeResult` 与 `revokeCloudLocation()`：未配对先失败返回（中文）；先发 `POST /location/revoke`，**无论成功失败都**复用 `stop(reason: .userTurnedOff)`（清持久化开关位 + 停 CoreLocation 更新，与关闭开关同一条路径）；失败走 `GatewayErrorText` 中文原因并注明「云端状态未知」；`setSharing` 清旧结果 | `GatewayClient.swift:158-160`；`LocationSharePolicy.swift:400-424`（停止原因与文案） |
| `CompanionApp/System/LocationSettingsView.swift`（改） | 233 | 运行状态卡之后新增「清空云端位置」卡：破坏性按钮 + `.confirmationDialog` 二次确认（「清空并停止上报」/「取消」）、请求中 ProgressView 并禁用按钮、结果按类别配色（已清空绿 / 未确认橙 / 失败红）；正文写明「本机停止 ≠ 云端已清空，以服务端回执为准」 | 入口沿用既有 `SettingsView.swift:279`「位置共享」→ `LocationSettingsView`，不新造页面 |

> **入口选择（为什么是位置共享页而不是地图隐私面板）**：地图侧 `Map/MapPanels.swift` 的隐私块自 M18 起口径是「服务端只读、无保存按钮」（`MapPanels.swift:268`「服务端只读隐私设置」），往里塞破坏性写动作会推翻该口径；位置共享页本来就是共享开关 + 停止路径的唯一宿主，撤销动作挂这里才能与「停止本机上报」同屏同路径。
>
> **如实边界**：① 本机停止上报发生在撤销请求返回之后（成功/失败都停），请求在途期间仍可能有已发出的单帧在途；② 云端是否真清空**只**看回执 `revoked`：`true` → 「服务端已确认清空」；`false` → 「未清空」；缺字段/空对象 → 「已请求清空，以服务端回执为准」，**不写「已彻底删除」**（ADR-0004 §4 第 6 条）；③ App 层无自动化测试 target ⇒ 不新建，App 侧只做 `xcodebuild` 构建验证；④ 新增 Kit 文件由 SwiftPM 自动纳入 ⇒ `project.pbxproj` 未改、未新增 App 源文件；⑤ **未真机验**：二次确认弹窗、撤销成功/失败的真实服务端链路、停止后 CoreLocation 不再上传。

## M49 可见面止血（2026-12-10）

| 文件 | 作用 | 语义锚点 |
|---|---|---|
| `CompanionKit/Sources/CompanionKit/Home/PrivacyPreviewPanel.swift`（新，230 行） | 位置隐私透明预览的纯逻辑投影：`PrivacyPreviewInput` → 8 行真值（配对/共享开关/模式/权限三态/最近定位/最近上报/后台声明/「谁正在查看」如实未接入）+ `visibilityNotes` + `relativeTime`；`CompanionLocationFix` 精度与时间戳直接展示，不编造 | 上游 `feature/map/PrivacyPreviewPanel.kt`；数据源 = 既有 M17 `LocationShareController`（不新建状态源） |
| `CompanionApp/Home/PrivacyPreviewPanelView.swift`（新，208 行） | SwiftUI 面板：结论卡 + 共享开关（复用控制器单例）+ 本机字段卡 + 「谁能看到什么」卡 + 跳完整位置共享页；进入时 `controller.refresh()`，不联网 | `LocationSettingsView`（完整设置页） |
| `CompanionApp/Home/HomeView.swift`（改） | `quickSheetContent` 增 `privacyPanelSheet` 分支接真实面板；一起读卡「EPUB 本轮未支持」文案校准为已支持 | `HomeQuickSignal.target` |
| `CompanionKit/Sources/CompanionKit/Home/HomeQuickSignals.swift`（改） | `privacyPanel` 改 `.wired(.privacyPanelSheet)`；`travelPlan` 保持 notWired 但原因写清缺 `/travel/plan`、`/travel/event`（V2，7.5.7 未提供） | — |
| `CompanionApp/Map/MapPanels.swift`（改，540 行） | 室内子面板从两行「未接入」改为真实空间/楼层/房间列表 + `openIndoorStage()` 进 2D 画布；空态文案说明数据来自 bootstrap/state；快捷聊天文案明写「本机暂不支持（需 /map/api/scene/chat）」 | `IndoorSpace.effectiveFloors`、`MapStageModel.indoorSpaces` |
| `CompanionKit/Sources/CompanionKit/Map/MapPanelSources.swift`（改） | `MapPanelSourceInventory` 增 `indoorSpaceCount`；`.indoorStage` 可用性改由真实空间数判定并删除「fixture 驱动」旧口径 | `indoor_spaces` 同一数据源 |
| `CompanionApp/Map/MapStageModel.swift`（改） | 增 `openIndoorStage()`（与桥 `openNativeSubView(indoor)` 同一路由）；「iOS 无原生室内画布」注释改为原生画布事实 | `MapStageViewModel.kt:513-543` |
| `CompanionApp/Map/MapStageView.swift`（改） | 失败页去掉「子面板容器已接入（占位）」，改为真数据口径 | — |
| `CompanionKit/Sources/CompanionKit/Settings/SettingsModels.swift`（改） | `SettingsItemAvailability` 增 `.platformUnavailable`（徽标「平台不支持」）；LIFE_HEALTH 5 项按本机真实状态（只读/可设置/平台不支持/服务端缺失）+ 端点逐条写清；APPEARANCE 头像壁纸/桌面图标由 `.deferred` 改 `.actionable`；`MapDisplayPreference` 删除「iOS 无桌面小组件」旧口径；设置内搜索 11 条 `.notMigrated` 原因改为「平台不支持 / 该搜索条目未接线 / 缺某端点」 | — |
| `CompanionApp/Settings/SettingsView.swift`（改，995 行） | LIFE_HEALTH：`life.location` 包 NavigationLink 进位置共享页；健康投递开关/健康页说明/隐私说明/地图显示文案校准 | `SettingsCatalog` |
| `CompanionApp/Health/HealthSummaryView.swift`（改） | 顶部诚实标注改为「投递端点 /health/snapshot 在网关 7.5.7 未提供（需插件侧开通）；端点缺失时快照只留本机待发队列」 | `HealthEndpointProbe` |
| `CompanionKit/Sources/CompanionKit/Games/GameCatalog.swift`（改） | 注释澄清「内置 19 条兜底」不驱动大厅 UI（大厅空清单隐藏并给 blocker，内置目录仅供测试/显式入口） | `GameLobbyModel.swift:152-158` |
| `CompanionKit/Tests/CompanionKitTests/LocationShare.Tests.swift`（改） | 既有套件「Location 共享策略」+3 条：隐私预览真值/空态/相对时间（0 新套件） | — |
| `CompanionKit/Tests/CompanionKitTests/M12cIndoorDataSource.Tests.swift`（改） | 既有套件「M12c 平面图数据入口与真实回包」+1 条：室内面板可用性跟随真实空间数（0 新套件） | — |
| `CompanionKit/Tests/CompanionKitTests/HomeQuickSignals.Tests.swift`（改） | 2 条既有断言改为「4 个入口已接线 / 仅旅途计划未接线且写清端点」 | — |
| `CompanionKit/Tests/CompanionKitTests/Settings.Tests.swift`（改） | 2 条既有断言改为「LIFE_HEALTH 逐项真实状态」「APPEARANCE 无 deferred」 | — |

> `CompanionApp.xcodeproj/project.pbxproj` 新增 `PrivacyPreviewPanelView.swift` 一处（App target Sources + Home group）；Kit 新文件由 SwiftPM 自动纳入。测试计数与未验边界见 [08](08-testing.md) M49 节。



## 可见面补洞 A/B（2026-12-10 · 真机可见面审计 Top12 第一批）

> 触发：用户真机反馈「大量功能没有实现，只有一个框架」。审计（/tmp/companion-ios/device-surface-audit.md）结论为 77 个可见入口中 63 真实现 / 6 只读 / 3 空态 / 5 死入口，本批只补「无需外部依赖、用户一定会点到」的六处。**全部本机能力，不新增端点、不发新请求、不同步服务端。**

### A 批（4 个既有 App 文件，未新建文件）

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionApp/Game/GameLobbyView.swift`（改） | 84 行改动 | 对局按钮文案按棋种命名（「开始中国象棋」/「进入飞行棋房间」，无棋种名回落「创建房间」，未启用仍如实「未启用」）；棋种行加中性徽标「本机可玩 / 网页房间 / 本机对局未接入」，只由既有 `NativeGameKind` × 已有棋盘视图的 6 棋种推导（xiangqi 无棋盘视图故不冒充可玩）；房间卡原生入口去掉硬编码「（井字棋）」，改按 `room.gameType` 显示真实棋种 | 审计 Top12 #5；徽标只描述本机事实，不宣称服务端能力 |
| `CompanionApp/Home/HomeView.swift`（改） | 56 行改动 | 末尾新增 `UnconnectedGuidanceView`（本批禁新建文件，三页共用）：标题「先在电脑端启动插件」+ 复用 Kit `PairingTroubleshooting` 第 1/2 条步骤；仅首页有既有 `onRepair`，故只有首页出「重新配对」按钮 | 审计 Top12 #11；同一原因文案三页一致 |
| `CompanionApp/Map/MapStageView.swift`（改） | 7 行改动 | 地图失败页改用 `UnconnectedGuidanceView`（本页无重新配对入口故不出按钮） | 同上 |
| `CompanionApp/Settings/DiagnosticsExport.swift`（改） | 41 行改动 | 诊断 Sheet「导出诊断包」小节加「复制诊断文本」→ `UIPasteboard` + 2s 中文轻提示；正文只由 `DiagnosticSnapshot.exportText()`（`sanitizeHost` 已脱敏主机）与 `CrashReportRing.exportText()`（逐条 `DiagnosticRedactor.sanitize`）拼接，App 层不追加令牌或地址字段 | 审计 Top12 #12；脱敏复用 M45 Kit，不另造第二套 |

### B 批（6 个既有 App 文件 + 3 个新 Kit 文件 + 3 个新测试文件）

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionKit/Sources/CompanionKit/Call/CallPreferences.swift`（新） | 158 | 通话本机偏好：说话模式 `push_to_talk`(对讲) / `continuous`(连续，默认)；播报语种 `follow_plugin_tts`(默认) / 中文 / English / 日本語 / 한국어；容错解码、上行闸门判定、`boundaryNote`、UserDefaults 仓储（键 `companion.call.prefs.v1`） | 审计 Top12 #10；协议无字段 ⇒ 只影响本地上行闸门与本地 TTS 语种 |
| `CompanionKit/Sources/CompanionKit/Together/WatchRecentMedia.swift`（新） | 131 | 最近媒体直链：http(s)+host 校验、scheme/host 大小写归一去重、最近优先、上限 5 条、一键清除、损坏回落空（键 `companion.watch.recentMedia.v1`） | 审计 Top12 #8；只本机，不同步服务端 |
| `CompanionKit/Sources/CompanionKit/Together/ReadResume.swift`（新） | 128 | 本机续读：bookKey/书名/章/段/时间序列化、负数归零、同书去重、最近 5 本、`resolvedChapter` 越界返回 nil、`clampedParagraph` 夹取（键 `companion.read.resume.v1`；**不建 SQLite 表**） | 审计 Top12 #9；越界静默回退不崩溃 |
| `CompanionApp/Call/CallModel.swift`+`CallView.swift`（改） | 60 + 74 | 本地上行闸门消费对讲模式（未按住不上行麦克风 PCM）、本地 TTS 语种走 `resolvedLanguage(serverLanguage:)`；页面加分段 Picker + 语种 Menu + 常驻「仅本机偏好：不改变对方听到的声音，不上报服务端」+「按住说话」按钮。**全程零新请求**（不发 `set_mode`/`set_call_tts_language`） | 同上 |
| `CompanionApp/Together/WatchTogetherModel.swift`+`View.swift`（改） | 38 + 42 | 载入成功后记一条最近直链（复用同一 `loadMedia` 路径）；媒体源卡列「最近用过（本机）」+ 清除 + 「不同步服务端」；空态主文案改「先粘贴直链，或让对方发地址」 | 同上 |
| `CompanionApp/Together/ReadTogetherModel.swift`+`View.swift`（改） | 126 + 16 | 导入同一本书自动恢复章节/段落；页头「继续上次阅读」入口；翻章/段落去抖 1s、远端帧、离开时落盘；不同书或越界静默回退，如实提示先导入 | 同上 |

**验证**：`./Scripts/swift-test.sh test` → 1191 tests / 137 suites passed（B 批新增 29 条 / 7 套件：通话偏好 10/2、最近媒体 10/2、续读 9/3）；`xcodebuild … build` → BUILD SUCCEEDED。App 层无自动化测试 target（既有事实），验证走构建。**未验**：真机交互（徽标观感、长棋种名截断、动态字体、三页引导一致性、剪贴板实际粘贴、对讲闸门跨端互通、TTS 语种依赖系统语音包、签名 URL 过期）。


## 可见面补洞 C/D（2026-12-10 · 真机审计 Top12 第二批）

> Top12 #4（通知点按自动发起房间）与 #2（旅途与出行计划本机版面板）。均为本机能力，**不新增端点、不发新请求**。

| 文件 | 行数 | 职责 | 语义锚点 |
|---|---|---|---|
| `CompanionKit/Sources/CompanionKit/Routing/NotificationTap.swift`（改） | +89 | 新增 `Action`（openHome / openGameLobby / startRoom / showNotice）与 `action(for:isPaired:)`：call/watch 已配对 ⇒ 自动发起对应房间；未配对 ⇒ 回首页 + 可执行指引；travel 如实说明服务端未落地；未知 target 沿用原中文提示 | **取证**：通知 userInfo 全仓唯一写入 `CompanionApp/System/NotificationCenterAdapter.swift:55`，只有 `companion.notification.target` 一个键（无 room_id / 会话 id）⇒ 只按类型新建房间，**不得宣称「回到原通话」** |
| `CompanionApp/System/AppRouter.swift`（改） | +14 | 新增 `pendingNotificationRoom`（只登记待发起房间，不写视图状态；未配对清空） | 路由层只做副作用，不持有页面状态 |
| `CompanionApp/Home/HomeView.swift`（改，C 部分两处 hunk） | +4 | 消费 `consumeRouterPending`：call ⇒ `showingCall = true`、watch ⇒ `presentingTogether = .watch`，**复用同一 CallView/WatchTogetherView 的 `.task` 与既有 `/room/create` 主链**；已在房间内不重开 | 不复制第二套建房代码 |
| `CompanionKit/Sources/CompanionKit/Travel/TravelPlan.swift`（新） | 395 | 四类型（航班/高铁/通勤/其他）+ 条目模型（显式 CodingKeys、容错解码）+ 表单校验 + 倒计时/行程中/已过期三态 + 待出行升序/过期降序 + 容量裁剪（50/20）+ UserDefaults 仓储（键 `companion.travel.local.v1`，损坏回落空台账）；`boundaryNote` 单点定义「仅本机保存，未与服务器同步。」 | 服务端 `/travel/plan` `/travel/event` 属 V2 未上线 ⇒ 本机版**无自动提醒、无云同步、伙伴端不可见**，界面必须常驻写明 |
| `CompanionApp/Home/TravelPlanPanelView.swift`（新） | 294 | 顶部固定常驻边界声明、增删改表单、两段列表（待出行/已过期）、TimelineView 30s 行内倒计时、编辑回填与删除；视觉对齐 PrivacyPreviewPanelView（r18 卡片 / r14 行、系统语义色，无新增 hex） | 不新建 SQLite 表、0 新请求 |
| `CompanionKit/Sources/CompanionKit/Home/HomeQuickSignals.swift`（改） | +8 | 「旅途与出行计划」从 `.notWired` 改为 `.wired(.travelPlanSheet)` ⇒ **五个快捷入口全部接线** | 审计 B7 死入口消除 |
| `CompanionApp.xcodeproj/project.pbxproj`（改） | +4 | 新 App 文件完整登记（build file :49 / file ref :126 / Home group :301 / Sources :550） | 新 App 文件必须登记，否则构建必失败 |

**验证**：`./Scripts/swift-test.sh test` → **1217 tests / 139 suites passed**；`xcodebuild … build` → **BUILD SUCCEEDED**（`error:` 计数 0）。增量：C +4 条 / 0 新套件，D +22 条 / +2 套件。
**后续校准**：设置「出行」与对应搜索条目已指向本机旅途面板，见下节。
**未验**：真机通知投递与点按时序（含 M43 既有冷启动 `didReceive` 时序）、通知 payload 真实形状（仅源码级）、真实网关 `/room/create` 与 WS 握手、「已在房间内不重开」时序、旅途面板真机交互（表单/倒计时/持久化跨重启）。

## 设置搜索与入口文案校准

- `SettingsSearchBuckets.swift`：47 条跨页、全局和小游戏结果中 30 条可跳转；偏好条目不跳会自动建房的通话或阅读页。
- `SearchCatalog.swift`、`SettingsView.swift`、`HomeView.swift`：复用既有路由打开位置隐私预览与旅途面板。
- `WidgetSnapshot.swift`：纪念日空态为「本机无记录」，不再暗示尚未接入。
