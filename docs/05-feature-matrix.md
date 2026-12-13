---
title: 05 功能矩阵（Android 对齐口径 · D7）
status: active
owner: 产品 / Lead
last_reviewed: 2026-12-10
related:
  - 02-code-map.md
  - 06-roadmap.md
  - spec/02-feature-and-platform-mapping.md
  - 07-decisions/README.md
---

# 05 功能矩阵

首页健康速览中的「查看完整健康页」直接进入健康摘要，返回仍在速览中；两个页面共用读取结果。每次打开速览都会重新读取，也可下拉刷新；刷新不会主动请求授权，重新读取期间隐藏旧指标与运动记录。

设置 → 阅读排版与护眼：不用进入房间，即可调整字号、行距、字体、纸纹、护眼和自动滚屏。四个阅读搜索结果直接打开同一表单。字号显示保留半点步进，纸纹按钮随动态字体换行。

设置 → 通话与影音：无需创建房间即可更改本机说话模式、播报语种和观影降音。三个搜索结果直接打开同一偏好页。

一起看最近媒体：含用户信息、查询参数或片段的直链可用于当次播放，但不会保存至最近记录；首次读取会清理旧记录。路径本身为不透明字符的链接无法据此识别。

一起看：用户可选择收到说话状态时将本机影片音量降到 30%，收到结束信号或退出时恢复。TTS 回退使用本机语音朗读，可被 stop_audio 中断。房间说话状态 12 秒未刷新时解除降音，本机仍在朗读则等朗读结束。服务端发来的完整非 PCM 音频片段由原生播放器在内存播放；下一段替换上一段，退出房间或断线即停止。裸 PCM 只触发降音，不播放。观影页展示最近 30 条自己和伙伴的点评（包括音频附带文字）；连接房间后可发送文字，发送失败保留草稿，不保存到本机历史。此版本已安装并启动于真机；尚未在真实房间验证连续点评是否被截断、实际听感与音量恢复。

**唯一用途**：回答「Android 有没有 / iOS 做到哪了 / 算不算完成 / 下一步做什么」。排序依据 = **D7（先 1:1 复刻 Android 已有功能，iOS 特色一律押后；[决策卡](../companion-ios-ledger-memory/decisions/D7.md)）**。

**判据（D7 口径）**：`完成` = Android 对应功能在 iOS 真机上可由用户完成同样的操作，并满足本行「完成判据」；只有代码/单测不算完成。状态枚举：`完成` / `进行中` / `未开始` / `等 V2 host` / `不可行` / `砍掉`。
**排序规则**：§1 = Android 有但 iOS 没有（**排最前**，含下一步里程碑）；§2 = 进行中/部分；§3 = 已完成；§4 = 等 V2 host（Android 有、7.5.7 无端点）；§5 = 押后（D7，iOS 特色）；§6 = Android 独有、iOS 不可行。`砍掉` 只允许用于 §6 不可行项，且需 ADR（D5 全功能必做）。
**优先级口径**：D7 之后不用 P0/P1/P2 表示交付顺序（那是 spec/02 的 Android 侧人日分组）；交付顺序唯一看 [06](06-roadmap.md) 的里程碑编号。

**数据来源**：Android 实现与行数取 [spec/02](spec/02-feature-and-platform-mapping.md) §A/§B 快照及本文历史行；端点事实取 [04](04-protocol.md)；iOS 现状取 [02](02-code-map.md) 与 202 条测试（[08](08-testing.md) §4）。Android 源码不在本仓库，文中路径为上游仓库相对路径。

## 0. 汇总

| 状态 | 条数 | 位置 |
|---|---|---|
| Android 有、iOS 没有（缺口） | 15 | §1 |
| 进行中 / 部分 | 7 | §2 |
| 已完成 | 5 | §3 |
| 等 V2 host | 3 | §4 |
| 押后（D7，iOS 特色） | 6 | §5 |
| Android 独有、iOS 不可行 | 6 | §6 |

> M12a（2026-12-07）交付地图宿主+13 方法桥骨架；M12b 第一批（2026-12-07）补明信片保存/分享、子面板容器、快捷聊天参数与 native→web 真实调用点，但面板数据源与真机对拍仍缺；M12c 已落室内 2D 原生画布（数据源已接 bootstrap/state 的 indoor_spaces，空数据显示中文空态）；M18（2026-12-07）完成三个面板的数据源取证与接线（隐私真数据、雷达/足迹三态如实标注），§1 #7 仍留本表等真机对拍。

## 1. Android 有、iOS 没有（排最前，按 D7 顺序）

| # | 功能 | Android 有无 / 实现证据 | iOS 现状 | 完成判据 | 下一步 |
|---|---|---|---|---|---|
| 1 | 其余 6 个棋种原生对局 + rematch | **有**：`games/`（3,386）、19 款、网页房间 `game_room`；7.5.7 原生支持 7 种（`gomoku`/`xiangqi`/`tictactoe`/`turtle_soup`/`pig_dice`/`draw_guess`/`blackjack`，vendor `companion_v2/games/models.py`） | **已完成（M7）**：井字棋 + 五子棋/骰子/21 点/海龟汤/你画我猜共 6 种可原生玩，结算与「再来一局」齐全；xiangqi 因 Pikafish 依赖不做，入口置灰 | 5 种新棋种在 App 内完成一局且结算正确；rematch 同步换新 ticket | **M7 已完成** |
| 2 | 设置页（骨架/全量/全局搜索/诊断） | **有**：SettingsScreen（2,595）+ `settings/`（11,337）+ SettingSearchRegistry（1,570）+ DiagnosticsSheet（415） | 未开始（仅 `Settings/GatewayConfig.swift` 存网关配置） | Android 设置清单在 iOS 逐项可找到并可改（隐私/通知/配对管理/主题基础项）；重启仍生效；权限拒绝路径完整 | **M9 主链已落地（部分交付）**：4 分区卡 + CONNECTION/APPEARANCE/PRIVACY_ABOUT 基础项 + LIFE_HEALTH 逐项真实状态（M49：健康只读摘要/投递开关/位置共享可设置，音乐=平台不支持，日常问候与出行=缺 V2 端点，健康上报端点 /health/snapshot 需插件侧开通）；全局搜索/图标定制/通知实验室等见 §7 T10。**M15b（2026-12-07）**：设置内搜索与深链已交付并复核（373/33）—— 73 条索引、五层打分照 Android、未移植项标「未移植」不可点、两段式滚动定位 + 1.2s 高亮；深链只到整页级（`companion://settings`，Android 亦无条目级路由）；**M20（2026-12-07）补齐 Android L2 拼音层（全拼/首字母/汉字+拼音混合）与 L3 大白话同义簇（13 簇）**，索引 73→75 条（补 M19「桌面图标」「主题」子页条目，锚点 `appearance.appIcon`/`appearance.themePresets`）；测试 756 条 / 74 套件（M31 局域网自动发现 +26/+1；M30 一起工作 Web 视觉增强 +20/+2；M29 地图与位置 +23/+2；M28 设置与主题 +25/+5；M24 tint 统一 +7/+1；M23a 健康只读 +20/+1）。**M24（2026-12-07）**：主题 tint 收敛为单一决策点 `CompanionThemeEngine.resolve(preference:isDark:)`（上游 BotanicalPalette.kt:327-344），`RootView` 全局 tint 改由 `ThemePreference` 驱动、不再读 M9 `AccentPalette`；7 套静态色板 8 槽逐字对齐上游硬编码（jade onPrimary/border = `#FFFFFF`/`#CBE0D3`、`#092016`/`#2D5947`）；头像动态无种子回落 jade 只在决策点内判断一次。**M22（2026-12-07）**：跨页页面入口 14 / 全局动作 14 / 小游戏入口 19 已全部进索引并按上游 bucket 归属（设置 89 = 75+14 跨页；功能与游戏 33 = 14 全局+19 小游戏），App 侧按四桶筛选 + 按区段分组/徽标；iOS 无条目级可达路由，47 条全部 `.notLinked` 禁用并逐条写明原因。**M46（2026-12-10）**：条目级跳转接线——47 条里 15 条接真实目标（6 个首页功能页 + 设置内健康数据子页 + 首页纪念日/常用地点面板 + 本机可玩 6 棋种 → 游戏大厅），32 条目标页仍不存在保留 `.notLinked` 并逐条中文原因；目标标识由 `SettingsSearchDestination.targetIdentifier` 稳定导出（不随文案漂移），跨页/子页复用既有 `AppRouter` 与 `NavigationStack`。仍缺：通话页说话模式/播报语种、一起看自动降音、位置隐私面板/隐身、手记与时刻、桌面磁贴/接力（这些目标页本身未实现）；一起读的排版/纸纹/护眼/滚屏已由 **M48（2026-12-10）** 在读者页内补齐（工具栏 sheet，设置搜索里 3 条 reader 条目仍 `.notLinked`，因为入口不是独立页）；「清空云端位置」能力已于 2026-12-10 接到位置共享页（见 §1 #12），但设置搜索里该条目仍是 `.notLinked`（未做条目级跳转，不冒充可达）。**M47（2026-12-10）**：诊断 Sheet 增「导出诊断包（JSON）→ 系统分享」与「崩溃记录查看/清除」——脱敏/文本格式/6000 字截断/环形缓冲全部复用 Kit M45 实现，崩溃记录落 `Application Support/CompanionDiagnostics`（不写 UserDefaults），生成/写盘失败给中文提示不崩；**仅 `xcodebuild` 构建通过，导出与分享面板未跑模拟器/真机交互验证** |
| 3 | 实时通话（音频，含转写/TTS） | **有**：CallScreen（1,393）+ FullDuplexAudioEngine（1,120）（[spec/02](spec/02-feature-and-platform-mapping.md) C1） | **已修真机闪退（2026-12-10）**：定位并根除真机日志 `AVAE_CheckNodeHasEngine()` 闪退（`CallAudioEngine.stopPlayback()` 在未 attach/未启动时调用 `player.play()`）；补齐启动前异步麦克风权限检查、硬件采样率校验、标准 Float32 播放重采样与扬声器/听筒路由切换；待真机复测 30 分钟/切网/互通 | 真机连续通话 30 分钟不崩；Wi-Fi↔蜂窝切换恢复；与 Android 互通 | 真机复测通话稳定性与扬声器切换 |
| 4 | 一起看（同步播放） | **有**：WatchTogetherScreen（830）+ Media3 | **已接 B 站解析与原生双轨 DASH（2026-12-10）**：`WatchMediaSourceInput` 对齐「我会陪你刷视频」支持 B 站分享文案/链接/`b23.tv`/裸 BV 与 av 号提取 → 房间 WS `resolve_media` 交由服务端解析并同步元数据/清晰度/字幕 → 收到 `media_ready` 自动解析 `/media/{token}` 与 `/media/{token}/audio`，原生主视频 `AVPlayer` + 辅助音轨 `AVPlayer` 双轨同步播放（含 0.15s 音画校时与观影降音联动）；保留 MP4/HLS 直链与 PiP/全屏 | 两端播放进度误差 <2s；B 站链接解析与音画同步播放 | 真机实测 B 站解析播放与双端对拍 |
| 5 | 一起读（txt/epub/划词/朗读） | **有**：ReadTogetherScreen（1,356）+ LocalBookImporter（260） | **App 层已落地（M11b/M11d）**：`ReadTogetherModel/View` 用 `.fileImporter`（UIDocumentPicker，接受 txt/markdown/epub）→ `TogetherBookImporter` 按扩展名分派：txt/markdown 走 `LocalBookImporter` 切章/切段，**epub 走零依赖 `EPUBBook`（M11d 接入，章节复用 `ImportedChapter`）**；解析失败展示 `EPUBError.userMessage` 中文文案（「暂不支持」与「文件损坏」分开）；翻章 `novel_chapter_request`、进度 `novel_progress`（800ms 去抖）、远端 `novel_state` 用 `ReadSyncMachine` 跟随；**M48（2026-12-10）阅读体验补齐**：字号 14–24（步进 1.5）/ 行距三档 / 字体样式三档 / 4 套护眼纸纹 / 护眼暖光滤镜 / 自动滚屏，全部走本机 UserDefaults（`companion.reader.settings.v1`，非敏感偏好），设置入口在读者页工具栏 sheet；**未真机验**（仅 `xcodebuild` BUILD SUCCEEDED）；上游「音量键翻页」因 iOS 无公开音量键事件 API 未实现，不伪造开关 | 导入 txt/markdown/epub（epub 以 OPF spine 切章，`META-INF/encryption.xml` 即报加密）；章节/进度双端同步（模拟器构建通过，无真机对拍） | 后续：真机双端对拍 |
| 6 | 一起工作 Web 房间 | **有**：TogetherHubViewModel 建房 + `CompanionNavHost.kt:635` SafeWebView；WorkRoomWebEnhancer（316） | **已修 iOS 布局错位（2026-12-10）**：移除 `WorkRoomWebView` 的 `.ignoresSafeArea(edges: .bottom)` 防底栏压入 Home 条，设置 `contentInsetAdjustmentBehavior = .never`，在 `documentEnd` 与 `didFinish` 注入 `#companion-ios-work-layout-fix`（统一 `border-box`、`.topbar` 取消 sticky 改 relative 防遮挡、`.work-overview/.work-conversation` 防 flex 压缩重叠、`.message-composer` 提层不透底、深浅色切换实时重注） | 工作房间 Web 页在真机排版不重叠、不裁切 | 真机复测工作间排版与输入法弹起 |
| 7 | 地图主舞台（WKWebView + JS 桥 + 子面板） | **有**：MapStageScreen（1,567）+ RetainedMapWebViewHost（1,229）+ CompanionAndroidBridge（473） | **已补「陪伴地图」双模式联动（2026-12-10）**：查明 7.5.9 主网关 6322 未实现 CEP `register_gateway_extension` 致 `/map` 404；新增 `MapConnectionMode.standalone` 直连 `astrbot_plugin_map_companion`（`X-Map-Companion-Token` 存 Keychain + `/api/bootstrap`/`/api/state`），页面 404 时给出直达「配置陪伴地图联动」表单，并配套本机统一反代 `Scripts/companion-frp-proxy.py` 自动把 `/map/*` 挂载到 18768 | 主舞台可开（网关挂载或独立陪伴地图联动均可）；子面板可用；WebKit 进程崩溃可恢复 | 真机实测陪伴地图加载与 frp 统一反代 |
| 8 | 地图室内 2D 自绘 Canvas | **有**：IndoorFloorplanCanvas（1,151） | **已交付（M12c 首版 2026-12-07 + 真实数据源批次）**：CompanionKit/Map/IndoorFloorplan.swift 纯几何/布局（空间/楼层/房间解析、命中测试、像素变换、门洞半径、地板色板，11 条单测）+ CompanionApp/Map/IndoorFloorplanView.swift SwiftUI Canvas（地板纹理/墙线/房间标签/兜底家具/点选详情）；**数据源已接入**：`GET /map/api/bootstrap` 与 `GET /map/api/state` 的复数 `indoor_spaces` 由 `CompanionKit/Map/IndoorSpaceModels.swift` 解析、`CompanionApp/Map/MapStageModel.swift:158-181`（`loadIndoorSpaces()`）灌入画布；拿不到数据显示中文空态、不伪造房间；M49 地图「室内空间」子面板直接列出真实空间/楼层/房间并可点进画布。脱敏 fixture 现仅用于单测与调试画布（`IndoorFloorplan.swift:329`），不再驱动 UI | 同一份室内数据在 iOS Canvas 渲染一致，可交互 | **M12** |
| 9 | 小组件（Glance → WidgetKit） | **有**：Glance 3 个（1,758） | **已实现（M9b + M9d，ADR-0005）**：`CompanionWidget` WidgetKit 扩展（`.systemSmall`/`.systemMedium`/`.systemLarge` 三尺寸共用同一份快照，Timeline 30 分钟，整块 `widgetURL` = `companion://home`），数据走 App Group `group.com.companion.space` 的脱敏只读快照（配对状态 + 最近更新 + **最近更新的常用地点名**，只写名称不含坐标）；App 侧 /status 成功后发布、常用地点增删改成功且 reload 成功后刷新 `place_name`、退出配对清空；**M9d（2026-12-10）**已补三尺寸与点按回首页（`companion://home` 深链，未配对也直接回根页，未知目标仍走中文降级）；**缺口**：Android 的 3 个部件（Mini/Dashboard/DualCity）未一一对应、纪念日已接本机 `anniversaries` 表（v3 迁移 + DAO + 首页编辑面板，`anniversary_title`/`anniversary_date_iso` 显示真实「还有 N 天」，无数据/非法日期回中性空态，不造假）、真机未验 | 桌面可添加 small/medium/large 三种尺寸并随 App 刷新；点按回 App 首页 | **M9b 最小切片 + M9d 多尺寸/深链已交付**；后续：真机验 App Group 与深链点按 |
| 10 | 通知体系 | **有**：LiveUpdateNotificationManager（574）+ 本地通知调试页（454） | **能力与开关已交付（M13a，2026-12-07）**：授权申请/拒绝态去系统设置/开关/自检；纯逻辑（权限决策、同 key 替换、延时裁剪、64 条待处理上限）在 `CompanionKit/System/CompanionNotification.swift`（12 条单测）；事件桥只接首页 `/status` 连接状态（M13a）。**M16a（2026-12-07，381/33 复核）**：通话接通投递、结束/对端挂断/恢复失败撤销已接（`CallModel` 4 处，文案照 Android 逐字）；一起看触发点不在写域、旅途/位置无数据源，已标注未接 | 本地通知可触达；Android 通知开关对应项存在；权限拒绝路径完整；真实业务触发点接入（通话✓ / 一起看未接） | **M16a 已接通话联动**；**M25 已接一起看开始/结束（WatchTogetherViewModel.kt:257-264 投递 / :424 撤销，同一套事件模型）**；**M13-③（2026-12-10）**：App 前台 `UNUserNotificationCenterDelegate.willPresent` 已补（banner/list/sound；全仓无「前台不打扰」既有策略可尊重，未新增权限/Info.plist/entitlements）；真机权限/投递/前台 banner 验证仍待 |
| 11 | 健康（步数/睡眠/心率） | **有**：Health Connect（health 1,439） | **M23a 已落地 iOS 本地只读**（HealthKit 读取 + 摘要卡片；入口 设置→生活与健康感知） | 四项 P0（睡眠/静息心率/HRV/运动）+ 可选步数/能量；权限三态不崩；真机授权弹窗与 entitlement 未验 | **M23a 只读已落地；M34 已接 App 前台触发（30 分钟节流）+ 文件待发快照**：端点 /health/snapshot 在 7.5.7 未开通 → 只本机留存（M49 文案：需插件侧开通，当前版本不发送）；**2026-12-10 追加 App 内投递开关（默认开，可关）并解锁付费开发者 HealthKit entitlement**：关闭=只本机读取展示、不再投递，已排队快照丢弃；`CompanionApp.entitlements` 已启用 `com.apple.developer.healthkit = true`（ADR-0004 §9） |
| 12 | 位置共享（前台 + 有限后台） | **有**：AdaptiveLocationEngine（1,048）+ LocationShareService（518） | **已交付（M17，2026-12-07，406/34）**：纯逻辑 `CompanionKit/System/LocationSharePolicy.swift`（三档采样 15s/10m·60s/35m·600s/150m、上传闸门 首帧/位移≥35m+冷却15s/间隔≥120s/档位变化、重复帧 2s/2m/精度改善5m、停止条件、上报体）；App 层 `System/LocationShareController.swift` 用 CoreLocation 持续更新 + 既有 `GatewayClient.location()` 上报 POST /location；开关持久化、权限三态中文文案、退出配对即停 | 前台共享可见；后台有限共享有明确文案与状态提示 | **M17**：前台共享+上报已接；后台定位**已声明并接线**：`CompanionApp/Info.plist:138-142` 的 `UIBackgroundModes` 含 `location`、`:132-133` 有 Always 用途文案；`System/LocationShareController.swift:254` 请求 Always、`:353` 调 `GatewayClient.location()` 上报 POST /location。**后台实际放行与续航待真机验**（当前真机只验到安装+启动无崩溃）。**2026-12-10 清空云端位置（隐藏行踪）已接**：位置共享页「清空云端位置」卡 → `.confirmationDialog` 二次确认 → `LocationShareController.revokeCloudLocation()` 调既有 `GatewayClient.locationRevoke()`（POST /location/revoke）→ **无论成功失败都**走既有 `stop(reason: .userTurnedOff)` 停本机上报（与关闭开关同一条，不留第二个开关）→ 结论文案：仅回执 `revoked == true` 说「服务端已确认清空」，`false` 说「未清空」，缺字段说「已请求清空，以服务端回执为准」，失败给中文原因 + 「云端状态未知」；判定纯函数在 `CompanionKit/System/LocationRevokePolicy.swift`（+1 条单测 / 0 新套件，1130 条 / 126 套件）。**未真机验**：二次确认、真实服务端撤销链路、停止后不再上传 |
| 13 | 关于页 | **有**：AboutScreen（1,101）+ AppUpdateChecker | **页面已交付（M13a，2026-12-07）**：版本/build 取自 Bundle、上游署名与许可（Android MIT；服务端插件 AGPL-3.0 且本仓库不分发）、零第三方依赖；更新检查纯逻辑就绪（GitHub Releases 解码 + 语义化版本，9 条单测）但**更新源显式未配置**（零 commit/无远端），UI 标「更新源未配置（待发布后填写）」，不发网络请求 | 版本/开源许可/隐私声明/更新检查可用 | **M13 续**：发布后填 `AppUpdateSource` 坐标 + 真机走查 |
| 14 | 图标切换（9 套）+ 主题引擎 | **有**：AppIconManager（767）+ AvatarDynamicThemeEngine（769） | **已落地（M13b 实现，M19 收口复核）**：`CompanionKit/System/AppIconCatalog.swift`（9 预设 = 1 主 + 8 备用，名称/色板逐字照搬；M19 追加 `AppIconSwitchCoordinator` 名称校验/当前值解析/不可用回退/中文文案）、`CompanionThemeEngine.swift`（sRGB↔OKLab/OKLCH、8 套主题色板）；App 侧 `SettingsView` APPEARANCE 分区已挂 `AppIconSettingsView` / `ThemeSettingsView`（`NavigationLink`），切换走 `UIApplication.setAlternateIconName`。**差异**：29 语义色/圆角/字体 token 属 `docs/03` DesignSystem 层（§9），本轮只落 accent 四槽色板，未重构 DesignSystem | 9 套图标可切换；主题色与 Android 同一套 token 对齐 | **M19 已收口**：`Info.plist` 8 个 alternate 与 `AppIconCatalog` 常量逐一对应；新增 12 条纯逻辑单测（`AppIconSwitch.Tests.swift`）；主题全局生效仍走 M9 `SettingsModel.accentColor`（RootView tint），`ThemeSettingsView` 预览为页内 tint —— 32 语义色全量对齐押后 M9b；**M21（2026-12-07）**已补 29 语义色槽 / 5 圆角 / 12 字号 token 全量（`CompanionKit/DesignSystem/DesignTokens.swift` + `CompanionApp/Shared/DesignTokens.swift`），设置→主题预设页真实渲染引用（470/43） |
| 15 | 双城/虚拟世界 Canvas + DualCity 小组件 | **有**：DualCity（926）+ Virtual（681）+ DualCity 小组件 | 未开始（成本高收益低） | 同源数据可渲染；按 [06](06-roadmap.md) R3 评估是否后置（D7 不豁免，但排最后） | **M13 后** |

## 2. 进行中 / 部分

| 功能 | Android 证据 | iOS 现状 | 缺口 | 下一步 |
|---|---|---|---|---|
| 配对（手输/二维码/mDNS/深链） | `feature/pairing/`（2,885）、图码扫描 1,021、LanMdnsDiscovery | **全链路已打通（M1/M31/M51/M52）**：手输配对 + mDNS 局域网自动发现 + 页内二维码扫描/粘贴 + 系统深链（`companion://pair?...&v=2` 走 7.5.10+ `POST /auth/qr-redeem` 并带 `platform="ios"`，`companion://setup?...` 走统一反代 `POST /pair`）+ 多候选地址顺序预检与双线路落盘 | 真机实测陪伴小屋扫码与 30 天 refresh 续签 | 真机扫码实测（当前 1254 条 / 144 套件全绿） |
| 陪伴首页 | HomeScreen（1,587）+ HomeViewModel（776）+ 4 个 sheet | 连接态/协议代际/网关版本/延迟/游戏卡/已配对设备/capabilities 已接线；**M27（2026-12-07）**：A6 快捷入口行（5 信号：健康速览 + 常用地点已接线，M32 补线后常用地点点开即达 M29 面板；纪念日（P1）与位置隐私透明预览（M49，接本机 M17 运行态）已接线，仅旅途计划 notWired 并写清缺 /travel/* V2 端点）、A7 今日节奏卡（iOS 仅电量/音频路由可读，空态折叠）、A8 临场脉冲（呼吸 2200ms，纪念日已接本机 v3 `anniversaries`：取下一次最近一条显示「距离『标题』还有 N 天」/当天「就是今天」，无数据或非法日期回落既有中性文案）、A9 健康速览 sheet（步数/睡眠/静息心率/血压 + 最近运动；无 entitlement 中文降级）已接线；756 条测试 / 74 套件绿 | 旅行计划 sheet（**M35 客户端已接**：`/travel/plan` 服务端无此路由 ⇒ 本机行程降级、`savedLocalOnly` 不冒充已同步）、纪念日本地库、隐私面板 | 客户端已接（M35）；真机与「新版服务端有端点」联调待办 |
| 鉴权 / Keychain / 连接状态机 | `ResilientTokenVault`、`AuthRepositoryImpl` | Keychain（`AfterFirstUnlockThisDeviceOnly`）+ 401 单飞刷新完成（P1/M1）；**2026-12-10 接 `AUTH_EXPIRED` 终态到 App 层**：Kit `AuthExpiryPresentation` 判定 + 中文文案（逐字 `AuthExpiryReason.userMessage`）→ 全 App 顶部横幅 + 「重新配对」（清 Keychain 回配对页）；**已接全量网络入口**（首页 `/status` + 游戏大厅/原生棋盘/地图主舞台/通话/工作房间/一起读/位置共享/设置诊断，经 `AppRouter.current?.reportIfAuthExpired(error)` 上报；未真机验） | 连接状态机 UI（8 态仍无独立页面）；真机 token 过期/撤销全链路未验 | 连接状态机 UI；真机验 token 过期/撤销全链路 |
| 网络层全量（V1 组 + 37 端点 + DTO） | GatewayApiClient（2,274）+ GatewayModels（1,656） | 已接读 4（health/pair/refresh/status）+ 写 13；V2-only 404/405 降级就绪；401 终态展示已接 App 层（见上一行「鉴权」） | 其余 V1 代理/媒体/工作房间/小说等端点与 DTO | M11/M12 |
| 工程骨架（DI/导航/主题/组件库/本地化） | `di/*`、`ui/navigation`（1 Activity + 15 目的地）、`ui/theme` | App 层仅 Pairing/Home/Game/Settings/Shared；未拆五层；DesignSystem 未建 | 五层拆分、DesignSystem、本地化 | M9 前 |
| 本地库 10 表 + 迁移（**2026-12-10 游戏手记草稿迁入后实测：3/10 已建**） | Room v5（[spec/01](spec/01-protocol-and-data.md) §5） | 系统 SQLite3 + 自研 `StoreMigrator`（v1 建 saved_places + name/updated_at 索引、v2 UPDATE 归一化、v3 建 anniversaries + updated_at/target_date_iso 索引、v4 建 diary_entries 16 列 + created_at_ms/updated_at_ms 索引）；`SQLiteSavedPlaceRepository` / `SQLiteAnniversaryRepository` / `SQLiteDiaryEntryRepository` 真 upsert，常用地点面板、纪念日面板/小组件、游戏手记草稿已接库。**v4 起 `diary_entries` 已建**（[ADR-0006](07-decisions/ADR-0006-game-diary-drafts-into-sqlite.md)）：游戏手记草稿从单 JSON 文件迁入、16 列对齐上游 Room v5，`GameDiaryDraft` → `title`/`content`/`created_at_ms`/`updated_at_ms`，`gameType`/`outcome`/本机草稿 id 走 `tags_csv` 的 `game:`/`outcome:`/`draft:` 段，`author_role="user"`、`is_draft=1`、`synced_at_ms`/`sync_moment_id` 为 NULL（V2 `/moment` 手记编辑页接同一张表）。**其余 7 张表无本机读写方，按「不建死表」未建**：location_trail（今日足迹只读服务端 `user_live_context.user_trail`，`MapPanelSources.swift:128`）、game_stats（无本机战绩类型/视图）、watch_resume（无本机续播）、local_books（一起读本地书只内存导入，无书架/续读持久化）、moment_history（无 `/moment` 写路径）、geofence_events（M13 围栏未做）、pending_travel_events（`/travel/event` 无调用方） | 其余 7 表**随对应功能切片**再建并同批补 DAO + 迁移测试：轨迹→M13 位置共享离线缓冲；战绩/续播/书架→游戏大厅/一起看/一起读本地续读；围栏事件→M13；出行事件→V2 host 提供 `/travel/event` 后；V2 `/moment` 手记编辑页复用已建 `diary_entries`（`is_draft=0`、`tags_csv` 不带游戏段） | M8 前置；M9 起需要；实现选型见 [ADR-0003](07-decisions/ADR-0003-sqlite3-instead-of-grdb.md)、[ADR-0006](07-decisions/ADR-0006-game-diary-drafts-into-sqlite.md) |
| ATS / 明文白名单 / 本地网络授权 | `PrivateNetworkPolicy` + manifest | Info.plist 无 ATS 例外（`NSAllowsArbitraryLoads` = 0）；本地网络用途描述已加（M1） | 真实主机确定后按主机精确放行 | M1 尾项 |

## 3. 已完成

| 里程碑 | 功能 | Android 对照 | 达成的判据与证据 | 代码位置 |
|---|---|---|---|---|
| UGC-1.2 | App Store Guideline 1.2 内容治理四件套（举报 / 屏蔽 / 条款同意 / 治理声明） | 无对应（审核追加项；服务端无举报端点） | ① 举报入口：通话「举报此内容」+ 地图子面板「安全与治理」，系统 `confirmationDialog`；② 本机屏蔽名单过滤通话字幕与本地通知，文案写「本机屏蔽，不是服务端封禁」；③ 配对页首次进入须同意社区准则，未同意禁用配对按钮；④ 关于页「内容治理（UGC）」如实声明模型生成与「本机处理，未接入服务端审核」；纯逻辑 `Moderation.Tests.swift` 24 条 / 5 套件（枚举归一/去重幂等/名单增删过滤/空非法输入） | `CompanionKit/Sources/CompanionKit/Moderation/`（3 文件）、`CompanionApp/Shared/ModerationStore.swift`、`CallView`、`MapPanels`、`PairingView`、`AboutView` |
| P1 | 网络层（V1 读端点 + 降级 + outbox） | GatewayApiClient 读写路径 | 32 条网络层测试；404/405 分层；幂等键重试复用；离线重放 | `CompanionKit/Sources/CompanionKit/Network/`（[02](02-code-map.md) §1.1） |
| M1 | 配对主链（手输 + 配对码 + Keychain） | `feature/pairing/` 手输路径 | 真机配对成功；杀进程重启仍在登录态 | `CompanionApp/Pairing/`、`Security/KeychainTokenStore.swift` |
| M2 | 写路径 13 端点 + 离线幂等 | Android 对应写操作（设备/位置/遥测/房间） | 13 端点测试 + 离线 20 条按序重放；同 `request_id` 复用 | [04](04-protocol.md) §3.3、`WritePath.Tests.swift` |
| M3 | 游戏大厅（建房/邀请/房间码/加入恢复） | `tab_games` 大厅与建房 | 真机（/status 游戏清单 → 建房 → 邀请链接/房间码 → 加入/恢复）；D8 对齐上游：进大厅只读 /status、点「创建房间」才发一次 /game/room/create（无预热/无缓存）；建房中只显示普通加载态；90s 长请求不变；实测 /status 0.045s、建房热态 0.16–0.24s，进程内首次 tictactoe 11.50s、turtle_soup 12.35s（服务端一次性加载/LLM 出题） | `CompanionApp/Game/GameLobby*`、`GameRoomLink.swift` |
| M4/M5 | 原生井字棋（state 轮询 + action 落子 + 头像/轮次/结算） | `game_room` 网页棋盘展示 | 真机可落子、胜负/平局正确；头像相对路径解析；首建不再误报「地址不可达」 | `NativeGameBoardModel/View`、`NativeGameClient`、`TransportRetry` |

## 4. 等 V2 host（Android 有、7.5.7 无端点 → 记阻塞，不绕开）

| 功能 | Android 证据 | 缺的端点（[04](04-protocol.md) §3.2） | iOS 现状 | 解禁判据 |
|---|---|---|---|---|
| 手记 / 瞬间 / 纪念日 | NotebookScreen（1,029）+ NoteEditor（791/VM 415）+ MomentSnapSheet（620） | `POST /moment`（另有本地纪念日逻辑） | 未开始；outbox 落 `.unsupported` 不重试；能力位标不支持 | 服务端升级 V2 host 或提供等价端点 → 写 ADR → 同步 [04](04-protocol.md)/本表 |
| 旅行 | TravelStateMachine（1,328）+ TravelPlanSheet（724） | `/travel/event`、`/travel/plan` | 未开始 | 同上 |
| 生活信号 | `core/signals`（4,014，可迁移子集） | `POST /device/life-signals` | 未开始；不可迁移的信号源见 §6 | 同上 |

> 三条都**不是砍掉**：D7 要求「缺 V2 端点的功能记录为等 V2 host，而不是绕开」；D5 要求全功能。它们既不算完成，也不从范围删除。

## 5. 押后（D7，iOS 特色）

以下项 Android 没有（或只有不等价形态），按 D7 一律押后到复刻完成之后；不得用它们替代 §1 的复刻项。

| 项 | Android 有无 | 押后理由（D7） | 解禁条件 |
|---|---|---|---|
| 动效/触感/视觉精修（超出 Android 已有视觉） | 无对等项 | D7 点名「动画打磨」押后 | [06](06-roadmap.md) M14 后且 §1 清零 |
| 灵动岛 / 锁屏 Live Activity 形态 | 无（Android 是通知与悬浮窗） | iOS 独占形态，D7 点名「动态岛」押后 | 同上；通话先对齐 Android 行为 |
| 语音播报 / 个性音色（iOS 独占部分） | Android 有 TTS，但形态不同 | D7 点名「语音播报」押后 | 同上 |
| 自定义主题 / 生成式图标（超出 Android 9 套复刻） | 9 套图标与主题引擎属可复刻；生成式属 iOS 特色 | D7 点名「自定义主题」押后 | 同上 |
| CallKit + PushKit 系统来电 | 无对等项 | 需服务端 APNs VoIP，XL；iOS 系统形态 | 复刻完成后按需，先出 ADR |
| Control Center 控件 / App Intents | Android 是 QS 磁贴（`tile/` 338） | iOS 独有入口形态；QS 磁贴本身 iOS 无等价 API | 复刻完成后按需 |

## 6. Android 独有、iOS 不可行（不是砍掉，是做不了）

| Android 能力 | iOS 结论 | 依据 |
|---|---|---|
| 开机自启 / 精确闹钟 / Doze 心跳 / 电池白名单 | 不可行 | 无等价 API；BGTask 只能「尽力」 |
| App 内 APK 自更新 | 不可行 | 审核禁止；只保留版本检查 + 跳商店 |
| 读取第三方播放状态（NotificationListener） | 不可行 | iOS 无通知监听 |
| `PACKAGE_USAGE_STATS` 前台 App 统计 | 不可行 | 无 API（ScreenTime 仅家长控制场景） |
| 读已安装 App 图标生成图标包 | 不可行 | 无 PackageManager |
| 通知栏 QS 磁贴 | 降级 | iOS 无等价入口（Control Center 见 §5，押后） |

> 审核/合规风险不改变「可行性」判定，只影响能否上架；见 [09-release.md](09-release.md)。

## 7. 技术债与降级（带债通过必须登记）

| # | 债 / 降级 | 影响 | 偿还计划 |
|---|---|---|---|
| T1 | 服务端进程内首次加载 game 扩展 ~11.5s；turtle_soup 首次 LLM 出题 ~12.3s（硬超时 60s） | 首次建房等待长 | 非 iOS 侧：D8 回退预热后 iOS 与上游同序列（`/status` → `/game/room/create`，90s 长请求）；实测热态建房 0.16–0.24s；只保留普通加载态 + 失败提示，不做预热/缓存 |
| T2 | 中国象棋引擎（Pikafish）未就绪：`/game/room/create` 对 `native_v2:xiangqi` 返回 ok=false + code=game_xiangqi_engine_unavailable | 象棋 native 化不可用 | 服务端环境依赖，不是 iOS bug；本次不实现象棋 native 化，等上游装好引擎后再做（D8 口径） |
| T2 | 扫码配对需 V2 服务端 | V1 用户只能手输 | 若升级 V2 host 则解除 |
| T3 | 事件 WS 仅 V2 预留（7.5.7 无 `/events/ws`） | 实时性依赖前台恢复 | 服务端推送（APNs） |
| T4 | 一起看依赖服务端 HLS；DASH 分轨无解 | DASH 源不可播 | 服务端出 HLS；否则只做直链/HLS 子集 |
| T5 | 通话后台/锁屏降级 | 体验降级 | 先按 Android 对齐；iOS 专属形态（Live Activity）在 §5 押后 |
| T6 | 原生对局是 2s 同源 HTTP 轮询（7.5.7 无对局 WS） | 实时性 2s 级 | 与 Android 网页端一致；服务端出 WS 再改 |
| T7 | 地图 M12a 只交付宿主+桥骨架；M12b 第一批已补明信片/子面板容器/快捷聊天参数/native→web 调用点；室内 2D 由 M12c 交付且真实数据源已接（bootstrap/state 的 `indoor_spaces`）；**M18 已接面板数据源（隐私真数据；雷达/足迹受限于 iOS 无本地库、无服务端端点，按三态如实标注；室内子面板 M49 已接真实空间（空间/楼层/房间列表 → 2D 画布）；快捷聊天仍无等价）**；双城/虚拟世界后置 | 面板数据源与室内 2D 已接；剩真机对拍 | M12b 遗留只剩真机对拍；双城/虚拟世界 M13 后按收益评估（§1 #15） |
| T8 | 设置 20+ 分区搜索索引手工维护 | 新增设置项易漏 | M9 加注册表断言测试 |
| T9 | 7.5.7 缺 V2 端点（手记/瞬间/旅行/生活信号） | 三条功能阻塞 | 见 §4；等 V2 host |
| T10 | **已收口（M15b + M20 + M22）**：设置内搜索已落地（122 条索引 = 75 设置页 + 14 跨页 + 14 全局 + 19 小游戏；五层打分含拼音层/大白话同义簇，阈值 1200/950/760/740/420 跨桶不变；两段式定位 + 整页级深链）；M22 收口跨页/全局/小游戏三组：索引 + bucket 归属 + 分组/徽标；**M46（2026-12-10）**条目级跳转已接线：15 条接真实目标（6 个首页功能页/设置内健康子页/首页纪念日与常用地点面板/本机可玩 6 棋种→游戏大厅），32 条仍 `.notLinked` 并逐条中文原因；其余 M9b 待办：App 图标定制（setAlternateIconName）、App 图标定制（setAlternateIconName）、通知实验室、BackgroundKeepAliveCard、LifeSignals 全量、主题深度定制（壁纸/毛玻璃/头像取色）、Android 其余 3 个色板与精确色值 token 对齐（M21 已补 29 槽/圆角/字号 token，色板仍 7 套）；**M48（2026-12-10）**一起读阅读体验已补（字号/行距/字体/纸纹/护眼/滚屏），但设置搜索里 `read_paper_theme`/`read_eye_care_filter`/`read_auto_scroll` 三条仍 `.notLinked`（入口是读者页内 sheet，不是独立目标页，不冒充可达） | 设置页覆盖度低于 Android | D7 复刻后按 M9b 补齐；本轮已如实标注「押后（见 docs/06 §3）」 |
| T14 | **M16a（2026-12-07）已收口通知部分**：通话接通投递 / 结束撤销已接（文案照 Android 逐字），首页连接状态改走同一 mapper；一起看已由 M25 接入（WatchTogetherViewModel.kt:257-264/:424）/旅途/位置（无数据源）仍如实标注未接；前台 `willPresent` 已于 2026-12-10 补齐；真机投递与前台 banner 仍未验。M13a 系统集成第一批原口径：本地通知只接首页连接状态；全局搜索为纯本地子集（页面入口 + SettingsCatalog），拼音表/模糊纠错/设置项深链/本地记录未接入；更新源未配置（零 commit/无远端），不发起网络请求 | 三项能力可用但业务联动不完整 | M13 续：通话/一起看触发点接入 + 搜索深链 + 发布后配置更新源 |
| T16 | M14b 错误兜底与自签脚本 | 包内 UserFacingError 统一映射（15 条测试，总 320/27）+ Scripts/selfsign.sh（默认 dry-run，未真跑 archive/真机） | 仅 dry-run 验证；真机安装与 7 天重签未验 | 需真机时按 docs/09 §2 执行并补记 |
| T15 | M14a 加固第一批：Outbox 落盘（`OutboxFileStore`）已交付但**未接入 App 写路径**（`AppOutbox` 曾是注入点、无调用方；**M16b（2026-12-07）已接通消费端**：`HomeModel` 用生产 `GatewayClient` 作 `OutboxSender`，`/status` 成功后 `replayPending()` 按序重放，App 重启后遗留队列现在会真正发送；另有 `OutboxEnqueuePolicy` 入队前失败分类）；隐私清单按现有代码实写（位置自 M17 起持续上报/照片仅本机相册不计「收集」）；check-docs 无 git HEAD ⇒ docs/spec 只读检查降级 WARN；pbxproj 既有对象 ID 23/24/25 位混用（M14a 新增两项已统一为 24 位、全局唯一） | 离线队列持久化就绪；**M16b 已接通消费端**（App 装配 + `/status` 成功后重放 + 入队失败分类），**生产写入方仍未接**（iOS 无 travel/location/moment 功能） | M16 续：随 `/location`、`/moment`、`/travel/event` 写路径落地接入 `OutboxEnqueuePolicy`；建首个 commit 后 spec 检查自动判定 |

| T11 | 服务端缺失 `/auth/devices`、`/auth/revoke`（vendor 全仓无 `/auth/*` 路由，只有 `/pair` 与 `/session/close`） | 设备列表/撤销设备不可实现 | 不擅自改服务端；等上游补端点，设置页已标「服务端缺失」 |
| T13 | M11 一起看/读/工作协议层 + App 层已交付（Kit `Together/` 5 文件 + 28 条测试）：App 层 Watch/Read/Work 三页 + 首页三卡已交付（`CompanionApp/Together/` 6 文件 1619 行）；EPUB 零依赖读取器已交付（811 行 / 25 测试）并经 **M11d 接入一起读**（`TogetherBookImporter` 分派 → `BookFormat.epub`；`META-INF/encryption.xml` 报加密；`EPUBError.userMessage` 中文文案）；本轮无真机，结论止于 `swift-test` | 真机未验（App 层已交付但未装机点检） | **已由 M11c/M11d 解除**：App 层 `CompanionApp/Together/` 六文件 + 首页三张入口卡已落地，`xcodebuild` 模拟器 BUILD SUCCEEDED；EPUB 由 M11c 分支交付、M11d 接入一起读（`TogetherBookImporter` + `EPUBError.userMessage` + encryption.xml 检测）；真机双端对拍仍未做 |
| T12 | M15a 已补齐两处媒体缺口。① 相机帧采集：`AVCaptureSession` → JPEG（长边 720 / 质量 0.72 / 5s 周期上行 / 2s 缓存帧随 audio_utterance.frame 上行），复用既有 `call_frame` 通道；默认关、默认前置（对齐 Android `CallScreen.kt:1104-1393`、`CallViewModel.kt:41-42`）；权限拒绝或 Info.plist 缺 `NSCameraUsageDescription` 时降级为仅音频不崩；退后台停采。② 本地 TTS 兜底：`AVSpeechSynthesizer`，仅服务端 `tts_fallback`（服务端 TTS 缺失/失败）触发，用户可关，语言按帧 `language` → ready `effective_tts_language` → zh-CN（对齐 `FullDuplexAudioEngine.kt:746/749/868-871`；归一表见 `LocalTtsFallbackPlayer.kt:105-122`），朗读时压低对端音频。仍缺验证：真机摄像头 / 30 分钟稳定性 / Wi-Fi↔蜂窝 / 与 Android 互通 / 回声与打断（本机无设备，只有模拟器 build + 346 单测）；**Lead 已补 Info.plist 的 `NSCameraUsageDescription`（2026-12-07），可走采集路径；真机仍未被验证** | 通话视频可采集但真机未验；TTS 兜底可用性未验；相机权限说明已补（真机未验） | 再做真机（含切网/回声）验收；后台策略验证后再决定是否保留 `audio` 后台模式 |

### 7.4 M7 原生对局与 rematch（2026-12-07）

- 完成：5 种新棋种（gomoku/pig_dice/blackjack/turtle_soup/draw_guess）state/action 全量 DTO + 最小可玩界面；rematch 同步端点接「再来一局」并换新 ticket；轮询 1.8s（对齐网页 native.js:1377），终局/离开即停；draw_guess 保持轮询到服务端懒结算（provider.py:1754-1769）。
- **不做**：xiangqi —— 服务端返回 `game_xiangqi_engine_unavailable`（未安装 Pikafish，provider.py:1770-1774）；iOS 入口置灰并提示依赖。interact/reply/棋盘拖拽/棋子微调是网页专有交互（NP:1004-1077、:1837-1871），D8 明确不做。
- 降级：rematch 返回新 ticket 时用 `GameRoomLink.replacingCode` 重建链接；旧 ticket 被服务端就地重绑，本地换新更干净（provider.py:2137-2141）。
- 依赖登记：xiangqi 可用性取决于服务端是否安装 Pikafish（`companion_v2/games/pikafish.py`）；插件开关 `native_v2_xiangqi_enabled` 与引擎可用性是两件事。

## 8. 维护规则

| 触发 | 动作 |
|---|---|
| 新增功能/页面 | 先填「Android 有无」；Android 有 → 进 [06](06-roadmap.md) 复刻队列；Android 没有 → 进 §5 押后 |
| 功能开始 | 状态改`进行中`，补 [06](06-roadmap.md) 里程碑编号与 Issue |
| 功能完成 | 状态改`完成`，判据列写清验证方式，并在 [02](02-code-map.md) 补实际文件路径 |
| 功能被阻塞 | 状态改`等 V2 host`，在 §4 写缺的端点；**不得**标完成或改用本地假实现充数 |
| 功能砍掉 | 只允许 §6 不可行项；Android 已有可能复刻的功能被砍需 ADR 推翻 D5 |
| Android 上游发新版 | 重跑 [spec/02](spec/02-feature-and-platform-mapping.md) 的盘点方式（按模块 `wc -l` + grep），更新「Android 证据」列 |
| 排序/优先级变更 | 同步 [06](06-roadmap.md) 对应里程碑；D7 判据不变则不重排本表 |
## M13b 追加（2026-12-07）

| # | 功能 | iOS 状态 | 说明 |
|---|---|---|---|
| ⑥ | 可切换 App 图标 | 已做（9 套 = 1 主 + 8 备用） | setAlternateIconName + CFBundleAlternateIcons；iOS 必弹「已更改图标」提示，无法静默。任务书写「9 个备用」与上游 9 个预设（含 DEFAULT）差 1，按 D8 不发明第 10 套。7 套为占位图，设计保真度未达。 |
| ⑦ | OKLCH 动态主题 | 已做（7 静态 + 1 动态 = 8 套） | 算法在 CompanionKit 纯计算并单测；头像像素采样未接入（需 CoreGraphics），动态主题先手动选种子色。上游无第 9 套主题。 |
| ④ | 定位（D7 降级） | 已接：前台共享 + 后台声明 | 三档采样/上传闸门在 `CompanionKit/System/LocationSharePolicy.swift`；`requestWhenInUseAuthorization`（:103）→ `requestAlwaysAuthorization`（:254）；后台由 `Info.plist:141` 的 `UIBackgroundModes: location` 放行；坐标经 `GatewayClient.location()`（:353）上报 POST /location；无 Doze 心跳/开机自启（iOS 无等价 API）。**仍缺**：后台实际放行与续航待真机验 |

## M14c 启动性能审计（工程加固，2026-12-07）

不含新业务功能（D8）。交付：包内 `PerformanceTrace`（纯逻辑启动计时，10 条测试）；App 启动引导把 UserDefaults 读取 / 设置 JSON 解码 / 目录查询 / URLSession 构造 / Keychain 读取移出主线程首帧路径；诊断页只读展示本次冷启动三段耗时。模拟器打点与波动说明见 [08-testing.md](08-testing.md) 的 M14c 节；真机冷启动未测。


### M26 游戏大厅（2026-12-07）

| 项 | 上游 | iOS 落点 | 状态 |
|---|---|---|---|
| A4 四档分类筛选 | `GamesViewModel.kt:41-47,90-95,221,243-248`（GameCategory **五值**：全部/棋类/策略/推理/派对；filteredGames 过滤；未知回落 PARTY；换档播 TAB_TICK）、`GamesScreen.kt:169-175,503-541` | 纯逻辑 `CompanionKit/Games/GameLobbyCatalog.swift` + App `GameLobbyModel.selectedCategory/filteredGames/selectCategory`、`GameLobbyView` 五枚等宽胶囊 | **已交付**（`GamesScreen.kt:169` 注释「全部 · 棋类 · 互动 · 休闲」为陈旧注释，以枚举为准） |
| A5 游戏卡徽章 | `GameEmblemBadge.kt:30,35-56,63-196`（52dp/16dp/1dp、19 棋种 × 明暗三元色）、`GamesScreen.kt:563` | 纯逻辑 `CompanionKit/Games/GameEmblemCatalog.swift` + `Games/GameEmblemGlyph.swift` + App `Game/GameEmblemBadge.swift` | **部分交付**：尺寸/圆角/边框/19 棋种三元色已移植，徽章字形统一走 `GameEmblemGlyphCatalog`（19 棋种定长双字缩写 + 未知按显示名推导 + 「棋」兜底，UI 只渲染 token）；19 段 Compose Canvas 手绘字形（`:223-821`）未逐笔移植，用稳定文字字形替代（不再用目录 emoji 充当字形） |
| A17 触觉统一引擎 | `HapticEmotionEngine.kt:26-69,89-133,136-166`、`CoreBindingsModule.kt:29`、`GamesViewModel.kt:118` | 纯逻辑 `CompanionKit/System/HapticEmotion.swift`（7 情绪/原语/波形/档位倍率）+ App 唯一入口 `System/HapticEngine.swift` | **已交付**：`MapStageModel.loadHaptic` 与 `SettingsModel.haptic` 已收敛；iOS 设置 Bool → STANDARD/OFF，SUBTLE 无 UI 入口 |

测试：`GameLobby.Tests.swift`（2 套件）+ `HapticEmotion.Tests.swift`（1 套件），共 17 条；总 **999 条 / 108 套件（M45 +43/+5）（M44 +11/+3）（M43 +20/+2）**（M42 首页氛围条轮询与深链 rematch 恢复追加 `M42LeftoverWiring.Tests.swift` 13 条 / 2 套件：60s 基础间隔与失败退避封顶 300s、页面消失即停、深链按持久化 `companion.game.lastRoomMemory.v1` 恢复 rematch、无 room_id 中文禁用、404/405 回落仍生效；M18 三块只读面板接真实数据源追加 `M18PanelDataSource.Tests.swift` 26 条 / 1 套件：`sync_fields.nodes` + presence 雷达自绘、`user_live_context.user_trail` ≤120 点保留最近抽样、隐私只读无保存、DTO 容错与中文空态；M12c 室内平面图真实数据源 +26/+4：数据源由 fixture 改为 bootstrap/state 的复数 `indoor_spaces`、`RoomSpec` 的 x/y/w/h 按 `space.viewbox` 归一化（非 640×440 世界禁用 anchor 当百分比）、viewbox 四数/两数解析、单条坏数据不拖垮整包、空空间中文空态不回落 fixture；M41 App 层接线 +23/+5：棋盘页网关「再来一局」与 room_id 持久化、手记草稿入口 0 网络、大厅拼音搜索、weather_code 氛围层；M40 用户可见增量 +43/+8：游戏入口三态门控、动态目录+拼音钩子、原生 rematch 404/405 回落、一键手记 0 网络、能力雷达 6 项、WMO weather_code、error_code 优先、圆角 8/12/16/20/24；M39 网络与鉴权自愈 +26/+3；M38 协议与能力位对齐 +12/+1；M31 局域网 mDNS 自动发现 +26/+1；M30 工作间 Web 视觉增强 +20/+2）。

## M28 设置与主题（2026-12-07）

| 组件 | 上游 | iOS 落点 | 状态 |
| --- | --- | --- | --- |
| A11 通知权限引导 | `NotificationAccessOnboardingSheet.kt:92`、`SettingsScreen.kt:2124` | `Settings/NotificationOnboarding.swift` + `System/NotificationSettingsView.swift` sheet | **已交付（降级）**：授权横幅 / 跳系统设置 / 返回自动复检 / 已授权不弹；Android 通知使用权与受限设置 iOS 无对应面 |
| A12 本地通知实验室 | `LocalNotificationLabSheet.kt`、`SettingsScreen.kt:2134` | `Settings/NotificationLab.swift` + 设置页 sheet | **已交付（降级）**：7 个上游离线样本、20 条内存环、零落盘、仅结构报告；不读第三方通知、不造 Live Activity |
| A13 头像与日夜壁纸 | `SettingsScreen.kt:989-1016`、`ImageCropSheet.kt:74-106` | `Settings/LocalMediaCrop.swift` + `SettingsView` 三行 + 裁剪 sheet | **已交付（部分）**：512×512 头像、1080×1920 日夜壁纸、恢复默认、本机 `custom_media`；首页壁纸渲染与缩放取景框未接 |
| A14 头像像素取种子色 | `AvatarDynamicThemeEngine.kt:181-288/293/322/357` | `System/AvatarSeedSampling.swift` + `ThemeSettingsView` 开关 + ImageIO 解码 | **已交付**：96px/4096 像素、72 槽加权、灰度 232° 兜底、接单一决策点 `resolve` |
| A16 配对排障 | `PairingTroubleshootingSheet.kt:42`、`PairingScreen.kt:785` | `Settings/PairingTroubleshooting.swift` + 配对页 sheet | **已交付**：静态 6 步逐字；上游本就没有分流/复制/跳转动作 |
| 删除 `AccentPalette` | 非上游概念（上游为 7 套 `AccentPalettePreset`） | 三文件引用全删 | **已完成**：grep = 0，tint 只走 `DesignTokens.tintColor` |



## M29 地图与位置（D7 A10/A18，2026-12-07）

| 上游 | iOS 落点 | 状态 |
|---|---|---|
| A10 常用地点面板 `feature/map/PlacesSheet.kt:63-462`（本地 Room saved_places，仅编辑/删除，无排序过滤） | 纯逻辑 `CompanionKit/Map/SavedPlacesPanel.swift` + App `CompanionApp/Map/SavedPlacesPanelView.swift`（入口：地图隐私子面板「常用地点管理」） | **已完成（本机 SQLite，可增删改）**：M29 的条目结构/距离胶囊/四档类型/表单字段与两条校验文案逐字复刻保留；**批次③ P1 已接本地持久层**——系统 SQLite3 + `Store/` 五文件（`SQLiteDatabase.swift` / `Migrations.swift` / `AppDatabase.swift` / `Models/LocalModels.swift` / `Daos/SavedPlaceStore.swift`）+ `Store.Tests.swift` 14 条 / 1 套件（全量 1050 tests / 117 suites）；**P1 缺口收尾（2026-12-10）**：面板从只读改为可增删改——工具栏「+」/ 行点击进系统 Form sheet（新增预填当前定位、编辑预填现值）、滑动删除 + `.confirmationDialog` 二次确认、写失败 alert / 校验失败内联文案、DB 为 nil 时保持中文不可用态；校验抽成 Kit 纯函数 `SavedPlaceValidation`（名字必填、纬度 -90~90、经度 -180~180 含边界）并加 `MapPlaces.Tests.swift` 6 条 / 1 套件；`SavedPlacesPanelView` 三态（有数据 / 空「还没有常用地点」/ 开库失败中文降级）。**P1 诚实缺口**：① 无真机/模拟器运行时 UI 验证（只做 generic build + Kit 单测）；② 已解决（M46，2026-12-10）：GCJ02/BD09→WGS84 真实换算落地——`CompanionKit/Map/CoordinateTransform.swift`（5 次定点迭代反解、BD09→GCJ02→WGS84 链、境外/非法原样），读路径 `SavedPlace.item` 归一、写路径 coord_system 恒落 wgs84；新增 5 条 / 1 套件单测，Kit 全量 1084 tests / 123 suites 全绿（v2 迁移仍只做非法 coord_system 归一，老库非 wgs84 行改在读路径懒迁移）；③ 面板已收口为可增删改（新增/编辑/删除表单已接线，写路径经真实 SQLite 单测；未在真机/模拟器做运行期 UI 走查）。**M32**：首页 A6「常用地点与省电围栏」信号接线到同一面板（此前 .notWired 僵桩已解除）。 |
| A18 三级反地理编码 `core/location/ThreeTierReverseGeocoder.kt:84-133`（调用点 `LocationRepositoryImpl.kt:780-810`） | 纯逻辑 `CompanionKit/Map/ReverseGeocodeChain.swift` + App `CompanionApp/Map/SystemReverseGeocoder.swift` | **分级降级已交付**：tier 顺序/占位判定/中文地址拼接/附近地点兜底/坐标文案/100m 网格缓存均已单测；App 层用 CLGeocoder 作 Tier 2（=Android Geocoder），Tier 1 与上游生产同口径不实现，Tier 3 Nominatim 直连不新增外部依赖 → 未实现（如实降级） |

## M30 一起工作 Web 视觉增强（D7 A3，2026-12-07）

| 上游 | iOS 落点 | 状态 |
|---|---|---|
| A3 工作间 WebView 视觉补丁 `feature/together/WorkRoomWebEnhancer.kt:13`（Botanical Warm Paper CSS 覆盖 + 4 个人名元素 slug 替换 + MutationObserver） | 纯逻辑 `CompanionKit/Together/WorkRoomWebEnhancer.swift` + App 胶水 `CompanionApp/Together/WorkRoomModel.swift` | **已交付**：CSS/JS 逐字常量（深浅两套，各 205 行 / IIFE 40 行）与上游 Kotlin 生成结果逐字节 diff 一致；注入时机 = 主框架 `didFinish`，闸门 = 非 about:blank + 严格同源（scheme+host+有效端口，同 `SafeWebViewOriginGuard`），注入失败静默；20 条单测 / 2 套件 |
| 上游角色名来源 `MainActivity.kt:190-192`（customRoleAlias→presence.roleName→「伙伴」） | `WorkRoomModel.roleName` | **如实降级**：iOS 无伙伴称呼来源（设置页「伙伴称呼」= 未同步，`/status` 不返回昵称）→ 取 fallback 链末档「伙伴」；上游脚本在 preferredName == 「伙伴」时同样跳过改名，故该分支在 iOS 幂等不生效（非伪造） |

## M33（2026-12-07）：健康快照上报客户端 + 图片 Bearer 鉴权

| # | 能力 | 状态 | 说明 |
|---|---|---|---|
| M33a | 健康快照聚合/编码/探测/降级 | **客户端已就绪，服务端端点未实现** | docs/13 §3 契约；/health/snapshot 在 7.5.7 缺失 → 只本地留存、不谎报；等插件端（≥7.5.8） |
| M33b | 图片 Bearer 鉴权（头像等网关资源） | **纯逻辑已落地**（ImageAuthPolicy）；App 层 URLSession 接线未做 | 上游 GatewayImageAuthInterceptor.kt:1-38 同源双头；跨源不带令牌；失败分类 401/403、404、408/429/5xx、其它 |

## M34（2026-12-07）：App 层两条接线

| 项 | 状态 | 说明 |
|---|---|---|
| 图片鉴权加载器（B3） | **App 层已接线** | App 唯一加载器 Shared/AuthedImageLoader.swift；对局页对方头像由 AsyncImage 换为 AuthedAvatarView；同源才带双鉴权头、跨源不带、缓存键=绝对 URL、失败中文降级；令牌走 Keychain（R7） |
| 健康上报入口/触发（M23b 客户端半） | **App 层已接线，服务端端点仍未开通** | HealthModel 装配时激活 HealthUploadService：App 前台触发 + 30 分钟节流（对齐上游 HealthTelemetryWorker.kt:43-62 的 30 分钟周期；iOS 无 BGTask 标识 → 已降级并如实登记）；HealthSnapshotFileStore 落盘待发，仅探测 available 才入 Outbox；UI 只显示「本机已采集 / 端点未开通」。未接 HealthKit entitlement → 真机授权与真实上报未验 |

## M35（2026-12-07）：V2-only 端点口径变更（§4 三行状态更新）

实测（docs/12 §2 #1 + vendor `mobile_gateway.py:42/2683/2692/2695`）：7.5.7 与 7.5.8 服务端
**都没有** `/moment`、`/travel/*`、`/device/life-signals`、`/companion/presence` 路由。
因此 §4 的「等 V2 host」口径改为：**客户端已实现 + 能力位门控 + 404/405 优雅降级**，仍不算「完成」
（真机验收要求服务端有端点）。

| 功能 | 旧状态 | 新状态 | 依据 |
|---|---|---|---|
| 瞬间 `POST /moment` | 等 V2 host | 客户端已实现 · 服务端无端点 ⇒ 降级「仅存本机 · 未同步」 | docs/15 §4.1/§7.3、M35 8 条 + M36 9 条 |
| 旅途事件 `POST /travel/event` | 等 V2 host | 客户端已实现 · 服务端无端点 ⇒ 降级「本机记录、未同步」 | docs/15 §4.2 |
| 行程计划 `/travel/plan` | 等 V2 host | 客户端已实现 · 服务端无端点 ⇒ 本机行程（GET nil / POST 回显 / DELETE 本地成功） | docs/15 §4.3-4.4 |
| 生活信号 `POST /device/life-signals` | 等 V2 host | 客户端已实现 · 服务端无端点 ⇒ 静默丢弃（未同步） | docs/15 §4.5 |
| 伙伴在场 `GET /companion/presence` | 等 V2 host | 客户端已实现 · 服务端无端点 ⇒ V1 合成 presence | docs/15 §4.6 |

> **M36（2026-12-07）接线口径**：上述五条的能力位由 `/health.features` → `/status.capabilities` 五键 → 运行时 404/405 三源驱动（优先级见 docs/15 §7.1）；首页「服务端能力位」卡片与设置诊断页对**明确不支持**的位显示「仅存本机 · 未同步」/「本地合成 · 未同步」，不显示成功态。本仓 App 层仍无 `/moment` 撰写页、行程计划编辑页与 life-signals 上报入口（UI 接线点未定，理由见 docs/15 §7.5）。

**禁止**把上述任一行改标「完成」或「已同步」：服务端没有端点，用户看到的是「仅本地留存 / 未同步」。

## 上游增量审计（2026-12-08 · Android beta.2 / beta.3 + 两条修复）

只读审计：上游 main 解包 `/tmp/ca-latest`（基线 `d85cf5d` 之后 4 条单父提交：`a642d70` beta.2、`35c69e6` beta.3、`1e0ccf9` auth 假死修复、`86f6db4` 4dp 圆角统一），报告 `/tmp/m38-upstream-delta.md`。**Lead 抽验 4 处协议/能力位锚点（下表标 ✅ 者已亲验行号与内容）**；标 ⚠ 的行来自审计报告、未逐条复验。

| # | 上游 file:line | 变更 | iOS 现状 | 影响 |
|---|---|---|---|---|
| U1 ✅ | `core/model/GatewayModels.kt:48-60`（类 `GatewayFeaturesV2` 11 键）、`:116`（`/status` 顶层新增 `features`） | `/status` 多了 `features` 段 | `StatusData` 只有 `capabilities`；`features` 仅出现在 `/health`（`StatusModels.swift:3,46,160,460`） | 缺源：`/status` 的 11 键被静默丢弃 |
| U2 ✅ | `core/preferences/ServerCapabilities.kt:118-136`（对照基线 `:106-146`） | **删除 v1-pure blanket**：不再因 `api_version` 以 `1.` 开头而全关 moment / life-signals / travel（代码注释 `:122-124` 明写 CEP v1 网关仍可能在 v1.0 暴露 `/moment`） | 仍是旧语义（`ServerCapabilityCache.swift:167-203,285` 的 `explicitV1Pure`） | **语义反转**：iOS 在 CEP v1 网关上会把真实可用功能误标「未同步」→ **潜在功能缺失**，不只是保守优化 |
| U3 ✅ | `core/model/GatewayModels.kt:191-209`（`GameDescriptor`） | 新增 8 字段：`category`/`tags`/`engine`/`source`/`min_players`/`max_players`/`supports_lite_ui` | 仅 5 字段（`StatusModels.swift:167-180`），未知字段按 R6 安全丢弃 | 解码不崩；阻塞「直读服务端分类」的 UI 对齐（现分类硬编码 `GameLobbyCatalog.swift:70-89`） |
| U4 ✅ | `core/network/GatewayApiClient.kt:1008-1020`（path `:1014`） | 新端点 `POST /game/room/{room_id}/rematch`，body `request_id`/`game_type`，走长请求 client，回 `RoomCreateResult` | 无此端点；iOS 只有另一层 `/api/native/{ticket}/rematch`（`NativeGameRematch.swift:3,8`） | 需新增端点 + 404/405 回落建房 |
| U5 ⚠ | `GatewayApiClient.kt:1125-1163` | 新聚合端点 `GET /map/api/mobile-bundle`（`?lite=1` / `include_bootstrap`、`If-None-Match`、304 零解析、旧后端并发降级 scene/state/bootstrap） | 全仓 `mobile-bundle|ETag|If-None-Match` 0 命中 | 地图首屏需新增 |
| U6 ⚠ | `GatewayModels.kt:186`、`ServerCapabilities.kt:25-27,152-176` | `games.providers` + 引擎推断三流（engine→native_v2→external_plugin） | `GamesStatus` 无 `providers`；8 位能力里无 games（`ServerCapabilityCache.swift:11-27,92-98`） | 需补 |
| U7 ⚠ | `GatewayModels.kt:724-738,762-765` / `:680-695` | `RoomCreateResult` 7 新字段 + `RoomJoinRequest.request_id`；`MomentUploadResult` 别名 `pinned`/`pin_id` | `RoomCreateResponse` 有 `request_id`、缺 `reused_room`/`switched_game`/`uncertain`（`WritePathModels.swift:491-514`）；moment 无别名容错 | 部分（低风险缺容错） |
| U8 ⚠ | `AuthRepositoryImpl.kt:539-575`、`:105,450-461,530` + `PrivateNetworkPolicy.kt:145` | 403/404/405/410 → `AUTH_EXPIRED` 终态；`failoverMutex` + `LAN_HEAD_START_DELAY_MS=150` | `AuthCoordinator` 有 refreshFailed/refreshUnsupported 但无终态映射；`LanDiscovery` 只发现、无 150ms 竞速 | 假死修复缺失 |
| U9 ⚠ | `GameFeatureMode.kt:14-46`、`GameFeatureGate.kt:30-97` | 游戏入口三态 AUTO/HIDDEN/ENABLED，默认零干扰 | 无 | 需端点 |
| U11 ✅ | `ui/theme/BotanicalRadius.kt`（beta.3，`BotanicalShapes` 收口） | 圆角 token 改为严格 4dp 谐波 **8 / 12 / 16 / 20 / 24 dp** + `CircleShape` 胶囊；另有导航岛 30/22 同心（`30-8=22`） | `DesignTokens.swift:268-272` 仍是旧值 **8 / 12 / 18 / 24 / 30**（M21 按旧 `BotanicalMotion.kt:101-107` 复刻） | **token 漂移**：medium 18→16、extraLarge 30→24；改起来很小但要连带改 M21 测试与 docs/03 §9 口径 |
| U12 ✅ | `RetainedMapWebViewHost` 401 滑动窗口熔断（beta.3）：60s 窗口计数 + 页面就绪/强制重载/静默续签成功即归零 + JS 桥 `onAuthExpired()` 配合地图前端 WS `1006` 探测自动续签 | iOS 地图宿主只有崩溃重建（1/2/5s 退避）与 cookie 预置，**无 401 计数熔断、无 `onAuthExpired` 桥方法** | 进 M39：长驻地图页会 401 锁死，属真实缺陷 |
| U13 ✅ | beta.3 全面改「消费服务端权威元数据」：游戏 `category`/`icon` 与结构化 `outcome`（`win`/`loss`/`draw`）替代客户端词表抓取；`NetworkErrorFormatter` 优先 `error_code`，天气优先 WMO `weather_code` | iOS 对局胜负为本地棋盘计算（无需抓文案，此项天然对齐）；但 `UserFacingError.swift` 仍走关键词分类、`V2CapabilityModels.swift:117-125` 无 `weather_code` | S：`error_code` 优先 + `weather_code` 解码，进 M40 |
## 批次③ P3 判定（2026-12-10 · 只登记，无可实现项）

上游证据：`/tmp/upstream-sync/01-android-delta.md` §2（beta.3→beta.5 delta，P3 = #6/#7/#8/#9；#10 平台特有；#11–#13 无 iOS 对应物；#15 的断言对象 iOS 均无等价层）。本批**无代码改动**（不改 Kit、不改 App），故不跑 `swift-test.sh` / `xcodebuild`。

| # | 项 | 上游证据 | iOS 现状 | 判定 | 依据 |
|---|---|---|---|---|---|
| P3-1 | 会话恢复 `retry_nonce`（弱网换路重试复用同一 nonce，服务端 15s 单次消费宽限） | `data/repository/impl/AuthRepositoryImpl.kt:361-379`（每次恢复铸 UUID 并随 device_id 上送）、`core/model/GatewayModels.kt:87`（`retry_nonce` 字段） | `Network/GatewayClient.swift:124-135` 的 `refreshAuth` 只有 refresh_token/device_id/device_name，无 retry_nonce；该端点本身 V2-only | **不做（硬阻塞）** | 服务端 7.5.7/7.5.8 **无 `/auth/*` 任何路由**（[12](12-server-contract-verified.md):85,149,198），`/auth/refresh` 一律 404 → 没有可携带 nonce 的路由，补字段即空实现。待服务端补 `/auth/*` 后另开 ADR/里程碑 |
| P3-2 | 中国大陆轮廓多边形（67 顶点大陆轮廓 + 海南多边形 + 港澳排除，射线法判境内） | `core/location/CoordinateSystemDetector.kt:175-178`（`CHINA_MAINLAND_POLYGON`，共 565 行）；delta #7 | **无消费者**：iOS 定位由 CoreLocation 直出 WGS-84，`System/LocationSharePolicy.swift:491` 明确不上报 `coord_system`；M46 换算走**显式** `coord_system`（`Map/SavedPlacesPanel.swift:270,289-294`），不做猜测；delta #7 列的规划落点 `CompanionKit/Algorithms/CoordinateSystem.swift` 不存在 | **不做（无消费者）** | 上游用途是「Android 端猜测坐标系」；iOS 无猜测路径 → 移植即死代码。若未来引入「未知坐标系猜测」再移植 |
| P3-3 | GPS 状态药丸（实景 3D 地球顶栏改可折叠 HUD：`GpsOverlayCollapseTrigger` 8 触发源 + `MapGpsHudPolicy` 状态机） | `feature/map/MapStageScreen.kt:2054-2180`（delta #8，同文件 872 行改动） | iOS `CompanionApp/Map/MapStageView.swift` 192 行，仅 WKWebView 宿主；Swift 侧 grep `LiveGpsStatusChip` / `MapGpsHud` / `GpsOverlayCollapse` = 0 | **不做（无同层 UI）** | delta #8 结论：iOS **无实景 3D 地球层、无原生定位遥测条** → 新增功能、非差异对齐；delta §4 判「纯状态机与文案可选择性移植（若未来做同层 UI）」；docs 无该层页面规格 → 不凭空造 UI |
| P3-4 | PrivacyBadge（iconOnly 圆形紧凑形态 + fullLabel 分离，窄屏 <384dp / 字体 ≥1.15 切 icon-only） | `ui/components/PrivacyBadge.kt`（delta #9） | Swift 侧 grep `PrivacyBadge` 仅 `DesignSystem/DesignTokens.swift:282` 一行注释；[03](03-design-system.md):208 只登记组件尺寸 token，无页面规格 | **不做（无宿主顶栏）** | delta §4：iOS 无该组件，「仅未来做窄屏 icon-only 顶栏需要」；当前地图隐私面板（M18/M29）是系统 Form/List，无 48dp 顶栏可挂 |
| P3-5 | `SafeWebViewResourceInterceptor` 同源资源代理（no-cache/ETag/Vary/304 细节） | delta #10 | 无自定义拦截层（WKWebView 直接 load，自带缓存协商） | **不适用（平台特有）** | delta §4 可忽略清单 |
| P3-6 | versionCode / RELEASE_NOTES / Kotlin 单测（#11–#13）、`Beta5MapHardeningTest`（#15） | delta §2 #11–#13/#15 | 无对应物；#15 的断言对象（GPS 药丸/拦截器/JS 注入）iOS 均无等价层 | **不移植** | delta §4 |
| P3-7 | #14 `Beta4GatewayContractTest.kt`（delta 标 P1 蓝本，非 P3 实现项） | delta #14 | 对应 P1 切片已由 P1/P2 批次覆盖（`P1Beta5Alignment.Tests.swift` 5 套件：health.capabilities / mc_map_sid / presence_update / GeoPoint 短键 / Moment 幂等；`P2Beta5Alignment.Tests.swift` 2 套件） | **不另做** | 其中 retry_nonce、China 多边形两切片随 P3-1/P3-2 一并登记 |

> 结论：批次③ P3 **无可实现项**（1 项硬阻塞、2 项无消费者/无宿主、1 项无同层 UI，其余无 iOS 对应物）。判定同步 [12](12-release-checklist.md) §4 与 [06](06-roadmap.md)。

## M49（2026-12-10）：可见面止血 —— 死入口改真内容 / 陈旧文案改真话

| 项 | 改了什么 | 关键落点 | 边界（未做/未验） |
|---|---|---|---|
| A 首页「位置隐私透明预览面板」 | 不再弹「暂未接入」说明页：真实本机面板展示共享开关、共享模式、定位权限三态、最近一次定位/上报（相对时间 + 精度）、UIBackgroundModes 后台定位声明、「谁能看到什么」如实说明；可跳完整位置共享页（隐身/清空云端位置口径不变） | `CompanionKit/Home/PrivacyPreviewPanel.swift`（纯逻辑投影，230 行）+ `CompanionApp/Home/PrivacyPreviewPanelView.swift`（208 行）+ `HomeView.quickSheetContent` 的 `privacyPanelSheet` 分支；数据源只有既有 `LocationShareController`（不新建状态源、不联网） | 「谁正在查看 / 查看历史」网关无字段：面板如实写「未接入」并注明需 `/map/api/state` 增加查看者状态；不读服务端轨迹 |
| B 地图「室内空间」子面板 | 不再列两行「未接入」：列真实 `indoor_spaces` 的空间标识/楼层数/房间数 + 逐层房间列表，点空间调 `MapStageModel.openIndoorStage()` 进原生 2D 画布；空数据显示「还没有室内数据」并说明数据来自 bootstrap/state | `CompanionApp/Map/MapPanels.swift` 的 `indoorSections`；`CompanionKit/Map/MapPanelSources.swift` 增 `indoorSpaceCount` 可用性判定；`CompanionApp/Map/MapStageModel.swift` 增 `openIndoorStage()` | 快捷聊天只改文案（明写「本机暂不支持快捷聊天（需服务端 /map/api/scene/chat，当前版本未提供）」），未造输入框、未假装能发送；真机未验 |
| C 设置「生活与健康感知」 | 5 项全部去掉「暂未接入」：健康作息=只读（HealthKit 已接）、位置与共享=可设置（可点进位置共享页）、音乐与情景锚点=平台不支持（iOS 无系统播放状态 API）、日常问候=服务端缺失（需 `/device/life-signals`）、出行=服务端缺失（需 `/travel/plan|event`）；健康投递开关文案写明 `/health/snapshot` 在 7.5.7 未提供、需插件侧开通、端点缺失只留本机 | `CompanionKit/Settings/SettingsModels.swift`（新增 `SettingsItemAvailability.platformUnavailable`）、`CompanionApp/Settings/SettingsView.swift`、`CompanionApp/Health/HealthSummaryView.swift` | 真机 HealthKit 授权流、真实网关端点仍未验 |
| D 陈旧文案 7 处 | 一起读卡「EPUB 本轮未支持」→ 已支持；设置内搜索 11 条 `.notMigrated` 原因从「iOS 暂未接入」改为「平台不支持 / 该搜索条目未接线 / 缺某端点」（只改原因文案，不改可点状态）；地图失败页「子面板容器已接入（占位）」→ 真数据；室内「fixture 驱动」→ 真实 indoor_spaces；`MapStageModel`「无原生室内画布」注释 → 原生画布；设置清单「头像与壁纸 / 桌面图标押后」→ 已实现（M28/M13b）；隐私说明「iOS 无桌面小组件」→ 小组件已交付、播放状态监听平台不支持；`GameCatalog` 注释澄清「内置 19 条兜底」只在测试/显式入口使用（大厅不渲染） | 同上各文件 | 只改文案，不改行为 |

- 测试：`./Scripts/swift-test.sh test` → 1162 条 / 130 套件；本切片 +4 条 / 0 新套件（隐私预览投影 3 条 + 室内面板可用性 1 条；M48 后基线 1158/130）。
- App 构建：`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates -derivedDataPath /tmp/companion-dd-surfacefix build` → **BUILD SUCCEEDED**。
- **未真机验**：隐私面板实时刷新与开关联动、权限拒绝路径文案、室内画布跳转后返回、设置徽标真实观感。

> 口径：本批不解阻任何服务端/插件依赖。能本机做的接真数据；缺端点的写清「缺哪个端点/哪一端要开什么」；平台做不到的写「平台不支持」——不用「暂未接入」四字糊过去（ADR-0004 §4 第 6 条）。

## 7. 可见面补洞（2026-12-10 · 真机审计 Top12 第一批，A/B 两批）

> 依据：用户真机反馈「大量功能没有实现，只有一个框架」。审计口径（不改口）：77 个可见入口 = **63 真实现 / 6 只读展示 / 3 空态占位 / 5 入口禁用未接线**；「只有框架」的成因是少数高频死入口 + 陈旧文案 + 服务端不给数据，而非整体未实现。本批六项均为**本机能力**，不新增端点、不发新请求、不同步服务端。

| # | Top12 项 | 本批结果 | 口径边界（不得夸大） |
|---|---|---|---|
| 5 | 游戏大厅对局按钮按棋种命名 + 棋种行徽标 | **已补**：按钮「开始中国象棋」/「进入飞行棋房间」，无棋种名回落「创建房间」；徽标「本机可玩 / 网页房间 / 本机对局未接入」只由本机既有 `NativeGameKind` × 已有棋盘视图的 6 棋种推导，xiangqi 无棋盘视图故标「本机对局未接入」，不冒充可玩 | 徽标描述本机事实，不代表服务端已开该棋种 |
| 8 | 一起看记住最近媒体直链 + 空态引导 | **已补**：本机记最近 5 条（去重、最近优先、可一键清除）；空态改「先粘贴直链，或让对方发地址」 | **仅本机**，不同步服务端；签名 URL 过期未处理 |
| 9 | 一起读本机续读 | **已补**：记最近 5 本的章节/段落，重进自动恢复，页头给「继续上次阅读」；越界静默回退 | **仅本机**；不建 `local_books`/`watch_resume` 表（本机库仍按 §2 现状），同名书章节结构变化时段落夹取到末段（不崩溃但可能偏移） |
| 10 | 通话说话模式 + 播报语种 | **已补（本机偏好）**：对讲/连续 + 播报语种，写 `companion.call.prefs.v1`；对讲模式走**本地上行闸门**（未按住不上行 PCM），语种只影响本地 TTS | 页面常驻写明「仅本机偏好：不改变对方听到的声音，不上报服务端」；**未发** `set_mode`/`set_call_tts_language`，上游该两项能力仍按 §1 #2 记为缺 |
| 11 | 未连接空态改分步引导 | **已补**：首页状态卡（degraded/failure）、地图失败页、游戏大厅清单失败/降级三处统一 `UnconnectedGuidanceView`（「先在电脑端启动插件」+ PairingTroubleshooting 第 1/2 条）；仅首页有既有 `onRepair` 故只首页出「重新配对」 | 纯文案/视图，不新增虚假按钮 |
| 12 | 诊断 Sheet 复制诊断文本 | **已补**：诊断 Sheet 加「复制诊断文本」→ UIPasteboard + 2s 中文轻提示，正文复用既有脱敏导出文本 | 只复制脱敏文本；崩溃落盘与分享面板的真机往返仍未验 |

> 未在本批的 Top12 剩余项：**#2 旅途与出行计划本机版面板**（L 量，主因 `/travel/plan` `/travel/event` 属 V2）、**#4 通知点按 call/watch 自动发起房间**。Top12 表与外部阻塞分组见审计 §3/§4。


## 8. 可见面补洞（2026-12-10 · 真机审计 Top12 第二批 C/D）

| # | Top12 项 | 本批结果 | 口径边界（不得夸大） |
|---|---|---|---|
| 4 | 通知点按 call/watch → 回首页并自动发起对应房间 | **已补**：通知点按 call/watch 现在**真正发起对应房间**（复用首页既有 `/room/create` 主链，未复制第二套）；未配对回首页给可执行指引；已在房间内不重开；死句「通话页需要从房间内重新进入」已删 | **取证**：通知 payload 全仓唯一写入只有 `companion.notification.target` 一个键，**没有 room_id / 会话 id** ⇒ 只能按类型新建房间，**不能「回到原通话」**；真机投递与 payload 真实形状未验 |
| 2 | 旅途与出行计划本机版面板 | **已补（本机版）**：首页「旅途与出行计划」从死入口改为真面板 —— 四类型条目增删改、倒计时/行程中/已过期三态、待出行升序 + 过期归档、UserDefaults 持久化（`companion.travel.local.v1`）、顶部常驻「仅本机保存，未与服务器同步。」 | 服务端 `/travel/plan` `/travel/event` 属 V2 未上线 ⇒ **无自动提醒、无云同步、伙伴端不可见**；本机版不等同于 Android 的旅途功能，§4 的 V2 阻塞项不变 |

> 本批只补上述两个入口；健康作息、观影自动降音等功能仍有缺口，真机交互未验。
> 设置「出行」文案与搜索入口已在 §9 校准。

## 9. 设置搜索与入口文案校准

- 47 条跨页、全局及小游戏结果中，30 条可跳转（M46 首版 15 条），17 条提供说明。新增旅途、位置隐私预览、清空云端位置入口；打开位置共享设置不会立即清除数据。
- 12 个网页棋种结果可打开游戏大厅；是否显示及可建房由当前网关目录决定，不保证每个棋种可用。
- 说话模式、播报语种与四项阅读偏好保留操作指引，不从搜索自动创建通话或阅读房间。偏好仍可从对应功能页调整。
- 出行、小组件纪念日空态、位置隐私和室内平面图文案按真实能力校准。
