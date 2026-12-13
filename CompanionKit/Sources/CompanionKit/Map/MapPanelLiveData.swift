import Foundation

// M18 地图三个只读面板的**真实数据源**（纯逻辑 + DTO 容错），不新增写路径、不伪造数据。
//
// 取证（只读 grep /tmp/mapcmp/x/astrbot_plugin_map_companion-main，v1.0.0-beta.2 / head 2d0e70b）：
// - 雷达：服务端**没有** radar 端点（全仓 *.py grep radar 0 命中；前端只有桥方法 openNativeRadar）。
//   真实点源 = bootstrap/state 的 sync_fields.nodes[]：
//   core/services/state_snapshot.py:344 _build_virtual_sync_fields → :377 x_pct / :378 y_pct /
//   :381 fog_state / :382-388 discovered/is_home/is_current/indoor_space_id / :463 "nodes": nodes；
//   bootstrap 展开在 :689 **sync_fields，state 展开在 :790 **sync_fields。
//   雷达中心 = presence 位置（core/world_models.py:1276 current_lat / :1277 current_lng，
//   由 state_snapshot.py:1326-ish presence.to_dict 下发）；位置缺失时回退 user_live_context.location。
// - 今日足迹：无独立端点、无回放；唯一数据 = state 的 user_live_context.user_trail
//   （owner-private 环形缓冲 ≤120 点：core/services/user_device_sync.py:1212 注释、:665 docstring、
//   :657 _append_user_trail_points、:1419 "user_trail": trail_out；点字段由 :597 _sanitize_trail_point
//   产出 {lat,lng,ts,coord_system,[mode],[accuracy_m],[motion_state]}，上游已把 gcj02 归一成 wgs84）。
// - 隐私：只有只读 user_live_context.privacy（:1423-1427 / _scope_user_live_context :1482-1486：
//   scope="owner_private_only"、strip_in_group=true、address_precision；精度来源 :972-973 / :1098）。
//   全仓无隐私写 API ⇒ 面板只展示，不做保存按钮、不显示「已保存」。
//
// 端点仍是既有 Endpoints.mapBootstrap / mapState（V2-only，availableOnV752=false）；
// 404/405/网络失败按 docs/15 静默降级为中文空态，不冒泡成错误、不写能力位。

// MARK: - DTO（bootstrap / state）

/// sync_fields.nodes[] 的一项。来源：core/services/state_snapshot.py:373-400。
public struct MapSyncNode: Decodable, Equatable, Sendable {
    public var placeID: String = ""
    public var name: String = ""
    public var city: String = ""
    public var kind: String = ""
    /// 归一化画布坐标（0.05-0.95）；缺失为 nil，**不得**当 0 用（否则左上角会有假点）。
    public var xPct: Double?
    public var yPct: Double?
    public var latitude: Double?
    public var longitude: Double?
    public var fogState: String = ""
    public var discovered: Bool = false
    public var isHome: Bool = false
    public var isCurrent: Bool = false
    public var indoorSpaceID: String = ""
    public var summary: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case placeID = "place_id"
        case name, city, kind
        case xPct = "x_pct"
        case yPct = "y_pct"
        case latitude = "lat"
        case longitude = "lng"
        case fogState = "fog_state"
        case discovered
        case isHome = "is_home"
        case isCurrent = "is_current"
        case indoorSpaceID = "indoor_space_id"
        case summary
    }

    public init(from decoder: Decoder) throws {
        guard let c = TolerantDecode.keys(decoder, CodingKeys.self) else {
            throw DecodingError.typeMismatch(MapSyncNode.self, .init(
                codingPath: decoder.codingPath,
                debugDescription: "sync_fields.nodes 元素不是 JSON 对象"
            ))
        }
        placeID = TolerantDecode.string(c, .placeID)
        name = TolerantDecode.string(c, .name)
        city = TolerantDecode.string(c, .city)
        kind = TolerantDecode.string(c, .kind)
        xPct = TolerantDecode.optionalDouble(c, .xPct)
        yPct = TolerantDecode.optionalDouble(c, .yPct)
        latitude = TolerantDecode.optionalDouble(c, .latitude)
        longitude = TolerantDecode.optionalDouble(c, .longitude)
        fogState = TolerantDecode.string(c, .fogState).lowercased()
        discovered = TolerantDecode.bool(c, .discovered)
        isHome = TolerantDecode.bool(c, .isHome)
        isCurrent = TolerantDecode.bool(c, .isCurrent)
        indoorSpaceID = TolerantDecode.string(c, .indoorSpaceID)
        summary = TolerantDecode.string(c, .summary)
    }

    /// 坐标是否可画：纬度/经度都在合法范围；缺失或非法一律丢弃（不落 0,0）。
    public var hasValidCoordinate: Bool {
        guard let latitude, let longitude else { return false }
        return latitude.isFinite && longitude.isFinite
            && (-90.0 ... 90.0).contains(latitude)
            && (-180.0 ... 180.0).contains(longitude)
    }

    /// fog_state 中文标签（上游取值 hidden | heard | visited | home，world_models.py:459）。
    public var fogLabel: String {
        switch fogState {
        case "home": return "常住地"
        case "visited": return "已到访"
        case "heard": return "听闻"
        case "hidden": return "未发现"
        default: return fogState.isEmpty ? "未知" : fogState
        }
    }
}

/// 伙伴 presence 位置。来源：core/world_models.py:1261-1286 PresenceState.to_dict()。
public struct MapPresenceSnapshot: Decodable, Equatable, Sendable {
    public var roleID: String = ""
    public var worldID: String = ""
    public var currentPlaceID: String = ""
    public var state: String = ""
    public var moodLabel: String = ""
    public var activity: String = ""
    /// 缺失为 nil；**不得**把缺键当 (0,0)（否则雷达中心落在几内亚湾）。
    public var currentLatitude: Double?
    public var currentLongitude: Double?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case roleID = "role_id"
        case worldID = "world_id"
        case currentPlaceID = "current_place_id"
        case state
        case moodLabel = "mood_label"
        case activity
        case currentLatitude = "current_lat"
        case currentLongitude = "current_lng"
    }

    public init(from decoder: Decoder) throws {
        let c = TolerantDecode.keys(decoder, CodingKeys.self)
        roleID = TolerantDecode.string(c, .roleID)
        worldID = TolerantDecode.string(c, .worldID)
        currentPlaceID = TolerantDecode.string(c, .currentPlaceID)
        state = TolerantDecode.string(c, .state)
        moodLabel = TolerantDecode.string(c, .moodLabel)
        activity = TolerantDecode.string(c, .activity)
        currentLatitude = TolerantDecode.optionalDouble(c, .currentLatitude)
        currentLongitude = TolerantDecode.optionalDouble(c, .currentLongitude)
    }

    public var hasValidPosition: Bool {
        guard let currentLatitude, let currentLongitude else { return false }
        return currentLatitude.isFinite && currentLongitude.isFinite
            && (-90.0 ... 90.0).contains(currentLatitude)
            && (-180.0 ... 180.0).contains(currentLongitude)
    }
}

/// user_live_context.location（本机位置；雷达中心回退用）。来源：user_device_sync.py:1340-1400。
public struct MapUserLocation: Decodable, Equatable, Sendable {
    public var available: Bool = false
    public var latitude: Double?
    public var longitude: Double?
    public var accuracyMeters: Double?
    public var freshness: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case available, lat, lng, freshness
        case accuracyMeters = "accuracy_m"
    }

    public init(from decoder: Decoder) throws {
        let c = TolerantDecode.keys(decoder, CodingKeys.self)
        available = TolerantDecode.bool(c, .available)
        latitude = TolerantDecode.optionalDouble(c, .lat)
        longitude = TolerantDecode.optionalDouble(c, .lng)
        accuracyMeters = TolerantDecode.optionalDouble(c, .accuracyMeters)
        freshness = TolerantDecode.string(c, .freshness)
    }

    public var hasValidCoordinate: Bool {
        guard let latitude, let longitude else { return false }
        return latitude.isFinite && longitude.isFinite
            && (-90.0 ... 90.0).contains(latitude)
            && (-180.0 ... 180.0).contains(longitude)
    }
}

/// user_live_context.user_trail[] 的一项。来源：user_device_sync.py:597 _sanitize_trail_point。
public struct MapUserTrailPoint: Decodable, Equatable, Sendable {
    public var latitude: Double?
    public var longitude: Double?
    /// Unix 秒（上游 round(ts, 1)）；缺失/非有限为 nil。
    public var timestampSeconds: Double?
    /// 上游逐点归一化为 wgs84（:631-632）；本端只读透传，若上游给了非 wgs84 值，
    /// 展示/比较前需过 `CoordinateTransform.canonicalWgs84(point:from: CoordSystem(storedRaw:))`。
    public var coordSystem: String = "wgs84"
    public var mode: String = ""
    public var accuracyMeters: Double?
    public var motionState: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case latitude = "lat"
        case longitude = "lng"
        case timestampSeconds = "ts"
        case coordSystem = "coord_system"
        case mode
        case accuracyMeters = "accuracy_m"
        case motionState = "motion_state"
    }

    public init(from decoder: Decoder) throws {
        let c = TolerantDecode.keys(decoder, CodingKeys.self)
        latitude = TolerantDecode.optionalDouble(c, .latitude)
        longitude = TolerantDecode.optionalDouble(c, .longitude)
        timestampSeconds = TolerantDecode.optionalDouble(c, .timestampSeconds)
        coordSystem = TolerantDecode.string(c, .coordSystem, default: "wgs84").lowercased()
        mode = TolerantDecode.string(c, .mode).lowercased()
        accuracyMeters = TolerantDecode.optionalDouble(c, .accuracyMeters)
        motionState = TolerantDecode.string(c, .motionState).lowercased()
    }

    public var hasValidCoordinate: Bool {
        guard let latitude, let longitude else { return false }
        return latitude.isFinite && longitude.isFinite
            && (-90.0 ... 90.0).contains(latitude)
            && (-180.0 ... 180.0).contains(longitude)
    }
}

/// user_live_context.privacy（只读）。来源：user_device_sync.py:1423-1427、:1482-1486。
public struct MapUserPrivacy: Decodable, Equatable, Sendable {
    public var scope: String = ""
    public var stripInGroup: Bool = false
    public var addressPrecision: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case scope
        case stripInGroup = "strip_in_group"
        case addressPrecision = "address_precision"
    }

    public init(from decoder: Decoder) throws {
        let c = TolerantDecode.keys(decoder, CodingKeys.self)
        scope = TolerantDecode.string(c, .scope)
        stripInGroup = TolerantDecode.bool(c, .stripInGroup)
        addressPrecision = TolerantDecode.string(c, .addressPrecision)
    }
}

/// user_live_context（owner-private；群聊里上游下发 null，user_device_sync.py:215 / state_snapshot.py:667）。
public struct MapUserLiveContext: Decodable, Equatable, Sendable {
    public var available: Bool = false
    public var observedAt: Double?
    public var trail: [MapUserTrailPoint] = []
    public var privacy: MapUserPrivacy?
    public var location: MapUserLocation?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case available
        case observedAt = "observed_at"
        case trail = "user_trail"
        case privacy, location
    }

    public init(from decoder: Decoder) throws {
        let c = TolerantDecode.keys(decoder, CodingKeys.self)
        available = TolerantDecode.bool(c, .available)
        observedAt = TolerantDecode.optionalDouble(c, .observedAt)
        trail = TolerantDecode.lossyArray(c, .trail)
        privacy = TolerantDecode.decodable(c, .privacy)
        location = TolerantDecode.decodable(c, .location)
    }
}

/// bootstrap / state 回包的地图面板子集（与 M12c 的 indoor_spaces 共用同一次请求，不新增 RTT）。
public struct MapStageSyncPayload: Decodable, Equatable, Sendable {
    public var indoor: IndoorSpacesPayload
    public var nodes: [MapSyncNode]
    public var presence: MapPresenceSnapshot?
    public var userLiveContext: MapUserLiveContext?

    public init(
        indoor: IndoorSpacesPayload = IndoorSpacesPayload(),
        nodes: [MapSyncNode] = [],
        presence: MapPresenceSnapshot? = nil,
        userLiveContext: MapUserLiveContext? = nil
    ) {
        self.indoor = indoor
        self.nodes = nodes
        self.presence = presence
        self.userLiveContext = userLiveContext
    }

    enum CodingKeys: String, CodingKey {
        case nodes, presence
        case userLiveContext = "user_live_context"
    }

    public init(from decoder: Decoder) throws {
        indoor = (try? IndoorSpacesPayload(from: decoder)) ?? IndoorSpacesPayload()
        let c = TolerantDecode.keys(decoder, CodingKeys.self)
        nodes = TolerantDecode.lossyArray(c, .nodes)
        presence = TolerantDecode.decodable(c, .presence)
        userLiveContext = TolerantDecode.decodable(c, .userLiveContext)
    }

    /// 裸 JSON / 信封（{"data": {...}}）都接受；无法解析返回 nil。
    public static func decodeJSON(_ data: Data) -> MapStageSyncPayload? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var target: Any = object
        if let root = object as? [String: Any], let inner = root["data"] { target = inner }
        guard JSONSerialization.isValidJSONObject(target),
              let payloadData = try? JSONSerialization.data(withJSONObject: target) else { return nil }
        return try? JSONDecoder().decode(MapStageSyncPayload.self, from: payloadData)
    }

    /// bootstrap 优先给 nodes/presence；state 优先给 user_live_context（state 是更近的一次运行态）。
    public static func merged(
        bootstrap: MapStageSyncPayload?,
        state: MapStageSyncPayload?
    ) -> MapStageSyncPayload {
        let b = bootstrap ?? MapStageSyncPayload()
        let s = state ?? MapStageSyncPayload()
        return MapStageSyncPayload(
            indoor: IndoorSpacesPayload(
                indoorSpaces: b.indoor.indoorSpaces.isEmpty ? s.indoor.indoorSpaces : b.indoor.indoorSpaces
            ),
            nodes: b.nodes.isEmpty ? s.nodes : b.nodes,
            presence: b.presence ?? s.presence,
            userLiveContext: s.userLiveContext ?? b.userLiveContext
        )
    }

    /// 是否任何一块有真实数据（false ⇒ 面板统一中文空态）。
    public var hasAnyPanelData: Bool {
        !nodes.isEmpty || presence != nil || userLiveContext != nil
    }
}

// MARK: - 雷达（喂既有 MapRadarMath 几何，不重写量程/刻度）

/// 雷达中心及其来源（如实标注，不猜）。
public struct MapRadarCenter: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var source: String
}

/// 雷达一次快照：真实点喂进 MapRadarMath 后的结果 + 供 UI 展示的元数据。
public struct MapRadarLiveSnapshot: Equatable, Sendable {
    public var center: MapRadarCenter
    public var range: MapRadarRangeOption
    public var blips: [MapRadarBlip]
    public var scaleMeters: Double
    public var drawableNodeCount: Int
    public var droppedNodeCount: Int

    public var isEmpty: Bool { blips.isEmpty }
}

public enum MapRadarLiveSource {
    /// 中心：presence 位置优先（伙伴当前所在），缺失回退 user_live_context.location（本机位置）。
    public static func center(
        presence: MapPresenceSnapshot?,
        userLiveContext: MapUserLiveContext?
    ) -> MapRadarCenter? {
        if let p = presence, p.hasValidPosition, let lat = p.currentLatitude, let lng = p.currentLongitude {
            return MapRadarCenter(latitude: lat, longitude: lng, source: "伙伴位置（presence.current_lat/lng）")
        }
        if let loc = userLiveContext?.location, loc.hasValidCoordinate, let lat = loc.latitude, let lng = loc.longitude {
            return MapRadarCenter(latitude: lat, longitude: lng, source: "本机位置（user_live_context.location）")
        }
        return nil
    }

    /// nodes → 既有 MapRadarPlace（半径上游无字段，填 0：isInside 恒 false，面板不展示“在范围内”徽标）。
    public static func places(from nodes: [MapSyncNode]) -> [MapRadarPlace] {
        nodes.compactMap { node in
            guard node.hasValidCoordinate, let lat = node.latitude, let lng = node.longitude else { return nil }
            return MapRadarPlace(
                id: node.placeID.isEmpty ? node.name : node.placeID,
                name: node.name.isEmpty ? node.placeID : node.name,
                latitude: lat,
                longitude: lng,
                radiusMeters: 0
            )
        }
    }

    public static func drawableNodes(from nodes: [MapSyncNode]) -> [MapSyncNode] {
        nodes.filter(\.hasValidCoordinate)
    }

    /// 组装快照；无可画节点或无中心 ⇒ nil（调用方显示中文空态，不画假点）。
    public static func snapshot(
        nodes: [MapSyncNode],
        presence: MapPresenceSnapshot?,
        userLiveContext: MapUserLiveContext?,
        range: MapRadarRangeOption = .defaultOption
    ) -> MapRadarLiveSnapshot? {
        guard let center = center(presence: presence, userLiveContext: userLiveContext) else { return nil }
        let drawable = drawableNodes(from: nodes)
        guard !drawable.isEmpty else { return nil }
        let places = places(from: drawable)
        let blips = MapRadarMath.blips(
            centerLatitude: center.latitude,
            centerLongitude: center.longitude,
            places: places,
            range: range
        )
        return MapRadarLiveSnapshot(
            center: center,
            range: range,
            blips: blips,
            scaleMeters: MapRadarMath.scaleMeters(blips: blips, range: range),
            drawableNodeCount: drawable.count,
            droppedNodeCount: nodes.count - drawable.count
        )
    }

    /// 空态文案（数据缺失时如实说明，不伪造点）。
    public static let emptyText =
        "暂无雷达数据：/map/api/bootstrap|state 未返回可绘制的 sync_fields.nodes（V2-only 端点，7.5.7 不提供），或缺少 presence/user_live_context 中心位置。"
}

// MARK: - 今日足迹（user_live_context.user_trail → 既有 MapTrailNormalizer）

public enum MapTrailLiveSource {
    /// 上游环形缓冲上限（user_device_sync.py:665 <=120 pts）。
    public static let maxPoints = 120

    /// 抽样策略：先按 ts 升序，超过 120 点时**保留最近 120 点**（旧点先丢），再交给今日归一。
    public static let samplingPolicyText =
        "上游环形缓冲 ≤120 点（user_device_sync.py:665）；回包超过 120 点时按 ts 升序保留最近 120 点，旧点丢弃。"

    /// DTO → 既有 MapTrailPoint：丢非法坐标/缺 ts 的点，按 ts 升序，超 120 点保留最近 120 点。
    public static func points(from context: MapUserLiveContext?) -> [MapTrailPoint] {
        guard let raw = context?.trail, !raw.isEmpty else { return [] }
        var points: [(ts: Double, point: MapTrailPoint)] = []
        for item in raw {
            guard item.hasValidCoordinate,
                  let lat = item.latitude, let lng = item.longitude,
                  let ts = item.timestampSeconds, ts.isFinite, ts > 0, ts < 1e15 else { continue }
            let millis = Int64((ts * 1_000).rounded())
            let point = MapTrailPoint(
                id: Int64(points.count + 1),
                latitude: lat,
                longitude: lng,
                coordSystem: item.coordSystem.isEmpty ? "wgs84" : item.coordSystem,
                provider: item.mode,
                accuracyMeters: item.accuracyMeters ?? 0,
                recordedAtMillis: millis
            )
            points.append((ts, point))
        }
        points.sort { $0.ts < $1.ts }
        let kept = points.count > maxPoints ? Array(points.suffix(maxPoints)) : points
        return kept.enumerated().map { index, entry in
            var point = entry.point
            point.id = Int64(index + 1)
            return point
        }
    }

    /// 今日（dayStart 之后）的点：复用既有归一化，不另写一套。
    public static func todayPoints(from context: MapUserLiveContext?, dayStartMillis: Int64) -> [MapTrailPoint] {
        MapTrailNormalizer.normalize(points(from: context), dayStartMillis: dayStartMillis)
    }

    public static let emptyText =
        "暂无今日足迹：/map/api/state 的 user_live_context.user_trail 为空（owner-private 环形缓冲 ≤120 点，user_device_sync.py:1212；群聊作用域上游下发 null）。"
}

/// 足迹折线归一化（纯数学，供 App 用 Canvas 绘制；不含 CoreGraphics）。
public struct MapTrailPlotPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
}

public enum MapTrailPlot {
    /// 等距圆柱近似（经度按平均纬度压 cos），把点投到 0...1 画布；纬度向上（北在顶部）。
    /// 单点 → 画布中心；单一轴退化（所有点同经度/同纬度）→ 该轴 0.5。
    public static func normalized(_ points: [MapTrailPoint]) -> [MapTrailPlotPoint] {
        guard !points.isEmpty else { return [] }
        guard points.count > 1 else { return [MapTrailPlotPoint(x: 0.5, y: 0.5)] }
        let meanLatitude = points.reduce(0) { $0 + $1.latitude } / Double(points.count)
        let cosLat = max(0.01, cos(meanLatitude * .pi / 180))
        let xs = points.map { $0.longitude * cosLat }
        let ys = points.map { $0.latitude }
        let minX = xs.min() ?? 0, maxX = xs.max() ?? 0
        let minY = ys.min() ?? 0, maxY = ys.max() ?? 0
        let spanX = maxX - minX
        let spanY = maxY - minY
        return zip(xs, ys).map { x, y in
            MapTrailPlotPoint(
                x: spanX > 0 ? (x - minX) / spanX : 0.5,
                y: spanY > 0 ? 1 - (y - minY) / spanY : 0.5
            )
        }
    }
}

// MARK: - 隐私面板（只读，无写 API）

public enum MapPrivacyLiveSource {
    public static func rows(from privacy: MapUserPrivacy?) -> [MapPrivacyRow] {
        guard let privacy else { return [] }
        return [
            MapPrivacyRow(
                label: "可见范围",
                value: scopeText(privacy.scope),
                state: .live,
                upstream: "user_device_sync.py:1423-1427 privacy.scope（值 owner_private_only）"
            ),
            MapPrivacyRow(
                label: "群聊中隐藏",
                value: privacy.stripInGroup ? "是（群聊里剥离位置细节）" : "否",
                state: .live,
                upstream: "user_device_sync.py:1425 strip_in_group=true；presence_fsm.py:635 群聊 100% 剥离"
            ),
            MapPrivacyRow(
                label: "地址精度",
                value: precisionText(privacy.addressPrecision),
                state: .live,
                upstream: "user_device_sync.py:1426 / :972-973 address_precision"
            ),
        ]
    }

    public static func scopeText(_ scope: String) -> String {
        switch scope {
        case "owner_private_only": return "仅自己可见"
        case "owner_private": return "仅自己可见（owner_private）"
        case "group_visible": return "群内可见"
        default: return scope.isEmpty ? "未提供" : scope
        }
    }

    public static func precisionText(_ precision: String) -> String {
        switch precision {
        case "district": return "区/街区级"
        case "city": return "城市级"
        case "street": return "街道级"
        case "exact", "precise": return "精确坐标"
        default: return precision.isEmpty ? "未提供" : precision
        }
    }

    /// 只读声明：上游没有任何隐私写 API，故不做保存按钮、不显示「已保存」。
    public static let readOnlyNote =
        "只读：上游 user_live_context.privacy 没有任何写 API（全仓 *.py 无隐私写端点），本面板不提供保存按钮，也不显示「已保存」。"

    public static let emptyText =
        "未获取到服务端隐私设置：/map/api/state 的 user_live_context.privacy 为空（V2-only 端点，7.5.7 不提供；群聊作用域上游下发 null）。"
}

// MARK: - 容错解码补充（TolerantDecode 本在 IndoorSpaceModels.swift:109）

private struct MapLossy<Wrapped: Decodable>: Decodable {
    let value: Wrapped?
    init(from decoder: Decoder) throws { value = try? Wrapped(from: decoder) }
}

extension TolerantDecode {
    static func bool<K: CodingKey>(_ container: KeyedDecodingContainer<K>?, _ key: K, default fallback: Bool = false) -> Bool {
        guard let container else { return fallback }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        if let text = try? container.decodeIfPresent(String.self, forKey: key) {
            return ["true", "1", "yes", "on"].contains(text.lowercased())
        }
        return fallback
    }

    static func optionalDouble<K: CodingKey>(_ container: KeyedDecodingContainer<K>?, _ key: K) -> Double? {
        guard let container else { return nil }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key), value.isFinite { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        if let text = try? container.decodeIfPresent(String.self, forKey: key),
           let value = Double(text), value.isFinite { return value }
        return nil
    }

    static func decodable<K: CodingKey, T: Decodable>(_ container: KeyedDecodingContainer<K>?, _ key: K) -> T? {
        guard let container else { return nil }
        return try? container.decodeIfPresent(T.self, forKey: key)
    }

    /// 逐元素容错：数组里混入非对象元素时只丢该元素，不让整块 nodes 变空。
    static func lossyArray<K: CodingKey, T: Decodable>(_ container: KeyedDecodingContainer<K>?, _ key: K) -> [T] {
        guard let container,
              let values = try? container.decodeIfPresent([MapLossy<T>].self, forKey: key) else { return [] }
        return values.compactMap(\.value)
    }
}
