# 陪伴空间（Companion Space）移植 iPhone 实施方案

> 目标仓库：https://github.com/JosephTian876/companion_android （MIT，v1.0.0-beta.1，2026-12-06 首发）
> 依据：本目录 `01-protocol-and-data.md`（协议/数据/鉴权）、`02-feature-and-platform-mapping.md`（功能盘点与平台映射）、`03-strategy-evidence.md`（路线调研与官方约束）

---

## 0. 一页结论

| 问题 | 结论 |
|---|---|
| 能不能移植 | **能，且无需改服务端**。传输是纯 HTTP(S) + WebSocket，**没有 WebRTC**；音视频是 base64 的 WAV/JPEG 帧，照协议实现即可 |
| 推荐路线 | **Swift 6 + SwiftUI 原生独立 iOS App**，协议层做成独立 Swift Package（`CompanionKit`），与 Android 仓库并行维护。KMP/CMP 只在"同一作者要长期双端共用一份协议代码"时才值得 |
| 工作量 | 全功能对齐 **178–247 人日（中位 ≈210 ≈ 9.5 人月）**：单人全职 9–11 个月；2 人 5–6 个月；3 人 4–5 个月。**可用 MVP 约 75–95 人日，单人全职约 3 个月** |
| 最大风险 | ① **协议代差**：Android 客户端用的是"V2 未来协议"，公开版服务端 7.5.2 缺 `/auth/*`、`/events/ws`、`/travel/*`、`/map/*`，必须能力探测 + 降级；② 一起看的 DASH/分轨（AVPlayer 无等价物，需服务端出 HLS）；③ 后台/锁屏/来电在 iOS 无 Android 等价物，只能降级 |
| 前置条件 | 本机目前只有 CommandLineTools、**没有 Xcode** —— 先装 Xcode 26.x；iOS 26 SDK 自 2026-04-28 起为 App Store 硬要求 |
| 首版建议砍掉 | 19 款游戏全量、3 套自绘地图 Canvas、CallKit/PushKit、9 套图标、HealthKit 深度集成、生活信号体系 |

---

## 1. 事实基线（已核实）

- **规模**：主源 195 个 `.kt` / 88,653 行；测试 39 文件 / 19,778 行；`res/` 50 个文件；Kotlin 2.0.21 + Compose BOM 2024.12 + Hilt + Room 2.6.1（DB v5，10 张表）+ OkHttp + Media3 + CameraX + ZXing + Glance + Health Connect。
- **功能面**：6 个主 Tab（陪伴 / 一起 / 时光 / 游戏 / 位置 / 设置）+ 9 个二级页 + 9 个 overlay = **24 个页面级界面**；19 款小游戏；3 套小组件 + 3 个通知栏磁贴 + 9 套图标；37–40 个网关端点；两条 WebSocket。
- **协议**：端口 6322；18 个网关原生路由 + 房间代理；统一信封 `{ok,data,message,code,uncertain}`；鉴权是**双请求头**（`Authorization: Bearer` + `X-Companion-Mobile-Token`）；会话默认 168h；**公开版 7.5.2 无 refresh token、无 QR 兑换**，客户端的 `/auth/pair|refresh|qr-redeem|devices|revoke` 在 7.5.2 全部 404，必须回退。
- **通话**：麦克风 16-bit PCM 16 kHz → 手写 44 字节 WAV 头 → Base64 → WS `audio_utterance`；回包 24 kHz base64 WAV；视频是 **JPEG 单帧**（服务端做多模态理解），不是连续流。
- **服务端**：AstrBot 插件 `astrbot_plugin_private_companion`（AGPL-3.0，本地 v7.5.2 源码在 `tmp-upstream/`）。**iOS 只做客户端，不改服务端，不触发 AGPL 传染**。

---

## 2. 路线选型

### 2.1 四条路线

| | A. SwiftUI 原生 + Swift Package | B. KMP 共享层 + SwiftUI | C. KMP + Compose Multiplatform 全 UI | D. Flutter / RN |
|---|---|---|---|---|
| 复用 Android 代码 | 0（协议照文档重写） | 30–45%（需先把 Android 从 OkHttp/Room/Hilt 解耦） | 50–70%（6 个 Android 专有栈仍要重写） | 0 |
| iOS 原生体验 | ★★★★★ | ★★★★★ | ★★★（启动、无障碍、互操作延迟有已知坑） | ★★★ |
| 平台集成（CallKit/WidgetKit/HealthKit） | 原生直写 | 原生直写 | 仍要 Swift 桥 | 仍要原生桥 |
| 额外工程 | — | +30–50 pd 重构 Android + KMP 工具链 | +40–60 pd，需锁 CMP 版本 | +工具链与生态适配 |
| 适合 | **移植者/非 Android 作者** | Android 作者、长期双端 | 不愿写 Swift 的 Compose 团队 | 已有 RN/Flutter 栈的团队 |

### 2.2 决策规则与推荐

- **若 Android 仓库不是你维护的，或想尽快拿到可用 iPhone App → 选 A**（本方案默认）。
- 如果你是 Android 作者、明确两端长期同步演进 → 选 B；但第一版 iOS 不要等 KMP 抽象完成，先按 A 的结构做薄协议层，后面再抽。
- C 只在"完全不想学 Swift"时考虑，预期是通话/相机/小组件/健康仍必须写 Swift 桥，首月主要在调 CMP 与 UIKit 互操作。
- D 负收益：零复用，音视频与后台仍要原生。

**推荐 A**：协议最贵也最容易错（37 端点、双 WS、snake_case、幂等键、版本代差），做成规格文档 + 契约测试就能一次做对；UI 的 SwiftUI 投入在通话、小组件、健康、Widget 上会连本带利收回。

---

## 3. 目标架构

### 3.1 分层

    CompanionApp (SwiftUI, iOS 18+)
    ├── App/            入口、Tab 壳、全局路由、依赖容器
    ├── DesignSystem/   暖纸色板/字体/材质/动效/触觉（Botanical Warm Paper）
    ├── Features/       Home, Together(Call/Watch/Read/Work), Timeline(Notebook/Moment),
    │                   Map, Games, Settings, Pairing
    ├── Platform/       AudioCall, Camera, QRScan, Health, Location, Widgets, WebView
    └── CompanionKit (Swift Package)   ← 纯逻辑、可单测、无 UIKit 依赖
        ├── Transport/  URLSession + WebSocket actor、重试、超时、多端点漫游
        ├── Protocol/   37 端点 + 信封 + DTO（Codable, snake_case）+ 能力探测
        ├── Auth/       Keychain 令牌库、刷新互斥、连接状态机
        ├── Store/      GRDB/SQLite（10 表）
        ├── Sync/       离线 outbox、指数退避、幂等键
        └── Diagnostics/ 错误分类与文案表

### 3.2 技术选型

| 能力 | Android | iOS 选型 | 说明 |
|---|---|---|---|
| UI | Compose + Material3 | SwiftUI（iOS 18+，Observation） | 不用第三方 UI 框架 |
| 架构 | Hilt + ViewModel + StateFlow | `@Observable` + 协议注入 + Environment | 不引入重型 DI |
| 网络 | OkHttp 单例 | URLSession（async/await）+ 自建 actor | 超时/重试照抄 01 `1.2 |
| WS | OkHttp WebSocket | `URLSessionWebSocketTask` | 业务 ping 25s；`ready` 10s 超时 |
| 序列化 | kotlinx.serialization | `Codable` + 显式 `CodingKeys`（snake_case） | 缺字段用 `decodeIfPresent` 容忍 |
| DB | Room v5（10 表） | **GRDB.swift**（推荐）或 SwiftData | 选 GRDB：SQL 迁移可控、可与 Room schema 一一对应 |
| 键值 | DataStore Preferences | `UserDefaults` + 文件 | 键名照 01 `5.2 |
| 令牌 | AndroidKeyStore AES-256-GCM | **Keychain** `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` | 绝不用 UserDefaults；排除 iCloud 备份 |
| 图片 | Coil | `AsyncImage` | 头像/背景 |
| 相机 | CameraX | AVCaptureSession + preview layer | 拍照/快照帧/扫码 |
| 扫码 | ZXing + MLKit | AVCaptureMetadataOutput（QR）+ VisionKit（相册） | 格式：`companion://pair?url=&code=&v=2&name=&urls=` |
| 音频 | AudioRecord/AudioTrack + 自研 AEC | **AVAudioEngine + AVAudioSession(.voiceChat)** | 系统级回声消除/降噪 |
| 视频 | CameraX 预览 + JPEG 帧 | AVCaptureSession 抓帧 → JPEG → WS | 不是 WebRTC，不要引入 WebRTC |
| 播放 | Media3 ExoPlayer | AVPlayer + AVPictureInPictureController | ducking 用 AVAudioSession |
| EPUB | 自写解析 | ZIPFoundation + 自写 OPF/XHTML 解析，或 Readium | 01/02 有低成本路线 |
| 地图 | WebView + 3 套 Canvas | WKWebView + SwiftUI Canvas/CoreGraphics | JS 桥照 `RetainedMapWebViewHost` 语义 |
| 小组件 | Glance | WidgetKit + App Intents | 首版 1–2 个 |
| 磁贴 | QS Tile | **不可行** → Control Center 控件（iOS 18 ControlWidget） | 降级 |
| 后台 | WorkManager/前台服务 | BGTaskScheduler + BGAppRefreshTask | 仅"尽力"，不承诺 |
| 定位 | FusedLocation + 自研引擎 | CoreLocation（后台需理由） | 语义降级 |
| 健康 | Health Connect | HealthKit | 默认关；审核需文案 |
| 更新 | 下载 APK | **不可行** → TestFlight/Ad Hoc 重新分发 | 见 `7 |
| 测试 | JUnit/Robolectric/MockWebServer | swift-testing/XCTest + 录制 fixtures | 见 `8 |

### 3.3 建议目录树

    companion-ios/
    ├── CompanionApp.xcodeproj / .xcworkspace
    ├── Package.swift                 # CompanionKit
    ├── Sources/CompanionKit/...
    ├── Tests/CompanionKitTests/      # 解码/重试/鉴权/幂等 契约测试
    ├── CompanionApp/
    │   ├── App/ (CompanionApp.swift, AppContainer.swift, RootTabView.swift)
    │   ├── DesignSystem/ (PaperPalette.swift, PaperMaterial.swift, Motion.swift)
    │   ├── Features/{Pairing,Home,Timeline,Together,Map,Games,Settings}/
    │   └── Platform/{Audio, Camera, Health, Location, Widgets, WebView, Keychain}/
    ├── CompanionWidgets/             # WidgetKit extension
    ├── CompanionShare/               # 可选 Share Extension
    ├── Resources/ (Assets.xcassets, Localizable.xcstrings, PrivacyInfo.xcprivacy)
    └── docs/ (本方案 + 01/02/03 附录 + 抓包 fixtures)

---

## 4. 分阶段实施计划（单人全职基线）

| 阶段 | 周 | 交付物 | 关键任务 | 验收（DoD） |
|---|---|---|---|---|
| **P0 准备** | 1 | 可编译空壳 + 规格冻结 | 装 Xcode 26.x；开发者账号；抓一次 Android 真机会话做 golden fixtures（配对、/health、/status、房间、10 秒通话帧）；建仓 + CI；定 ATS/本地网络配置 | 空壳装真机；fixtures 入库；CI 绿 |
| **P1 连接与配对** | 2.5 | 能配对、能保持登录 | URL 归一化 + 私网/回环/Tailscale 明文白名单；双请求头；`/health` 能力探测；`/pair`；Keychain 令牌库；连接状态机；手动配对 UI + 诊断页 | 对 v7.5.2 真机配对成功；杀进程重启仍在线；错误提示与 Android 文案一致 |
| **P2 协议与数据** | 1.5 | 37 端点可调 + 本地库 | DTO 全量（snake_case）；信封解析；404/405 降级矩阵；GRDB 10 表 + 迁移；outbox；`/status` 周期刷新 + events WS | 全部端点有单测；断网写入→联网补发；未知字段不崩 |
| **P3 设计系统 + 壳 + 首页** | 3 | 4 Tab 壳 + 陪伴首页 | 暖纸色板/字体/材质/动效/触觉；悬浮岛 Tab；角色卡、心情/语录、在线脉搏、分享此刻（拍照/语音便签）、今日默契卡 | 视觉走查通过；冷启动 <2s；60fps |
| **P4 时光** | 2 | 手记/纪念日/瞬间墙 | 草稿自动保存、心情/标签筛选、图片与 m4a 语音、离线队列、纪念日倒数、回放墙、本地全文搜索 | 飞行模式写 20 条→联网全量同步；搜索 <100ms |
| **P5 实时通话（音频）** | 3 | 前台语音通话 | `/room/create`（90s 超时）→ ticket → `/ws?ticket=` → `ready` 握手 → resume_token；PCM16 16k→WAV→base64；播放 24k WAV；转写/TTS 帧；后台音频 + 锁屏 | 连续 30 分钟不崩；Wi-Fi/蜂窝切换可恢复；与 Android 端互通 |
| **P6 一起看 / 一起读** | 3 | 同步观影 + 伴读 | AVPlayer + 同步帧；PiP；duck audio；EPUB/TXT 导入、云章节、划词提问、朗读；**先尽调服务端 watch source 是否 DASH 分轨** | 两端进度误差 <2s；1000 章 EPUB 不卡 |
| **P7 地图** | 2.5 | 主舞台 + 地点/雷达 | WKWebView 宿主 + JS 桥双通道 + 资源代理；scene/bootstrap/state 合并；室内 2D 户型 Canvas（voxel/双城后置） | 内存稳定；WebKit 进程崩溃可恢复 |
| **P8 设置全量 + 系统集成** | 4 | 20+ 分区 + 小组件 + 健康/位置 | 设置搜索、诊断、图标/主题；WidgetKit 1–2 个；HealthKit；CoreLocation 前台 + 有限后台；通知 + Live Activity | 每个开关有真实效果；权限拒绝路径完整 |
| **P9 加固与分发** | 2 | 可长期使用的包 | 真机矩阵回归（iOS 18/26，SE/15/17）；崩溃/内存/耗电；隐私清单 + 权限文案；TestFlight/Ad Hoc | 连续 7 天日常使用无阻断问题 |

**累计**：P0–P5 ≈ **13 周**（可用 MVP）；P0–P9 ≈ **24–26 周**（近全功能）。2 人并行按 5–6 个月规划；3 人（iOS + 服务端 + UI）4–5 个月。
> 上表是"熟 Swift/SwiftUI 的单人全职"基线。AI 辅助编码可压缩 20–30%，但联调、真机验证、签名/审核不压缩。

---

## 5. 关键实现规格

### 5.1 连接与寻址（iOS 特有坑最多）
- base URL：`http(s)://host:6322`，路径前缀 `/astrbot_plugin_private_companion/mobile`，但裸路径同样注册；遇 404 再退旧前缀。归一化：补 scheme、去尾斜杠、校验私网/回环/`100.64/10` 段/单标签主机名。
- **ATS**：iOS 17+ 默认不放行裸 IP 明文 HTTP。Info.plist 需 `NSAppTransportSecurity` 按主机精确放行 + `NSAllowsLocalNetworking`；加 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices`（mDNS 时）。**推荐用户在 Tailscale 下用 MagicDNS 主机名**，可大幅减少 ATS 与本地网络弹窗问题。
- 超时/重试照 01 `1.2：普通 15s、建房 90s、`/health` 4s 快探；幂等写操作重试复用同一 request_id。

### 5.2 鉴权（最容易做错）
- 每个请求都带**两个头**：`Authorization: Bearer <t>` 与 `X-Companion-Mobile-Token: <t>`；服务端优先读后者。
- 配对：`POST /pair {device_name, device_id, user_id}`，鉴权用主 pairing_token；`device_id` 首次生成后**永久不变**（建议 `ios-<uuid12>`）。
- V2 探测：先 `GET /health` 读 `api_version`/`features`，再决定是否走 `/auth/pair`、refresh、events、travel、map；**404/405 一律静默降级**（见 01 `2.7）。
- 401：提前 300s 预刷新，用 actor/Mutex 串行；失败置 `AUTH_EXPIRED` 并引导重连。
- 令牌只进 Keychain（`AfterFirstUnlockThisDeviceOnly`），写失败保留旧密文，不进日志、不进 iCloud 备份。

### 5.3 信封与幂等
- 统一解析 `{ok,data,message,code,uncertain}`；HTTP 非 2xx 与 `ok:false` 都走错误路径。
- 字段名逐字 snake_case（显式 `CodingKeys`），不要依赖自动转换；缺字段用 `decodeIfPresent`。
- 可重试写操作保留幂等键：`request_id`（建房/游戏）、`event_id`（行程）、`idempotency_key`（动态），重试间复用。

### 5.4 双 WebSocket
- 房间通道 `GET /ws`：URL 推导照 01 `4.2；握手头 `Origin`、`X-Together-Native-Client: ios-v1`；先等 `ready` 帧（10s 超时）拿 `room.id`/`resume_token`，断线用 `?resume=`；业务 ping 25s。
- 事件通道 `GET /events/ws`：订阅 presence，2s 起指数退避（上限 30s ±25%），网络恢复立即重连。
- 背压：不要无限排队；发送失败由上层状态机重建连接。

### 5.5 通话音频链路（不是 WebRTC，别引 WebRTC）

    AVAudioEngine 采集 → AVAudioConverter 转 16k/mono/Int16 → 44 字节 WAV 头 → Base64
    → {"type":"audio_utterance","audio":"...","mime_type":"audio/wav","sample_rate":16000}
    ← {"type":"audio|audio_chunk|tts_audio","audio":"...","sample_rate":24000} → AVAudioPlayerNode 播放

- 会话配置 `AVAudioSession.Category.playAndRecord` + `.voiceChat`（系统 AEC/降噪），开 `allowsBluetooth`，处理路由变化/来电中断。
- 视频：相机抓帧 → JPEG → `call_frame{active, frame}`；服务端只做理解，不需要连续流。
- 后台：`UIBackgroundModes: audio`；锁屏继续通话；CallKit/PushKit 放 P2（需服务端 APNs 通道）。

### 5.6 数据层
- 10 张表照 01 `5.1 建；GRDB `DatabaseMigrator` 与 Room 版本对齐，写迁移测试。
- DataStore 键清单照 01 `5.2，用 `UserDefaults` + `Codable` 包一层 `AppSettings`。
- 离线队列：指数退避（12h / 12 次上限），幂等键在入队时生成。

### 5.7 地图 WebView
- 保留 `WKWebView` 宿主（不要每次重建）；JS 桥两条通道（`window.webkit.messageHandlers.*` + `evaluateJavaScript`）；资源代理需带鉴权头，只对同源注入。
- 三套自绘 Canvas（室内 1151 行 / 双城 926 行 / 虚拟 681 行）是纯重写点：首版只做室内 2D，其余后置。

### 5.8 后台与系统集成降级表

| Android | iOS 方案 | 降级说明 |
|---|---|---|
| 前台服务常驻 + 后台 WS | 仅通话/一起看时保持后台音频；其余靠前台恢复 + 短时 BGTask | 不做常驻长连接 |
| WorkManager 周期同步 | BGAppRefreshTask（系统决定时机） | 同步改为"打开即同步 + 心跳触发" |
| 精确闹钟 / 开机自启 | 本地通知 / BGTask | 纪念日提醒可保；开机自启不可 |
| 电池优化白名单 | 无 | 删除该设置项 |
| QS 磁贴 | Control Center 控件 / App Intents | 降级实现 |
| 读其他 App 播放状态 | **不可行**（MediaRemote 私有） | 删除"通知栏听歌感知" |
| UsageStats / 已安装 App 图标 | **不可行** | 删除 |
| APK 应用内更新 | TestFlight/Ad Hoc 重新分发 | App 内只做版本提示 |
| 9 套桌面图标 | `UIApplicationAlternateIconName` | 可做，首版 2–3 套 |

---

## 6. 测试与验收

1. **契约测试（最高优先）**：用 P0 抓到的真实报文做 fixtures，验证每个 DTO 解码、错误信封、缺字段容忍；CI 跑 `swift test`。
2. **协议行为测试**：MockURLProtocol 模拟 404 降级、429 限流、409 位置重取、401 刷新互斥、幂等重试。
3. **集成测试**：本地起一份插件（`tmp-upstream/` 的 v7.5.2），真机连局域网跑通配对→状态→房间→通话 60s。
4. **真机矩阵**：iPhone SE3 / 15 / 17，iOS 18.x 与 26.x；弱网（Network Link Conditioner）、飞行模式、Wi-Fi↔蜂窝、锁屏 30 分钟。
5. **体验验收**：冷启动 <2s、首页 60fps、通话 30 分钟无断流、内存峰值 <300MB、离线写入不丢。
6. **迁移自测**：从"Android 已配对"迁移到 iOS 是重新配对（服务端按 device 管理），文档写清。

---

## 7. 发布与分发（Apple 硬约束）

- **工具链**：Xcode 26.x（iOS 26 SDK；2026-04-28 起 App Store 提交强制）。Apple Developer Program $99/年。
- **分发选项**：自用首选 **Ad Hoc（100 台/年）** 或 **TestFlight（构建 90 天有效，内测 100 人）**；免费账号侧载 7 天有效（不适合长期日常）；Enterprise 需 100+ 员工不可用；iOS 无"安装 ipa"的 API，**App 内自更新不可行**。
- **上架审核风险**（若要公开发布）：自建服务器 + 局域网 HTTP 需解释；`UIBackgroundModes: audio` 必须与实际功能一致；HealthKit 需清晰文案；CallKit+PushKit 需服务端 APNs；`PrivacyInfo.xcprivacy` 必填；加密合规 `ITSAppUsesNonExemptEncryption`。
- **许可证**：客户端 MIT → 衍生 iOS 仓库保留版权与许可声明、附 THIRD_PARTY_NOTICES；服务端 AGPL 不改动即无传染。
- **命名**：对外发布前确认"陪伴空间/Companion Space"名称与图标可用性；包名建议 `com.companion.space.ios` 或自定义。

---

## 8. 风险登记册

| # | 风险 | 概率/影响 | 对策 |
|---|---|---|---|
| R1 | 协议代差（V2 客户端 vs V1 服务端）导致大面积 404 | 高/高 | P0 先抓包确认真实端点集；能力探测 + 降级矩阵（01 `2.7）；必要时升级服务端 |
| R2 | 一起看 DASH 分轨 AVPlayer 不支持 | 中/高 | P0 尽调 watch source；服务端出 HLS；否则只做"直链 + HLS"子集 |
| R3 | 后台/锁屏/来电体验不如 Android | 高/中 | 产品层面接受降级；CallKit 与 APNs 放 P2 |
| R4 | 地图 Web 页与原生强耦合 | 中/中 | 先只做 WKWebView 宿主 + 只读；自绘 Canvas 后置 |
| R5 | 通话音质/回声（iOS 音频路由复杂） | 中/中 | `.voiceChat` + 系统 AEC；弱网矩阵；TTS 兜底 |
| R6 | 单人时间被低估 | 高/高 | 先交付 P0–P5 的 MVP；P6+ 按周切片，每阶段可停 |
| R7 | App Store 拒审 | 中/中 | 首版走 TestFlight/Ad Hoc；上架前逐条自查 `7 |
| R8 | 数据迁移/多设备会话冲突 | 中/低 | device_id 稳定 + 服务端会话表；迁移文档 |

---

## 9. 本周就能执行的第一步（Checklist）

1. 从 Mac App Store 装 **Xcode 26.x**，`sudo xcode-select -s /Applications/Xcode.app`，确认 `xcodebuild -version`。
2. 注册 Apple ID；决定免费账号试跑还是直接加入 Developer Program（$99）。
3. 在 Android 端同一网络抓一次完整会话（Proxyman / mitmproxy 作 6322 与 WS 代理），导出：配对请求、`/health`、`/status`、`/room/create`、`/ws` 前 30 帧、10 秒 `audio_utterance`，存 `docs/fixtures/`。
4. 用 01 文档建 `CompanionKit` 骨架：`Envelope<T>`、`GatewayClient`、`PairingService`、`TokenVault(Keychain)`，先写 10 个解码测试（fixtures 断言）。
5. 建 Xcode 工程，配 ATS/本地网络权限，真机跑通 `GET /health` → `POST /pair` → `GET /status` 三条链路。
6. 冻结首版范围：**通话只做音频、地图/游戏/一起看/健康不做**；把 `4 的 P0–P5 写成 GitHub Issues。

---

## 10. 需要你确认的 5 个决策（影响排期 ±30%）

1. **分发方式**：只自己用（Ad Hoc/TestFlight）还是准备公开上架？
2. **你是否拥有 Android 仓库的维护权**？→ 决定是否走 KMP 共享（否则默认 A）。
3. **首版必须有的功能**：通话？一起看？地图？→ 默认 MVP 为"配对 + 首页 + 音频通话 + 手记 + 设置"。
4. **是否愿意改服务端**（HLS、APNs、JS 桥、`/auth/*` 补齐）？→ 决定 R1/R2 的解法。
5. **时间预算与人数**：单人全职 3 个月 MVP / 6 个月全量，还是 2–3 人压到 4–5 个月？

---

## 附录：详细规格索引

- `01-protocol-and-data.md` — 37 端点表、鉴权全链路、双 WS 帧清单、Room 10 表、错误文案、P0/P1/P2 协议行为清单
- `02-feature-and-platform-mapping.md` — 24 个页面清单、Android→iOS 能力矩阵、五大难点、按模块人日估算
- `03-strategy-evidence.md` — KMP/CMP 现状、App Store 官方约束（附链接）、最低 iOS 版本、分发选项
