import Foundation

// A18 三级反地理编码纯逻辑（M29）。
// 上游：core/location/ThreeTierReverseGeocoder.kt:33-361（调用点 data/repository/impl/LocationRepositoryImpl.kt:780-810、:866-881）。
// 降级顺序（:84-133）：
//   0. 网格缓存 ~0.001°（≈100m，:91-92/:145-149）
//   1. 网关注入查询（:94-103）——**生产恒为 nil**（:72-74 注释：上游无 /map/api/geo/reverse，靠 POST /location 的 amap 回包）
//   2. 系统 Geocoder(Locale.CHINA)（:105-110/:280-327，API 33+ 异步，3.5s 超时 :288）
//   3. Nominatim zh-CN 直连（:112-117/:329-359，4s 连接/读超时）
//   兜底：附近已保存地点 “在X附近”（:119-127），否则坐标文案（:129-132）
// 本文件只做「多级解析与降级顺序 + 文案格式化」，系统调用留在 App 层（CLGeocoder，R4）。
// iOS 平台差异：Tier 3 Nominatim 是上游直连的第三方 HTTP 服务，iOS 不新增外部依赖 → 只实现 Tier 2（CLGeocoder）+ 兜底；
// Tier 1 与上游生产同口径（不实现）。

/// 反地理编码来源分级（ThreeTierReverseGeocoder.kt:39 的 tier 值）。
public enum ReverseGeocodeTier: Int, Sendable, Comparable, CaseIterable {
    /// 附近常用地点 / 坐标兜底（上游 tier = 0，:39）。
    case fallback = 0
    /// 网关注入查询（上游 tier = 1；生产禁用，:74）。
    case gateway = 1
    /// 系统反地理编码（上游 Android Geocoder / iOS CLGeocoder，:105/:280）。
    case systemGeocoder = 2
    /// Nominatim 直连（:112/:329；iOS 未实现，见文件头）。
    case nominatim = 3

    public static func < (lhs: ReverseGeocodeTier, rhs: ReverseGeocodeTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// 分级展示名（iOS 适配文案；上游没有给 tier 起中文名，仅注释用途）。
    public var displayName: String {
        switch self {
        case .fallback: return "常用地点 / 坐标兜底"
        case .gateway: return "网关反查"
        case .systemGeocoder: return "系统反地理编码"
        case .nominatim: return "Nominatim"
        }
    }
}

/// 一级解析结果的原始字段（上游 ReverseGeocodeResult 的地址部分，:33-40）。
public struct ReverseGeoAddress: Equatable, Sendable {
    public var city: String
    public var district: String
    public var street: String
    public var poi: String
    public var fallbackDescription: String

    public init(city: String = "", district: String = "", street: String = "", poi: String = "", fallbackDescription: String = "") {
        self.city = city
        self.district = district
        self.street = street
        self.poi = poi
        self.fallbackDescription = fallbackDescription
    }
}

/// 解析最终结果（对应上游 ReverseGeocodeResult，:33-40）。
public struct ReverseGeocodeResult: Equatable, Sendable {
    public var displayLabel: String
    public var city: String
    public var district: String
    public var street: String
    public var poi: String
    public var tier: ReverseGeocodeTier

    public init(
        displayLabel: String,
        city: String = "",
        district: String = "",
        street: String = "",
        poi: String = "",
        tier: ReverseGeocodeTier = .fallback
    ) {
        self.displayLabel = displayLabel
        self.city = city
        self.district = district
        self.street = street
        self.poi = poi
        self.tier = tier
    }
}

/// 已保存地点投影（用于附近地点兜底，ThreeTierReverseGeocoder.kt:184-195）。
public struct SavedPlaceAnchor: Equatable, Sendable {
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double

    public init(name: String, latitude: Double, longitude: Double, radiusMeters: Double = 150) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
    }
}

/// A18 纯逻辑入口。
public enum ReverseGeocodeChain {
    /// 系统反地理编码超时（ThreeTierReverseGeocoder.kt:288 `withTimeoutOrNull(3_500L)`），留给 App 层执行。
    public static let systemGeocoderTimeoutSeconds: Double = 3.5

    // 文案常量（逐字）。
    /// 未解析副标题（ThreeTierReverseGeocoder.kt:140）。
    public static let unresolvedFallbackSubtitle = "离线或暂未解析地名，联网后自动补全"
    /// 附近地点兜底（:123）。
    public static func nearbyLabel(_ name: String) -> String { "在\(name)附近" }
    /// 无坐标时的占位（:180）。
    public static let acquiringLabel = "正在获取当前位置…"
    /// 已共享且无地名的标题（GatewayModels.kt:448-449 的 `已共享当前位置`）。
    public static let sharedLocationLabel = "已共享当前位置"

    /// 坐标人文文案（GatewayModels.kt:454-465 逐字：`已共享当前位置 · 31.23°N, 121.47°E`）。
    public static func formatHumanCoordinateLabel(latitude: Double, longitude: Double) -> String {
        let ns = latitude >= 0 ? "N" : "S"
        let ew = longitude >= 0 ? "E" : "W"
        return String(
            format: "%@ · %.2f°%@, %.2f°%@",
            sharedLocationLabel,
            abs(latitude),
            ns,
            abs(longitude),
            ew
        )
    }

    /// 占位/开发术语判定（ThreeTierReverseGeocoder.kt:151-158 逐条）。
    public static func isUnresolvedPlaceholder(_ label: String?) -> Bool {
        let clean = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clean.isEmpty { return true }
        if clean.contains("等待地理解析") { return true }
        if clean == "尚未共享位置" || clean == "未开启位置共享" { return true }
        if clean == sharedLocationLabel || clean.hasPrefix(sharedLocationLabel + " ·") { return true }
        return false
    }

    /// ~100m 网格缓存键（ThreeTierReverseGeocoder.kt:145-149：0.001° 四舍五入）。
    public static func gridCellKey(latitude: Double, longitude: Double) -> String {
        let latBucket = Int64((latitude * 1_000).rounded())
        let lngBucket = Int64((longitude * 1_000).rounded())
        return "\(latBucket):\(lngBucket)"
    }

    /// 逐级降级：输入按 tier 升序的候选（1→2→3），返回首个非占位结果；全失败走兜底（:94-132）。
    public static func resolve(
        candidates: [(tier: ReverseGeocodeTier, address: ReverseGeoAddress)],
        latitude: Double,
        longitude: Double,
        savedPlaces: [SavedPlaceAnchor] = []
    ) -> ReverseGeocodeResult {
        for candidate in candidates.sorted(by: { $0.tier < $1.tier }) {
            let label = composeLabel(candidate.address)
            guard !isUnresolvedPlaceholder(label) else { continue }
            return ReverseGeocodeResult(
                displayLabel: label,
                city: candidate.address.city,
                district: candidate.address.district,
                street: candidate.address.street,
                poi: candidate.address.poi,
                tier: candidate.tier
            )
        }
        return fallback(latitude: latitude, longitude: longitude, savedPlaces: savedPlaces)
    }

    /// 兜底：附近已保存地点优先，否则坐标文案（:119-132）。
    public static func fallback(
        latitude: Double,
        longitude: Double,
        savedPlaces: [SavedPlaceAnchor]
    ) -> ReverseGeocodeResult {
        if let place = nearestSavedPlace(latitude: latitude, longitude: longitude, savedPlaces: savedPlaces) {
            return ReverseGeocodeResult(displayLabel: nearbyLabel(place.name), poi: place.name, tier: .fallback)
        }
        return ReverseGeocodeResult(
            displayLabel: formatHumanCoordinateLabel(latitude: latitude, longitude: longitude),
            tier: .fallback
        )
    }

    /// 组合中文地址（ThreeTierReverseGeocoder.kt:246-278 逐条）：
    /// city → district → street → poi，逐级去重，最多 3 段；≥2 段时首段 + “ · ” + 其余直接拼接。
    public static func composeLabel(_ address: ReverseGeoAddress) -> String {
        var parts: [String] = []
        let city = address.city.trimmingCharacters(in: .whitespacesAndNewlines)
        let district = address.district.trimmingCharacters(in: .whitespacesAndNewlines)
        let street = address.street.trimmingCharacters(in: .whitespacesAndNewlines)
        let poi = address.poi.trimmingCharacters(in: .whitespacesAndNewlines)

        if !city.isEmpty { parts.append(city) }
        if !district.isEmpty, district != city { parts.append(district) }
        if !street.isEmpty, street != district, street != city { parts.append(street) }
        if !poi.isEmpty, poi != street, poi != district, poi != city, parts.count < 3 { parts.append(poi) }

        if !parts.isEmpty {
            return parts.count >= 2 ? "\(parts[0]) · \(parts.dropFirst().joined())" : parts[0]
        }
        let description = address.fallbackDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty, !isUnresolvedPlaceholder(description) {
            let segments = description.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if segments.count > 3 {
                return segments.prefix(3).joined(separator: " · ")
            }
            return description
        }
        return ""
    }

    /// 渲染前清洗任意旧文案，开发术语绝不上屏（ThreeTierReverseGeocoder.kt:164-182）。
    public static func sanitizeDisplayLabel(
        rawLabel: String?,
        latitude: Double,
        longitude: Double,
        savedPlaces: [SavedPlaceAnchor] = []
    ) -> String {
        let clean = rawLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !clean.isEmpty, !isUnresolvedPlaceholder(clean) {
            return clean
        }
        if let place = nearestSavedPlace(latitude: latitude, longitude: longitude, savedPlaces: savedPlaces) {
            return nearbyLabel(place.name)
        }
        if latitude != 0 || longitude != 0 {
            return formatHumanCoordinateLabel(latitude: latitude, longitude: longitude)
        }
        return acquiringLabel
    }

    /// 附近已保存地点：阈值 = max(radiusMeters, 100) × 1.8，取最近（ThreeTierReverseGeocoder.kt:184-195）。
    public static func nearestSavedPlace(
        latitude: Double,
        longitude: Double,
        savedPlaces: [SavedPlaceAnchor]
    ) -> SavedPlaceAnchor? {
        if savedPlaces.isEmpty { return nil }
        var best: (place: SavedPlaceAnchor, distance: Double)?
        for place in savedPlaces {
            let distance = MapRadarMath.distanceMeters(
                latitude1: latitude,
                longitude1: longitude,
                latitude2: place.latitude,
                longitude2: place.longitude
            )
            let threshold = max(place.radiusMeters, 100) * 1.8
            guard distance <= threshold else { continue }
            if let current = best, current.distance <= distance { continue }
            best = (place, distance)
        }
        return best?.place
    }

    /// 解析上游 JSON 风格的字段字典（ThreeTierReverseGeocoder.kt:207-244 的 pick 键序与嵌套 address 兼容）。
    /// 取第一个非空且非 “null” 的值；顶层优先，其次嵌套 address。
    public static func address(from fields: [String: String], nestedAddress: [String: String] = [:]) -> ReverseGeoAddress {
        func pick(_ keys: [String]) -> String {
            for key in keys {
                if let value = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty, value != "null" {
                    return value
                }
                if let value = nestedAddress[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty, value != "null" {
                    return value
                }
            }
            return ""
        }
        return ReverseGeoAddress(
            city: pick(["city", "town", "municipality", "state", "province"]),
            district: pick(["district", "suburb", "county", "city_district", "borough"]),
            street: pick(["street", "road", "neighbourhood", "residential"]),
            poi: pick(["poi", "name", "amenity", "building"]),
            fallbackDescription: pick(["description", "area_label", "street_label", "formatted_address", "display_name"])
        )
    }
}

/// ~100m 网格缓存（ThreeTierReverseGeocoder.kt:64/:91-92，100m 内重复定位零额外请求）。
public struct ReverseGeocodeGridCache: Sendable {
    private var entries: [String: ReverseGeocodeResult] = [:]
    public init() {}

    public func result(latitude: Double, longitude: Double) -> ReverseGeocodeResult? {
        entries[ReverseGeocodeChain.gridCellKey(latitude: latitude, longitude: longitude)]
    }

    public mutating func store(_ result: ReverseGeocodeResult, latitude: Double, longitude: Double) {
        entries[ReverseGeocodeChain.gridCellKey(latitude: latitude, longitude: longitude)] = result
    }

    public mutating func clear() {
        entries.removeAll()
    }
}
