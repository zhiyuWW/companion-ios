import Foundation

// M18 地图主舞台三个原生子面板（隐私 / 雷达 / 足迹）的数据源纯逻辑。
//
// 取证结论（只读 grep /tmp/companion_android + vendor/，详见 docs/05 §1 #7 与 docs/02 §1.11）：
// - 三个面板在 Android 都是 Compose 原生面板，不是网页面板：
//   隐私 = MapStageScreen.kt:755-813 的 CompanionBottomSheet + PrivacyPreviewPanel.kt:90；
//   雷达 = DualCityFallbackCanvas.kt:568 内嵌 LocalCompanionRadarCard.kt:207-264；
//   足迹 = MapStageScreen.kt:307 的今日轨迹列表（state.todayTrail）。
// - 网页侧没有对应数据推送：RetainedMapWebViewHost.encodePushEventForWebView
//   （RetainedMapWebViewHost.kt:168-180）只映射 6 种事件，不含隐私/雷达/足迹；
//   13 个桥方法里只有 openNativePrivacy / openNativeRadar / openNativeSubView 是「打开面板」的指令，
//   不携带面板数据（CompanionAndroidBridge.kt:356-369）。
// - 数据本体是本地数据：雷达 = 当前 LocationSnapshot + 本地已保存地点（LocalCompanionRadarCard.kt:207-264，
//   distanceMeters / computeBearingDegrees / 量程过滤 / 按距离排序）；
//   足迹 = 本地轨迹表按当日 0 点过滤（LocationRepositoryImpl.kt:211-216，字段 LocalModels.kt:27-38）；
//   隐私 = 本地设置 + 定位遥测（MapStageScreen.kt:783-813 传给 PrivacyPreviewPanel 的参数表）。
// - 服务端没有对应路由：vendor 全仓无 /map/api/* handler；iOS 端点表把这些标成 V2-only
//   （Endpoints.swift:59-64，availableOnV752: false）。
//
// 因此这里只放面板数据的纯逻辑：雷达几何/量程、今日足迹归一、隐私面板行、面板三态。

/// 三个原生子面板（与 MapSubViewTarget 对应，室内单独有 M12c 画布）。
public enum MapPanelKind: String, Sendable, CaseIterable {
    case privacy
    case radar
    case trail

    /// 由桥方法 target 得到面板种类；室内舞台不属于本文件的三面板。
    public static func from(_ target: MapSubViewTarget) -> MapPanelKind? {
        switch target {
        case .privacyPlaces: return .privacy
        case .localRadar: return .radar
        case .todayTrail: return .trail
        case .indoorStage: return nil
        }
    }
}

/// 面板三态（有数据 / 无数据 / 该平台无等价能力）；理由必须能回溯上游。
public enum MapPanelLoadState: Equatable, Sendable {
    case ready
    case noData(reason: String)
    case noEquivalent(reason: String)

    public var title: String {
        switch self {
        case .ready: return "已接入"
        case .noData: return "无数据"
        case .noEquivalent: return "该平台无等价能力"
        }
    }

    public var reason: String? {
        switch self {
        case .ready: return nil
        case .noData(let reason), .noEquivalent(let reason): return reason
        }
    }

    public var isReady: Bool { self == .ready }
}

/// 当前本机可用的数据源清单（App 层按真实能力填，不伪造）。
public struct MapPanelSourceInventory: Equatable, Sendable {
    public var locationFixAvailable: Bool
    public var savedPlaceCount: Int
    public var trailPointCount: Int
    public var privacyPreferencesAvailable: Bool
    /// M18：bootstrap/state 的 sync_fields.nodes 可绘制点数（真实点源，见 MapPanelLiveData.swift）。
    public var syncNodeCount: Int
    /// M18：presence 是否带合法 current_lat/current_lng（雷达中心）。
    public var presenceAvailable: Bool
    /// M18：state 的 user_live_context.user_trail 合法点数（≤120，已抽样归一）。
    public var liveTrailPointCount: Int
    /// M18：state 的 user_live_context.privacy 是否存在（只读）。
    public var livePrivacyAvailable: Bool
    /// M49：bootstrap/state 的 indoor_spaces 可渲染空间数（室内子面板与 2D 画布同一数据源）。
    public var indoorSpaceCount: Int

    public init(
        locationFixAvailable: Bool = false,
        savedPlaceCount: Int = 0,
        trailPointCount: Int = 0,
        privacyPreferencesAvailable: Bool = false,
        syncNodeCount: Int = 0,
        presenceAvailable: Bool = false,
        liveTrailPointCount: Int = 0,
        livePrivacyAvailable: Bool = false,
        indoorSpaceCount: Int = 0
    ) {
        self.locationFixAvailable = locationFixAvailable
        self.savedPlaceCount = savedPlaceCount
        self.trailPointCount = trailPointCount
        self.privacyPreferencesAvailable = privacyPreferencesAvailable
        self.syncNodeCount = syncNodeCount
        self.presenceAvailable = presenceAvailable
        self.liveTrailPointCount = liveTrailPointCount
        self.livePrivacyAvailable = livePrivacyAvailable
        self.indoorSpaceCount = indoorSpaceCount
    }
}

/// 面板可用性判定：只读清单 → 三态；每个 reason 都带上游出处。
public enum MapPanelAvailability {
    public static func state(for target: MapSubViewTarget, inventory: MapPanelSourceInventory) -> MapPanelLoadState {
        switch target {
        case .privacyPlaces:
            // M18：真实数据源 = state 的 user_live_context.privacy（只读）。
            if inventory.livePrivacyAvailable { return .ready }
            guard inventory.privacyPreferencesAvailable || inventory.locationFixAvailable else {
                return .noEquivalent(reason: "未获取到 /map/api/state 的 user_live_context.privacy（只读；V2-only 端点 7.5.7 不提供），且本机 M17 位置共享运行态尚未就绪")
            }
            return .ready
        case .localRadar:
            // M18：真实点源 = sync_fields.nodes + presence 中心（服务端无 radar 端点）。
            if inventory.syncNodeCount > 0 && inventory.presenceAvailable { return .ready }
            if inventory.syncNodeCount > 0 {
                return .noData(reason: "已有 sync_fields.nodes，但缺少 presence 中心位置（presence.current_lat/lng）；不把缺键当 (0,0) 画点")
            }
            guard inventory.savedPlaceCount > 0 else {
                return .noData(reason: "未获取到 sync_fields.nodes：/map/api/bootstrap|state 为 V2-only（7.5.7 不提供）；本机也没有已保存地点（Android 雷达目标点来自 savedPlaceDao，LocationRepositoryImpl.kt:218-220）")
            }
            guard inventory.locationFixAvailable else {
                return .noData(reason: "缺少当前定位：Android 用 LocationSnapshot 作雷达中心（LocalCompanionRadarCard.kt:207-264）")
            }
            return .ready
        case .todayTrail:
            // M18：真实数据源 = state 的 user_live_context.user_trail（≤120 点）。
            if inventory.liveTrailPointCount > 0 { return .ready }
            guard inventory.trailPointCount > 0 else {
                return .noEquivalent(reason: "未获取到 user_live_context.user_trail：上游 owner-private 环形缓冲 ≤120 点（user_device_sync.py:1212/665），V2-only 端点 7.5.7 不提供；iOS 也没有本地轨迹库（Android 为 Room locationTrailDao，LocationRepositoryImpl.kt:211-216）")
            }
            return .ready
        case .indoorStage:
            // M49：室内子面板与 2D 画布同源（bootstrap/state 的 indoor_spaces），有空间即可用；
            // 空数组给中文空态，不再声称「fixture 驱动」（fixture 只用于单测/调试）。
            if inventory.indoorSpaceCount > 0 { return .ready }
            return .noData(reason: "未获取到 /map/api/bootstrap|state 的 indoor_spaces（2D 画布与子面板同一数据源）；端点不可用或插件未布置房间时显示中文空态，不用脱敏 fixture 冒充真实房间")
        }
    }
}

/// 快捷聊天在本平台的能力判定（Android 发送走 /map/api/scene/chat）。
public enum MapQuickChatCapability {
    public static func state(sceneChatAvailableOnV752: Bool) -> MapPanelLoadState {
        guard sceneChatAvailableOnV752 else {
            return .noEquivalent(reason: "Android 快捷聊天打开原生气泡并发送到 /map/api/scene/chat（MapStageViewModel.kt:826-897）；该端点 7.5.7 不提供（Endpoints.swift:63 availableOnV752=false）")
        }
        return .ready
    }
}

// MARK: - 雷达（对应 LocalCompanionRadarCard.kt:207-264）

/// 量程选项（Android RadarRangeOption：不限 / 1km / 10km / 50km，默认 10km）。
public enum MapRadarRangeOption: String, Sendable, CaseIterable {
    case unlimited
    case oneKilometer
    case tenKilometers
    case fiftyKilometers

    public var label: String {
        switch self {
        case .unlimited: return "不限"
        case .oneKilometer: return "1km"
        case .tenKilometers: return "10km"
        case .fiftyKilometers: return "50km"
        }
    }

    public var maxMeters: Double? {
        switch self {
        case .unlimited: return nil
        case .oneKilometer: return 1_000
        case .tenKilometers: return 10_000
        case .fiftyKilometers: return 50_000
        }
    }

    /// Android 默认 remember(mutableStateOf(RadarRangeOption.TEN_KM))。
    public static let defaultOption: MapRadarRangeOption = .tenKilometers
}

/// 雷达目标点（Android SavedPlace 的定位子集；坐标由调用方先归一成 WGS84——
/// 用 `CoordinateTransform.canonicalWgs84(point:from:)`，雷达几何不再做二次换算）。
public struct MapRadarPlace: Equatable, Sendable {
    public var id: String
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double

    public init(id: String, name: String, latitude: Double, longitude: Double, radiusMeters: Double) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
    }
}

/// 雷达光点（Android RadarPlaceBlip）：距离、方位角、是否在自定半径内。
public struct MapRadarBlip: Equatable, Sendable {
    public var place: MapRadarPlace
    public var distanceMeters: Double
    public var bearingDegrees: Double
    public var isInside: Bool
}

/// 雷达几何纯逻辑。
public enum MapRadarMath {
    /// 地球半径与 M17 位置共享一致（LocationSharePolicy.swift:241 earthRadiusMeters）。
    public static let earthRadiusMeters = 6_371_000.0

    public static func distanceMeters(
        latitude1: Double,
        longitude1: Double,
        latitude2: Double,
        longitude2: Double
    ) -> Double {
        let lat1 = latitude1 * .pi / 180
        let lat2 = latitude2 * .pi / 180
        let dLat = (latitude2 - latitude1) * .pi / 180
        let dLon = (longitude2 - longitude1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusMeters * atan2(sqrt(a), sqrt(1 - a))
    }

    public static func bearingDegrees(
        latitude1: Double,
        longitude1: Double,
        latitude2: Double,
        longitude2: Double
    ) -> Double {
        let lat1 = latitude1 * .pi / 180
        let lat2 = latitude2 * .pi / 180
        let dLon = (longitude2 - longitude1) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// 量程过滤 + 按距离升序（Android filter(maxMeters) 后 sortedBy(distanceMeters)）。
    public static func blips(
        centerLatitude: Double,
        centerLongitude: Double,
        places: [MapRadarPlace],
        range: MapRadarRangeOption
    ) -> [MapRadarBlip] {
        places.compactMap { place in
            let distance = distanceMeters(
                latitude1: centerLatitude,
                longitude1: centerLongitude,
                latitude2: place.latitude,
                longitude2: place.longitude
            )
            if let maxMeters = range.maxMeters, distance > maxMeters { return nil }
            return MapRadarBlip(
                place: place,
                distanceMeters: distance,
                bearingDegrees: bearingDegrees(
                    latitude1: centerLatitude,
                    longitude1: centerLongitude,
                    latitude2: place.latitude,
                    longitude2: place.longitude
                ),
                isInside: distance <= place.radiusMeters
            )
        }
        .sorted { $0.distanceMeters < $1.distanceMeters }
    }

    /// 雷达刻度半径（Android：range.maxMeters ?: max(最远距离, 500) ?: 1000）。
    public static func scaleMeters(blips: [MapRadarBlip], range: MapRadarRangeOption) -> Double {
        if let maxMeters = range.maxMeters { return maxMeters }
        let farthest = blips.map { $0.distanceMeters }.max() ?? 0
        return farthest >= 500 ? farthest : 1_000
    }
}

// MARK: - 今日足迹（对应 LocationRepositoryImpl.kt:211-216、LocalModels.kt:27-38）

/// 本地轨迹点（Android LocationTrailPoint 的展示子集，字段逐条对齐）。
public struct MapTrailPoint: Equatable, Sendable {
    public var id: Int64
    public var latitude: Double
    public var longitude: Double
    public var coordSystem: String
    public var provider: String
    public var accuracyMeters: Double
    public var addressLabel: String
    public var recordedAtMillis: Int64
    public var firstRecordedAtMillis: Int64

    public init(
        id: Int64 = 0,
        latitude: Double,
        longitude: Double,
        coordSystem: String = "wgs84",
        provider: String = "",
        accuracyMeters: Double = 0,
        addressLabel: String = "",
        recordedAtMillis: Int64,
        firstRecordedAtMillis: Int64? = nil
    ) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
        self.coordSystem = coordSystem
        self.provider = provider
        self.accuracyMeters = accuracyMeters
        self.addressLabel = addressLabel
        self.recordedAtMillis = recordedAtMillis
        self.firstRecordedAtMillis = firstRecordedAtMillis ?? recordedAtMillis
    }
}

/// 足迹汇总（面板顶部的点数 / 最近一次）。
public struct MapTrailSummary: Equatable, Sendable {
    public var pointCount: Int
    public var latest: MapTrailPoint?
    public var earliest: MapTrailPoint?
}

/// 今日足迹归一：丢无效坐标、只留当日 0 点之后、按时间升序（对齐 Room observeSince）。
public enum MapTrailNormalizer {
    public static func normalize(_ points: [MapTrailPoint], dayStartMillis: Int64) -> [MapTrailPoint] {
        points
            .filter { point in
                point.latitude.isFinite && point.longitude.isFinite
                    && (-90...90).contains(point.latitude)
                    && (-180...180).contains(point.longitude)
                    && point.recordedAtMillis >= dayStartMillis
            }
            .sorted { $0.recordedAtMillis < $1.recordedAtMillis }
    }

    public static func summary(_ points: [MapTrailPoint]) -> MapTrailSummary {
        MapTrailSummary(
            pointCount: points.count,
            latest: points.max { $0.recordedAtMillis < $1.recordedAtMillis },
            earliest: points.min { $0.recordedAtMillis < $1.recordedAtMillis }
        )
    }
}

// MARK: - 隐私面板（对应 MapStageScreen.kt:783-813 的参数表）

/// 隐私面板一行的状态：真实接入 / Android 有但本机无数据源。
public enum MapPanelRowState: String, Sendable, Equatable {
    case live
    case notIntegrated
}

/// 隐私面板一行。
public struct MapPrivacyRow: Equatable, Sendable {
    public var label: String
    public var value: String
    public var state: MapPanelRowState
    public var upstream: String
}

/// 隐私面板行构造（数据源 = M17 位置共享运行态；Android 对应 PrivacySettings + 定位遥测）。
public enum MapPrivacyPanel {
    public static func modeText(_ mode: LocationShareMode) -> String {
        switch mode {
        case .off: return "关闭"
        case .foreground: return "仅前台"
        case .backgroundLimited: return "前台 + 有限后台"
        }
    }

    public static func lastFixText(ageSeconds: Int?) -> String {
        guard let ageSeconds else { return "尚无定位" }
        if ageSeconds < 60 { return "\(ageSeconds) 秒前" }
        if ageSeconds < 3_600 { return "\(ageSeconds / 60) 分钟前" }
        return "\(ageSeconds / 3_600) 小时前"
    }

    public static func rows(
        sharingEnabled: Bool,
        mode: LocationShareMode,
        authorization: CompanionLocationAuthorization,
        lastFixAgeSeconds: Int?,
        savedPlaceCount: Int,
        trailPointCount: Int
    ) -> [MapPrivacyRow] {
        [
            MapPrivacyRow(label: "位置共享", value: sharingEnabled ? "已开启" : "已关闭", state: .live, upstream: "MapStageScreen.kt:783-813 onToggleSharing / isSharingActive"),
            MapPrivacyRow(label: "共享模式", value: modeText(mode), state: .live, upstream: "MapStageScreen.kt:801-808 onSelectLocationMode"),
            MapPrivacyRow(label: "定位权限", value: authorization.statusMessage, state: .live, upstream: "MapStageScreen.kt:783-813 hasLocationPermission"),
            MapPrivacyRow(label: "最近定位", value: lastFixText(ageSeconds: lastFixAgeSeconds), state: .live, upstream: "MapStageScreen.kt:816 latestTrailPoint / locationTelemetry"),
            MapPrivacyRow(label: "活动备注", value: "未接入", state: .notIntegrated, upstream: "MapStageScreen.kt:810 onUpdateActivityNote（iOS 无该写路径）"),
            MapPrivacyRow(label: "常用地点", value: savedPlaceCount > 0 ? "\(savedPlaceCount) 个" : "见常用地点面板", state: savedPlaceCount > 0 ? .live : .notIntegrated, upstream: "LocationRepositoryImpl.kt:218-220 savedPlaceDao（本地 Room）"),
            MapPrivacyRow(label: "今日足迹", value: trailPointCount > 0 ? "\(trailPointCount) 个点" : "未接入", state: trailPointCount > 0 ? .live : .notIntegrated, upstream: "LocationRepositoryImpl.kt:211-216 locationTrailDao"),
        ]
    }
}
