---
title: ADR-0005 iOS 小组件采用系统 WidgetKit + App Group 只读快照
status: accepted
owner: iOS 主程
last_reviewed: 2026-12-10
related:
  - README.md
  - ADR-0004-appstore-compliance-baseline.md
  - ../02-code-map.md
  - ../05-feature-matrix.md
  - ../12-release-checklist.md
---

# ADR-0005：iOS 小组件 = WidgetKit + App Group 只读快照

## 1. 背景与口径

功能矩阵 #9「小组件（Glance → WidgetKit）」需要落地。Android 侧是 Glance 3 个部件（1,758 行，含 WidgetStateStore 515 行）。iOS 侧必须回答三件事：用什么框架、主 App 与扩展怎么交换数据、扩展里能做什么/不能做什么。

上游 Android 事实（只读参考，不进本仓库）：`widget/CompanionMiniWidget.kt`、`CompanionDashboardWidget.kt`、`CompanionDualCityWidget.kt`、`WidgetStateStore.kt`、`WidgetRefreshAction.kt`、`BotanicalGlanceTheme.kt`。

## 2. 决策

| 项 | 决策 | 理由 |
|---|---|---|
| 框架 | 系统 **WidgetKit**（SwiftUI），零第三方 SDK | 唯一受支持的系统部件框架；引第三方等于多一个审核面 |
| 数据交换 | **App Group `group.com.companion.space`** + `UserDefaults(suiteName:)` 共享**只读**快照 | 扩展不能读 Keychain（R7 令牌不进扩展），也不能跑 App 的 Repository；只传一份已脱敏展示快照 |
| 快照契约 | `CompanionKit/Sources/CompanionKit/Widget/WidgetSnapshot.swift`：显式 snake_case `CodingKeys`、`schema_version`、`app_list_key` 常量、encode/decode | R6；版本不符/损坏一律返回 nil，扩展显示中性空态，不猜 |
| 扩展能力 | **不发网络请求 / 不读 HealthKit / 不做定位 / 不读 Keychain** | 扩展进程没有 App 的鉴权与用户授权上下文；越权读会让审核与隐私口径失控 |
| 快照字段 | 只写最小已脱敏字段：`schema_version`、`paired`、`device_name`、`place_name`、`anniversary_title`、`anniversary_date`、`updated_at` | 无令牌、无 UMO/设备指纹、无健康原始数据、无经纬度 |
| 降级 | App Group 不可用（免费 Apple ID / 未开 capability）⇒ 读写**静默跳过**（`isAvailable = false`），扩展恒显中性空态「还没有可展示的内容」；**不伪造**配对态或数字 | ADR-0004 §4 第 6 条：不得出现「已同步」类虚假状态 |
| 深链 | 首版**不设** widgetURL/Link（无 home 路由），点按只打开 App 根页 | 真实缺口写进 docs/05 #9 与 docs/12，不假装可跳到具体页 |
| 刷新 | Timeline 30 分钟；App 侧 `WidgetCenter.shared.reloadAllTimelines()` 在 /status 成功与退出配对后触发 | 系统预算内，避免为刷而刷 |

## 3. 硬线（违反即回退）

1. 扩展 `CompanionWidget/` 内**禁止** `import HealthKit` / `CoreLocation` / `Network`；只允许 SwiftUI / WidgetKit / Foundation / CompanionKit。
2. `CompanionKit` 侧新增文件仍守 R4（Foundation-only）；格式化逻辑（今天/昨天/N 天前、倒计时、地点名、空态）必须是纯函数并单测。
3. 快照写入点只有三处：`HomeModel.refresh()` /status 成功后（配对态 + 顺带读一次本机 `saved_places` 刷新 `place_name`）、`SavedPlacesPanelModel.save/delete` 写库并 reload 成功后（只刷 `place_name`）、`SettingsModel.signOut` 退出配对后清理。其他功能不得顺手写；地点只写名称，不写坐标。
4. 双侧 entitlements 必须一致（`CompanionApp/CompanionApp.entitlements` + `CompanionWidget/CompanionWidget.entitlements` 同为 `group.com.companion.space`）；改 App Group ID 必须同步改 `WidgetSnapshot.appGroupID` 与本 ADR。
5. 不得为「让构建过」而关闭签名或删 entitlements —— 免费账号签名失败要如实登记，不得用文案占位。

## 4. 与 ADR-0004 的关系

本 ADR 不新增任何系统权限（App Group 是 capability，不是运行时权限），因此不改 ADR-0004 的 10 条硬线，只在 ADR-0004 末尾追加「后续影响（ADR-0005）」一节做交叉引用。

## 5. 后果（诚实缺口）

- 小组件接「配对状态 + 最近更新时间 + 最近更新的常用地点名」（M9c，2026-12-10）：`place_name` 来自本机 `saved_places`（`WidgetPlaceSelector` 取 `updatedAt` 最新一条，并列取 id 大者），无地点写 null；**纪念日仍无 App 侧数据源**（本地库未建纪念日表），`anniversary_*` 保持 null，不为好看造假。
- 免费 Apple ID 无 App Group 的降级路径已实现但**未实测**；真机上的 App Group 读写与 Widget 刷新**未验证**（本仓库无真机）。
- 只有 `.systemMedium` 单部件；Android 的 3 个部件与 DualCity 未一一对应。

## 6. 修订记录

| 日期 | 修订 | 理由 |
|---|---|---|
| 2026-12-10 | §3 写入点由两处扩为三处；§5 常用地点由「未接数据源」改为已接本机 `saved_places`，纪念日维持「无 App 侧数据源」 | 功能矩阵 #9 收口：只接真实本机数据源，不新增定时器/后台任务/网络请求；纪念日不造假 |

## 追加（2026-12-10）

**背景**：§2「深链」一行原决策是「首版不设 widgetURL/Link（无 home 路由），点按只打开 App 根页」，§5 记「只有 .systemMedium 单部件」。功能矩阵 #9 要求补「多尺寸 + 点击回首页」，故追加以下两节；**上面 §2 的深链决策被本节取代，其余决策与 §3 五条硬线不变**。

### A. 多尺寸（取代「只有 medium 单部件」的限制）

| 项 | 追加决策 | 理由 |
|---|---|---|
| 尺寸 | .supportedFamilies([.systemSmall, .systemMedium, .systemLarge]) | 三尺寸覆盖桌面常用形态；DualCity 仍不做，不与 Android 3 个部件假装一一对应 |
| 布局分级 | small = 状态 + 最要紧一行；medium = 主文案 + 一行次文案；large = 主文案 + 「最近地点」「纪念日」分两行 + 只读快照脚注 | 小尺寸放不下就分级，不把字缩到不可读 |
| 共用 | 同一份 WidgetSnapshot、同一套空态文案（WidgetSnapshotFormatter）、同一 jade 色板与圆角 20、只用系统字体 + SF Symbols、**无图片资源** | 单真源，避免「三个部件三套数据/三套文案」 |
| 诚实空态 | 无快照 ⇒ 「还没有可展示的内容」三尺寸逐字一致；纪念日无 App 侧数据源 ⇒ large 逐字「纪念日 · 尚未接入」（WidgetSnapshotFormatter.unwiredAnniversaryText） | ADR-0004 §4 第 6 条：不得出现「已同步」类未确认状态，也不得用假日期填空 |

### B. 点按回首页（取代 §2「深链」一行）

| 项 | 追加决策 | 理由 |
|---|---|---|
| 深链目标 | 新增 DeepLinkRouter.Route.home，解析 companion://home（host 大小写与尾斜杠容错） | 原无 home 目标；新增而非另造第二个「首页」概念 |
| 字面量单一真源 | DeepLinkRouter.homeHost 与 CompanionNotificationTarget.home.rawValue 同为 "home"，WidgetDeepLink.homeURLString = companion://home 由它拼出；单测锁定三者一致 | 不在扩展、App、通知三处各写一份 "home" |
| 点按方式 | 整块部件一个 .widgetURL(WidgetDeepLink.homeURL)，**不设 Link 子控件** | 小组件是整体入口；Link 会把部件切成多个点击区且与整块语义冲突 |
| App 侧接线 | AppRouter.apply(.home) ⇒ selectedTab = 0，且**不依赖配对态**（未配对也立即回根页，不参与冷启动暂存） | 首页永远可达；不因未配对吞掉点按 |
| 降级不变 | 未知目标仍返回 .unknown(reason:) 中文原因、不崩溃、留在首页；通知点击目标映射不变 | 只加一个目标，不改变既有降级路径 |

**硬线补充（与 §3 并列，违反即回退）**：
6. 扩展仍未新增任何网络请求 / HealthKit / CoreLocation / Keychain 读取；widgetURL 只是字符串跳转，不引入网络或权限。
7. 三尺寸不得各自缓存或各自写快照；写入点仍只有 §3 的三处。
8. 不得为「让大尺寸好看」给 WidgetSnapshot 加令牌/UMO/坐标/健康原始数据字段；新增字段必须重新过本 ADR。

**后果**：三尺寸与 home 深链已构建通过，但**真机未验**（尺寸渲染、点按唤起、免费账号降级）；纪念日仍无 App 侧数据源，保持 null 并在 large 如实显示「尚未接入」。


## 7. 追加（2026-12-10）：纪念日字段与空态口径

- 新增显示字段 `anniversary_date_iso`（"YYYY-MM-DD"，与 `anniversary_title` 配套）：App 侧唯一写入点 `WidgetSharedStore.publishAnniversary(title:dateISO:)`，**只写标题与日期**，不写 emoji/备注/时间戳/位置/健康数据；老快照缺该键解码为 nil（可选字段，向后兼容，schema_version 仍为 1）。
- 数据源：本机 SQLite `anniversaries` 表（Migrations v3），日期按「每年同月日」倒数（2/29 非闰年回落 2/28，纯逻辑 `Home/AnniversarySchedule.swift`），不做农历/复杂重复规则。
- 空态口径不变：无数据/日期非法时小组件继续用 `WidgetSnapshotFormatter.unwiredAnniversaryText`（「纪念日 · 尚未接入」），不伪造日期、不宣称已同步服务端。
- §2 快照字段与 §5 写入点的原有硬线（无令牌/UMO/设备指纹/健康原始数据/经纬度、扩展只读、零网络）全部不变；小组件扩展仍不读 SQLite、不看 Keychain。

