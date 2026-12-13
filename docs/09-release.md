---
title: 09 发布与分发
status: active
owner: 发布负责人
last_reviewed: 2026-12-10
related:
  - 06-roadmap.md
  - 04-protocol.md
  - 08-testing.md
  - spec/03-strategy-evidence.md
---

# 09 发布与分发

Apple 硬约束与出处见 [spec/03-strategy-evidence.md](spec/03-strategy-evidence.md)；本文件是**操作口径**。

## 1. 工具链与账号

| 项 | 要求 |
|---|---|
| Xcode | **27.2（27B52）已装**；SDK iOS 27.2 / Simulator 27.2；真机系统 iOS 27.2 与之对齐 |
| 账号 | **当前事实：免费 Apple ID（个人团队）** —— 见 D4。付费 Program（$99/年）待做决定；买了才解锁 TestFlight / Ad Hoc / App Store / 推送 |
| 目标系统 | **部署目标 = iOS 27.2**（D6，对齐用户唯一设备）；不再兼容 iOS 18；真机与模拟器均为 27.2 |
| 加密合规 | Info.plist `ITSAppUsesNonExemptEncryption = NO`（仅系统 HTTPS） |

## 2. 分发方式

| 方式 | 适用 | 限制 | 采用 |
|---|---|---|---|
| **免费侧载（Xcode 直装）** | 当前唯一可用方式 | 描述文件 **7 天过期**，需连 Mac 重签；同机 App 数有限（约 3 个）；**无推送**、App Groups/iCloud 不可用、HealthKit 等受限能力大概率不可用 | **当前采用** |
| **Ad Hoc** | 自己/小范围长期用 | 100 台/年；需 UDID；证书 1 年；**需付费账号** | 挂起（D4） |
| **TestFlight** | 内测 | 构建 90 天；内测 100 人；**需付费账号** | 挂起（D4） |
| App Store | 公开上架 | 审核；**需付费账号** | 暂不 |
| 企业 MDM | 100+ 员工 | 不适用 | 否 |

**不可行**：App 内下载安装包自更新（审核禁止）。App 内只做「有新版本」提示 + 跳转分发渠道。

> **能力门槛证据冲突（2026-12-07，未解）**：上表「App Groups/iCloud 不可用、HealthKit 大概率不可用」出自 Apple 官方 supported-capabilities 说明；但 2026 年多份公开实测称**免费个人团队已可启用 App Groups 与 HealthKit**（该官方页面为 JS 渲染，离线未能取到正文）。**离线不可断言**，必须在真机上用当前免费 Apple ID 实测「Signing & Capabilities 能否添加」才能定论。
> 验收口径：M13 按**可降级**设计 —— 小组件先做静态入口（无 App Group 共享容器，主 App 写入文件不可读），步数先走 `CMPedometer`；睡眠/心率/血压/运动等 HealthKit 只读项**押后**，能力确认后单独增量。若实测可用，再补 App Group/HealthKit 增量，不改已交付结构。


## 3. 权限与隐私文案（每个 key 必须有用途文案）

| 能力 | Info.plist key | 文案要点 | 缺失后果 |
|---|---|---|---|
| 麦克风 | `NSMicrophoneUsageDescription` | 与陪伴角色的实时语音通话 | 通话不可用 |
| 相机 | `NSCameraUsageDescription` | 扫码配对、拍摄瞬间、通话发送快照 | 配对/瞬间不可用 |
| 相册读 | `NSPhotoLibraryUsageDescription` | 选择照片作为瞬间/头像 | — |
| 相册写 | `NSPhotoLibraryAddUsageDescription` | 保存拍摄的瞬间到相册 | — |
| 定位（使用中） | `NSLocationWhenInUseUsageDescription` | 与已配对伙伴共享使用期间的位置（**M17 起已如实写明会上传、退后台可能继续**） | 位置共享不可用 |
| 定位（始终） | `NSLocationAlwaysAndWhenInUseUsageDescription` | 退到后台后继续上报位置给已配对伙伴（顶部有定位指示条；2026-12-10 补齐） | 退后台即停止共享（仅前台可用） |
| 运动 | `NSMotionUsageDescription` | 步数/活动状态 | 健康降级 |
| 健康（读取后上报） | `NSHealthShareUsageDescription` | 读取本人睡眠/静息心率/HRV/运动摘要，日聚合后经 Outbox 上报到用户自建的陪伴网关（**口径 2026-12-10 与 Android 端看齐**）；App 内「健康数据投递到网关」开关默认开、可关闭投递（关闭后只本机读取展示）；不写入/不修改健康数据、不用于广告 | 健康页降级为「不可用」 |
| 健康 | HealthKit entitlement + `NSHealthShareUsageDescription` | 逐项说明只读类型 | 健康不可用 |
| 本地网络 | `NSLocalNetworkUsageDescription` + `NSBonjourServices` | 发现同一局域网的陪伴服务 | mDNS 发现失败 |
| 后台 | `UIBackgroundModes: audio` + **`location`（M17 起）** | 必须与实际功能一致（通话/一起看/位置共享） | 审核拒 |

**M10 通话（2026-12-07）已落地**：`Info.plist` 已含 `NSMicrophoneUsageDescription`（文案「用于语音通话时采集你的声音，发送给陪伴网关。」）与 `UIBackgroundModes: [audio]`；`plutil -lint CompanionApp/Info.plist` → OK。**未新增任何 ATS 例外**（`grep -rn NSAllowsArbitraryLoads CompanionApp/ | wc -l` = 0）。后台/锁屏留活只登记未实机验证，见 05 §7 T12。

**M11b 一起看/读/工作（2026-12-07）**：`Info.plist` 的 `NSAppTransportSecurity` **只**含 `NSAllowsLocalNetworking: true`——精确放行本地网络明文，用于同源 `WKWebView` 工作房间页与局域网媒体直链；**未加** `NSAllowsArbitraryLoads`（`grep -c NSAllowsArbitraryLoads CompanionApp/Info.plist` = 0）。理由：工作房间页与媒体源都在局域网/回环网关，`NSAllowsLocalNetworking` 已覆盖且不放开公网明文。`UIBackgroundModes: [audio]` 同时服务 M10 通话与 M11b 一起看的 `AVPlayer` 后台/锁屏播放（一起读/一起工作无音频，不依赖）。

**M12b 地图原生面板（2026-12-07）**：`Info.plist` 新增 `NSPhotoLibraryAddUsageDescription`（文案「用于把地图明信片保存到系统相册。」），**仅 add-only 写入**（`PHPhotoLibrary` + `PHAssetCreationRequest`，不读取相册，故无需 `NSPhotoLibraryUsageDescription`）；`NSAppTransportSecurity` 仍**只**含 `NSAllowsLocalNetworking: true`（`grep -c NSAllowsArbitraryLoads CompanionApp/Info.plist` = 0）。如实登记的两处平台差异：iOS 无公开 API 创建 Android 的 `Pictures/CompanionSpace` 自定义相簿，保存后落用户默认相册；`UIActivityViewController` 无公开 subject 字段，Android 分享的 `EXTRA_TITLE` 未传。真机权限弹窗与相册写入**未点验**。
`PrivacyInfo.xcprivacy` 必填：声明采集的数据类型（位置、健康、音频、照片）与 required-reason API 使用理由。

**M14a 隐私清单已实配（2026-12-07，Lead 复核）**：`CompanionApp/PrivacyInfo.xcprivacy` 已入仓并打进 `CompanionApp.app`（`plutil -lint` OK）。实测声明（**按代码实际用法如实填**）：`NSPrivacyTracking=false` + `NSPrivacyTrackingDomains=[]`；`NSPrivacyCollectedDataTypes` 三项 = `DeviceID`（配对/会话标识）/ `UserID`（AstrBot 用户标识）/ `AudioData`（通话采集，`AVAudioRecorder` 在用），三项均 `Linked=true`、`Tracking=false`、用途 `AppFunctionality`；`NSPrivacyAccessedAPITypes` 两项 = `UserDefaults`（`CA92.1`）+ `FileTimestamp`（`C617.1`，来源 `MapPanels.swift:73-77` 读明信片文件修改时间）。**未声明**：照片（只 add-only 写相册、不读取）、健康（M13 未做）。**M17 起修正**：位置已改为「使用期间持续上报 `POST /location`」，故 `PrivacyInfo.xcprivacy` 已追加 `NSPrivacyCollectedDataTypePreciseLocation`（`Linked=true`、`Tracking=false`、用途 `AppFunctionality`）；M13b 时「位置不上传」的口径自 M17 起作废。这些采集行为改动时**必须同步改本清单**，否则与 App Store Connect 隐私问答不一致。

**ATS 纪律**：禁止 `NSAllowsArbitraryLoads`。按主机精确放行 + `NSAllowsLocalNetworking`；推荐 Tailscale MagicDNS 主机名以减少弹窗。

**M1 待办（2026-12-07）**：配对页默认 `http://127.0.0.1:6322`（回环 IP 字面量，ATS 不适用），本次**未新增任何 ATS 例外**（`grep -rn NSAllowsArbitraryLoads CompanionApp/ | wc -l` = 0）。**待真实局域网主机名/域名确定后**，按主机在 `Info.plist` 加 `NSExceptionDomains`（`NSExceptionAllowsInsecureHTTPLoads` 仅对该主机）+ `NSAllowsLocalNetworking`；在此之前不要用通配或全局放行。

## 4. 版本号与协议版本

| 字段 | 规则 | 例 |
|---|---|---|
| `CFBundleShortVersionString` | 主.次.修订；MVP = 1.0.0 | `1.0.0` |
| `CFBundleVersion` | 单调递增整数，每次上传 +1 | `42` |
| 协议支持级别 | App 内常量 `protocolSupportLevel = .v1/.v2`，与 04 §3 对应 | `.v1` |

## 5. 发布 checklist（每次分发逐条打勾）

- [ ] `swift test` + `xcodebuild test` 全绿；L3 主链 5 条通过
- [ ] 真机矩阵冒烟（SE3/15/17 × iOS 18/26）
- [ ] 隐私清单与实际采集一致；上表权限文案齐全
- [ ] UGC 治理（Guideline 1.2）：App 内四件套齐全（通话/地图子面板举报入口、本机屏蔽、配对前条款同意、关于页治理声明）；提审说明如实写「内容是模型生成，举报/屏蔽在本机生效，本机处理、未接入服务端审核」，**不得**声称已上报平台或已提交审核
- [ ] 无硬编码测试地址/令牌；fixtures 不在 App 包内
- [ ] 版本号已递增；CHANGELOG 有本次条目
- [ ] 签名证书/描述文件有效（Ad Hoc 设备列表含目标机）
- [ ] 存档上传成功；TestFlight 处理完可安装
- [ ] 回滚方案：上一版 ipa 留存可重装
- [ ] 发布后更新 [06-roadmap.md](06-roadmap.md) 与 [05-feature-matrix.md](05-feature-matrix.md) 状态

## 6. 许可与署名

Android 客户端 MIT → 保留原版权声明、`LICENSE`、`THIRD_PARTY_NOTICES`（GRDB 等）。
服务端 AGPL-3.0：本仓库只做客户端、不分发服务端代码，无传染风险；若将来内嵌服务端代码，必须单独评估。

## 7. 维护触发

发版、权限文案变化，苹果政策变化（SDK 最低要求/隐私清单规则）、分发方式变更时更新。

## 4. M15a 相机权限与隐私口径（2026-12-07）

- **权限**：`Info.plist` 已补 `NSCameraUsageDescription`（「通话中可选开启摄像头，把画面发送给对方；默认关闭，可随时关掉。」）。缺该 key 时 `AVCaptureDevice.requestAccess` 会直接终止进程，故 `CallCameraFrameSource` 先查 `Bundle` key、缺失即降级为「仅音频」。
- **隐私清单口径待裁**：通话相机帧（`call_frame`，JPEG/data URL）是上传到网关的用户内容，`PrivacyInfo.xcprivacy` 目前**只声明了 AudioData，未声明相机画面**。是否按「Photos or Videos」声明、是否算 linked 收集，须按上架口径与真机实测留存行为裁定后再改清单；当前自签阶段不影响安装，**不擅自声明**。
- **默认关闭**：与 Android 一致（`CallViewModel.kt:41-42` `isCameraEnabled = false`，默认前置 `useFrontCamera = true`）。
- **未验**：真机实际采集、退后台停采、权限拒绝降级文案、与 Android 端画面互通、回声/barge-in。

## 5. URL Scheme（M15b 设置深链）

- 已注册 `CFBundleURLTypes`（scheme **`companion`**，`CFBundleURLName = com.companion.space.CompanionApp`），由 Lead 在 M15b 收口时补入；App 侧 `SettingsView.onOpenURL` 解析 `companion://settings` → 打开设置页，其它 host 透传，非法 URL 返回可展示中文错误、不崩。
- 与 Android 对齐的口径：Android 亦**无条目级**深链（`ui/navigation/AppDestination.kt:60-72` 只有整页级 `companion://settings`；Manifest 另注册 `companion://pair`），故 iOS 不做 `settings/<key>` 路由。
- **未验**：真机点击 `companion://settings` 的实际唤起（可用 `xcrun simctl openurl` 在模拟器自测）。

## 6. M17 位置共享权限与上报口径（2026-12-07）

- **用途文案已按真实行为改写**：`NSLocationWhenInUseUsageDescription` = 「用于在你开启位置共享后，把你使用期间的位置发送给已配对的伙伴并显示彼此距离；退到后台时可能继续共享（系统顶部会显示定位指示条）。可随时在设置中关闭位置共享。」——M13b 时期的「仅前台使用，不上传位置」自 M17 起作废（代码已持续 `POST /location`）。
- **后台模式**：`UIBackgroundModes` 由 `[audio]` 改为 `[audio, location]`。这是让「有限后台共享」生效的唯一途径；`LocationShareController` 启动前用 `Bundle.main` 检测该键，未声明时**绝不**设 `allowsBackgroundLocationUpdates`（否则系统抛异常），并降级为「退后台暂停」+ 明确文案。免费 Apple ID 自签不受影响（`UIBackgroundModes` 是 Info.plist 键，不需要额外 entitlement），但签名仍 7 天过期。
- **两段式授权（2026-12-10 整改）**：`Info.plist` 已补 `NSLocationAlwaysAndWhenInUseUsageDescription`（写明「退到后台也会继续发送位置、顶部有定位指示条、不上传无关内容」）；代码先 `requestWhenInUseAuthorization()`，用户开启共享且已授权「使用期间」后再 `requestAlwaysAuthorization()` 升级「始终」，且**只升级一次**（`didRequestAlwaysUpgrade`，被拒不重复弹窗）。未声明 `location` 后台模式时不请求 Always。真机弹窗时序与三种选择（仅一次 / 使用期间 / 始终）的降级路径仍待验。
- **隐私清单**：`PrivacyInfo.xcprivacy` 的 `NSPrivacyCollectedDataTypes` 追加 `NSPrivacyCollectedDataTypePreciseLocation`（`Linked=true`：与已配对用户绑定；`Tracking=false`：不做跨 App 追踪；用途 `AppFunctionality`）。上架前若再改上报字段/频率，必须同步改本节与清单。
- **未做**：`/location/heartbeat` 与 `/location/revoke`（Android 靠前台服务常驻实现心跳与撤销，iOS 无等价物，不伪造）；无运动唤醒/围栏/夜间作息（见 docs/06 M17 行降级声明）。
- **未验（真机，需用户点检）**：三态权限弹窗与「去系统设置」跳转、后台持续共享是否被放行与蓝色定位指示条、真实 `POST /location` 端到端、功耗与漂移、退出配对→共享立即停止的时序。
