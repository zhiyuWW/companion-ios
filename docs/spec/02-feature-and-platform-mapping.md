# 陪伴空间（Companion Space）iOS 移植：功能盘点与 Android→iOS 能力映射

- 盘点对象：`/tmp/companion_android`（MIT，Kotlin + Jetpack Compose，versionName 1.0.0-beta.1，minSdk 26 / targetSdk 36）
- 盘点方式：AndroidManifest 全表 + Gradle 依赖 + 导航图 + 195 个主源文件按模块聚合（`grep`/定向 `read`），未改动任何源码
- 代码规模实测：主源 **195** 个 .kt / **88,653** 行（与题述 234 文件一致：含 test 39 文件 / 19,778 行）；res 50 个资源文件

## 0. 规模基线

| 维度 | 实测 | 说明 |
|---|---|---|
| feature 层 | home 4,793 / together 6,351 / map 10,296 / notebook 2,900 / settings 11,337 / pairing 2,885 / games 3,386 / moment 1,199 | 与题述一致 |
| core 层 | network 5,632 / location 4,721 / signals 4,014 / search 3,099 / model 2,497 / travel 2,407 / audio 2,255 / activity 1,501 / health 1,439 / icon 1,406 / security 1,006 / database 790 / notifications 574 / discovery 476 / datastore 465 / preferences 423 / sync 298 / haptics 168 | 与题述一致 |
| 单元测试 | 39 文件 / 19,778 行（Robolectric + MockWebServer + Turbine） | 纯 JVM 逻辑占比高，可平移到 XCTest |
| 网关客户端 | `GatewayApiClient.kt` 2,274 行，**37** 个 `path = ` 端点、**38** 个 suspend 方法 | 服务契约稳定，iOS 侧照抄模型即可 |
| 依赖清单 | 无 WebRTC、无 FFmpeg、无地图 SDK（高德/MapLibre 均无） | 见 C1/C4：地图与通话都是"WebView / WebSocket + 自研 PCM"路线 |

**移植结论先行**：这不是一个"依赖 Android 独有能力的重度原生 App"，而是一个**自研协议 + 自托管 Web 页 + 大量自绘 UI** 的 App。真正的 iOS 不可行/高代价项集中在 4 处：**后台常驻定位**、**通话的锁屏/系统通话集成**、**一起看的 MPEG-DASH**、**通知栏磁贴/APK 自更新/第三方播放状态读取**。其余约 80% 是"重写 UI + 换框架名"，属于 M 级机械工作量。

---

## A. 屏幕 / 路由清单

导航：单一 Activity（`MainActivity.kt` 378 行）+ Navigation-Compose（`ui/navigation/CompanionNavHost.kt` 644 行），15 个目的地 + 底部浮动导航岛 6 Tab（`ui/components/FloatingNavIsland.kt:71`）+ 9 个 overlay sheet。

| # | 路由 / 页面 | 职责（一句话） | 主要依赖 | LOC 量级 |
|---|---|---|---|---|
| 1 | `tab_home` 陪伴（HomeScreen） | 主页：陪伴态头像、今日节奏、临场脉冲、健康速览、旅行计划、快捷入口 | Compose、CompanionRepository、HealthTelemetry、7 个 sheet | 1,587 + VM 776 + sheet ~2,400 |
| 2 | `tab_together` 一起（TogetherHubScreen） | 双人room聚合：通话/一起看/一起读/一起工作/游戏入口 | TogetherSocketClient、TogetherRepository | 626 + VM 191 |
| 3 | `tab_moments` 时光（NotebookScreen，主 Tab） | 笔记 + 纪念日 + 瞬间墙三合一 | Room、SharedTransition、MomentRepository | 1,029 |
| 4 | `tab_games` 游戏（GamesScreen） | 19 款双人小游戏大厅（分类、徽章、发起邀请） | WebView 游戏页、GameRoomBridge | 736 + VM 556 + 徽章 821 |
| 5 | `tab_map` 位置（MapStageScreen） | 3D 世界/双城/室内三层地图舞台 + 地点/隐私/雷达子面板 | RetainedMapWebViewHost、3 套 Canvas、MapStageViewModel 958 | 1,567 + 10,296（模块） |
| 6 | `tab_settings` 设置（SettingsScreen） | 20+ 设置分区：隐私、定位、健康、通知、主题、图标、诊断、后台保活 | SettingsViewModel 1,042、SettingSearchRegistry 1,570 | 2,595 + 1,134 搜索层 |
| 7 | `about` 关于（AboutScreen） | 版本、开源许可、更新检查、隐私声明 | AppUpdateChecker、AboutScreen | 1,101 |
| 8 | `notebook`（旧路由别名） | 同 #3，非主 Tab 形态（带返回） | 同上 | 复用 |
| 9 | `note_editor?noteId` | 单条笔记编辑（富文本/图片/情绪标签） | Room、NoteEditorViewModel | 791 + VM 415 |
| 10 | `pairing?qr` | 配对：扫二维码 / 手输地址 / 局域网 mDNS 发现 / 深链 | CameraX 扫码 1,021、NsdManager 发现 | 886 + VM 459 |
| 11 | `call?roomUrl` | 实时"通话"：全双工语音 + 相机快照帧 + 转写 + TTS + PiP | FullDuplexAudioEngine 1,120、TogetherSocketClient 1,139 | 1,393 + 引擎 2,255 |
| 12 | `watch?roomUrl&mediaUrl` | 一起看：Media3 播放 + 双端同步 + 画中画 + 语音避让 | ExoPlayer、WatchMediaSourceHelper、AudioDuckingController 498 | 830 + VM 444 |
| 13 | `read?bookId` | 一起读：云端书架 + 本机 .txt/.epub 导入 + 章节共读 + 划词提问 | LocalBookImporter 260、NovelProtocolParser、TTS | 1,356 + VM 872 |
| 14 | `work?roomUrl` | 一起工作：嵌入房间 Web 页 + 主题注入增强 | SafeWebView、WorkRoomWebEnhancer 316 | ~200（在 NavHost:583） |
| 15 | `game_room?type&title&url` | 单局游戏房间：网页棋盘 + 结果桥 + 观战 | SafeWebView、GameRoomBridge 674 | 404 |
| S1 | MomentSnapSheet | 瞬间拍照/选图 + 文字 + 上传 | CameraX、PHPicker 等价 | 620 |
| S2 | GlobalSearchOverlay | 全局搜索（设置项 + 笔记 + 功能指令） | SettingSearchRegistry、SearchEngine 620 | 1,134 + 595 |
| S3 | PrivacyPreviewPanel | 位置隐私预览 / 分级共享确认 | MapStageViewModel | 873 |
| S4 | PlacesSheet | 地点列表/收藏/导航外跳 | Places API、Intent 导航 | 462 |
| S5 | AppIconCustomizerSheet | 9 套图标选择器（含自定义生成） | AppIconManager 767、InstalledAppIconCache 639 | 680 |
| S6 | DiagnosticsSheet | 网络/权限/服务自检面板 | DiagnosticsRepository | 415 |
| S7 | LocalNotificationLabSheet | 本地通知调试与预览 | NotificationManager | 454 |
| S8 | TravelPlanSheet / HealthQuickSheet | 旅行计划、健康数据速览 | TravelStateMachine 1,328、HealthConnect | 724 + 547 |

**统计**：一级页面 15（其中 5 个"房间类"全屏页：call/watch/read/work/game_room），overlay/半屏 sheet 9，合计 **24 个页面级界面**；另有 11 个共享 UI 组件（`ui/components/…`）。

---

## B. Android → iOS 能力映射矩阵

图例：工作量 S ≤3 人日 / M ≤8 / L ≤20 / XL >20；风险 ★=低 ★★★=高。

### B1. UI 与架构

| Android 实现（类/库 + 位置） | iOS 方案 | 差异/限制 | 量 | 风险 |
|---|---|---|---|---|
| Jetpack Compose + Material3（全量，BOM 2024.12） | SwiftUI + 自定 DesignSystem（iOS 17+） | Compose 的 Modifier/共享元素转场需用 SwiftUI `matchedGeometryEffect`/`Layout` 重写；Botanical 主题引擎 `ui/theme/` 6 文件可平移为 `EnvironmentValues` | XL | ★★ 纯量 |
| Navigation-Compose（CompanionNavHost.kt:344-533） | NavigationStack + `NavigationPath`，房间路由用 enum + `navigationDestination` | 路由参数（url encode）需改 `URLQueryItem`；单 Activity 模型天然对应 | M | ★ |
| Hilt（`di/*.kt` 4 模块 + @HiltViewModel/@Inject） | 手写 `AppContainer` + SwiftUI `.environmentObject`；或 Factory/Needle | 无 Dagger 等价物；Repository 接口化已就绪（`data/repository/Repositories.kt`），改造成本低 | M | ★ |
| kotlinx.serialization（`core/model/GatewayModels.kt` 1,656 行） | Codable/JSONDecoder（自定义 `CodingKeys` 或自动 snake_case） | 大量 `@SerialName` 与宽松解析（未知字段忽略）→ Swift 端用 `JSONDecoder.keyDecodingStrategy` + 容错 `AnyCodable` | M | ★ |
| Room（`core/database` 790 行、Entities 400） | **SwiftData**（iOS17+）或 GRDB（成熟、SQL 可控） | 迁移策略与 DAO 查询需重写；本地日志/笔记表结构简单，建议 SwiftData；复杂检索用 GRDB | M | ★★ |
| DataStore Preferences（`core/datastore`、`preferences`） | UserDefaults（小组）+ 文件（大批量 JSON） | 无问题 | S | ★ |
| Coil `AsyncImage`（6 处） | `AsyncImage` + URLCache，或 Kingfisher | 头像/瞬间图需鉴权，iOS 用 URLRequest image loader | S | ★ |
| Compose Canvas 自绘（地图 4 个 Canvas、游戏徽章 821 行、氛围背景） | SwiftUI `Canvas` / `Path` / `Shape`；重绘级用 Metal | SwiftUI Canvas 走 CoreAnimation/CoreGraphics，图元数 >2k 时帧率低于 Compose(Skia)，虚拟世界地图建议 Metal 或降级 | L | ★★ |
| 触觉 `core/haptics` 168 行 + `HapticFeedbackConstants` | CoreHaptics + UIImpactFeedbackGenerator（`UINotificationFeedbackGenerator`） | 自定义波形可用 CHHapticPattern；普通震动 S | S | ★ |
| Toast / Snackbar / Dialog / BottomSheet | 自绘 toast overlay、`.sheet/.alert`、`.presentationDetents` | Compose 组件需 1:1 重写 | M | ★ |
| 深链 `companion://pair…`（AppDestination.kt:63） | Custom URL Scheme + Universal Links | 同一 schema 可保留；配对页二维码内容不变 | S | ★ |
| `supportRtl` + localeFilters zh/en | `.xcstrings` + 中文/英文本地化 | 已有中文文案，直接搬 | M | ★ |

### B2. 网络与传输

| Android | iOS | 差异/限制 | 量 | 风险 |
|---|---|---|---|---|
| OkHttp3 单例（`core/network/NetworkModule`，13 处 OkHttpClient） | `URLSession` + 自定义 `URLSessionConfiguration` | 拦截器链（鉴权/GatewayImageAuth/明文守卫）→ `URLProtocol` 或 async 请求包装 | M | ★ |
| OkHttp WebSocket（`TogetherSocketClient.kt:215 newWebSocket`，1,139 行；`CompanionEventsSocket.kt` 562） | `URLSessionWebSocketTask`（JSON 文本帧 + 心跳 ping） | 断线重连/resume_token 逻辑是纯业务代码，可平移；Android 的 `ByteString` 二进制帧改为 `Data` | M | ★★ 后台挂起见 C1 |
| 服务端 SSE / 实时推送（`GatewayApiClient` 长连接 + 轮询） | 同上；后台需 APNs 补 | iOS 无长期后台 socket，切后台 5-30s 后被挂起 | M | ★★★ |
| NsdManager mDNS（`core/discovery/LanMdnsDiscovery.kt:31`，_companion._tcp / _http._tcp） | **Network.framework** `NWBrowser`（Bonjour）+ `NSBonjourServices`/`NSLocalNetworkUsageDescription` | iOS 首次需用户授权"本地网络"；`NWBrowser` 结果需 `NWConnection` 解析地址；等价度高 | M | ★★ |
| 明文 HTTP 守卫 `PrivateCleartextGuardInterceptor.kt:11` + manifest networkSecurityConfig | ATS：`NSAllowsLocalNetworking` + 针对私有网段例外；应用层守卫逻辑照搬 | iOS ATS 不允许任意明文，只有 local networking 例外（.local/私有 IP）；用户"信任主机"白名单需 `NSAllowsArbitraryLoads` 才能彻底放开（审核需说明） | M | ★★ |
| 证书固定（若启用） | `URLSessionDelegate` `urlSession(_:didReceive:completionHandler:)` + 公钥 pin | 逻辑同构 | S | ★ |
| 网关 37 端点（GatewayApiClient 2,274 行） | 照抄路径与 DTO，Swift `async/await` | 无风险，纯体力 | L | ★ |

### B3. 媒体：通话 / 一起看 / 一起读

| Android | iOS | 差异/限制 | 量 | 风险 |
|---|---|---|---|---|
| AudioRecord(PCM16,16k)+AudioTrack(24k)+AEC+NS+`MODE_IN_COMMUNICATION`（FullDuplexAudioEngine.kt:416/645/705/1007/1108） | **AVAudioEngine** + **AVAudioSession** `.playAndRecord` + `.voiceChat` mode（系统 AEC/AGC/降噪）；`inputNode.installTap` 取 16k PCM → AVAudioConverter 重采样；回放 `AVAudioPlayerNode.scheduleBuffer` | iOS `voiceChat` 模式自动启用 VoiceProcessingIO（AEC），效果通常优于 Android 的 `AcousticEchoCanceler`；采样率/帧长（40ms）由 tap 的 `AVAudioFrameCount` 控制 | L | ★★ |
| 服务端 TTS 音频（`AudioChunk` mime/pcm, TogetherSocketClient.kt:692/702） | AVAudioPlayer（压缩格式） / AVAudioPlayerNode（裸 PCM） | 需按 mime 分流，逻辑同构 | M | ★ |
| 本地 TTS fallback（`LocalTtsFallbackPlayer.kt`，Android TextToSpeech） | **AVSpeechSynthesizer** + `AVSpeechSynthesisVoice(language:)` | 语言列表不同（zh-CN/zh-TW/en），需查 `speechVoices()` | S | ★ |
| 通话画面：CameraX 周期抓 JPEG 作"帧"上传（CallScreen.kt:1169-1175；**非 WebRTC 视频流**） | AVCaptureSession + AVCaptureVideoDataOutput → `UIImage` JPEG 压缩（`CIContext.jpegRepresentation`） | 无实时视频解码负担；前置/后置切换、闪光灯、曝光、屏幕补光均可用 AVCaptureDevice 实现 | M | ★ |
| 画中画（MainActivity.kt:273 `PictureInPictureParams`，16:9） | **AVPictureInPictureController**（需 AVPlayerLayer）或 `AVPictureInPictureVideoCallViewController`（iOS15+，通话类） | 本项目通话无视频流，PiP 只能承载"相机自画面"；更合理的是 AVPictureInPictureVideoCallViewController 承载自绘视图 + 后台音频。若放弃视频 PiP，用 **Live Activity**（灵动岛）显示通话态，工作量锐减 | L | ★★★ |
| Media3 ExoPlayer + PlayerView（WatchTogetherScreen.kt:83/116/303） | **AVPlayer** + `AVPlayerViewController`（或自绘控制层 + AVPlayerLayer） | 见 C2（DASH 是硬伤） | L | ★★★ |
| Media3 `MergingMediaSource`（WatchMediaSourceHelper.kt:14/84/97，视频+音频分轨合并） | AVPlayer 不支持客户端合并两路独立 URL → 需服务端出 HLS（推荐）或 AVAssetResourceLoader 自研（代价 XL） | **最高风险项之一** | XL | ★★★ |
| AudioFocus `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`（AudioDuckingController.kt:475） | `AVAudioSession.setCategory(.playback, options: [.duckOthers])` + `setActive(true)` | 语义一致（duck 其他 App）；恢复时 `setActive(false, options: .notifyOthersOnDeactivation)` | M | ★ |
| 蓝牙/听筒/扬声器路由（AudioDeviceInfo/AudioManager） | `AVAudioSession` `overrideOutputAudioPort(.speaker)`、`availableInputs`/`setPreferredInput`、`AVAudioSessionRouteChangeNotification` | 无直接"选蓝牙"API，走系统自动路由 | M | ★★ |
| 本机 .txt/.epub 解析（LocalBookImporter.kt:24/145/153/180：自写 ZipInputStream → container.xml → OPF spine → XHTML 提文本；含 GB18030/GBK 编码探测） | `.txt`：`String(contentsOf:usedEncoding:)` + CFStringEncoding 转换 GB18030；`.epub`：**ZIPFoundation** + 移植约 250 行 spine 解析（纯逻辑，可控），或 **Readium Swift Toolkit**（成熟但重、需自建阅读器 UI） | 自写解析成本低于引 Readium；章节渲染本就由 Compose 文本完成，无 EPUB 排版需求 | M | ★★ |
| 划词提问（ReadTogetherScreen 手势选段） | TextKit 2 / `UITextView` selection + `UIMenuBuilder` 自定义菜单项 | 若要精确到"段落/句子"，建议用 `UITextView` + range 映射，比 SwiftUI Text 选择更稳 | M | ★★ |
| 图片选择/拍照/保存（ActivityResultContracts.PickVisualMedia、MediaStore、FileProvider） | PHPickerViewController、UIImagePickerController、PHPhotoLibrary、UIActivityViewController、UIDocumentPicker | 语义一一对应；保存到相册需 `NSPhotoLibraryAddUsageDescription` | M | ★ |
| 扫码配对（CameraX + ZXing，QrScannerView 1,021 行） | AVCaptureSession + `AVCaptureMetadataOutput`（`AVMetadataObject.ObjectType.qr`）或 Vision `VNDetectBarcodesRequest` | 无需第三方库；手电筒/对焦/扫描框自绘平移 | M | ★ |

### B4. 系统集成与后台

| Android | iOS | 差异/限制 | 量 | 风险 |
|---|---|---|---|---|
| 前台服务 `LocationShareService`（foregroundServiceType=location，LocationShareService.kt:345 startForeground） | `CLLocationManager` + Background Modes → Location updates；**无"常驻服务"概念** | 后台定位需"始终允许"授权；功耗与系统回收不可控；停更需显式 stop | L | ★★★ |
| AlarmManager 精确闹钟 + DozeHeartbeat（DozeHeartbeatScheduler.kt:79；`SCHEDULE_EXACT_ALARM`） | **无等价物**：`UNCalendarNotificationTrigger`（通知，不唤醒代码）；`BGProcessingTask` 只能"尽力" | 心跳/零点步数基线轮转精度从"精确"降为"近似" | M | ★★★ |
| BOOT_COMPLETED 自启（BootRecoveryReceiver） | **不可行**；仅"后台推送唤醒"或用户打开 App | 需改为 APNs 静默推送 + 前台校准 | S | ★★★ 不可行 |
| 电池优化白名单 `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | **不存在**；以"低电量模式"提示替代 | 体验差需产品说明 | S | ★★★ |
| WorkManager（3 个 Worker：GentleRoutine/HealthTelemetry/DozeHeartbeat） | **BGTaskScheduler**（`BGAppRefreshTask` 30s / `BGProcessingTask` 数分钟），需 `BGTaskSchedulerPermittedIdentifiers` | 无法保证执行频率；Suggestions/健康同步改为"打开 App 时补采 + 后台刷新尽力" | M | ★★★ |
| NotificationChannel + ongoing 通知（LiveUpdateNotificationManager.kt:5，含进度条/分段） | `UNNotificationCategory`；ongoing → **ActivityKit Live Activity**（锁屏 + 灵动岛，iOS16.1+） | 通知栏"常驻+可交互进度"在 iOS 只有 Live Activity；App 内无通知栏磁贴 | L | ★★ |
| QS Tile 三个（tile/LocationShareTileService 等，BIND_QUICK_SETTINGS_TILE） | **Control Center ControlWidget**（iOS18+）+ App Intents / 快捷指令 / 主屏小组件按钮 | 不是"下拉磁贴"；iOS 18 前无入口 | M | ★★ |
| Glance 桌面小组件 3 个（widget/ 1,758 行：Mini 2x2 / DualCity 4x2 / Dashboard 4x4） | **WidgetKit** `TimelineProvider`（`.systemSmall/.systemMedium/.systemLarge`）+ AppIntents 交互 | Widget 刷新有预算（~40 次/天）；实时位置/节拍类内容需 `Timeline` 策略 + Live Activity 补偿 | L | ★★ |
| 9 套桌面图标（core/icon/AppIconManager.kt:39 + manifest 9 个 activity-alias） | **CFBundleAlternateIcons** + `UIApplication.setAlternateIconName` | 可行；需把 9 套图打进 App（体积）；无法"安装第三方图标包"（InstalledAppIconCache 1,000+ 行依赖 `PackageManager` 读已安装 App 图标——iOS 完全不可行） | M | ★★ |
| App 内 APK 更新（AppUpdateChecker.kt:476 解析 GitHub Release .apk） | **不可行**（App Store 审核禁止自更新）；替代：App Store / TestFlight 外测，或"有新版本"跳转商店页 | 需删除整块更新安装链路，仅保留版本检查+商店跳转 | S | ★★★ 不可行 |
| Google Play / 侧载分发 | App Store / TestFlight / 企业 MDM | 合规与审核（本地网络、健康、麦克风、定位、后台）需逐项说明 | M | ★★ |
| 读取第三方播放状态（NowPlayingListenerService，NotificationListenerService，`core/activity` 389 行） | **不可行**：iOS 无通知监听；`MPNowPlayingInfoCenter` 只写不读 | 该"生活信号"能力删除或改为用户手动选择 | S | ★★★ 不可行 |

### B5. 健康 / 位置 / 信号

| Android | iOS | 差异/限制 | 量 | 风险 |
|---|---|---|---|---|
| Health Connect（HealthConnectBridge.kt:65/72；Steps/Sleep/HeartRate/BP/Exercise） | **HealthKit**：`HKHealthStore`、`HKQuantityType(.stepCount)`、`HKCategoryType(.sleepAnalysis)`、`HKQuantityType(.heartRate)`、`.bloodPressureSystolic/Diastolic`、`HKWorkoutType` | 需 HealthKit entitlement + 用途文案；权限粒度更细；后台投递用 `enableBackgroundDelivery` + HKObserverQuery | L | ★★ |
| 硬件计步 `Sensor.TYPE_STEP_COUNTER`（HardwareStepCounterEngine.kt:245，累计开机步数 + 零点基线） | **CMPedometer**（`queryPedometerData(from:to:)` 日累计）或 HealthKit stepCount | iOS 不需要"开机累计+零点轮转"这一套技巧，直接按时段查 | M | ★ |
| 活动识别 `ACTIVITY_RECOGNITION`（AndroidSystemPermissionChecker.kt:54） | **CMMotionActivityManager**（`startActivityUpdates`）+ `CMPedometer` | 需 `NSMotionUsageDescription`；历史仅 7 天 | M | ★ |
| 定位引擎：LocationManager + GnssStatus + 传感器融合（AdaptiveLocationEngine.kt:115，1,048 行）+ Kalman（LocationKalmanFilter.kt:433）+ 运动地理围栏（MotionGeofenceEngine.kt:810）+ 惯性（InertialMotionMonitor.kt:187） | **CoreLocation** `CLLocationManager`（`desiredAccuracy`、`distanceFilter`、`allowsBackgroundLocationUpdates`、`pausesLocationUpdatesAutomatically`、`showsBackgroundLocationIndicator`）+ CoreMotion（加速度/陀螺仪）；Kalman/围栏/降采样为纯数学，可逐行平移 | iOS 不暴露 GNSS 卫星状态（无 GnssStatus 等价）；后台更新频率由系统决定；围栏 `CLCircularRegion` 上限 20 个 | XL | ★★★ |
| Wi-Fi 感知 `ACCESS_WIFI_STATE`（WifiAnchorDetector.kt 526 行，SSID/BSSID 锚点） | **NEHotspotNetwork.fetchCurrent**（iOS14+，需定位授权）或 `CNCopyCurrentNetworkInfo`（受限） | BSSID 在 iOS 14+ 需"精确位置"授权且部分机型返回占位符；锚点精度下降 | M | ★★ |
| 网络状态 `ConnectivityManager` | **NWPathMonitor** | 同构 | S | ★ |
| 前台 App 使用统计 `PACKAGE_USAGE_STATS`（DeviceContextSyncManager 640 行） | **不可行**（无 API）；可用 `UIApplication` 前台时长 + ScreenTime API（需 FamilyControls 授权，仅限家长控制场景） | 功能需重设计 | M | ★★★ |

### B6. 安全与存储

| Android | iOS | 差异/限制 | 量 | 风险 |
|---|---|---|---|---|
| AndroidKeyStore AES-256-GCM（ResilientTokenVault.kt:115/165 KeyGenParameterSpec） | **Keychain** `kSecClassGenericPassword` + `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`；加密本体用 CryptoKit AES.GCM | 语义一致；`ThisDeviceOnly` 保证不进 iCloud 钥匙串 | S | ★ |
| `allowBackup=false` + `dataExtractionRules`/`backup_rules` | 文件/数据库目录设 `isExcludedFromBackup = true`（`URLResourceValues`）；Keychain 项天然可控 | 需对 Cache/Documents 分类，iCloud 备份排除清单化 | S | ★ |
| 设备绑定（deviceId / 安全随机） | `identifierForVendor` 或 Keychain 持久 UUID | 卸载重装 IDFV 变化 → 存 Keychain | S | ★ |
| 明文守卫 / 主机白名单（PrivateNetworkPolicy.kt:21） | ATS 例外 + 应用层同逻辑校验 | 见 B2 | S | ★ |
| ProGuard/R8 混淆 | Swift 无等价；可用 `-Osize` + 符号剥离 | 无功能影响 | S | ★ |

---
## C. 五大难点深挖

### C1. 实时"通话"：不是 WebRTC，是自研 PCM-over-WebSocket

**事实（已核实）**：依赖清单中**没有 WebRTC / FFmpeg / Agora / TRTC**（`app/build.gradle.kts`、`gradle/libs.versions.toml` 全表）。实现路径：

1. 采集：`AudioRecord`，`MediaRecorder.AudioSource.VOICE_COMMUNICATION`（失败回退 MIC），**16 kHz 单声道 PCM16**（`CAPTURE_SAMPLE_RATE = 16000`，FullDuplexAudioEngine.kt:1108），**40 ms/帧 = 640 样本**（:494）。
2. 回声/降噪：`AcousticEchoCanceler.create(audioSessionId)`（:705）+ `NoiseSuppressor`（:713）+ `AudioManager.MODE_IN_COMMUNICATION`（:416）。
3. 传输：OkHttp `WebSocket`（TogetherSocketClient.kt:215），**JSON 文本帧**，音频字段 `audio_base64`（:692），上行消息类型 `audio_utterance`（:959），可附相机 JPEG 快照（:961/982）。
4. 下行：`audio_base64` + `sample_rate`（默认 **24000**，:702）；裸 PCM 走 `AudioTrack` 流式（:997-1034，USAGE_VOICE_COMMUNICATION / CONTENT_TYPE_SPEECH），压缩音频走 `MediaPlayer`。
5. 交互：VAD / 按键说话（CallTalkMode）、**打断 barge-in**、`<tts>` 标签清洗、多轮转写、`call_idle` 心跳（默认 120 s）、`resume_token` 自动重连。
6. "视频"：**不是视频流**。CameraX `ImageAnalysis` 周期编码 **≤720p JPEG**（CallScreen.kt:1169-1175），按帧附加到 utterance，对端看到静态帧序列；前后置/手电筒/曝光/屏幕补光都是本地相机控制（:1105-1190）。

**iOS 等价实现**

| 环节 | 方案 |
|---|---|
| 音频会话 | `setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])` + `setActive(true)`；`.voiceChat` 自动启用 VoiceProcessingIO（系统 AEC/AGC/NS），通常优于 Android 的 AcousticEchoCanceler |
| 采集 | `inputNode.installTap(bufferSize:640, format: 16k mono)` → Int16 LE → Base64；硬件 48k 用 `AVAudioConverter` 重采样 |
| 播放 | 裸 PCM：`AVAudioPlayerNode.scheduleBuffer` + AVAudioConverter 24k→48k；压缩：`AVAudioPlayer` |
| 传输 | `URLSessionWebSocketTask`（.string 帧 + sendPing 心跳）；重连/resume_token 逻辑照搬 |
| 打断 | 播放节点 `stop()`/`reset()` 立即截断，比 Android 简单 |
| TTS 兜底 | `AVSpeechSynthesizer` + `AVSpeechSynthesisVoice(language:"zh-CN")` |
| 相机 | `AVCaptureSession` + AVCaptureVideoDataOutput → `CIContext.jpegRepresentation`（质量 0.6，长边 720） |
| 画中画 | 首选**不迁移视频 PiP**：用 `AVPictureInPictureVideoCallViewController`（iOS15+）承载自绘相机视图，或放弃 PiP 改用 **Live Activity** + 后台音频 |
| 锁屏/后台 | Background Mode **Audio** + 持续 .playAndRecord + MPNowPlayingInfoCenter 锁屏卡片。**注意**：iOS 只保证音频会话存活，WebSocket 可能被挂起 → 需服务端音频缓冲/长轮询兜底或切"语音消息"模式 |
| 系统电话集成 | 要"全屏来电/接听"须 **CallKit + PushKit(VoIP push)**：APNs VoIP 证书、PKPushRegistry、CXProvider.reportNewIncomingCall，审核严格 → 建议 P2，XL |

**结论**：音频链路 L（10-14 人日）；CallKit 集成 XL（+15-20 人日，含服务端 APNs）；总风险 ★★★ 但**比真 WebRTC App 低一档**——协议只是 JSON+Base64 PCM，无编解码协商、无 ICE/STUN/NAT 穿透。

### C2. 一起看：Media3 → AVPlayer，DASH 是唯一硬伤

**事实**：WatchTogetherScreen.kt:83/116/303 用 ExoPlayer + PlayerView；WatchMediaSourceHelper.kt:14 明确"Media3 DASH stream-merging"，:84/:97 服务端返回 video_url + audio_url 两路分轨时用 `MergingMediaSource` 客户端合并；同步态由 WS 下发 `WatchMediaStatePayload{paused, currentTimeSeconds, durationSeconds, source, playbackRate}`。

| Android | iOS | 说明 |
|---|---|---|
| ExoPlayer 播 mp4/HLS/DASH | `AVPlayer`：原生 **HLS(m3u8)/mp4/mov**；**不支持 MPEG-DASH、mkv、webm** | 直链 mp4/HLS 零成本；控制层自绘 |
| MergingMediaSource 双路合并 | **无等价物**。A(推荐)服务端合并输出 HLS；B 客户端 AVAssetResourceLoader 自研（XL，不推荐）；C 只取带音轨的 video URL | 移植前必须做服务端 source 分布尽调 |
| PlayerView | `AVPlayerViewController` 或自绘 AVPlayerLayer | 建议自绘控制层复刻 UI |
| 画中画按钮（:424） | `AVPictureInPictureController(playerLayer:)` + Background Audio + .playback | 原生支持，S-M |
| AudioFocus duck（AudioDuckingController.kt:475） | `.playback` + `.duckOthers`，结束 `setActive(false, options:.notifyOthersOnDeactivation)` | 语义一致 |
| 双端同步 seek/pause/rate | 纯业务：接收 payload → `seek(to:toleranceBefore: .zero)` / `rate` | 无平台差异 |
| 字幕/多音轨 | `AVMediaSelectionGroup` | 若服务端字幕需转 WebVTT |

**结论**：L（10-14 人日）；服务端可改 HLS 则风险降到 ★；必须客户端吃 DASH 则 XL ★★★。

### C3. 一起读：自写 EPUB 解析，iOS 侧成本低

**事实**：LocalBookImporter.kt:24 明确 `.txt`（UTF-8/GB18030/GBK 自动探测）与 `.epub`（:145 parseEpub、:153 ZipInputStream、:180 container.xml→OPF spine→XHTML 抽文本），自写约 150 行，**不依赖第三方 EPUB 库**；云端章节由服务端 `NovelProtocolParser.parseChapter` 下发（ReadTogetherViewModel.kt:363），客户端只渲染 paragraphs；阅读 UI 含章节抽屉、段落高亮、划词提问、TTS 朗读、无剧透双端同步。

**iOS 方案**：
1. .txt：`String(contentsOf:usedEncoding:)`；GB18030/GBK 用 `CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))` 解码（iOS 无 String.Encoding 常量，需 CF 桥）。
2. .epub：**推荐自写**（ZIPFoundation 解压 + 移植 OPF spine ≈200 行 Swift），因为本项目不需要 EPUB 排版（CSS/字体/fixed-layout），只要"章节→纯文本/段落数组"。**Readium Swift Toolkit** 仅在需要真实 EPUB 渲染时引入，带 SwiftUI 集成与包体成本，首版不建议。
3. 划词：`UITextView`（TextKit 2）+ `editMenu(for:)` 增加"问一问"菜单，`selectedRange` 映射段落索引。
4. 高亮/朗读：NSAttributedString + AVSpeechSynthesizer 逐段朗读，`willSpeakRangeOfSpeechString` 驱动高亮。

**结论**：M（8-11 人日），风险 ★★（编码探测与 EPUB 脏数据容错，均为纯逻辑，可用 XCTest 覆盖）。

### C4. 地图：WKWebView 基本可复用，三套自绘 Canvas 才是重写点

**事实（分层）**：
1. **主舞台是远程 WebGL2 页面**，由自托管网关 `/map/`（map_companion）提供：SafeWebViewResourceInterceptor.kt:29/84 做 `/map`→`/map/` 代理守卫、MIME 解析、HTML 入口重写；RetainedMapWebViewHost.kt 1,229 行是 Activity 级保留 WebView（预热、WebGL2 能力探测、`__MC_READY__`、渲染进程崩溃指数退避恢复 WebViewRendererRecoveryPolicy、PAUSE_WEBGL_JS/TRIM_GPU_CACHE_JS、Cookie 管理）。
2. **JS↔原生桥**：`addJavascriptInterface(jsBridge, CompanionAndroidBridge.INTERFACE_NAME)`（RetainedMapWebViewHost.kt:1216）；CompanionAndroidBridge.kt 暴露 **15 个 @JavascriptInterface 方法**（:258-389）：onMapReady、onViewChanged、onCoBuildEvent、onRoomUpdated、triggerHaptic、saveOrSharePostcard、savePostcardPng、openNativePrivacy、openNativeRadar、openNativeSubView、requestLocationSync、openQuickChat、openExternalNavigation 等；反向用 evaluateJavascript（:416/425/436）。
3. **三套原生 Canvas**：IndoorFloorplanCanvas.kt 1,151（2D 户型/3D dollhouse/voxel 体素三模式）、DualCityFallbackCanvas.kt 926（+DualCityTileMapMath 468 坐标数学 + DualCityTileLoader 180）、VirtualWorldMapCanvas.kt 681，加 MapTouchGestures.kt 327。

| 层 | iOS 方案 | 量 |
|---|---|---|
| WebView 宿主 | `WKWebView` + WKWebViewConfiguration（allowsInlineMediaPlayback、mediaTypesRequiringUserActionForPlayback=[]）；WebGL2 iOS15+ 可用；预热池/崩溃恢复用 `webViewWebContentProcessDidTerminate` | M(8-10) |
| JS 桥 | Web 端双通道 shim：Android 保持 @JavascriptInterface，iOS 走 `window.webkit.messageHandlers.companion.postMessage({method,args})`；原生侧 WKScriptMessageHandler 分发 15 方法；回调 `WKScriptMessageHandlerWithReply`（iOS14+）或 evaluateJavaScript | M(5-7，**含 Web 前端改动，跨团队依赖**） |
| 资源代理/守卫 | WKWebView 无 shouldInterceptRequest 等价物 → `WKURLSchemeHandler`（自定义 scheme）或服务端 CORS + `WKHTTPCookieStore` 注入鉴权 | M(3-5) |
| 3 套自绘 Canvas | SwiftUI Canvas/Path/GraphicsContext 重写；voxel 3D 与大量瓦片建议 Metal 或 SceneKit（室内 3D 可用 SceneKit/RealityKit 直接建楼层模型，反而省事） | L(8-12) |
| 手势/坐标数学 | MagnificationGesture/DragGesture 组合；DualCityTileMapMath/CoordinateSystemDetector/LocationKalmanFilter 为纯函数，逐行平移 | M(3-4) |

**结论**：M-L（18-25 人日）；WebView 路线保真度高、风险 ★★；真正风险是 **WKWebView 的 WebGL 内存与进程崩溃**（iOS 比 Android 更易 OOM kill，必须自动恢复）与 **Web 前端双通道改造**。

### C5. 小组件/磁贴/图标/更新 vs 后台常驻与健康位置

| Android 能力 | iOS 结论 | 依据/实现 |
|---|---|---|
| Glance 小组件 3 个（widget/ 1,758 行：Mini 2x2、DualCity 4x2、Dashboard 4x4，GlanceAppWidget + actionStartActivity/actionRunCallback） | **可行**，WidgetKit | TimelineProvider 提供 systemSmall/Medium/Large；刷新预算约 40 次/天；位置/心跳内容靠 Timeline 条目 + 打开 App 回填；按钮交互 `AppIntent`（iOS17） |
| 通知栏磁贴 3 个（tile/，TileService） | **替代**：iOS18 `ControlWidget`（控制中心）+ App Intents / 快捷指令 / 小组件按钮；iOS17 及以前**无下拉磁贴** | 需产品接受入口变化 |
| 9 套动态图标（core/icon/AppIconManager.kt:39 + manifest 9 个 activity-alias） | **可行**：`CFBundleAlternateIcons` + `UIApplication.setAlternateIconName` | 图标需全部打入 App；"读已安装 App 图标生成图标包"（InstalledAppIconCache 依赖 PackageManager）**不可行** |
| APK 内更新（AppUpdateChecker.kt:476 GitHub Release .apk） | **不可行** | 删除安装链路，改版本检查 + 跳 App Store；TestFlight 外测 |
| 开机自启/精确闹钟/Doze 心跳/电池白名单 | **全部不可行** | 替代：BGTaskScheduler（尽力）、本地通知、服务端推送、Live Activity |
| 前台定位服务 LocationShareService | **弱化替代**：CoreLocation 后台定位 + Background Modes | 需"始终允许"；无法保证频率，产品需重新定义"低功耗连续共享" |
| 通知监听（Now Playing） | **不可行** | 删除该生活信号源 |
| Health Connect → HealthKit | **可行** | 后台投递 enableBackgroundDelivery（步数/睡眠按小时批） |
| mDNS 局域网发现 | **可行**（Network.framework），需"本地网络"授权弹窗 | NSBonjourServices + NSLocalNetworkUsageDescription |
| 画中画 | **可行**（AVPictureInPictureController） | 一起看直接支持；通话侧降级见 C1 |

---

## D. 功能优先级建议

**P0 核心可用**（没有就不算能用；目标 8-10 周 / 2 人）——理由是"配对连上自建服务 + 主页陪伴 + 双人语音 + 文字/瞬间记录"构成最小闭环：
1. 配对与连接（扫码/手输/局域网发现/深链/网关鉴权/Keychain 令牌）——没有它 App 是空壳。
2. 主页 Home + 今日节奏/临场态（网关状态 + 本地缓存 + 通知权限）。
3. 实时通话（音频链路 + 转写 + TTS 兜底 + 相机快照帧），CallKit/PiP 先不做，后台用音频模式 + Live Activity 占位。
4. 时光：笔记 + 瞬间墙（Room→SwiftData，覆盖最日常写入路径）。
5. 设置骨架（隐私/定位/通知/健康开关 + 配对管理 + 主题图标基础项）——隐私合规是审核硬门槛。
6. 中英本地化 + 诊断/日志最小集。

**P1 完整体验**（补齐 Android 版约 80% 日常功能；再 8-10 周）：
1. 一起看（AVPlayer + HLS/直链 + 同步 + 后台音频 + PiP）——先做服务端 DASH 尽调。
2. 一起读（txt/epub 导入 + 云端章节 + 划词提问 + 朗读）。
3. 地图（WKWebView 主舞台 + JS 桥 + 隐私/地点/雷达子面板）；三套自绘 Canvas 中**先做室内 2D 户型**，voxel/虚拟世界后置。
4. 设置全量（20+ 分区、全局搜索、诊断面板、图标切换、通知实验室）。
5. 游戏大厅 + 网页房间（WKWebView 复用 + 18 款徽章 Canvas 重绘）。
6. 小组件 2 个（Mini + Dashboard，先不做 DualCity）。
7. 健康（HealthKit 步数/睡眠/心率）+ 前台补采。
8. 位置共享（前台 + 有限后台）+ 基础地理围栏。
9. 一起工作 Web 房间。

**P2 平台特化与不可行替代**（长期/需产品决策）：
1. CallKit + PushKit 系统级来电体验（XL，含服务端 APNs VoIP）。
2. Live Activity/灵动岛全套（通话中、一起看进度、位置共享态）。
3. Control Center 控件 + App Intents/快捷指令（替代 QS Tile）。
4. 9 套图标 + 主题引擎（AvatarDynamicThemeEngine 769 行）高保真迁移。
5. 后台常驻定位的 iOS 新语义（低功耗共享 + 服务端地理围栏补偿）。
6. 旅行 TravelStateMachine（1,328 行）与 LifeSignals 体系重设计（Now Playing 不可行）。
7. DualCity 小组件 + voxel 室内 3D（收益低、成本高，可砍）。

---

## E. 工作量估算（人日）

**假设**：1 名熟 SwiftUI/Swift Concurrency 的高级 iOS 工程师；SwiftUI + iOS 17 起；服务端与 Web 前端可小改（HLS 化、JS 桥双通道）；UI 按现有视觉 1:1 复刻（不含设计稿重做）；不含 App Store 审核等待、不含 QA 全量回归、不含任何 Android 侧改动。

| 模块 | 人日 | 依据 | 风险 |
|---|---|---|---|
| 工程骨架：App 容器/DI/主题/组件库/导航/本地化 | 12-16 | Compose→SwiftUI 全量重写，11 个共享组件 | ★ |
| 网络层 + 37 端点 + DTO（Codable） | 8-10 | GatewayApiClient 2,274 + GatewayModels 1,656 | ★ |
| 配对（扫码/深链/mDNS/局域网） | 7-9 | pairing 2,885 + LanMdnsDiscovery | ★★ |
| Home（含 4 个 sheet） | 10-13 | home 4,793 | ★ |
| 通话音频引擎 + CallScreen + 相机帧 | 14-18 | audio 2,255 + CallScreen 1,393 | ★★★ |
| 通话后台/锁屏/Live Activity 兜底 | 4-6 | 无 Android 对等物，新增 | ★★★ |
| 一起看（AVPlayer + 同步 + PiP + duck） | 10-14 | 取决于 DASH 尽调结论 | ★★★ |
| 一起读（txt/epub/划词/朗读） | 8-11 | read 1,356 + VM 872 + LocalBookImporter | ★★ |
| 一起工作 Web 房间 | 2-3 | 316 增强 + SafeWebView | ★ |
| 游戏大厅 + 房间 + 18 徽章 | 6-9 | games 3,386，WebView 复用 | ★★ |
| 地图：WKWebView 宿主 + JS 桥 + 资源代理 | 10-13 | RetainedMapWebViewHost 1,229 + Bridge 473 | ★★ |
| 地图：3 套自绘 Canvas + 坐标数学 | 8-12 | Indoor 1,151 + DualCity 926 + Virtual 681 | ★★ |
| 时光：笔记/纪念日/瞬间墙（含编辑器） | 10-13 | notebook 2,900 + moment 1,199 | ★ |
| 设置全量（20+ 分区 + 全局搜索 + 诊断） | 14-18 | settings 11,337 + search 3,099 | ★ |
| 健康（HealthKit + CMPedometer + 后台投递） | 7-9 | health 1,439 | ★★ |
| 定位引擎（CoreLocation + Kalman/围栏/降采样） | 14-18 | location 4,721 | ★★★ |
| 生活信号/活动/设备上下文 | 5-7 | signals 4,014 中可迁移部分 | ★★★ |
| 小组件 2-3 个（WidgetKit） | 6-8 | widget 1,758 | ★★ |
| 通知体系 + Live Activity | 4-6 | notifications 574 | ★★ |
| 安全（Keychain/备份排除/ATS/明文策略） | 3-4 | security 1,006 | ★ |
| 相机/相册/文件/分享等系统能力 | 4-6 | 多页面零散 | ★ |
| 单元测试平移（19.8k 行中的纯逻辑） | 6-8 | 数学/解析/状态机可直译 | ★ |
| 集成联调 + 上架合规（隐私清单/权限文案/ATS） | 6-8 | 新增 | ★★ |
| **合计** | **约 178-247 人日** | 中位 ≈ **210 人日 ≈ 9.5 人月** | — |

**排期**：单人 9-11 个月；2 人 5-6 个月；3 人（iOS 架构 + iOS UI + 服务端配合）4-5 个月。**前置尽调 3-5 人日强烈建议先做**：① 服务端 watch 的 source 是否含 DASH/分轨；② Web 地图页对 `window.CompanionAndroid` 的耦合点清单；③ 网关能否增加 APNs/推送通道；④ 是否接受 CallKit 与"后台定位弱化"的产品决策。

---

## 附录 A：不可行清单（需产品明确接受）

1. 开机自启、精确闹钟、电池优化白名单、前台服务常驻 → 无 iOS 等价物。
2. App 内 APK 自更新 → 仅保留版本检查 + 跳商店。
3. 通知监听读第三方播放状态 → 删除。
4. PACKAGE_USAGE_STATS 前台应用统计 → 删除或改 ScreenTime（受限）。
5. 读取已安装 App 图标生成图标包 → 删除。
6. 通知栏 QS Tile → Control Center 控件（iOS18+）或不提供。
7. 后台 WebSocket 长连接 → 服务端推送或重连兜底。

## 附录 B：证据索引（file:line）

- 清单/权限：`app/src/main/AndroidManifest.xml`（9 个 activity-alias、3 个 QS Tile、3 个 Glance Receiver、2 个 Service、4 个 Receiver、FileProvider）
- 依赖：`app/build.gradle.kts`（media3/camerax/zxing/coil/glance/health-connect/webkit；无 webrtc/ffmpeg）
- 导航：`ui/navigation/CompanionNavHost.kt:344-533`、`ui/navigation/AppDestination.kt:8-40`
- 通话：`core/audio/FullDuplexAudioEngine.kt:416,494,645,705,1007,1108`；`core/network/TogetherSocketClient.kt:215,551,692,959`；`feature/together/CallScreen.kt:715,1105,1169`；`MainActivity.kt:273`
- 一起看：`feature/together/WatchTogetherScreen.kt:83,116,303`；`core/audio/WatchMediaSourceHelper.kt:14,84,97`；`core/audio/AudioDuckingController.kt:475`
- 一起读：`core/audio/LocalBookImporter.kt:24,145,153,180`；`feature/together/ReadTogetherViewModel.kt:363`
- 地图：`feature/map/RetainedMapWebViewHost.kt:1216`；`feature/map/CompanionAndroidBridge.kt:258-389`；`core/network/SafeWebViewResourceInterceptor.kt:29`；`feature/map/MapStageScreen.kt:437,675,1407`
- 游戏：`feature/games/GamesViewModel.kt`（18 个 gameType + 回退）、`feature/games/GameRoomScreen.kt:272`、`feature/games/GameEmblemBadge.kt:30`
- 后台：`core/location/LocationShareService.kt:345`、`core/location/DozeHeartbeatScheduler.kt:79`、`core/health/HealthTelemetryWorker.kt:55`
- 健康：`core/health/HealthConnectBridge.kt:65,72`、`core/health/HardwareStepCounterEngine.kt:245`
- 定位：`core/location/AdaptiveLocationEngine.kt:115`、`core/location/LocationKalmanFilter.kt:433`、`core/signals/WifiAnchorDetector.kt`
- 安全：`core/security/ResilientTokenVault.kt:115,165`、`core/security/PrivateCleartextGuardInterceptor.kt:11`
- 小组件/图标/更新：`widget/CompanionMiniWidget.kt` 等 6 文件、`core/icon/AppIconManager.kt:39`、`core/network/AppUpdateChecker.kt:476`

> 本报告只做盘点与评估，未修改 `/tmp/companion_android` 任何文件。
