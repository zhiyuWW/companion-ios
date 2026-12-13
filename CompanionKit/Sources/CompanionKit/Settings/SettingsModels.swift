import Foundation

/// 设置页主题模式（对齐 Android `ThemeMode`：SettingsScreen.kt:389/:794「跟随系统/温润浅纸/…」）。
public enum ThemeMode: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 地图显示偏好（Android SettingsScreen.kt:486「完整地图/纯净陪伴」；默认完整地图，见 :1700）。
/// 只落本机 UserDefaults；地图页与桌面小组件读取该偏好的联动尚未接线（桌面小组件本身已由 M9b/M9d 交付）。
public enum MapDisplayPreference: String, Codable, CaseIterable, Sendable {
    case full
    case companionOnly

    public var title: String {
        switch self {
        case .full: return "完整地图"
        case .companionOnly: return "纯净陪伴"
        }
    }

    public var subtitle: String {
        switch self {
        case .full: return "显示地图标签页与坐标纠偏"
        case .companionOnly: return "隐藏地图与多余定位入口，更省电"
        }
    }
}

/// 本地设置快照（非敏感，UserDefaults 持久化；令牌仍只进 Keychain，R7）。
public struct AppSettings: Codable, Equatable, Sendable {
    public var themeMode: ThemeMode
    public var hapticsEnabled: Bool
    /// 健康数据投递开关（App 内，默认**开**；口径向安卓看齐 = 保留上报）。
    /// 关闭后只在本机读取并展示健康数据，`HealthUploadService` 不再探测端点、不入队（见 docs/13）。
    public var healthUploadEnabled: Bool
    public var mapDisplay: MapDisplayPreference
    /// A13 本地自选媒体（M28）：只存 `custom_media/` 下的**文件名**，不存绝对路径
    /// （iOS 应用容器路径在升级/重装后会变；上游 Android 存绝对路径，见 PrivacySettings.kt:274-276）。
    public var customAvatarPath: String
    public var dayWallpaperPath: String
    public var nightWallpaperPath: String

    public init(
        themeMode: ThemeMode = .system,
        hapticsEnabled: Bool = true,
        healthUploadEnabled: Bool = HealthUploadPolicy.defaultEnabled,
        mapDisplay: MapDisplayPreference = .full,
        customAvatarPath: String = "",
        dayWallpaperPath: String = "",
        nightWallpaperPath: String = ""
    ) {
        self.themeMode = themeMode
        self.hapticsEnabled = hapticsEnabled
        self.healthUploadEnabled = healthUploadEnabled
        self.mapDisplay = mapDisplay
        self.customAvatarPath = customAvatarPath
        self.dayWallpaperPath = dayWallpaperPath
        self.nightWallpaperPath = nightWallpaperPath
    }

    /// 缺字段/旧数据按默认值补齐，不因单个键损坏丢整份设置。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themeMode = try c.decodeIfPresent(ThemeMode.self, forKey: .themeMode) ?? .system
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true
        // 旧版本设置没有该键：默认开（默认关会与安卓口径相反，见 docs/12 §2.1）。
        healthUploadEnabled = try c.decodeIfPresent(Bool.self, forKey: .healthUploadEnabled) ?? HealthUploadPolicy.defaultEnabled
        mapDisplay = try c.decodeIfPresent(MapDisplayPreference.self, forKey: .mapDisplay) ?? .full
        customAvatarPath = try c.decodeIfPresent(String.self, forKey: .customAvatarPath) ?? ""
        dayWallpaperPath = try c.decodeIfPresent(String.self, forKey: .dayWallpaperPath) ?? ""
        nightWallpaperPath = try c.decodeIfPresent(String.self, forKey: .nightWallpaperPath) ?? ""
    }
}

/// `AppSettings` 的 UserDefaults 仓储。破坏性重置只回滚外观（主题/色板），
/// 不动配对与地图偏好（对齐 Android「清理临时缓存并恢复默认外观」文案：SettingsScreen.kt:2187）。
public final class SettingsStore {
    public static let dataKey = "companion.settings.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: Self.dataKey) else { return AppSettings() }
        return Self.decode(data)
    }

    public func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.dataKey)
    }

    /// 清缓存并恢复默认外观：主题回「跟随系统」，本地头像/壁纸一并清空
    /// （对齐 Android safeResetUiPreservingTokens：SettingsViewModel.kt:992-1005 清 customAvatarPath 与动态种子）；
    /// 触觉/地图偏好保留。
    @discardableResult
    public func resetAppearance() -> AppSettings {
        var settings = load()
        settings.themeMode = .system
        settings.customAvatarPath = ""
        settings.dayWallpaperPath = ""
        settings.nightWallpaperPath = ""
        save(settings)
        return settings
    }

    /// 损坏数据回落默认值（不抛错、不清库）。
    public static func decode(_ data: Data) -> AppSettings {
        (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }
}

/// 设置分区（标题/摘要逐字取自 Android SettingsPureCompanionPolicy.kt:134-154 的 `SettingsHubCategory`）。
public enum SettingsCategory: String, CaseIterable, Sendable {
    case connection
    case appearance
    case lifeHealth
    case privacyAbout

    public var title: String {
        switch self {
        case .connection: return "小屋连接"
        case .appearance: return "视觉与感官"
        case .lifeHealth: return "生活与健康感知"
        case .privacyAbout: return "隐私与关于"
        }
    }

    public var subtitle: String {
        switch self {
        case .connection: return "配对状态、伙伴称呼、连接诊断与地图显示"
        case .appearance: return "主题色板、头像壁纸、桌面图标与触觉反馈"
        case .lifeHealth: return "生活小动态、情景锚点、健康步数、听歌与作息"
        case .privacyAbout: return "隐私透明说明、后台常驻引导、高级调试与版本"
        }
    }

    public var systemImage: String {
        switch self {
        case .connection: return "wifi"
        case .appearance: return "paintpalette"
        case .lifeHealth: return "heart.text.square"
        case .privacyAbout: return "lock.shield"
        }
    }
}

/// 设置项的 iOS 可操作状态（用于诚实标注，不假装可改）。
public enum SettingsItemAvailability: String, Sendable {
    /// 可设置。
    case actionable
    /// 只读展示。
    case readOnly
    /// iOS 暂未接入（缺权限/平台/里程碑）。
    case notIntegrated
    /// 服务端缺端点，等上游（不得擅自改服务端）。
    case serverMissing
    /// iOS 平台本身不提供该能力（不是「以后做」，是平台无等价 API）。
    case platformUnavailable
    /// D7 押后（Android 有、本轮不做）。
    case deferred

    public var badge: String {
        switch self {
        case .actionable: return "可设置"
        case .readOnly: return "只读"
        case .notIntegrated: return "暂未接入"
        case .serverMissing: return "服务端缺失"
        case .platformUnavailable: return "平台不支持"
        case .deferred: return "押后"
        }
    }
}

/// 一条设置项：标题 + 说明 + Android 出处 + iOS 状态（Android 清单在 iOS 逐项可找到的载体）。
public struct SettingsItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let androidSource: String
    public let availability: SettingsItemAvailability

    public init(id: String, title: String, detail: String? = nil, androidSource: String, availability: SettingsItemAvailability) {
        self.id = id
        self.title = title
        self.detail = detail
        self.androidSource = androidSource
        self.availability = availability
    }
}

/// 设置清单（纯数据，可单测）。Android 出处行号见伴随文档 docs/02-code-map.md §1.11。
public enum SettingsCatalog {
    public static func items(in category: SettingsCategory) -> [SettingsItem] {
        switch category {
        case .connection: return connectionItems
        case .appearance: return appearanceItems
        case .lifeHealth: return lifeHealthItems
        case .privacyAbout: return privacyAboutItems
        }
    }

    public static var allItems: [SettingsItem] {
        SettingsCategory.allCases.flatMap(items(in:))
    }

    /// 按实时网关能力位（`ServerCapabilities`）动态解析设置条目状态，避免连接 7.5.10+ V2 网关时仍显示旧版 7.5.7「服务端缺失」。
    public static func resolvedItems(
        in category: SettingsCategory,
        capabilities: ServerCapabilities,
        isV2Gateway: Bool = false
    ) -> [SettingsItem] {
        let base = items(in: category)
        guard capabilities.statusProbed || isV2Gateway else { return base }
        return base.map { item in
            switch item.id {
            case "life.routine":
                if capabilities.healthSnapshotSupported && isV2Gateway {
                    return SettingsItem(
                        id: item.id,
                        title: item.title,
                        detail: "已接入并支持自动上报：HealthKit 睡眠 / 静息心率 / HRV / 运动 / 步数经 POST /health/snapshot 按天幂等同步到网关（可在上方随时关闭投递）",
                        androidSource: item.androidSource,
                        availability: .actionable
                    )
                }
                return item
            case "life.greeting":
                if capabilities.lifeSignalsSupported && isV2Gateway {
                    return SettingsItem(
                        id: item.id,
                        title: item.title,
                        detail: "服务端已开通 POST /device/life-signals，本机通知与权限三态已就绪，可用于日常问候与生活动态同步",
                        androidSource: item.androidSource,
                        availability: .actionable
                    )
                }
                return SettingsItem(
                    id: item.id,
                    title: item.title,
                    detail: "本机通知能力已接入；当前连接的网关未开通 POST /device/life-signals，暂不同步生活动态",
                    androidSource: item.androidSource,
                    availability: .serverMissing
                )
            case "life.travel":
                if (capabilities.travelPlanSupported || capabilities.travelEventsSupported) && isV2Gateway {
                    return SettingsItem(
                        id: item.id,
                        title: item.title,
                        detail: "服务端已开通 /travel/plan 与 /travel/event；可在首页「旅途与出行计划」管理行程并与网关联动",
                        androidSource: item.androidSource,
                        availability: .actionable
                    )
                }
                return SettingsItem(
                    id: item.id,
                    title: item.title,
                    detail: "本机版已实现（首页「旅途与出行计划」）；当前连接的网关未开通 /travel/plan，仅存本机",
                    androidSource: item.androidSource,
                    availability: .serverMissing
                )
            case "privacy.devices":
                if capabilities.qrPairingSupported && isV2Gateway {
                    return SettingsItem(
                        id: item.id,
                        title: item.title,
                        detail: "服务端已开通 /auth/devices 与 /auth/revoke，支持多设备列表查看与远端吊销（含 Android / iOS 平台标识）",
                        androidSource: item.androidSource,
                        availability: .actionable
                    )
                }
                return item
            default:
                return item
            }
        }
    }

    private static let connectionItems: [SettingsItem] = [
        .init(id: "pairing.status", title: "配对状态", androidSource: "SettingsScreen.kt:704 退出配对；SettingsViewModel.kt:407 signOut()", availability: .readOnly),
        .init(id: "pairing.partnerName", title: "伙伴称呼", detail: "服务端 /status 不返回昵称，仅显示服务标识（owner）；Android 昵称取自本地资料", androidSource: "SettingsPureCompanionPolicy.kt:140", availability: .readOnly),
        .init(id: "connection.diagnostics", title: "连接诊断", androidSource: "SettingsScreen.kt:564「连接诊断」；DiagnosticsSheet.kt:136", availability: .actionable),
        .init(id: "map.display", title: "地图显示", detail: "本机偏好（UserDefaults）：完整地图 / 纯净陪伴；地图页与小组件读取该偏好的联动尚未接线", androidSource: "SettingsScreen.kt:486 完整地图/纯净陪伴；:1700 默认关闭", availability: .actionable),
        .init(id: "pairing.signOut", title: "退出配对", detail: "POST /session/close + 清 Keychain 会话令牌，回配对页", androidSource: "SettingsViewModel.kt:407 → GatewayApiClient.kt:306 /session/close", availability: .actionable),
    ]

    private static let appearanceItems: [SettingsItem] = [
        .init(id: "appearance.theme", title: "主题模式", detail: "跟随系统 / 浅色 / 深色，重启仍生效", androidSource: "SettingsScreen.kt:389/794 ThemeMode", availability: .actionable),
        .init(id: "appearance.accent", title: "主题色板", detail: "7 套静态护眼配色 + 随头像取色（M24 主题预设页）", androidSource: "PrivacySettings.kt:12-23 上游 7 套护眼色板枚举；BotanicalPalette.kt:191-231；SettingsScreen.kt:840-905", availability: .actionable),
        .init(id: "appearance.avatarWallpaper", title: "头像与壁纸", detail: "已实现（M28）：本机自选头像 / 白天 / 夜间壁纸，只存 Application Support/custom_media 文件名，不上传", androidSource: "SettingsScreen.kt:1005/1012 背景壁纸", availability: .actionable),
        .init(id: "appearance.appIcon", title: "桌面图标", detail: "已实现（M13b）：9 套图标（1 主图 + 8 备用），走系统 setAlternateIconName 切换", androidSource: "AppIconCustomizerSheet.kt；core/icon/AppIconManager.kt", availability: .actionable),
        .init(id: "appearance.haptics", title: "触觉反馈", detail: "开关状态落 UserDefaults；App 层用 UIFeedbackGenerator", androidSource: "SettingsScreen.kt:1227 触觉反馈强度", availability: .actionable),
    ]

    // 每项按本机真实状态标注：已能用的不留「暂未接入」，缺端点的写清缺哪个端点。
    private static let lifeHealthItems: [SettingsItem] = [
        .init(id: "life.routine", title: "健康作息", detail: "已接入（只读）：HealthKit 睡眠 / 静息心率 / HRV / 运动 / 步数在本机读取，展示在「健康数据（HealthKit）」页；上报端点 /health/snapshot 在网关 7.5.7 未提供，快照只留本机待发队列", androidSource: "LifeSignalsSettingsSection.kt；core/health/HealthConnectBridge.kt", availability: .readOnly),
        .init(id: "life.music", title: "音乐与情景锚点", detail: "平台不支持：iOS 不向第三方 App 提供系统播放状态（无 Android NotificationListener 等价物，docs/05 §6 已定不做）", androidSource: "core/activity/NowPlayingListenerService.kt", availability: .platformUnavailable),
        .init(id: "life.greeting", title: "日常问候", detail: "本机通知能力已接入（本地通知 + 通知权限三态）；「日常问候」业务信号需服务端 POST /device/life-signals（V2 端点，7.5.7 未提供），当前版本不会发送", androidSource: "LifeSignalsSettingsSection.kt（生活小动态）", availability: .serverMissing),
        .init(id: "life.travel", title: "出行", detail: "本机版已实现（首页快捷入口「旅途与出行计划」）：手动记录航班/高铁/通勤，只存本机 UserDefaults、不发请求；服务端 /travel/plan、/travel/event 为 V2 端点、7.5.7 未提供，故无云同步与自动提醒", androidSource: "SettingsScreen.kt:1698；TravelPlanSheet.kt", availability: .serverMissing),
        .init(id: "life.location", title: "位置与共享", detail: "已接入（M17）：共享开关 / 三档采样 / 权限三态 / 前台共享 + 有限后台，位置经 POST /location 上报；「清空云端位置（隐藏行踪）」可用", androidSource: "SettingsScreen.kt:1698/1718 前台/持续后台", availability: .actionable),
    ]

    private static let privacyAboutItems: [SettingsItem] = [
        .init(id: "privacy.disclosure", title: "隐私透明说明", androidSource: "PrivacyDisclosureSheet.kt", availability: .actionable),
        .init(id: "privacy.background", title: "后台刷新引导", detail: "iOS 等效方案：已接入 BGAppRefreshTask（后台 App 刷新），点此检查系统开关、低电量模式与上次后台同步记录", androidSource: "SettingsScreen.kt:1260 BackgroundKeepAliveCard", availability: .actionable),
        .init(id: "privacy.diagnostics", title: "高级调试", androidSource: "SettingsScreen.kt:1888/1950 诊断入口", availability: .actionable),
        .init(id: "privacy.reset", title: "清理临时缓存并恢复默认外观", detail: "不会断开配对；只清图片缓存/临时目录并重置本地外观", androidSource: "SettingsScreen.kt:1975/2187-2190", availability: .actionable),
        .init(id: "privacy.devices", title: "已配对设备管理", detail: "服务端缺失 /auth/devices、/auth/revoke（vendor 无路由，等上游；不擅自改服务端）", androidSource: "GatewayApiClient.kt:252 /auth/devices；:290 /auth/revoke", availability: .serverMissing),
        .init(id: "privacy.about", title: "关于与版本", androidSource: "SettingsScreen.kt:1802 版本；AboutScreen.kt", availability: .actionable),
    ]
}

/// 连接诊断快照（纯逻辑组装，可单测）。字段全部来自 /status 与 /health，不含令牌。
public struct SettingsDiagnostics: Equatable, Sendable {
    public let gatewayAddress: String
    public let reachable: Bool
    public let paired: Bool
    public let userIdentifier: String?
    public let ownerIdentifier: String?
    public let gatewayVersion: String?
    public let apiVersion: String?
    public let executionPath: String?
    public let gamesCount: Int
    public let gamesReady: Bool?
    public let lastError: String?

    public init(gatewayAddress: String, reachable: Bool, paired: Bool, userIdentifier: String?, ownerIdentifier: String?, gatewayVersion: String?, apiVersion: String?, executionPath: String?, gamesCount: Int, gamesReady: Bool?, lastError: String?) {
        self.gatewayAddress = gatewayAddress
        self.reachable = reachable
        self.paired = paired
        self.userIdentifier = userIdentifier
        self.ownerIdentifier = ownerIdentifier
        self.gatewayVersion = gatewayVersion
        self.apiVersion = apiVersion
        self.executionPath = executionPath
        self.gamesCount = gamesCount
        self.gamesReady = gamesReady
        self.lastError = lastError
    }
}

/// 诊断组装：/status 为主数据源，/health 补 gateway_version / execution_path（与 HomeModel 同口径）。
public enum SettingsDiagnosticsBuilder {
    public static func build(
        status: StatusData?,
        health: HealthResponse?,
        gatewayAddress: String,
        reachable: Bool,
        lastError: String?
    ) -> SettingsDiagnostics {
        let executionPath = status?.connections?.executionPath
            ?? status?.reality?.executionPath
            ?? health?.executionPath
        return SettingsDiagnostics(
            gatewayAddress: gatewayAddress,
            reachable: reachable,
            paired: status?.paired ?? false,
            userIdentifier: status?.userID,
            ownerIdentifier: health?.owner,
            gatewayVersion: health?.gatewayVersion,
            apiVersion: status?.apiVersion ?? health?.apiVersion,
            executionPath: executionPath,
            gamesCount: status?.games?.games?.count ?? 0,
            gamesReady: status?.games?.ready,
            lastError: lastError
        )
    }
}

/// 临时缓存清理：只删给定目录下的内容（图片缓存/临时目录），保留目录本身；
/// 对应 Android「清理临时缓存并恢复默认外观」（SettingsScreen.kt:2187）。
public enum SettingsCacheCleaner {
    @discardableResult
    public static func clearContents(of directory: URL, fileManager: FileManager = .default) -> Int {
        guard let entries = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: []) else {
            return 0
        }
        var removed = 0
        for entry in entries {
            do {
                try fileManager.removeItem(at: entry)
                removed += 1
            } catch {
                continue
            }
        }
        return removed
    }
}

// MARK: - M15b 设置内搜索与深链（D7 复刻 Android SettingSearchRegistry + CompanionSearchEngine）
//
// 取证（只读参考仓 /tmp/companion_android）：条目形状 SearchCatalogEntry（SettingSearchRegistry.kt:241-254）；
// 归一化 normalizeSingleChar（CompanionPinyinTable.kt:362-370）；打分与排序 CompanionSearchEngine.kt:160-368/143-148；
// 深链只有整页级 companion://settings（AppDestination.kt:60-72）。逐条 file:line 见 docs 汇报。
// 非 Android 对齐项：L2 拼音与 L3 大白话同义簇未实现（拼音表 360+ 行，M15b 禁新增文件），
// 其余层级与阈值照 Android 顺序执行，见 search 内注释。

/// 设置页内已存在的二级页（M46：搜索条目可直接 push，沿用 RootView 的 NavigationStack，不引入新导航框架）。
/// 只列 SettingsView 里真实存在 NavigationLink 的 4 个页面；目前只有健康数据被搜索条目使用。
public enum SettingsSubpage: String, CaseIterable, Hashable, Sendable {
    case healthSummary = "settings.healthSummary"
    case locationShare = "settings.locationShare"
    case appIcon = "settings.appIcon"
    case themePresets = "settings.themePresets"
    case roomMedia = "settings.roomMedia"
    case readerPreferences = "settings.readerPreferences"

    /// 页面标题（与 SettingsView 里 NavigationLink 的文案一致）。
    public var title: String {
        switch self {
        case .healthSummary: return "健康数据（HealthKit）"
        case .locationShare: return "位置共享"
        case .appIcon: return "桌面图标"
        case .themePresets: return "主题预设"
        case .roomMedia: return "通话与影音"
        case .readerPreferences: return "阅读排版与护眼"
        }
    }
}

/// 首页已存在的功能页（M46：设置内搜索的跨页跳转目标）。
/// App 层用既有 M43 AppRouter 切到首页 Tab 再打开对应页（SearchDestination），不新增路由框架。
public enum SettingsAppPage: String, CaseIterable, Hashable, Sendable {
    case call = "app.call"
    case watch = "app.watch"
    case read = "app.read"
    case work = "app.work"
    case map = "app.map"
    case gameLobby = "app.gameLobby"

    public var title: String {
        switch self {
        case .call: return "语音通话"
        case .watch: return "一起看"
        case .read: return "一起读"
        case .work: return "一起工作"
        case .map: return "地图"
        case .gameLobby: return "游戏大厅"
        }
    }
}

/// 搜索条目的跳转目标。只指向 iOS 上真实存在的控件/页面；Android 有而 iOS 无的条目走 .notMigrated，
/// iOS 有但目标页不存在于设置内的条目走 .notLinked（M46 起把「目标页已存在」的条目接成真实目标）。
public enum SettingsSearchDestination: Equatable, Sendable {
    /// 定位到某个分区卡内的一行：展开分区卡 + 滚动到该行 + 1.2s 高亮
    /// （对齐 Android SettingsFocusCoordinator 两段式 focus，SettingsFocusCoordinator.kt:29-46/96-140）。
    case item(SettingsCategory, itemID: String)
    /// 设置页内已存在的二级页：直接 push（M46）。
    case subpage(SettingsSubpage)
    /// 首页已存在的功能页：切 Tab 后打开（M46，复用 AppRouter）。
    case appPage(SettingsAppPage)
    /// 首页快捷入口面板（M27/A6 五个真实 sheet；M46 接常用地点/纪念日等本机数据面板）。
    case homeQuick(HomeQuickSignal)
    case diagnosticsSheet
    case privacySheet
    case refresh
    case signOut
    case clearCache
    /// iOS 上该功能/面板仍不存在，或只存在于首页且无可跳转入口：如实禁用并给中文原因（不伪造入口）。
    case notLinked(reason: String)
    /// Android 有、iOS 设置页没有对应项：如实标注且不可点击（硬规则：不得伪造入口）。
    case notMigrated(reason: String)

    public var isTappable: Bool {
        switch self {
        case .notMigrated, .notLinked: return false
        default: return true
        }
    }

    public var notMigratedReason: String? {
        if case .notMigrated(let reason) = self { return reason }
        return nil
    }

    /// 未移植 / 入口不在设置页的统一禁用原因（M22 新增 .notLinked）。
    public var disabledReason: String? {
        switch self {
        case .notMigrated(let reason), .notLinked(let reason): return reason
        default: return nil
        }
    }

    /// 稳定目标标识（M46 单测锚点）：只由枚举 rawValue 与条目 id 组成，不随中文文案漂移。
    /// 不可点击的目标返回 nil。
    public var targetIdentifier: String? {
        switch self {
        case .item(let category, let itemID):
            return "item.\(category.rawValue).\(itemID)"
        case .subpage(let page):
            return page.rawValue
        case .appPage(let page):
            return page.rawValue
        case .homeQuick(let signal):
            return "home.quick.\(signal.rawValue)"
        case .notLinked, .notMigrated:
            return nil
        case .diagnosticsSheet:
            return "sheet.diagnostics"
        case .privacySheet:
            return "sheet.privacy"
        case .refresh:
            return "action.refresh"
        case .signOut:
            return "action.signOut"
        case .clearCache:
            return "action.clearCache"
        }
    }
}

/// 命中层级。映射 Android SearchMatchKind：titleExact/titlePrefix/titleContains 同名；keyword → SYNONYM；
/// subtitle → SUBTITLE；category → SUBTITLE（Android 复用，:203-205）；fuzzy → FUZZY；subsequence → SUBSEQUENCE。
public enum SettingsSearchMatchKind: String, Equatable, Sendable {
    case titleExact
    case titlePrefix
    case titleContains
    case keyword
    case subtitle
    case category
    case fuzzy
    case subsequence
    /// Layer 2 拼音全拼（CompanionSearchEngine.kt:214-227 PINYIN_FULL）。
    case pinyinFull
    /// Layer 2 拼音首字母 / 同义词拼音（:228-278 PINYIN_INITIALS）。
    case pinyinInitials
    /// Layer 2 汉字+拼音混合（:242-247/288-290 PINYIN_HYBRID）。
    case pinyinHybrid
    /// Layer 3 大白话同义簇（:296-315 SYNONYM_CLUSTER）。
    case synonymCluster
}

/// 一条设置搜索条目（对齐 Android SearchCatalogEntry 的可用子集）。
public struct SettingsSearchEntry: Identifiable, Equatable, Sendable {
    /// Android registry id（未移植条目沿用 Android id）；iOS 独有项用 ios. 前缀。
    public let id: String
    public let title: String
    public let category: SettingsCategory
    /// Android synonyms。
    public let keywords: [String]
    public let destination: SettingsSearchDestination
    /// 对应 SettingsCatalog 条目的 id（若有），供文档与测试对账。
    public let settingsItemID: String?
    /// Android priorityBoost；未取到证据的条目为 0（不臆造）。
    public let priorityBoost: Int
    /// M22：结果桶归属，逐字对齐 Android SearchResultBucket（CompanionSearchEngine.kt:9-14）。
    public let bucket: SettingsSearchResultBucket
    /// M22：上游 SettingSearchRegistry 的三段条目来源；SETTINGS 的 75 条为 nil。
    public let section: SettingsSearchEntrySection?
    /// M22：上游 groupLabel（SettingSearchRegistry.kt:241-254）；SETTINGS 条目回落到 category.title。
    public let groupLabel: String?
    /// M22：上游 groupOrderMap 排序值（SettingSearchRegistry.kt:1490-1500）；nil 时按 category 序号。
    public let groupOrder: Int?

    public init(
        id: String,
        title: String,
        category: SettingsCategory,
        keywords: [String],
        destination: SettingsSearchDestination,
        settingsItemID: String? = nil,
        priorityBoost: Int = 0,
        bucket: SettingsSearchResultBucket = .settings,
        section: SettingsSearchEntrySection? = nil,
        groupLabel: String? = nil,
        groupOrder: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.keywords = keywords
        self.destination = destination
        self.settingsItemID = settingsItemID
        self.priorityBoost = priorityBoost
        self.bucket = bucket
        self.section = section
        self.groupLabel = groupLabel
        self.groupOrder = groupOrder
    }

    /// 结果显示的组名：M22 条目用上游 groupLabel，SETTINGS 条目用分区标题。
    public var displayGroupLabel: String { groupLabel ?? category.title }

    /// 排序权重：M22 条目用上游 groupOrderMap（位置与隐私 4 / 通话与影音 5 / 阅读设置 6 / 陪伴功能 7 / 小游戏 8），
    /// SETTINGS 条目回落到分区序号（0…3），与 M15b 现有排序等价。
    public var sortOrder: Int {
        groupOrder ?? SettingsSearchIndex.sectionOrder(category)
    }

    /// 副标题由目标推导：iOS 与 Android 载体不同，不照抄 Android 副标题以免误导。
    public var subtitle: String {
        switch destination {
        case .item(let category, _): return "\(category.title) · 点击定位并高亮该行"
        case .subpage(let page): return "打开设置子页：\(page.title)"
        case .appPage(let page): return "打开首页功能页：\(page.title)"
        case .homeQuick(let signal): return "打开首页快捷面板：\(HomeQuickRegistry.entry(for: signal).title)"
        case .diagnosticsSheet: return "打开连接诊断弹窗"
        case .privacySheet: return "打开隐私透明说明"
        case .refresh: return "重新拉取 /status 与 /health"
        case .signOut: return "断开连接并清除本机令牌"
        case .clearCache: return "清理缓存并恢复默认外观"
        case .notLinked(let reason): return "入口不在设置页：\(reason)"
        case .notMigrated(let reason): return "未移植：\(reason)"
        }
    }

    public var isTappable: Bool { destination.isTappable }
    /// 是否来自 Android registry（ios. 前缀为 iOS 独有项）。
    public var isAndroidAligned: Bool { !id.hasPrefix("ios.") }
}

/// 一条搜索命中（对齐 Android SearchHit）。
public struct SettingsSearchHit: Equatable, Sendable {
    public let entry: SettingsSearchEntry
    public let score: Int
    public let matchKind: SettingsSearchMatchKind
    public let reason: String?
    /// 标题高亮范围（原始标题 Character 下标；对齐 Android titleHighlightRanges）。
    public let titleHighlight: Range<Int>?
}

/// 搜索归一化与相似度工具（纯 Foundation，可单测）。
public enum SettingsSearchNormalizer {
    /// 逐字符归一化：全角 ASCII → 半角、全角空格 → 空格、ü/Ü → v、小写
    /// （对齐 CompanionPinyinTable.kt:362-370）。
    public static func normalize(_ raw: String) -> String {
        var out = ""
        for character in raw {
            for scalar in String(character).unicodeScalars {
                switch scalar.value {
                case 0x3000: out.append(" ")
                case 0xFF01...0xFF5E: out.append(Character(Unicode.Scalar(scalar.value - 0xFEE0)!))
                case 0x00FC, 0x00DC: out.append("v")
                default: out.append(Character(scalar))
                }
            }
        }
        return out.lowercased()
    }

    /// 归一化后只保留字母/数字（对齐 normalizeCompact，CompanionSearchEngine.kt:442-452）。
    public static func compact(_ raw: String) -> String {
        String(normalize(raw).filter { $0.isLetter || $0.isNumber })
    }

    /// 分词：按空白（含全角空格）切分，逐词归一化并丢空（对齐 tokenizeQuery，:436-440）。
    public static func tokenize(_ raw: String) -> [String] {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .map(compact)
            .filter { !$0.isEmpty }
    }

    /// compact + 「每个 compact 字符来自原始标题的第几个 Character」映射（对齐 normalizeWithIndexMap）。
    static func compactWithIndexMap(_ raw: String) -> (compact: [Character], map: [Int]) {
        var compact: [Character] = []
        var map: [Int] = []
        for (index, character) in raw.enumerated() {
            for folded in normalize(String(character)) where folded.isLetter || folded.isNumber {
                compact.append(folded)
                map.append(index)
            }
        }
        return (compact, map)
    }

    /// 原始标题按非字母数字切段（对齐 extractSegments，:468-482），只保留达到最小长度的段。
    static func segments(_ raw: String, minimumLength: Int = 2) -> [String] {
        var segments: [String] = []
        var current = ""
        for character in raw {
            for folded in normalize(String(character)) {
                if folded.isLetter || folded.isNumber {
                    current.append(folded)
                } else if !current.isEmpty {
                    segments.append(current)
                    current = ""
                }
            }
        }
        if !current.isEmpty { segments.append(current) }
        return segments.filter { $0.count >= minimumLength }
    }

    /// 有序子序列在目标中的最紧跨度（对齐 matchCompactSubsequence，:567-596）。
    static func compactSubsequenceSpan(_ target: [Character], _ query: [Character]) -> Range<Int>? {
        guard !query.isEmpty, target.count >= query.count else { return nil }
        let maxSpan = min(target.count, query.count * 4 + 2)
        var best: Range<Int>?
        var start = indexOf(query[0], in: target, from: 0)
        while let startIndex = start {
            var cursor = startIndex + 1
            var queryIndex = 1
            while queryIndex < query.count && cursor < target.count {
                if target[cursor] == query[queryIndex] { queryIndex += 1 }
                cursor += 1
            }
            if queryIndex == query.count {
                let span = startIndex..<cursor
                if span.count <= maxSpan && (best == nil || span.count < best!.count) { best = span }
            }
            start = indexOf(query[0], in: target, from: startIndex + 1)
        }
        return best
    }

    /// 1 编辑距离（替换/插入/删除/相邻换位，OSA；对齐 damerauLevenshteinDistance，:512-561）。
    /// 距离 >1 时返回 false（调用方只判 ==1，与 Android 提前退出口径一致）。
    public static func editDistanceIsOne(_ a: String, _ b: String) -> Bool {
        let left = Array(a), right = Array(b)
        if abs(left.count - right.count) > 1 { return false }
        if left == right { return true }
        if left.isEmpty || right.isEmpty { return false }
        if left.count == right.count {
            var firstDiff = -1
            var diffs = 0
            for index in 0..<left.count where left[index] != right[index] {
                diffs += 1
                if diffs == 1 {
                    firstDiff = index
                } else if diffs == 2 {
                    guard index == firstDiff + 1,
                          left[firstDiff] == right[index],
                          left[index] == right[firstDiff] else { return false }
                } else {
                    return false
                }
            }
            return true
        }
        let shorter = left.count < right.count ? left : right
        let longer = left.count < right.count ? right : left
        var i = 0, j = 0
        var skipped = false
        while i < shorter.count && j < longer.count {
            if shorter[i] == longer[j] {
                i += 1; j += 1
            } else if skipped {
                return false
            } else {
                skipped = true; j += 1
            }
        }
        return true
    }

    static func indexOf(_ needle: Character, in haystack: [Character], from start: Int) -> Int? {
        guard start < haystack.count else { return nil }
        var index = start
        while index < haystack.count {
            if haystack[index] == needle { return index }
            index += 1
        }
        return nil
    }

    /// 子串首次出现的起始下标（needle 为空返回 nil）。
    static func indexOf(_ needle: [Character], in haystack: [Character]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for start in 0...(haystack.count - needle.count) where Array(haystack[start..<(start + needle.count)]) == needle {
            return start
        }
        return nil
    }
}

/// 设置内搜索索引（SSOT：70 条 Android SETTINGS 条目 + 3 条 iOS 独有入口）。
public enum SettingsSearchIndex {
    public static let entries: [SettingsSearchEntry] = androidAlignedEntries + iosOnlyEntries

    public static func entry(id: String) -> SettingsSearchEntry? {
        entries.first { $0.id == id }
    }

    /// 搜索：多词 AND、打分与排序逐条对齐 Android CompanionSearchEngine.search（:83-151）。
    public static func search(_ rawQuery: String, limit: Int = 30) -> [SettingsSearchHit] {
        let tokens = SettingsSearchNormalizer.tokenize(rawQuery)
        guard !tokens.isEmpty else { return [] }
        let combined = tokens.count > 1 ? tokens.joined() : tokens[0]
        var hits: [SettingsSearchHit] = []
        for document in documents {
            var total = 0
            var bestScore = -1
            var bestKind = SettingsSearchMatchKind.subsequence
            var bestReason: String?
            var bestHighlight: Range<Int>?
            var matchedAll = true
            for token in tokens {
                guard let match = score(token: token, in: document) else {
                    matchedAll = false
                    break
                }
                total += match.score
                if match.score > bestScore {
                    bestScore = match.score
                    bestKind = match.kind
                    bestReason = match.reason
                    if let highlight = match.highlight { bestHighlight = highlight }
                }
            }
            guard matchedAll else { continue }
            if tokens.count > 1, let whole = score(token: combined, in: document), whole.score >= 600 {
                total += 180
                if let highlight = whole.highlight { bestHighlight = highlight }
            }
            hits.append(SettingsSearchHit(
                entry: document.entry,
                score: total + document.entry.priorityBoost,
                matchKind: bestKind,
                reason: bestReason,
                titleHighlight: bestHighlight
            ))
        }
        hits.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let leftGroup = groupOrder(lhs.entry.category)
            let rightGroup = groupOrder(rhs.entry.category)
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            if lhs.entry.title.count != rhs.entry.title.count { return lhs.entry.title.count < rhs.entry.title.count }
            return lhs.entry.id < rhs.entry.id
        }
        return hits.count > limit ? Array(hits.prefix(limit)) : hits
    }

    /// M22：对任意条目集检索。与 75 条 SETTINGS 走同一套五层打分与排序（仅换了条目集），
    /// 层间阈值 950/620/420 不变（CompanionSearchEngine.kt:208/294/317），bucket 只在调用方过滤条目。
    static func search(_ rawQuery: String, entries: [SettingsSearchEntry], limit: Int) -> [SettingsSearchHit] {
        let tokens = SettingsSearchNormalizer.tokenize(rawQuery)
        guard !tokens.isEmpty else { return [] }
        let combined = tokens.count > 1 ? tokens.joined() : tokens[0]
        let documents = entries.map { Document($0) }
        var hits: [SettingsSearchHit] = []
        for document in documents {
            var total = 0
            var bestScore = -1
            var bestKind = SettingsSearchMatchKind.subsequence
            var bestReason: String?
            var bestHighlight: Range<Int>?
            var matchedAll = true
            for token in tokens {
                guard let match = score(token: token, in: document) else {
                    matchedAll = false
                    break
                }
                total += match.score
                if match.score > bestScore {
                    bestScore = match.score
                    bestKind = match.kind
                    bestReason = match.reason
                    if let highlight = match.highlight { bestHighlight = highlight }
                }
            }
            guard matchedAll else { continue }
            if tokens.count > 1, let whole = score(token: combined, in: document), whole.score >= 600 {
                total += 180
                if let highlight = whole.highlight { bestHighlight = highlight }
            }
            hits.append(SettingsSearchHit(
                entry: document.entry,
                score: total + document.entry.priorityBoost,
                matchKind: bestKind,
                reason: bestReason,
                titleHighlight: bestHighlight
            ))
        }
        hits.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.sortOrder != rhs.entry.sortOrder { return lhs.entry.sortOrder < rhs.entry.sortOrder }
            if lhs.entry.title.count != rhs.entry.title.count { return lhs.entry.title.count < rhs.entry.title.count }
            return lhs.entry.id < rhs.entry.id
        }
        return hits.count > limit ? Array(hits.prefix(limit)) : hits
    }

    /// 分区排序权重：与 Android groupOrderMap（:1490-1500）同序的前 4 组。
    static func groupOrder(_ category: SettingsCategory) -> Int {
        sectionOrder(category)
    }

    /// M22：分区序号（供 SettingsSearchEntry.sortOrder 回落；与原 groupOrder 等价）。
    static func sectionOrder(_ category: SettingsCategory) -> Int {
        SettingsCategory.allCases.firstIndex(of: category) ?? 9
    }

    /// 是否 CJK 统一表意文字（拼音层判「汉字+拼音混合查询」用，对齐 Android isHanzi 口径）。
    static func isHanzi(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    // MARK: - 打分

    private struct TokenMatch {
        let score: Int
        let kind: SettingsSearchMatchKind
        let reason: String?
        let highlight: Range<Int>?
    }

    private struct Document {
        let entry: SettingsSearchEntry
        let titleCompact: [Character]
        let titleIndexMap: [Int]
        let titleSegments: [String]
        let subtitleCompact: [Character]
        let categoryCompact: [Character]
        let keywordCompacts: [String]
        /// M20 拼音层：标题/副标题/同义词的拼音 profile（对齐 IndexedDoc.titleProfile 等）。
        let titleProfile: SettingsPinyinProfile
        let subtitleProfile: SettingsPinyinProfile
        let keywordProfiles: [SettingsPinyinProfile]

        init(_ entry: SettingsSearchEntry) {
            let (compact, map) = SettingsSearchNormalizer.compactWithIndexMap(entry.title)
            self.entry = entry
            titleCompact = compact
            titleIndexMap = map
            titleSegments = SettingsSearchNormalizer.segments(entry.title)
            subtitleCompact = Array(SettingsSearchNormalizer.compact(entry.subtitle))
            categoryCompact = Array(SettingsSearchNormalizer.compact(entry.category.title + entry.category.subtitle))
            keywordCompacts = entry.keywords.map(SettingsSearchNormalizer.compact).filter { !$0.isEmpty }
            titleProfile = SettingsPinyinTable.profile(for: entry.title)
            subtitleProfile = SettingsPinyinTable.profile(for: entry.subtitle, maxVariants: 4)
            keywordProfiles = entry.keywords.map { SettingsPinyinTable.profile(for: $0) }
        }
    }

    private static let documents: [Document] = entries.map { Document($0) }

    private static func score(token: String, in document: Document) -> TokenMatch? {
        let tokenCharacters = Array(token)
        guard !tokenCharacters.isEmpty else { return nil }
        let isASCIIAlpha = tokenCharacters.allSatisfy { $0.isASCII && $0.isLowercase && $0.isLetter }
        let hasHanzi = tokenCharacters.contains(where: SettingsSearchIndex.isHanzi)
        let hasASCIILetter = tokenCharacters.contains { $0.isASCII && $0.isLetter }
        // Android isMixedPinyinHanzi（:163）：既含 ASCII 字母又含汉字，如 "mb玻璃"。
        let isMixedPinyinHanzi = !isASCIIAlpha && hasASCIILetter && hasHanzi
        var best: TokenMatch?

        func consider(_ candidate: TokenMatch) {
            if best == nil || candidate.score > best!.score { best = candidate }
        }

        // Layer 1：直接归一化匹配（CompanionSearchEngine.kt:172-208）
        if let start = SettingsSearchNormalizer.indexOf(tokenCharacters, in: document.titleCompact) {
            let end = start + tokenCharacters.count - 1
            let highlight = document.titleIndexMap[start]..<(document.titleIndexMap[end] + 1)
            if document.titleCompact == tokenCharacters {
                consider(TokenMatch(score: 1200, kind: .titleExact, reason: nil, highlight: highlight))
            } else if start == 0 {
                consider(TokenMatch(score: 950, kind: .titlePrefix, reason: nil, highlight: highlight))
            } else {
                consider(TokenMatch(score: 760, kind: .titleContains, reason: nil, highlight: highlight))
            }
        }
        for (index, keyword) in document.keywordCompacts.enumerated() {
            let keywordCharacters = Array(keyword)
            guard let start = SettingsSearchNormalizer.indexOf(tokenCharacters, in: keywordCharacters) else { continue }
            let keywordScore: Int
            if keyword == token {
                keywordScore = 740
            } else if start == 0 {
                keywordScore = 680
            } else {
                keywordScore = 640
            }
            consider(TokenMatch(score: keywordScore, kind: .keyword,
                                reason: "关键词：\(document.entry.keywords[index])", highlight: nil))
        }
        if SettingsSearchNormalizer.indexOf(tokenCharacters, in: document.subtitleCompact) != nil {
            consider(TokenMatch(score: 380, kind: .subtitle, reason: nil, highlight: nil))
        }
        if SettingsSearchNormalizer.indexOf(tokenCharacters, in: document.categoryCompact) != nil {
            consider(TokenMatch(score: 300, kind: .category, reason: "分区：\(document.entry.category.title)", highlight: nil))
        }
        if let best, best.score >= 950 { return best }

        // Layer 2：中文拼音引擎（全拼 / 首字母 / 汉字+拼音混合）——对齐 CompanionSearchEngine.kt:210-292。
        if isASCIIAlpha || isMixedPinyinHanzi {
            if isASCIIAlpha {
                // 2a：标题全拼（PINYIN_FULL，:214-227）
                for full in document.titleProfile.fullVariants {
                    let pinyinScore: Int
                    if full == token {
                        pinyinScore = 880
                    } else if full.hasPrefix(token) {
                        pinyinScore = 780
                    } else if full.contains(token) {
                        pinyinScore = 660
                    } else {
                        continue
                    }
                    let span = SettingsPinyinTable.matchHybridSpan(document.titleProfile, token)
                    consider(TokenMatch(score: pinyinScore, kind: .pinyinFull, reason: "拼音匹配", highlight: span))
                }
                // 2a：标题首字母（PINYIN_INITIALS，:228-239）
                for initials in document.titleProfile.initialsVariants {
                    let pinyinScore: Int
                    if initials == token {
                        pinyinScore = 820
                    } else if initials.hasPrefix(token) {
                        pinyinScore = 720
                    } else if initials.contains(token) {
                        pinyinScore = 620
                    } else {
                        continue
                    }
                    let span = SettingsPinyinTable.matchHybridSpan(document.titleProfile, token)
                    consider(TokenMatch(score: pinyinScore, kind: .pinyinInitials, reason: "首字母匹配", highlight: span))
                }
            }
            // 2b：标题混合匹配（"mb玻璃" → "毛玻璃"，:242-247）
            if let span = SettingsPinyinTable.matchHybridSpan(document.titleProfile, token) {
                let baseScore = span.lowerBound == 0 ? 700 : 610
                consider(TokenMatch(score: baseScore, kind: .pinyinHybrid, reason: "拼音匹配", highlight: span))
            }
            // 2c：同义词拼音（:249-278）
            for (index, profile) in document.keywordProfiles.enumerated() {
                var pinyinScore = 0
                if isASCIIAlpha {
                    for full in profile.fullVariants {
                        if full == token {
                            pinyinScore = max(pinyinScore, 700)
                        } else if full.hasPrefix(token), tokenCharacters.count >= 2 {
                            pinyinScore = max(pinyinScore, 630)
                        } else if full.contains(token), tokenCharacters.count >= 3 {
                            pinyinScore = max(pinyinScore, 580)
                        }
                    }
                    for initials in profile.initialsVariants {
                        if initials == token {
                            pinyinScore = max(pinyinScore, 680)
                        } else if initials.hasPrefix(token), tokenCharacters.count >= 2 {
                            pinyinScore = max(pinyinScore, 610)
                        } else if initials.contains(token), tokenCharacters.count >= 2 {
                            pinyinScore = max(pinyinScore, 560)
                        }
                    }
                }
                if pinyinScore == 0,
                   SettingsPinyinTable.matchHybridSpan(profile, token) != nil {
                    pinyinScore = 590
                }
                if pinyinScore > 0 {
                    consider(TokenMatch(score: pinyinScore, kind: .pinyinInitials,
                                        reason: "拼音：\(document.entry.keywords[index])", highlight: nil))
                }
            }
            // 2d：副标题拼音（长度 ≥2，防止单字母噪声，:280-291）
            if tokenCharacters.count >= 2 {
                if isASCIIAlpha {
                    let initialsHit = document.subtitleProfile.initialsVariants.contains { $0.contains(token) }
                    let fullHit = tokenCharacters.count >= 3
                        && document.subtitleProfile.fullVariants.contains { $0.contains(token) }
                    if initialsHit || fullHit {
                        consider(TokenMatch(score: 340, kind: .pinyinInitials, reason: "拼音匹配", highlight: nil))
                    }
                } else if SettingsPinyinTable.matchHybridSpan(document.subtitleProfile, token) != nil {
                    consider(TokenMatch(score: 340, kind: .pinyinHybrid, reason: "拼音匹配", highlight: nil))
                }
            }
        }

        if let best, best.score >= 620 { return best }

        // Layer 3：大白话同义簇（SYNONYM_CLUSTER，:296-315）
        let clusterPeers = SettingsColloquialClusters.peers(of: token)
        if !clusterPeers.isEmpty {
            for peer in clusterPeers {
                let peerCharacters = Array(peer)
                if SettingsSearchNormalizer.indexOf(peerCharacters, in: document.titleCompact) != nil {
                    consider(TokenMatch(score: 470, kind: .synonymCluster, reason: "相关：\(token)", highlight: nil))
                    break
                }
                if document.keywordCompacts.contains(where: {
                    SettingsSearchNormalizer.indexOf(peerCharacters, in: Array($0)) != nil
                }) {
                    consider(TokenMatch(score: 440, kind: .synonymCluster, reason: "相关：\(token)", highlight: nil))
                    break
                }
                if SettingsSearchNormalizer.indexOf(peerCharacters, in: document.subtitleCompact) != nil {
                    consider(TokenMatch(score: 350, kind: .synonymCluster, reason: "相关：\(token)", highlight: nil))
                }
            }
        }

        if let best, best.score >= 420 { return best }

        // Layer 4：1 编辑距离容错（CompanionSearchEngine.kt:320-349）
        let eligibleForFuzzy = (isASCIIAlpha && tokenCharacters.count >= 3) || (!isASCIIAlpha && tokenCharacters.count >= 2)
        if eligibleForFuzzy, (best?.score ?? 0) < 420 {
            for segment in document.titleSegments where SettingsSearchNormalizer.editDistanceIsOne(token, segment) {
                consider(TokenMatch(score: 420, kind: .fuzzy, reason: "近似：\(segment)", highlight: nil))
            }
            for (index, keyword) in document.keywordCompacts.enumerated() where keyword.count >= 2 {
                if SettingsSearchNormalizer.editDistanceIsOne(token, keyword) {
                    consider(TokenMatch(score: 390, kind: .fuzzy,
                                        reason: "近似：\(document.entry.keywords[index])", highlight: nil))
                }
            }
        }
        if let best { return best }

        // Layer 5：有序子序列（CompanionSearchEngine.kt:356-365），只对非纯 ASCII 查询生效
        if tokenCharacters.count >= 2, !isASCIIAlpha,
           let span = SettingsSearchNormalizer.compactSubsequenceSpan(document.titleCompact, tokenCharacters) {
            let penalty = (span.count - tokenCharacters.count) * 18
            let subsequenceScore = min(340, max(130, 340 - penalty))
            let highlight = document.titleIndexMap[span.lowerBound]..<(document.titleIndexMap[span.upperBound - 1] + 1)
            consider(TokenMatch(score: subsequenceScore, kind: .subsequence, reason: nil, highlight: highlight))
        }
        return best
    }

    // MARK: - 条目表
    // MARK: - 条目表

    private static func make(
        _ id: String,
        _ title: String,
        _ category: SettingsCategory,
        _ keywords: [String],
        _ destination: SettingsSearchDestination,
        item: String? = nil,
        boost: Int = 0
    ) -> SettingsSearchEntry {
        SettingsSearchEntry(
            id: id, title: title, category: category, keywords: keywords,
            destination: destination, settingsItemID: item, priorityBoost: boost
        )
    }

    // 未移植条目共用原因（逐条取自 docs/05 与 SettingsCatalog 的 availability 口径）
    private static let noHealth = SettingsSearchDestination.notMigrated(
        reason: "该搜索条目未接线（健康数据已在「健康数据（HealthKit）」页只读展示；/health/snapshot 在 7.5.7 未提供）")
    private static let noLifeCard = SettingsSearchDestination.notMigrated(
        reason: "生活卡片依赖系统通知读取（iOS 平台不支持）与服务端 /device/life-signals（V2，7.5.7 未提供）")
    private static let noNotificationRead = SettingsSearchDestination.notMigrated(
        reason: "平台不支持：iOS 无通知读取权限（docs/05 §6）；服务端 /device/life-signals 亦未提供")
    private static let noKeepAlive = SettingsSearchDestination.notMigrated(
        reason: "平台不支持：iOS 无常驻后台服务（BGTaskScheduler 只能尽力），无 Android OEM 保活等价物")
    private static let noAvatarWallpaper = SettingsSearchDestination.notMigrated(
        reason: "该搜索条目未接线（头像/日间/夜间壁纸已在设置页「头像与壁纸」区可用）")

    /// 70 条 Android SETTINGS bucket 条目（id/标题/关键词逐条取自 SettingSearchRegistry.kt:309-1418）。
    private static let androidAlignedEntries: [SettingsSearchEntry] = [
        // 卡 1：小屋连接（7）
        make("conn_status", "小屋连接状态与地址", .connection,
             ["连接状态", "在线", "离线", "服务器地址", "ip", "局域网", "连不上"],
             .item(.connection, itemID: "pairing.status"), item: "pairing.status"),
        make("conn_pairing", "重新配对连接", .connection,
             ["扫码", "扫一扫", "二维码", "配对", "令牌", "token", "换电脑", "换手机", "重连", "局域网", "sm"],
             .notMigrated(reason: "设置页无「重新配对」入口（已配对时首页有「重新配对」按钮；未配对时 RootView 直接展示配对页）")),
        make("conn_diagnostics", "连接诊断与一键修复", .connection,
             ["诊断", "连不上", "断线", "断连", "修复", "体检", "排查", "网络异常", "zd"],
             .diagnosticsSheet, item: "connection.diagnostics", boost: 40),
        make("conn_map_feature_mode", "地图功能显示模式", .connection,
             ["地图显示", "纯净陪伴", "纯净模式", "隐藏地图", "开启地图", "地图开关", "完整地图", "地图"],
             .item(.connection, itemID: "map.display"), item: "map.display", boost: 50),
        make("conn_role_alias", "伙伴称呼自定义", .connection,
             ["改名", "昵称", "称呼", "叫什么", "备注名", "自定义名字", "伙伴名字"],
             .notMigrated(reason: "iOS 只读展示伙伴称呼：服务端 /status 不返回昵称，改名未移植"), item: "pairing.partnerName"),
        make("conn_paired_devices", "管理已配对设备与移除", .connection,
             ["已配对设备", "设备管理", "移除设备", "踢下线", "解绑手机", "旧手机"],
             .notMigrated(reason: "服务端缺失 /auth/devices、/auth/revoke（vendor 无路由）"), item: "privacy.devices"),
        make("conn_sign_out", "退出配对", .connection,
             ["退出登录", "断开连接", "解除配对", "解绑", "注销"],
             .signOut, item: "pairing.signOut"),
        // 卡 2：视觉与感官（12）
        make("app_theme_mode", "主题外观与深浅模式", .appearance,
             ["换肤", "皮肤", "主题", "深色", "暗夜", "夜间模式", "浅色", "白天", "昼夜", "外观"],
             .item(.appearance, itemID: "appearance.theme"), item: "appearance.theme", boost: 70),
        make("app_dynamic_avatar_theme", "随伙伴头像自动取色", .appearance,
             ["头像取色", "动态取色", "染色", "换肤", "皮肤", "主题色", "配色", "oklch", "tx"],
             .notMigrated(reason: "该搜索条目未接线（头像动态取色已随主题引擎提供，无种子回落 jade）")),
        make("app_accent_palette", "主题色板（7 套护眼配色）", .appearance,
             ["配色", "色板", "颜色", "换肤", "皮肤", "薄荷", "玫瑰", "丁香", "换颜色"],
             .item(.appearance, itemID: "appearance.accent"), item: "appearance.accent", boost: 55),
        make("app_frosted_depth", "卡片通透质感与毛玻璃", .appearance,
             ["毛玻璃", "磨砂", "透明", "半透明", "通透", "虚化", "高斯模糊", "rendereffect", "mbl"],
             .notMigrated(reason: "毛玻璃/通透质感未移植")),
        make("app_custom_avatar", "本地伙伴头像裁剪与恢复", .appearance,
             ["换头像", "头像", "裁剪头像", "恢复头像", "伙伴头像", "tx", "touxiang"],
             noAvatarWallpaper, item: "appearance.avatarWallpaper"),
        make("app_day_wallpaper", "浅色日间背景壁纸", .appearance,
             ["壁纸", "日间壁纸", "浅色壁纸", "背景图", "换背景", "首页背景"],
             noAvatarWallpaper, item: "appearance.avatarWallpaper"),
        make("app_night_wallpaper", "深色夜间背景壁纸", .appearance,
             ["壁纸", "夜间壁纸", "深色壁纸", "暗夜壁纸", "背景图", "换背景"],
             noAvatarWallpaper, item: "appearance.avatarWallpaper"),
        make("app_icon_customizer", "更换应用图标与名称", .appearance,
             ["换图标", "应用图标", "桌面图标", "图标", "改图标", "自定义图标", "app图标"],
             .item(.appearance, itemID: "appearance.appIcon"), item: "appearance.appIcon"),
        make("app_icon_pin_avatar", "用伙伴头像设为桌面图标", .appearance,
             ["头像图标", "桌面图标", "快捷方式", "伙伴头像桌面", "固定桌面", "tx"],
             .notMigrated(reason: "伙伴头像设为图标未移植")),
        make("app_atmosphere_particles", "天气与窗灯氛围粒子", .appearance,
             ["粒子", "氛围", "动画", "下雪", "下雨", "特效", "省电动画"],
             .notMigrated(reason: "氛围粒子未移植")),
        make("app_haptic_intensity", "触觉反馈强度与试震", .appearance,
             ["震动", "振动", "触感", "手感", "马达", "试震", "关闭震动"],
             .item(.appearance, itemID: "appearance.haptics"), item: "appearance.haptics"),
        make("app_live_updates", "状态栏实时胶囊提醒", .appearance,
             ["实时胶囊", "状态栏", "常驻通知", "灵动胶囊", "胶囊提醒", "通知栏"],
             .notMigrated(reason: "状态栏实时胶囊未移植")),
        // 卡 3：生活与健康感知（39）——逐条如实标注（平台不支持 / 缺端点 / 已接入但无条目级入口）
        make("life_health_master", "健康作息守护总开关", .lifeHealth,
             ["健康", "作息", "健康守护", "计步", "运动健康", "步数", "睡眠", "心率"], noHealth, item: "life.routine"),
        make("life_health_steps", "今日步数记录", .lifeHealth,
             ["步数", "计步", "走路", "步行", "微信运动", "bs"], noHealth),
        make("life_health_sleep", "昨晚睡眠时长", .lifeHealth,
             ["睡眠", "睡觉", "熬夜", "失眠", "作息时长"], noHealth),
        make("life_health_heart_rate", "静息心率记录", .lifeHealth,
             ["心率", "心跳", "脉搏", "静息心率"], noHealth),
        make("life_health_blood_pressure", "血压记录", .lifeHealth,
             ["血压", "高压低压", "健康数据"], noHealth),
        make("life_health_exercise", "运动记录（跑步与健身）", .lifeHealth,
             ["运动", "跑步", "健身", "骑行", "锻炼", "体能"], noHealth),
        make("life_health_permissions_sync", "健康权限授权与立即同步", .lifeHealth,
             ["健康权限", "计步权限", "授权健康", "同步步数", "health connect", "健康连接"], noHealth),
        make("life_now_playing", "正在听的歌与播客", .lifeHealth,
             ["听歌", "音乐", "播客", "小宇宙", "网易云", "qq音乐", "媒体读取", "在听什么"],
             .notMigrated(reason: "平台不支持：iOS 无系统播放状态读取 API（docs/05 §6）"),
             item: "life.music"),
        make("life_gentle_routine", "早安与晚安作息感知", .lifeHealth,
             ["早安", "晚安", "起床", "睡觉提醒", "作息", "亮屏熄屏"],
             .notMigrated(reason: "该搜索条目未接线（本机通知已接入；作息感知信号需服务端 POST /device/life-signals，7.5.7 未提供）"), item: "life.routine"),
        make("life_outing_greeting", "出行与日常打招呼节奏", .lifeHealth,
             ["打招呼", "主动关心", "报平安", "太吵", "免打扰", "静默", "频率", "话太多"],
             .notMigrated(reason: "该搜索条目未接线（本机通知已接入；日常问候信号需服务端 POST /device/life-signals，7.5.7 未提供）"), item: "life.greeting"),
        make("life_signals_master", "生活小动态感知总开关", .lifeHealth,
             ["生活卡片", "生活动态", "外卖卡片", "奶茶卡片", "快递卡片", "自动提醒", "通知感知"], noNotificationRead),
        make("life_signals_notif_access", "开启通知使用权引导", .lifeHealth,
             ["通知使用权", "通知权限", "监听通知", "三步引导", "开启通知权", "收不到卡片"], noNotificationRead),
        make("life_signals_detail_level", "数据共享精细度（4 档切换）", .lifeHealth,
             ["精细度", "详细程度", "脱敏", "遮蔽", "极简状态", "全量原始", "共享程度"], noNotificationRead),
        make("life_signals_transient_ttl", "取餐码与取件码保留时长", .lifeHealth,
             ["取餐码", "取件码", "保留", "保留时长", "过期", "淡出", "外卖", "奶茶", "快递"], noNotificationRead),
        make("life_cat_navigation", "导航出行卡片", .lifeHealth,
             ["导航", "高德", "百度导航", "腾讯导航", "开车", "预计到达", "路线"], noLifeCard),
        make("life_cat_travel_tickets", "票务行程卡片（火车与航班）", .lifeHealth,
             ["12306", "高铁", "火车票", "航班", "机票", "航旅纵横", "飞常准", "检票口", "登机口", "车票"], noLifeCard),
        make("life_cat_ride_hailing", "打车行程卡片", .lifeHealth,
             ["打车", "滴滴", "网约车", "高德打车", "出租车", "曹操出行", "t3"], noLifeCard),
        make("life_cat_food_delivery", "外卖配送卡片", .lifeHealth,
             ["外卖", "美团", "饿了么", "点餐", "骑手", "送餐", "干饭", "wm"], noLifeCard),
        make("life_cat_drink_pickup", "饮品取餐卡片（奶茶与咖啡）", .lifeHealth,
             ["奶茶", "咖啡", "瑞幸", "霸王茶姬", "喜茶", "星巴克", "库迪", "饮品", "取餐码", "nc"], noLifeCard),
        make("life_cat_parcel_delivery", "快递取件卡片", .lifeHealth,
             ["快递", "菜鸟", "顺丰", "京东快递", "驿站", "包裹", "取件码"], noLifeCard),
        make("life_cat_weather_alert", "极端天气预警卡片", .lifeHealth,
             ["天气预警", "暴雨", "台风", "大风", "彩云天气", "墨迹天气", "极端天气"], noLifeCard),
        make("life_cat_entertainment_events", "电影与演出卡片", .lifeHealth,
             ["电影票", "演出", "猫眼", "淘票票", "大麦", "演唱会", "看电影"], noLifeCard),
        make("life_cat_focus_timer", "专注计时卡片", .lifeHealth,
             ["专注", "番茄钟", "番茄todo", "滴答清单", "forest", "学习", "自习", "计时器"], noLifeCard),
        make("life_cat_bike_sharing", "共享骑行卡片", .lifeHealth,
             ["共享单车", "骑车", "骑行", "哈啰", "美团单车", "单车"], noLifeCard),
        make("life_cat_dining_queue", "餐饮排号卡片", .lifeHealth,
             ["排号", "排队", "海底捞", "餐厅", "叫号", "美味不用等", "吃饭"], noLifeCard),
        make("life_cat_grocery_hotel", "生鲜与酒旅卡片", .lifeHealth,
             ["买菜", "生鲜", "盒马", "叮咚", "酒店", "携程", "飞猪", "去哪儿", "住宿"], noLifeCard),
        make("life_cat_sensitive_im", "即时通讯通知感知", .lifeHealth,
             ["微信", "wx", "qq", "飞书", "钉钉", "telegram", "聊天消息", "即时通讯"], noNotificationRead),
        make("life_cat_sensitive_sms_otp", "短信与验证码感知", .lifeHealth,
             ["短信", "验证码", "信息", "sms", "otp"], noNotificationRead),
        make("life_cat_sensitive_finance", "银行与支付通知感知", .lifeHealth,
             ["银行", "支付", "支付宝", "云闪付", "账单", "动账", "消费"], noNotificationRead),
        make("life_cat_sensitive_email", "电子邮件通知感知", .lifeHealth,
             ["邮箱", "邮件", "email", "工作邮件", "收件箱"], noNotificationRead),
        make("life_cat_sensitive_security", "安全与验证应用感知", .lifeHealth,
             ["安全应用", "验证器", "密码管理", "二次验证", "令牌应用"], noNotificationRead),
        make("life_custom_app_whitelist", "自定义已安装应用白名单", .lifeHealth,
             ["白名单", "自定义应用", "已安装应用", "添加应用", "选择软件", "任意应用"],
             .notMigrated(reason: "平台不支持：iOS 不向第三方 App 暴露已安装应用清单")),
        make("life_system_context_master", "系统原生情景感知", .lifeHealth,
             ["情景感知", "零耗电", "车载蓝牙", "耳机", "勿扰", "闹钟", "低电量", "行车静音", "省电"],
             .notMigrated(reason: "平台不支持：iOS 无勿扰/闹钟/低电量等系统情景读取等价 API")),
        make("life_wifi_anchors", "Wi-Fi 家与公司快捷锚点", .lifeHealth,
             ["wifi", "无线网", "到家", "公司wifi", "家wifi", "省电", "耗电", "锚点", "ssid"],
             .notMigrated(reason: "平台不支持：iOS 无法读取 Wi-Fi SSID 作家/公司锚点")),
        make("life_foreground_activity", "当前在忙什么", .lifeHealth,
             ["在忙什么", "当前应用", "应用使用情况", "使用权限", "前台状态"],
             .notMigrated(reason: "平台不支持：iOS 不向第三方 App 暴露前台应用使用情况")),
        make("life_activity_privacy", "活动感知隐私保护模式", .lifeHealth,
             ["隐藏应用", "隐私保护", "不暴露软件", "私密应用", "隐私"],
             .notMigrated(reason: "平台不支持：iOS 不向第三方 App 暴露前台应用使用情况")),
        make("life_screen_heartbeat", "在线状态同步", .lifeHealth,
             ["亮屏", "在线同步", "心跳", "来了", "在线状态"],
             .notMigrated(reason: "平台不支持：iOS 无法感知其他 App 亮屏；事件 WS /events/ws 亦未提供")),
        make("life_location_sharing", "智能省电位置共享", .lifeHealth,
             ["位置共享", "定位", "省电", "耗电", "掉电", "关闭定位", "后台定位", "所在城市", "sd"],
             .notMigrated(reason: "该搜索条目未接线（位置共享与清空云端位置已接入 M17，可在「生活与健康感知 → 位置与共享」进入）"),
             item: "life.location"),
        make("life_map_coord_calibration", "地图位置纠偏", .lifeHealth,
             ["纠偏", "坐标偏移", "定位偏了", "位置不准", "gcj02", "wgs84", "地图", "坐标系"],
             .notMigrated(reason: "该搜索条目未接线（地图坐标纠偏由网页侧处理；常用地点读写路径已做 GCJ02/BD09→WGS84 换算）"), item: "life.location"),
        // 卡 4：隐私与关于（12）
        make("priv_disclosure", "隐私与数据透明说明", .privacyAbout,
             ["隐私说明", "数据安全", "本地保存", "透明说明", "隐私政策", "收集什么"],
             .privacySheet, item: "privacy.disclosure"),
        make("priv_keep_alive_battery", "后台保活：电池与防杀后台", .privacyAbout,
             ["省电", "耗电", "掉电", "发烫", "发热", "杀后台", "保活", "后台", "电池优化", "收不到消息", "断连", "sd"],
             noKeepAlive, item: "privacy.background"),
        make("priv_keep_alive_notif", "后台保活：通知与锁屏权限", .privacyAbout,
             ["通知权限", "锁屏提醒", "收不到通知", "消息不弹", "保活"], noKeepAlive, item: "privacy.background"),
        make("priv_keep_alive_loc_alarm", "后台保活：定位与定时权限", .privacyAbout,
             ["后台定位", "定时保活", "闹钟权限", "锁屏定位", "保活"], noKeepAlive, item: "privacy.background"),
        make("priv_keep_alive_oem_guide", "各品牌手机保活指引", .privacyAbout,
             ["小米", "华为", "荣耀", "oppo", "vivo", "三星", "杀后台", "自启动", "保活指引", "耗电", "掉电", "省电"],
             .notMigrated(reason: "Android OEM 保活指引在 iOS 无对应机制"), item: "privacy.background"),
        make("priv_notif_lab", "本地通知实验室", .privacyAbout,
             ["通知实验室", "离线模拟", "测试卡片", "调试", "脱敏预览", "ringbuffer"],
             .notMigrated(reason: "该搜索条目未接线（通知能力已接入；本地通知实验室在「关于与系统 → 通知设置」内）")),
        make("priv_full_diagnostics", "全链路连接诊断与日志复制", .privacyAbout,
             ["全链路诊断", "复制日志", "导出诊断", "故障排查", "高级调试"],
             .diagnosticsSheet, item: "privacy.diagnostics"),
        make("priv_safe_reset", "清理临时缓存并恢复默认外观", .privacyAbout,
             ["清缓存", "清理缓存", "重置", "恢复默认", "太卡", "释放空间"],
             .clearCache, item: "privacy.reset"),
        make("priv_about_space", "关于陪伴空间与版本信息", .privacyAbout,
             ["关于", "版本号", "版本", "当前版本", "陪伴空间"],
             .item(.privacyAbout, itemID: "privacy.about"), item: "privacy.about"),
        make("priv_check_update", "检查新版本更新", .privacyAbout,
             ["更新", "检查更新", "升级", "新版本", "最新版本", "semver", "release"],
             .notMigrated(reason: "设置页无更新检查入口（Kit 已有 GitHub Releases 检查，接入见 05 矩阵）")),
        make("priv_open_source_repo", "开源仓库与生态联动", .privacyAbout,
             ["开源", "仓库", "源码", "github", "生态", "插件"],
             .notMigrated(reason: "开源仓库入口未移植")),
        make("priv_licenses_privacy", "开源协议与组件致谢", .privacyAbout,
             ["开源协议", "mit", "致谢", "许可", "组件", "版权"],
             .notMigrated(reason: "该搜索条目未接线（开源许可与致谢已在「关于与系统」页展示）")),
    ]

    /// iOS 设置页独有的真实入口（Android 无对应条目，ios. 前缀标记）。
    private static let iosOnlyEntries: [SettingsSearchEntry] = [
        make("ios.connection.refresh", "刷新连接状态", .connection,
             ["刷新", "重新加载", "重试", "连接状态", "status"], .refresh),
        make("ios.appearance.themePresets", "主题预设（OKLCH）", .appearance,
             ["主题预设", "oklch", "配色方案", "动态主题"],
             .item(.appearance, itemID: "appearance.themePresets"), item: "appearance.themePresets"),
        make("ios.appearance.location", "定位权限", .appearance,
             ["定位权限", "位置", "corelocation", "前台定位"],
             .item(.appearance, itemID: "appearance.location"), item: "appearance.location"),
        // M20：M19 落地的两个子页（AppIconSettingsView / ThemeSettingsView）各有独立可点条目，
        // 锚点与 SettingsView.swift:292/294 的 .modifier(anchor(...)) 一致。
        make("ios.appearance.appIconPage", "桌面图标（9 套图标选择页）", .appearance,
             ["桌面图标", "图标页", "图标选择", "9套", "主图", "备用图标", "换图标", "icon"],
             .item(.appearance, itemID: "appearance.appIcon"), item: "appearance.appIcon"),
        make("ios.appearance.themePage", "主题（OKLCH 主题预设页）", .appearance,
             ["主题", "主题预设", "oklch", "预设主题", "换主题", "动态主题", "8套"],
             .item(.appearance, itemID: "appearance.themePresets"), item: "appearance.themePresets"),
    ]

}

/// 设置深链解析结果。
public enum SettingsDeepLinkOutcome: Equatable, Sendable {
    /// 打开设置页（Android companion://settings → OpenSettingsTab，AppDestination.kt:72）。
    case openSettings
    /// 其它 companion:// 主机（pair/moment/map/call/…）不归设置模块接管，交给对应模块，不算错误。
    case passThrough(host: String)
    /// 解析失败：message 是可直接展示的中文错误，不抛异常。
    case failure(message: String)
}

/// 设置深链解析（纯 Foundation）。
///
/// 取证结论：Android 只有整页级设置深链 companion://settings（AppDestination.kt:60-72；
/// AndroidManifest.xml:85-90 只注册了 companion://pair）；不存在 settings/<key> 路由或 Intent extra，
/// 设置内跳转靠 SettingsFocusCoordinator 在页面内展开分区 + 滚动 + 高亮（CompanionNavHost.kt:236-245）。
/// 因此 iOS 也只解析整页级深链；条目级跳转由 SettingsSearchIndex 的 destination 驱动，不走 URL。
public enum SettingsDeepLink {
    public static let scheme = "companion"
    public static let settingsHost = "settings"

    public static func parse(_ url: URL) -> SettingsDeepLinkOutcome {
        guard url.scheme?.lowercased() == scheme else {
            return .failure(message: "不支持的深链：\(url.absoluteString)（期望 companion://settings）")
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return .failure(message: "深链缺少主机名：\(url.absoluteString)")
        }
        if host == settingsHost { return .openSettings }
        return .passThrough(host: host)
    }
}

