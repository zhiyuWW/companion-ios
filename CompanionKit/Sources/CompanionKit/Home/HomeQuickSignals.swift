import Foundation

// 上游取证（D8，R8 只读 /tmp/companion_android）：
// - 信号枚举 core/search/SettingSearchRegistry.kt:164-170（PRIVACY_PANEL / SAVED_PLACES / TRAVEL_PLAN /
//   HEALTH_QUICK / ANNIVERSARIES 五值）。
// - 首页点击 target：feature/home/HomeScreen.kt:178-188 LaunchedEffect(homeQuickSignal)：
//   PRIVACY_PANEL→showPrivacyPreviewSheet、SAVED_PLACES→showPlacesSheet、TRAVEL_PLAN→showTravelPlanSheet、
//   HEALTH_QUICK→showHealthQuickSheet、ANNIVERSARIES→showAnniversarySheet。
// - 数据来源（搜索注册表条目 = 入口文案与检索词）：SettingSearchRegistry.kt:1126-1130（loc_privacy_panel）、
//   :1136-1148（loc_stealth_one_hour）、:1150-1156（loc_revoke_server）、:1158-1166（loc_activity_note）、
//   :1168-1175（loc_saved_places）、:1177-1184（loc_travel_plan）、:1284-1297（nav_anniversaries）、
//   :1300-1318（nav_health_quick）。
// - 无数据降级：上游五个目标 sheet 各有数据源；iOS 健康速览（M23a HealthKit）有真实数据源，
//   常用地点（M29 面板已交付，见 Map/SavedPlacesPanel.swift）入口点开即达该面板；
//   纪念日（P1 缺口收尾）接本机 anniversaries 表；位置隐私透明预览（M49）接本机 M17 位置共享运行态
//   （共享开关/模式/权限/最近定位/后台声明，纯逻辑见 Home/PrivacyPreviewPanel.swift）；
//   旅途计划（可见面补洞切片 D）接本机版面板：手动记录航班/高铁/通勤，条目只存 UserDefaults
//   （键 companion.travel.local.v1，不新建 SQLite 表），纯逻辑见 Travel/TravelPlan.swift；
//   服务端 /travel/plan、/travel/event 为 V2 端点、网关 7.5.7 未提供，故面板常驻声明
//   「仅本机保存，未与服务器同步」并写明没有自动提醒与云同步。

/// 首页快捷入口信号（A6）。对应上游 HomeQuickSignal 五值。
public enum HomeQuickSignal: String, Sendable, CaseIterable, Equatable {
    case privacyPanel = "privacy_panel"
    case savedPlaces = "saved_places"
    case travelPlan = "travel_plan"
    case healthQuick = "health_quick"
    case anniversaries = "anniversaries"

    /// 上游 HomeScreen.kt:181-185 的点击 target（同序）。
    public var target: HomeQuickTarget {
        switch self {
        case .privacyPanel: return .privacyPanelSheet
        case .savedPlaces: return .savedPlacesSheet
        case .travelPlan: return .travelPlanSheet
        case .healthQuick: return .healthQuickSheet
        case .anniversaries: return .anniversariesSheet
        }
    }
}

/// 快捷入口点击后要打开的首页 sheet（App 层映射到具体 View）。
public enum HomeQuickTarget: String, Sendable, CaseIterable, Equatable {
    case privacyPanelSheet = "privacy_panel_sheet"
    case savedPlacesSheet = "saved_places_sheet"
    case travelPlanSheet = "travel_plan_sheet"
    case healthQuickSheet = "health_quick_sheet"
    case anniversariesSheet = "anniversaries_sheet"
}

/// 入口在本机的可用状态。
public enum HomeQuickAvailability: Sendable, Equatable {
    case wired(HomeQuickTarget)
    case notWired(reason: String)
}

/// 一个首页快捷入口（文案/检索词逐条取自上表注册表条目）。
public struct HomeQuickEntry: Sendable, Equatable, Identifiable {
    public let signal: HomeQuickSignal
    /// 注册表条目标题（上游 title 原文）。
    public let title: String
    /// 注册表条目副标题（上游 subtitle 原文）。
    public let subtitle: String
    /// 注册表 synonyms（上游检索词原文）。
    public let keywords: [String]
    public let availability: HomeQuickAvailability

    public var id: String { signal.rawValue }
    public var target: HomeQuickTarget { signal.target }
}

/// 首页快捷入口注册表（顺序与 HomeScreen.kt:181-185 一致）。
public enum HomeQuickRegistry {

    /// 上游五个信号的固定顺序。
    public static let orderedSignals: [HomeQuickSignal] = [
        .privacyPanel, .savedPlaces, .travelPlan, .healthQuick, .anniversaries,
    ]

    /// 全部入口（首页入口行渲染用）。
    public static func entries() -> [HomeQuickEntry] {
        orderedSignals.map { entry(for: $0) }
    }

    /// 单个入口。文案逐条取自 SettingSearchRegistry.kt 对应条目。
    public static func entry(for signal: HomeQuickSignal) -> HomeQuickEntry {
        switch signal {
        case .privacyPanel:
            return HomeQuickEntry(
                signal: signal,
                title: "位置隐私透明预览面板",
                subtitle: "一眼看清伙伴可见的位置摘要，随时关闭共享或清空云端位置",
                keywords: ["位置隐私", "隐私面板", "位置预览", "不看位置", "隐身", "定位隐私",
                           "1小时隐身", "暂停位置", "清空位置", "活动备注"],
                availability: availability(for: signal)
            )
        case .savedPlaces:
            return HomeQuickEntry(
                signal: signal,
                title: "常用地点与省电围栏",
                subtitle: "管理家、公司、车站等常用地点，进出时更省电准确",
                keywords: ["常用地点", "地理围栏", "家和公司", "地点管理", "省电围栏"],
                availability: availability(for: signal)
            )
        case .travelPlan:
            return HomeQuickEntry(
                signal: signal,
                title: "旅途与出行计划",
                subtitle: "记录航班、高铁或通勤计划，让伙伴在起落时准时问候",
                keywords: ["旅途计划", "出行计划", "航班计划", "高铁行程", "通勤", "12306"],
                availability: availability(for: signal)
            )
        case .healthQuick:
            return HomeQuickEntry(
                signal: signal,
                title: "今日健康与步数速览",
                subtitle: "快速查看今日步数、睡眠与心率卡片并一键同步",
                keywords: ["步数速览", "今日步数", "健康卡片", "看了多少步", "健康速览"],
                availability: availability(for: signal)
            )
        case .anniversaries:
            return HomeQuickEntry(
                signal: signal,
                title: "纪念日与倒数日管理",
                subtitle: "新增或编辑生日、相识纪念日与重要倒数提醒",
                keywords: ["纪念日", "倒数日", "生日", "重要日子", "日程", "纪念"],
                availability: availability(for: signal)
            )
        }
    }

    /// 本机可用性。健康速览有真实数据源（M23a HealthKit 只读）；常用地点入口接线到 M29 已交付的
    /// 面板（数据源缺失由面板自身「无数据源」说明，不伪造保存）；纪念日入口接本机 anniversaries 表
    /// （只读写本机 SQLite，不联网；库打不开由面板给中文降级说明）；位置隐私透明预览入口接本机 M17
    /// 位置共享运行态（只读投影 + 跳完整位置共享页，不新建状态源）；旅途计划接本机版面板
    /// （手动记录 + UserDefaults，服务端 /travel/plan、/travel/event 未上线故无自动提醒/云同步）。
    public static func availability(for signal: HomeQuickSignal) -> HomeQuickAvailability {
        switch signal {
        case .healthQuick:
            return .wired(.healthQuickSheet)
        case .savedPlaces:
            return .wired(.savedPlacesSheet)
        case .anniversaries:
            return .wired(.anniversariesSheet)
        case .privacyPanel:
            return .wired(.privacyPanelSheet)
        case .travelPlan:
            // 切片 D：本机版手动记录面板（UserDefaults 持久化，不联网、不发 /travel/* 请求）。
            return .wired(.travelPlanSheet)
        }
    }
}
