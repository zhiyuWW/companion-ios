# iOS 移植路线技术选型证据报告

- 对象：companion_android（Kotlin 2.0.21 + Compose BOM 2024.12 + Hilt + Room + OkHttp + Media3 + CameraX + ZXing + Glance + Health Connect；234 个 kt 文件 / 88.6k 行；配对、陪伴首页、实时语音视频、一起看/一起读、19 款小游戏、手记、纪念日、地图、设置、桌面小组件、磁贴）
- 服务端：自建 AstrBot 插件 menglimi/astrbot_plugin_private_companion（AGPL），HTTP + WebSocket，端口 6322，局域网 / Tailscale 直连
- 场景：单人开发者、Mac 落地、iPhone 长期自用；写作日期 2026-12-07
- 证据标注：**[官方]** = Apple/JetBrains/Google 官方文档或发布说明；**[社区]** = 工程博客、GitHub issue、Slack、第三方统计；**[推断]** = 本报告基于事实的估算，未直接验证

> 一句话结论：**推荐「KMP 共享业务层 + SwiftUI 原生 UI，纯 UI 模块（小游戏/一起读）局部嵌 Compose Multiplatform」；三个月只做砍过功能的 MVP；不建议 Flutter/RN；不建议从零整包 SwiftUI 重写。**

---

## 0. 结论表

| 路线 | 能复用多少（占 88.6k 行） | 3 个月能到「日常可用」？ | 主要风险 | 判断 |
|---|---|---|---|---|
| **A. KMP 共享业务层 + SwiftUI 原生 UI** | 业务/数据/网络层约 30–45%，UI 全部重写 **［推断］** | 能，但必须砍功能（先不做通话/小组件） | 两套 UI 长期维护；Swift 学习曲线 | **推荐（叠加局部 CMP）** |
| **B. KMP + Compose Multiplatform 全套 UI** | UI 层理论可复用 50–70%，但 6 个 Android 专有栈仍要全换 **［推断］** | 能，但首月大概率耗在 CMP 集成/渲染坑 | 启动性能、互操作、渲染回归、平台能力仍要写 Swift | 可行，作为「不想写 Swift」的备选 |
| **C. SwiftUI 从零原生重写** | 0 | 不能；更现实是 6–12 个月 **［推断］** | 88.6k 行 + 实时音视频 + 19 游戏，单人工程量最大 | 只适合「长期只做 iOS」 |
| **D. Flutter / React Native** | ≈0（本项目是 Compose 原生） | 不能 | 音视频/后台仍需原生桥，多一层运行时 | 不推荐 |

**关键判断依据**：难点不在「UI 用 Kotlin 还是 Swift 写」，而在于 **6 个 Android 专有栈必须逐个替换**（Hilt→DI、Room→持久化、OkHttp→网络、Media3→播放/通话、CameraX→相机、Glance→WidgetKit、Health Connect→HealthKit）。这些替换在 A/B 两条路线上**成本完全一样**；CMP 只能在「UI 层」省事。而 iOS 侧最难的三件事——**CallKit 通话、WidgetKit 小组件、AVFoundation 音视频/相机**——官方文档里只有 Swift/Objective-C 接口（见 §6）。

---

## 1. 技术现状：KMP 与 Compose Multiplatform 的官方成熟度

- **[官方]** KMP 的 iOS 目标 **Stable**；Compose Multiplatform 的 iOS 目标 **Stable**（JetBrains「平台稳定性」表，页面更新 2025-09-10）：https://kotlinlang.org/docs/multiplatform/supported-platforms.html
- **[官方]** CMP for iOS 在 **1.8.0（2025-05）** 宣布 Stable / production-ready：https://blog.jetbrains.com/kotlin/2025/05/compose-multiplatform-1-8-0-released-compose-multiplatform-for-ios-is-stable-and-production-ready/
- **[官方]** 截至 2026-12，最新线为 **CMP 1.13.0**（发布说明更新于 2026-12-01），新增 SwiftUI/UIKit 中 Compose 视图内容自适应尺寸、iOS 密码保存/自动填充：https://kotlinlang.org/docs/multiplatform/whats-new-compose-113.html
- **[官方]** JetBrains 自述 KMP 定位是「共享逻辑 + 可选共享 UI」：https://kotlinlang.org/docs/multiplatform/kmp-for-ios.html

**结论**：到 2026 年底，「KMP+CMP 能不能上生产」已不是问题；问题是**这个 App 的平台能力密度太高**，CMP 省不下最贵的那部分。

### 1.1 CMP 公开生产案例（官方口径）
- **Instabee**：把 Android 应用的逻辑与 UI 迁到 KMP + CMP，用现有 Android 代码库在「很短时间内」发布 iOS 版。
- **Respawn Pro**（习惯打卡）：iOS 用 CMP，与 Android 共享 96% 代码。
- 以上见官方用例页：https://kotlinlang.org/docs/multiplatform/use-cases-examples.html
- **TechnoAlpin**（[社区] STRV，2026-10-08）：iOS 主 UI 用 SwiftUI，只把 3 个高复杂度功能用 CMP 嵌入——与本项目最接近的「混合」案例：https://www.strv.com/blog/when-compose-multiplatform-made-sense-inside-the-technoalpin-app

注意：官方用例里没有「8 万行级、强平台能力（通话/相机/小组件/健康）」的公开案例，**不能把上述百分比当成本项目的承诺**。

### 1.2 社区报告的主要坑

| 坑 | 证据 | 对本项目的影响 |
|---|---|---|
| 启动慢 / 首屏渲染延迟（含字符串资源拖慢启动） | [官方 issue #4537](https://github.com/JetBrains/compose-multiplatform/issues/4537)；[社区 Slack「Slow first render」](https://slack-chats.kotlinlang.org/t/23217039/thread-slow-first-render) | 陪伴类 App 首屏要求高，需实测冷启动 |
| UIKit 互操作触摸：默认 cooperative 模式对原生视图有 **150 ms 决策延迟** | [官方文档](https://kotlinlang.org/docs/multiplatform/compose-ios-touch.html) | 相机/地图/播放器嵌进 Compose 时手势「粘手」 |
| 渲染回归：CMP 1.8 Skia 图层失效导致 Canvas 内 drawText 掉到个位数帧率，1.9 修复 | [社区 STRV 博客](https://www.strv.com/blog/when-compose-multiplatform-made-sense-inside-the-technoalpin-app) | 19 款游戏若大量用 Canvas，需锁 ≥1.9 并逐款压测 |
| 平台能力缺口：WidgetKit / CallKit / AVFoundation / HealthKit 只有 Swift/ObjC 接口 | [官方 WidgetKit](https://developer.apple.com/documentation/widgetkit)、[PushKit/CallKit](https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit) | 这些模块无论哪条路线都要写 Swift，CMP 只影响「壳」 |
| 无障碍：官方宣称支持 VoiceOver/全键盘访问，社区仍有个案，需逐页真机验收 | 官方稳定性页仅声明 Stable，未给覆盖率 | 自用影响小，上架/分享影响大 |

**[推断]** CMP 在 iOS 的真实成本集中在三类：① Skia 渲染路径性能调优（动画/Canvas/长列表）；② 原生视图互操作（相机、地图、播放器、键盘）；③ 每个平台能力的 Swift 桥接。本项目这三类恰好都有。

---

## 2. 路线 A：KMP 共享业务层 + SwiftUI 原生 UI

### 2.1 复用边界（逐模块）

| 现有 Android 组件 | iOS 侧替代 | 能否进 KMP 共享层 |
|---|---|---|
| Kotlin 领域模型 / Repository 接口 / 业务规则 / 19 款游戏的纯逻辑 | 原样共享 | 可以 |
| OkHttp + HTTP/WebSocket（6322 端口） | Ktor client（Darwin 引擎） | 传输层需重写，接口可共享 |
| Hilt | Koin / kotlin-inject / 手写 DI | 不可，必须换 |
| Room | Room 的 KMP 版本或 SQLDelight | **待核实**（见 §12） |
| Media3（播放/通话媒体） | AVPlayer / WebRTC SDK | 不可，全部重写 |
| CameraX | AVFoundation | 不可，全部重写 |
| ZXing | AVFoundation / Vision 条码识别 | 不可，重写（逻辑简单） |
| Glance 小组件 | WidgetKit（Swift 扩展） | 不可，必须写 Swift |
| Health Connect | HealthKit | 不可，必须写 Swift + 隐私合规 |
| WorkManager | BGTaskScheduler | 不可，重写 |
| Compose UI（234 文件的大头） | SwiftUI | 不可，全部重写 |

**[推断]** 88.6k 行里 UI 占比估计 50–60%，路线 A 直接复用率约 **30–45%**；但它把「框架不确定性」压到最低——每个屏幕都走苹果官方路径。

### 2.2 成本结构
- 优点：体验最好；Instruments/Xcode 原生调试；不会遇到 CMP 渲染/互操作问题；后续 iOS 新 API（ControlWidget、Live Activity、iOS 27 系统能力）直接可用。
- 缺点：**UI 写两遍**（Compose 不能复用）；19 款游戏在 SwiftUI 重画是纯工作量；长期双端 UI 维护。

---

## 3. 路线 B：KMP + Compose Multiplatform 全套 UI

### 3.1 理论收益
Compose UI（含 19 款游戏）若与 Android 专有 API 解耦得够好，可整体搬到 commonMain。这是 B 相对 A 的唯一实质优势：**把「重写 5 万行 UI」变成「改 1–2 万行适配」**。

### 3.2 但必须替换的清单与 A 相同
Hilt/Room/WorkManager/OkHttp/Media3/CameraX/Glance/Health Connect 全是 Android 专有，一个都跑不到 iOS。所以 B 的真实收益 = 「UI 层复用」−「CMP 集成/调优成本」。

### 3.3 现实风险
1. **启动与首帧**：CMP 走 Skia 自绘，冷启动/首帧慢于原生 SwiftUI（§1.2 issue）；陪伴 App 对「打开即见」敏感。
2. **互操作债**：相机预览、地图、视频通话画面要嵌原生视图，官方明确有 150 ms 触摸决策延迟与 isNativeAccessibilityEnabled 等参数要调（[官方](https://kotlinlang.org/docs/multiplatform/compose-ios-touch.html)）。
3. **平台能力仍要 Swift**：小组件、CallKit、HealthKit、后台音频官方接口都在 Apple 框架侧——**B 不消灭 Swift 工作量，只把它缩小到「桥」**。
4. **上架风险**：CMP 包体更大（Skia/skiko 运行时）［推断，需实测］；App Review 不歧视非原生 UI，但性能/崩溃会被拒。
5. **调试体验**：Kotlin/Native 与 Swift 双栈调试，单人排障成本高于纯 Swift。

### 3.4 什么时候 B 更优
- 19 款小游戏若都是纯 Compose（Canvas + 状态），用 CMP 复用收益极大；
- 开发者完全不想学 SwiftUI；
- 能接受「非原生手感」与首月集成调试。

---

## 4. 路线 C：SwiftUI 原生重写的工期参考

**没有找到「8.9 万行 App 移植 iOS」的公开可引用数据**（本次调研的明确空白，不编造）。

可用的参照：
- **[社区] 厂商报价**（低可信度，仅作量级参考）：SwiftUI + KMP 的 Simple MVP 8–12 周、$18k–48k；中/高复杂度按倍数上浮：https://ecorpit.com/swiftui-vs-kmp-2026/
- **[社区] 真实重写案例**：TechnoAlpin 把 Android 应用重写为 KMP、iOS 优先、主 UI 用 SwiftUI（STRV，2026）——规模未公开，不能直接外推：https://www.strv.com/blog/when-compose-multiplatform-made-sense-inside-the-technoalpin-app
- **[社区] 2026 横向对比**（观点文，非数据）：https://www.derar.dev/blog/kotlin-multiplatform-flutter-swiftui-cross-platform-guide-2026

**[推断] 单人月产出**：按 40+ 页面、实时音视频、19 游戏、88.6k 行估算，功能对齐需 **6–12 个月**；3 个月只能做到 **30–50% 功能**的日常可用子集。误差主要来自实时音视频与 19 款游戏两块。

---

## 5. 路线 D：Flutter / React Native 的适用性

- **复用率 ≈ 0**：本项目是 Compose 原生，Flutter/RN 要求用 Dart/JS 重写全部 UI 与业务；「移植」退化为「重写 + 多一层运行时」。
- **音视频**：flutter_webrtc / react-native-webrtc 可用，但 iOS 后台通话/锁屏仍必须接 CallKit + 后台音频（原生代码）；社区有明确后台音频问题单：https://github.com/flutter-webrtc/flutter-webrtc/issues/1005
- **后台/小组件/健康**：同样各自需要原生插件或自写桥。
- **结论**：只有团队已重度使用 Flutter/RN 时才考虑；对本项目是**负收益**。

---

## 6. App Store 审核与分发约束（官方事实为主）

### 6.1 局域网 HTTP 明文：ATS 例外 + 本地网络权限

- **[官方]** ATS 默认要求 HTTPS，可在 Info.plist 的 NSAppTransportSecurity 中配置例外：https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity
- **[官方]** NSAllowsLocalNetworking 允许连接非限定域名、.local 域名、IPv4/IPv6 地址；但 **iOS 17+ 起 ATS 默认不再放行「直接用 IP 地址」的连接，需要在 NSExceptionDomains 里逐个添加 IP / CIDR**：https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking
- **[官方]** 访问局域网会触发本地网络隐私弹窗（iOS 14+），需 NSLocalNetworkUsageDescription；用 Bonjour 还需 NSBonjourServices；组播需 com.apple.developer.networking.multicast 权限：https://developer.apple.com/documentation/bundleresources/information-property-list/nslocalnetworkusagedescription ；https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy

**落地建议（[推断]）**
1. 优先用**主机名**而非裸 IP：Tailscale MagicDNS 名（xxx.tailnet.ts.net）或 mDNS .local 名，可绕开 iOS 17 对 IP 的 ATS 限制；
2. NSAllowsLocalNetworking = YES 作声明，保留 NSExceptionDomains 给固定 IP 兜底；
3. NSAllowsArbitraryLoads 只在 Debug 配置用，Release 不开（审核会问，且削弱安全）；
4. **WebSocket 同样受 ATS 约束**（URLSessionWebSocketTask 走 URLSession）；ws:// 明文要么加例外，要么服务端上 wss://；
5. **待验证**：走 Tailscale 私网（100.64/10，VPN 隧道）是否触发本地网络弹窗——[推断] 大概率不触发（不属本地子网），必须真机验证；若触发，首次启动多一次授权。

### 6.2 实时语音/视频：后台音频、CallKit、VoIP 推送、画中画

- **[官方]** 后台执行模式（UIBackgroundModes）包括 audio / VoIP 等，但必须与实际功能一致，滥用会被 2.5.4 拒审：https://developer.apple.com/documentation/xcode/configuring-background-execution-modes
- **[官方]** 自 iOS 13 SDK 起，**用 PushKit 收 VoIP 推送就必须用 CallKit**；不支持 CallKit 就不能用 PushKit（改用普通 APNs）：https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit
- **[官方]** CallKit：https://developer.apple.com/documentation/callkit
- **对本项目的含义**（[推断]）：当前是「App 内发起、服务端在局域网」的通话，**不接 CallKit 也能前台通话**；但一旦退后台/锁屏，普通 WebSocket 会被挂起。想「锁屏也能接/持续通话」必须：后台音频模式 +（若要系统来电 UI/熄屏唤醒）CallKit + 服务端能发 VoIP 推送（自建 AstrBot 要接 APNs，成本高）。
- **画中画**：[官方] AVPictureInPictureController（https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller）；「一起看」做 PiP 属额外工程量，第二期再评估。
- **[社区/推断]** 用 CallKit 承载「AI 陪伴通话」有审核口径风险（CallKit 面向真实 VoIP 通话）；自用（Ad Hoc/TestFlight 不经 App Store 审核）不受此限。

### 6.3 HealthKit（若保留健康数据功能）

**[官方]** 硬性要求（违反会被拒）：不得把 HealthKit 数据用于广告；未经用户明示同意不得向第三方披露；不得出售；使用 HealthKit 的 App 必须提供隐私政策；必须清楚说明数据用途：https://developer.apple.com/documentation/healthkit/protecting-user-privacy
审核条款 5.1.3：https://developer.apple.com/app-store/review/guidelines/#health-and-health-research

**[推断]** 自用/TestFlight 可先不做 HealthKit；上架则必须补隐私政策页 + 权限文案 + 用途说明。

### 6.4 WidgetKit / Live Activity / 控制中心磁贴

- **[官方]** WidgetKit：https://developer.apple.com/documentation/widgetkit ——小组件是独立 Swift 扩展，主 App 用 App Group 共享数据；KMP 侧只能写 JSON/NSUserDefaults 再由 Swift 读。
- **[官方]** Live Activity / ActivityKit：https://developer.apple.com/documentation/activitykit
- **[官方]** 控制中心控件（对应 Android 磁贴）需 iOS 18+ 的 ControlWidget（WidgetKit 体系）。
- **结论**：**Glance 与「磁贴」在 A/B/C 任何路线里都要用 Swift 重写**。

### 6.5 分发选项矩阵（iPhone 长期自用怎么选）

| 方式 | 期限 / 上限 | 官方依据 | 适合 |
|---|---|---|---|
| App Store 公开上架 | 需审核；个人账号 $99/年 | https://developer.apple.com/programs/ | 想给别人用 |
| TestFlight | **每个 build 90 天**；单 App 可同时测最多 100 个 build | [官方 TestFlight 页](https://developer.apple.com/testflight/)；Apple TestFlight 加入页明确写「自上传起每个构建版本最多 90 天」 | 自用/小圈子，90 天一轮重传 |
| Ad Hoc | **100 台设备 / 产品家族 / 会员年**；需注册 UDID + 描述文件 | https://developer.apple.com/help/account/devices/devices-overview | **自用最省心**：自己 1 台设备常年白名单，每年重签 |
| Enterprise | **要求 100+ 员工、合法实体**，仅内部员工分发 | https://developer.apple.com/programs/enterprise/ | 单人不可用（明确排除） |
| 免费个人账号（Xcode 直装） | 签名 7 天，过期需重装 | Xcode 免费配置（官方帮助） | 仅开发调试 |
| AltStore / SideStore / 自签名 | 依赖开发者模式/漏洞，稳定性差 | [社区] | 不推荐长期 |
| 欧盟侧载 / 替代市场 / 网页分发 | **仅欧盟**，需满足 DMA 条款与公证；2026-10-01 起适用新条款 | https://developer.apple.com/support/dma-and-apps-in-the-eu/ | 中国区不适用 |

**推荐（[推断]）**：付费开发者账号（$99/年）+ **Ad Hoc** 装到自己 iPhone，一年重签一次；想频繁迭代就用 **TestFlight**（90 天自动过期，脚本化上传）。两者都不需要审核。

### 6.6 「App 内检查 APK 更新」在 iOS 上不可行

- iOS **不提供安装 ipa 的 API**；App 下载并执行可执行代码违反 App Review 2.5.2：https://developer.apple.com/app-store/review/guidelines/#software-requirements 。**没有应用内自更新这条路。**
- 替代方案（[推断]，技术上可行但需自行验证）：
  1. **TestFlight**：服务端推送新 build → 用户收到 TestFlight 通知，一键更新（90 天周期）；
  2. **Ad Hoc + itms-services**：已签名 ipa 与 manifest.plist 放 HTTPS 服务器，Safari 打开安装；要求设备 UDID 已在描述文件内、证书未过期；无法在 App 内自动触发，只能「检查到新版本 → 打开 Safari 链接」；
  3. 自建版本检查接口（HTTP GET 返回 build 号）→ App 内提示 + 跳转 TestFlight/安装页，最接近 Android 自更新体验。
- 注意：**普通个人/公司签名的 itms-services 并非完全不可用**，但绑定 UDID 白名单与证书有效期，不能像 APK 那样对任意设备分发；背景里「自建 itms-services 不可用于普通签名」更准确的说法是「不能对任意设备分发，且需 HTTPS + 每年重签」。

### 6.7 其他官方硬要求（2026 年）

- **[官方]** 自 **2026-04-28** 起，上传 App Store Connect 的 App 必须用 **Xcode 26+**、**iOS 26 SDK** 构建。
- **[官方]** 自 **2026-09-09** 起，iOS/iPadOS App 的 deployment target 必须 **iOS 13 或更高**。
- 年龄分级已于 2026-01-31 切到新体系；陪伴类内容（恋爱/情感）需如实填写。
- 以上均见：https://developer.apple.com/news/upcoming-requirements/

---

## 7. 是否已有同类 iOS 客户端 / 移植尝试（检索结果，2026-12-07）

| 检查项 | 结果 |
|---|---|
| companion_android 的 Issues | **0 条**（仓库 open issues = 0，API 拉取 issues 列表为空）→ 无 iOS 相关讨论 |
| companion_android 的 PR | **0 条** |
| companion_android 的 Forks | **0 个** → 无人在 fork 上做移植 |
| GitHub 搜 astrbot companion | 125 个仓库，均为服务端插件（private_companion / memory / together / screen 等），**无 iOS 客户端** |
| GitHub 搜「陪伴 ios」 | 24 个仓库，均为无关的通用陪伴 App（Flutter/SwiftUI 小项目），**无本项目的 iOS 版** |
| 唯一擦边命中 | feiyu-whale-05/fusion-companion 描述提到「出 DSH、AstrBot、NapCat、SnowLuma、iOS 五端」——另一个多端项目，不是本 App 的移植，需跟进确认 |

**结论**：截至 2026-12-07，**不存在 companion_android 的 iOS 客户端或公开移植尝试**；iOS 版从 0 开始，没有可参考/可复用的现成实现。可作技术参照的同类实现：
- hsuehly/xiaoyu（Flutter，接 Agora 做实时语音/视频的陪伴 App）：https://github.com/hsuehly/xiaoyu
- DJ1123000/companion-ios（SwiftUI 语音陪伴 thin client）：https://github.com/DJ1123000/companion-ios
- Lingximo/Lysmor（自托管 AI 陪伴，多端含视频通话）：https://github.com/Lingximo/Lysmor

---

## 8. 最低 iOS 版本建议

事实：
- **[社区/新闻]** iOS 27 于 **2026-09-14** 发布：https://9to5mac.com/2026/09/09/apple-confirms-ios-27-release-date-september-14/
- **[官方]** 新提交必须用 iOS 26 SDK 构建（2026-04-28 起）；deployment target 下限 iOS 13（2026-09-09 起）：https://developer.apple.com/news/upcoming-requirements/
- **[官方]** Observation 框架（@Observable，SwiftUI 现代状态管理）要求 **iOS 17+**：https://developer.apple.com/documentation/observation
- **[社区统计]** StatCounter 2026-11 快照显示 iOS 18 / 26 / 27 三代并存（非 Apple 官方数据）：https://gs.statcounter.com/ios-version-market-share

**建议（[推断]）**
- **纯自用 / Ad Hoc / TestFlight**：**iOS 18.0** 起步。自己设备必然 ≥18；可用 Observation、交互式 Widget、ControlWidget（18+）、新版 SwiftUI API；少写兼容分支。
- **要公开上架**：**iOS 17.0** 起步。覆盖绝大多数在用设备，同时拿到 Observation；再低会失去现代 SwiftUI 状态管理。
- **若选 CMP 路线**：CMP 1.13 发布说明仍为 iOS 16 以下给出兼容方案（IntrinsicContentSize），说明 CMP 支持面比 17 更宽，**不构成版本约束**。

---

## 9. 推荐路线与 3 个月切分

### 9.1 如果只能选一条：A + 局部 CMP

**「KMP 共享业务层 + SwiftUI 原生 UI，把 19 款小游戏/一起读这类纯 Compose UI 模块用 CMP 嵌进 SwiftUI」**。

理由（均可回溯上文）：
1. 6 个 Android 专有栈的替换成本与路线无关（§2.1），CMP 省不掉；
2. iOS 最难的平台能力（CallKit/WidgetKit/AVFoundation/HealthKit）官方只有 Swift 接口（§6.2–6.4），无论如何都要写 Swift；
3. CMP 的已知风险（启动、互操作 150ms、渲染回归）恰好落在本项目最重的部分（游戏 Canvas + 相机 + 通话画面），而 TechnoAlpin 的混合案例证明「SwiftUI 壳 + CMP 局部模块」是可控折中（§1.1）；
4. 陪伴类 App 是每天用的产品，原生手感/启动速度/无障碍的体验收益 > CMP 省下的 UI 工作量。

**如果开发者完全不想学 Swift**：选 B，但把预期调整为「首月做集成 + 调优，通话/小组件/相机仍要写 Swift 桥」，并锁死 CMP ≥ 1.9。

### 9.2 三个月落地切分（目标：能日常用的 MVP）

| 阶段 | 交付 | 关键任务 | 验收 |
|---|---|---|---|
| **第 1 月** | 能装上、能连上、能聊天 | KMP 共享层（Ktor client + WebSocket + 领域模型 + 状态机）；SwiftUI 壳：配对/首页/设置/手记/纪念日；ATS + 本地网络权限 + Ad Hoc 装到自己手机 | 真机每日使用；断线重连；冷启动 < 2s |
| **第 2 月** | 实时通话 + 一起看（最小版） | WebRTC（或 LiveKit）+ AVFoundation；后台音频模式；CallKit 最小接入；PiP 评估；地图/一起读；TestFlight 内测通道 | 前台通话 30 分钟稳定；锁屏策略明确 |
| **第 3 月** | 内容与外围 | 19 款游戏只挑 5–8 款高频（CMP 嵌入或 SwiftUI 重画）；WidgetKit 小组件 + Live Activity；HealthKit（可选）；打磨 + 分发 | 通过「连续 7 天日常使用」验收 |

**必须砍的**：19 款游戏全量、桌面小组件全家桶、磁贴等价物、HealthKit 深度集成——放第 4–6 月。

### 9.3 风险清单（按严重度）
1. **实时音视频**（最高）：WebRTC + 后台/锁屏策略是唯一可能拖垮 3 个月目标的部分；建议第 2 月先做前台通话，后台方案单独立项。
2. **19 款游戏**：纯 UI 工作量，砍数量是最有效的排期手段。
3. **CMP 渲染/互操作**（若走 B）：预留 2–4 周填坑。
4. **每年重签 / 90 天过期**：Ad Hoc/TestFlight 的运维成本，可脚本化。
5. **审核口径**：CallKit/HealthKit/后台音频三项若上架，需专门准备说明材料。

---

## 10. 来源清单

### 官方（Apple / JetBrains / Google）
- KMP/CMP 平台稳定性：https://kotlinlang.org/docs/multiplatform/supported-platforms.html
- CMP 1.8.0 iOS Stable 公告：https://blog.jetbrains.com/kotlin/2025/05/compose-multiplatform-1-8-0-released-compose-multiplatform-for-ios-is-stable-and-production-ready/
- CMP 1.13.0 发布说明：https://kotlinlang.org/docs/multiplatform/whats-new-compose-113.html
- KMP 生产用例（Instabee / Respawn Pro 96%）：https://kotlinlang.org/docs/multiplatform/use-cases-examples.html
- KMP for iOS 常见误区：https://kotlinlang.org/docs/multiplatform/kmp-for-ios.html
- iOS 互操作与触摸（150 ms）：https://kotlinlang.org/docs/multiplatform/compose-ios-touch.html
- ATS 总览：https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity
- NSAllowsLocalNetworking（iOS 17+ IP 限制）：https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking
- NSLocalNetworkUsageDescription：https://developer.apple.com/documentation/bundleresources/information-property-list/nslocalnetworkusagedescription
- TN3179 本地网络隐私：https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
- PushKit VoIP（iOS 13+ 必须 CallKit）：https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit
- CallKit：https://developer.apple.com/documentation/callkit
- 后台执行模式：https://developer.apple.com/documentation/xcode/configuring-background-execution-modes
- HealthKit 隐私要求：https://developer.apple.com/documentation/healthkit/protecting-user-privacy
- WidgetKit：https://developer.apple.com/documentation/widgetkit
- ActivityKit：https://developer.apple.com/documentation/activitykit
- AVPictureInPictureController：https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller
- Observation（iOS 17+）：https://developer.apple.com/documentation/observation
- App Review Guidelines（2.5.2 / 2.5.4 / 5.1.3）：https://developer.apple.com/app-store/review/guidelines/
- 上架硬要求（Xcode 26 / iOS 26 SDK）：https://developer.apple.com/news/upcoming-requirements/
- TestFlight：https://developer.apple.com/testflight/
- 设备注册 / Ad Hoc：https://developer.apple.com/help/account/devices/devices-overview
- Enterprise Program（100+ 员工）：https://developer.apple.com/programs/enterprise/
- 欧盟 DMA 变更：https://developer.apple.com/support/dma-and-apps-in-the-eu/

### 社区 / 第三方（可信度已标注）
- STRV：SwiftUI App 内嵌 CMP（TechnoAlpin）：https://www.strv.com/blog/when-compose-multiplatform-made-sense-inside-the-technoalpin-app
- JetBrains issue #4537（字符串资源拖慢启动）：https://github.com/JetBrains/compose-multiplatform/issues/4537
- Kotlin Slack「Slow first render」：https://slack-chats.kotlinlang.org/t/23217039/thread-slow-first-render
- flutter-webrtc 后台音频 issue #1005：https://github.com/flutter-webrtc/flutter-webrtc/issues/1005
- eCorpIT 2026 成本估算（厂商口径，低可信度）：https://ecorpit.com/swiftui-vs-kmp-2026/
- 2026 跨平台对比（观点文）：https://www.derar.dev/blog/kotlin-multiplatform-flutter-swiftui-cross-platform-guide-2026
- StatCounter iOS 版本份额（2026-11）：https://gs.statcounter.com/ios-version-market-share
- iOS 27 发布日期（9to5Mac）：https://9to5mac.com/2026/09/09/apple-confirms-ios-27-release-date-september-14/
- 目标仓库：https://github.com/JosephTian876/companion_android ；服务端插件：https://github.com/menglimi/astrbot_plugin_private_companion
- KMP→WidgetKit 数据桥参考：https://github.com/vaazh-studios/widgetbridge

---

## 11. 明确未验证 / 待跟进
1. **Room 的官方 KMP 支持**：本次 developer.android.com 抓取失败，需以 https://developer.android.com/kotlin/multiplatform 为准（若支持，路线 A 可多复用 Room 实体/DAO 定义）。
2. **Tailscale 100.64/10 是否触发 iOS 本地网络弹窗**：需真机验证。
3. **CMP 支持的最低 iOS 版本**：需查 CMP 官方 iOS 文档确认（本文只确认「比 iOS 16 更宽」）。
4. **TestFlight 外部/内部测试员上限**：以 App Store Connect 帮助页为准（本文只确认 90 天与 100 builds）。
5. **8.9 万行级移植的公开工期数据**：未找到，相关数字均为推断。
6. **fusion-companion 是否真在做 AstrBot iOS 端**：需跟进确认。
