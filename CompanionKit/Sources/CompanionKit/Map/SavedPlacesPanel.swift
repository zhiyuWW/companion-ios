import Foundation

// A10 常用地点面板纯逻辑（M29）。
// 上游：feature/map/PlacesSheet.kt:63-462。
// 事实（D8 取证）：
//   - 数据源 = 本地 Room 表 saved_places（core/database/Daos.kt:10-15，ORDER BY id ASC）；
//     面板本身不做排序、不做过滤、没有加载态与空态文案（PlacesSheet.kt:140 仅 `if (places.isNotEmpty())` 决定是否渲染列表）。
//   - 条目 = 图标(kind:171-176) / 名称(:189) / 副名 “· parentName”(:196-204) /
//     距离胶囊 “范围内 · X” 或 “距离 X”(:220-224, 半径判定 :153) / “半径 150m”(:233)；
//     无当前定位时退化为坐标行 “31.230000, 121.470000 · 范围 150m”(:240-246)。
//   - 点击行为只有「编辑」(:252-272) 与「删除」(:273-286)；**没有**定位到地图/复制/分享。
//   - 表单：kind 四档(:314-323)、名称(:331)、副名(:340)、经纬度(:356/:367)、半径滑杆 50..500 步长 50(:380-385)、
//     别名逗号分隔最多 8 个(:391/:418-421)、两条校验文案(:411/:415)、保存按钮文案(:453)。
// iOS 无本地持久层（ADR：不引入 GRDB），数据源由调用方注入，生产恒为空 → 面板走「无数据源」如实说明。

/// 常用地点类型（PlacesSheet.kt:171-176 图标分支 + :314-323 四档分段条）。
public enum SavedPlaceKind: String, Sendable, CaseIterable, Identifiable {
    case home
    case work
    case airport
    case custom

    public var id: String { rawValue }

    /// 分段条文案（PlacesSheet.kt:316-319 逐字）。
    public var label: String {
        switch self {
        case .home: return "家"
        case .work: return "公司学校"
        case .airport: return "机场车站"
        case .custom: return "常去"
        }
    }

    /// 上游图标名（Icons.Rounded.Home / Work / FlightTakeoff / Place，PlacesSheet.kt:171-176）。
    public var symbolName: String {
        switch self {
        case .home: return "house.fill"
        case .work: return "briefcase.fill"
        case .airport: return "airplane"
        case .custom: return "mappin.circle.fill"
        }
    }

    /// 上游 `when (place.kind)` 的 else 分支 → Place（PlacesSheet.kt:171-176），未知值归 custom。
    public static func from(_ raw: String) -> SavedPlaceKind {
        SavedPlaceKind(rawValue: raw) ?? .custom
    }
}

/// 常用地点条目（core/model/LocalModels.kt:5-15 的字段子集；coordSystem 归一由调用方完成）。
public struct SavedPlaceItem: Equatable, Sendable, Identifiable {
    public var id: Int64
    public var name: String
    public var kind: SavedPlaceKind
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double
    public var aliases: [String]
    public var parentName: String

    public init(
        id: Int64,
        name: String,
        kind: SavedPlaceKind = .custom,
        latitude: Double,
        longitude: Double,
        radiusMeters: Double = 150,
        aliases: [String] = [],
        parentName: String = ""
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.aliases = aliases
        self.parentName = parentName
    }
}

/// 面板一行的投影（PlacesSheet.kt:156-287）。
public struct SavedPlaceRow: Equatable, Sendable, Identifiable {
    public var item: SavedPlaceItem
    /// 距离胶囊文案；无当前定位时为 nil（上游 :206/:238 分支）。
    public var distanceText: String?
    /// 是否在识别范围内（PlacesSheet.kt:153 `distanceM <= radiusMeters`）。
    public var isInside: Bool
    /// “半径 150m”（PlacesSheet.kt:233）。
    public var radiusText: String
    /// 无当前定位时的坐标行（PlacesSheet.kt:240-246）；有当前定位时为 nil。
    public var coordinateText: String?
    /// “· 大学城” 形式副名；空副名不显示（PlacesSheet.kt:196-204）。
    public var parentSuffix: String?

    public var id: Int64 { item.id }
}

/// iOS 侧面板状态。上游只有「有数据 / 无数据」两态（PlacesSheet.kt:140）：
/// loading 与 unavailable 是 iOS 无本地库导致的适配态，不冒充上游存在。
public enum SavedPlacesPanelState: Equatable, Sendable {
    case loading
    case unavailable(reason: String)
    case empty
    case loaded([SavedPlaceRow])
}

/// A10 纯逻辑入口。
public enum SavedPlacesPanel {
    /// 标题（PlacesSheet.kt:125）。
    public static let title = "常用地点管理"
    /// 副标题（PlacesSheet.kt:130 逐字）。
    public static let subtitle = "仅保存在本机，到达后自动省电并显示温馨地点称呼"

    /// 当前定位（契约：坐标必须是 WGS84。iOS 唯一来源是 CLLocation（系统 GNSS 直出 WGS84），
    /// 见 `CompanionApp/Map/MapPanels.swift` 的构造点；上游 PlacesSheet.kt:73-77 用 CoordinateSystemDetector 归一）。
    public struct CurrentLocation: Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double
        public init(latitude: Double, longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    /// 距离紧凑格式（LocalCompanionRadarCard.kt:103-107 逐字）：
    /// <1000m → “123 m”；<10km → “1.23 km”；否则 “12.3 km”。
    public static func formatDistanceCompact(meters: Double) -> String {
        if meters < 1_000 {
            return "\(Int(meters)) m"
        }
        if meters < 10_000 {
            return String(format: "%.2f km", meters / 1_000)
        }
        return String(format: "%.1f km", meters / 1_000)
    }

    /// 列表顺序 = 上游 DAO 的 ORDER BY id ASC（Daos.kt:12/15），面板不重排。
    public static func sortedForDisplay(_ items: [SavedPlaceItem]) -> [SavedPlaceItem] {
        items.sorted { $0.id < $1.id }
    }

    /// 面板三态判定（上游从 Room 同步拿到列表，所以“有待保存”在本层不可见；见类型注释）。
    public static func state(
        items: [SavedPlaceItem],
        current: CurrentLocation?,
        isLoading: Bool = false,
        dataSourceAvailable: Bool = true
    ) -> SavedPlacesPanelState {
        if isLoading { return .loading }
        guard dataSourceAvailable else {
            return .unavailable(reason: noDataSourceReason)
        }
        let rows = sortedForDisplay(items).map { row(for: $0, current: current) }
        return rows.isEmpty ? .empty : .loaded(rows)
    }

    // iOS 适配文案：上游没有「等待定位 / 暂无地点」两种文案（PlacesSheet.kt:140 直接隐藏列表），
    // 以下三条仅用于 iOS 无数据源/解析中，标注来源为 iOS 适配，不冒充上游。

    /// 解析中（与上游“正在获取当前位置…”同文案，ThreeTierReverseGeocoder.kt:180）。
    public static let resolvingLabel = "正在获取当前位置…"
    /// 尚无定位（iOS 适配）。
    public static let noFixLabel = "尚未获取定位"
    /// 列表为空（iOS 适配；P1 接入本机库后口径 = 空库，不说「无数据源」）。
    public static let emptyLabel = "还没有常用地点"

    /// iOS 无数据源时给用户的如实说明（上游无空态文案，此处是 iOS 适配说明，不冒充上游）。
    public static let noDataSourceReason =
        "iOS 端未引入本地常用地点库（ADR：不做 GRDB 本地持久层），也没有服务端常用地点接口，因此无法保存或展示常用地点。"

    /// 单行投影（PlacesSheet.kt:142-287）。
    public static func row(for item: SavedPlaceItem, current: CurrentLocation?) -> SavedPlaceRow {
        var distanceText: String?
        var isInside = false
        if let current {
            let meters = MapRadarMath.distanceMeters(
                latitude1: current.latitude,
                longitude1: current.longitude,
                latitude2: item.latitude,
                longitude2: item.longitude
            )
            isInside = meters <= item.radiusMeters
            let compact = formatDistanceCompact(meters: meters)
            distanceText = isInside ? "范围内 · \(compact)" : "距离 \(compact)"
        }
        let radiusText = "半径 \(Int(item.radiusMeters))m"
        let coordinateText = current == nil
            ? String(format: "%.6f, %.6f · 范围 %dm", item.latitude, item.longitude, Int(item.radiusMeters))
            : nil
        let trimmedParent = item.parentName.trimmingCharacters(in: .whitespacesAndNewlines)
        return SavedPlaceRow(
            item: item,
            distanceText: distanceText,
            isInside: isInside,
            radiusText: radiusText,
            coordinateText: coordinateText,
            parentSuffix: trimmedParent.isEmpty ? nil : "· \(trimmedParent)"
        )
    }
}

// MARK: - 表单校验（纯函数；App 表单与单测共用，批次③ P1）

/// 表单校验失败原因（文案逐字取上游 PlacesSheet.kt:411/:415）。
public enum SavedPlaceValidationError: Error, Equatable, Sendable {
    /// 名称 trim 后为空。
    case nameRequired
    /// 经纬度缺失、非数字、非有限值或越界（纬度 -90...90，经度 -180...180）。
    case coordinateInvalid

    /// 用户可见中文文案（与 SavedPlaceForm.validationError 同源）。
    public var message: String {
        switch self {
        case .nameRequired: return SavedPlaceForm.nameRequiredError
        case .coordinateInvalid: return SavedPlaceForm.coordinateInvalidError
        }
    }
}

/// 校验通过的草稿值：名称已 trim、坐标已转 Double 且通过范围检查。
public struct SavedPlaceDraft: Equatable, Sendable {
    public var name: String
    public var latitude: Double
    public var longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// 常用地点表单校验（纯 Foundation，App 层不重复实现）。
///
/// 规则：名称必填（trim 后非空）；纬度 **-90...90**、经度 **-180...180**（含边界，
/// 即 ±90/±180 合法）；非数字/NaN/无穷一律判非法。
public enum SavedPlaceValidation {
    /// 纬度合法范围（含边界）。
    public static let latitudeRange: ClosedRange<Double> = -90...90
    /// 经度合法范围（含边界）。
    public static let longitudeRange: ClosedRange<Double> = -180...180

    /// 校验并产出草稿；失败返回带中文文案的错误原因。
    public static func draft(
        name: String,
        latitudeText: String,
        longitudeText: String
    ) -> Result<SavedPlaceDraft, SavedPlaceValidationError> {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return .failure(.nameRequired) }
        let latitude = Double(latitudeText.trimmingCharacters(in: .whitespacesAndNewlines))
        let longitude = Double(longitudeText.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let latitude, let longitude,
              latitude.isFinite, longitude.isFinite,
              latitudeRange.contains(latitude),
              longitudeRange.contains(longitude) else {
            return .failure(.coordinateInvalid)
        }
        return .success(SavedPlaceDraft(name: cleanName, latitude: latitude, longitude: longitude))
    }
}

// MARK: - 面板条目 ↔ 本地库模型（写路径共用，避免 UI 层各写一份转换）

public extension SavedPlace {
    /// 由面板条目构造库模型：编辑时调用方保留 created_at、刷新 updated_at；新增时两者都取 now。
    /// kind 以 SavedPlaceKind 的 rawValue 落库（未知值在读取侧回落 custom）。
    init(item: SavedPlaceItem, createdAt: Date, updatedAt: Date, coordSystem: CoordSystem = .wgs84) {
        self.init(
            id: item.id,
            name: item.name,
            kind: item.kind.rawValue,
            latitude: item.latitude,
            longitude: item.longitude,
            radiusMeters: item.radiusMeters,
            aliases: item.aliases,
            parentName: item.parentName,
            coordSystem: coordSystem,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// 库模型 → 面板条目：坐标在读路径统一归一到 WGS84。
    ///
    /// 上游对每条 place 先调 toCanonicalWgs84 再算距离/展示（PlacesSheet.kt:143-147）。
    /// 老库里 coord_system 非 wgs84 的行由此懒迁移：读出来即 WGS84，下次编辑保存按 wgs84 落库。
    /// 该属性同时是面板距离比较与编辑表单预填的唯一入口，改这里影响两处。
    var item: SavedPlaceItem {
        let canonical = CoordinateTransform.canonicalWgs84(
            point: CoordinateTransform.GeoPoint(latitude: latitude, longitude: longitude),
            from: coordSystem
        )
        return SavedPlaceItem(
            id: id,
            name: name,
            kind: SavedPlaceKind.from(kind),
            latitude: canonical.latitude,
            longitude: canonical.longitude,
            radiusMeters: radiusMeters,
            aliases: aliases,
            parentName: parentName
        )
    }
}

// MARK: - 表单状态机（PlacesSheet.kt:81-105 / :314-457）

/// 编辑中的表单。字段与上游 remember 状态一一对应（PlacesSheet.kt:81-93）。
public struct SavedPlaceForm: Equatable, Sendable {
    /// 编辑目标 id；nil = 新增（PlacesSheet.kt:299 标题分支）。
    public var editingID: Int64?
    public var name: String = ""
    public var parentName: String = ""
    public var kind: SavedPlaceKind = .home
    public var latitudeText: String = ""
    public var longitudeText: String = ""
    public var radiusMeters: Double = 150
    public var aliasesText: String = ""
    public var validationError: String?

    public init(current: SavedPlacesPanel.CurrentLocation? = nil) {
        reset(current: current)
    }

    /// 重置为「新增」并预填当前定位（PlacesSheet.kt:95-105）。
    public mutating func reset(current: SavedPlacesPanel.CurrentLocation?) {
        editingID = nil
        name = ""
        parentName = ""
        kind = .home
        latitudeText = current.map { Self.coordinateText($0.latitude) } ?? ""
        longitudeText = current.map { Self.coordinateText($0.longitude) } ?? ""
        radiusMeters = Self.defaultRadiusMeters
        aliasesText = ""
        validationError = nil
    }

    /// 载入一个已有条目进入编辑（PlacesSheet.kt:252-272）。
    public mutating func beginEditing(_ item: SavedPlaceItem) {
        editingID = item.id
        name = item.name
        parentName = item.parentName
        kind = item.kind
        latitudeText = Self.coordinateText(item.latitude)
        longitudeText = Self.coordinateText(item.longitude)
        radiusMeters = Self.clampedRadius(item.radiusMeters)
        aliasesText = item.aliases.joined(separator: ", ")
        validationError = nil
    }

    /// 经纬度文本格式 “%.6f”（PlacesSheet.kt:86/89/258/259，Locale.US）。
    public static func coordinateText(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    public static let defaultRadiusMeters: Double = 150
    public static let radiusRange: ClosedRange<Double> = 50...500
    /// 面板标题（PlacesSheet.kt:299）。
    public var sectionTitle: String { editingID != nil ? "编辑常用地点" : "添加新常用地点" }
    /// 保存按钮文案（PlacesSheet.kt:453）。
    public var saveButtonTitle: String { editingID != nil ? "保存地点修改" : "保存常用地点" }

    /// 滑杆取值：valueRange 50..500、steps = 8 → 10 个离散值，步长 50（PlacesSheet.kt:380-385）。
    public static let radiusSteps: [Double] = stride(from: 50.0, through: 500.0, by: 50.0).map { $0 }

    /// 编辑已有条目时上游 `coerceIn(50f, 500f)`（PlacesSheet.kt:260）。
    public static func clampedRadius(_ meters: Double) -> Double {
        min(max(meters, radiusRange.lowerBound), radiusRange.upperBound)
    }

    /// 别名解析：按英文/中文逗号切分、trim、去空、最多 8 个（PlacesSheet.kt:418-421）。
    public static func parseAliases(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(8)
            .map { String($0) }
    }

    /// 校验 + 产出待保存条目（PlacesSheet.kt:405-436）。返回 nil 时 validationError 已按上游文案设置。
    /// 校验规则单一真源 = SavedPlaceValidation（纯函数，见上）；成功时清空上一次的错误。
    public mutating func submit() -> SavedPlaceItem? {
        let result = SavedPlaceValidation.draft(
            name: name,
            latitudeText: latitudeText,
            longitudeText: longitudeText
        )
        switch result {
        case .failure(let error):
            validationError = error.message
            return nil
        case .success(let draft):
            validationError = nil
            return SavedPlaceItem(
                id: editingID ?? 0,
                name: draft.name,
                kind: kind,
                latitude: draft.latitude,
                longitude: draft.longitude,
                radiusMeters: radiusMeters,
                aliases: Self.parseAliases(aliasesText),
                parentName: parentName.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    /// 校验文案（PlacesSheet.kt:411 逐字）。
    public static let nameRequiredError = "请填写地点名称"
    /// 校验文案（PlacesSheet.kt:415 逐字）。
    public static let coordinateInvalidError = "请输入有效的经纬度坐标（开启定位后会自动填入当前位置）"

    // 表单字段标签（PlacesSheet.kt:331/340/356/367/376/391 逐字）。
    public static let nameLabel = "地点名称（如：家里 / 工作室 / 咖啡馆）"
    public static let parentNameLabel = "所属片区 / 建筑（可选，如：大学城 / 科技园）"
    public static let latitudeLabel = "纬度"
    public static let longitudeLabel = "经度"
    public static let aliasesLabel = "别名（逗号分隔，最多 8 个，可选）"
    public static let cancelEditTitle = "取消编辑"

    /// “识别范围：150 米”（PlacesSheet.kt:376）。
    public static func radiusCaption(_ meters: Double) -> String {
        "识别范围：\(Int(meters)) 米"
    }
}
