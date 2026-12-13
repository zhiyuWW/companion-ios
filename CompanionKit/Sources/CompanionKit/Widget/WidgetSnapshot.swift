import Foundation

/// iOS 小组件共享快照（ADR-0005）。
///
/// 主 App 写入、Widget 扩展只读；经 App Group 的 `UserDefaults(suiteName:)` 传递。
/// 只承载**已脱敏最小字段**：无令牌、无 UMO/设备指纹、无健康原始数据、无经纬度。
/// 纯 Foundation（R4），字段名逐字 snake_case 且显式 `CodingKeys`（R6）。
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// App Group 标识；改它必须同步两份 entitlements 与 ADR-0005。
    public static let appGroupID = "group.com.companion.space"
    /// 共享 `UserDefaults` 里的键名（扩展与 App 唯一约定）。
    public static let defaultsKey = "companion.widget.snapshot.v1"
    /// 快照结构版本；与当前值不符视为不可用（宁可空态，不猜字段）。
    public static let schemaVersion = 1
    /// 无任何可展示内容时的中性文案（禁止伪造配对态或数字）。
    public static let emptyStateText = "还没有可展示的内容"

    /// 快照结构版本（落盘为 `schema_version`）。
    public let schema: Int
    /// 是否已配对（唯一来自 /status 的字段）。
    public let paired: Bool
    /// 已配对设备名（可选展示，不含 uid/令牌）。
    public let deviceName: String?
    /// 常用地点名（首版 App 侧未接数据源，可为 nil）。
    public let placeName: String?
    /// 纪念日标题 / 日期（首版 App 侧未接数据源，可为 nil）。
    public let anniversaryTitle: String?
    /// 纪念日日期（旧字段，倒计时用；向后兼容保留）。
    public let anniversaryDate: Date?
    /// 纪念日「每年同月日」的 ISO 日期 "YYYY-MM-DD"（P1 本地库接入后的展示字段）。
    ///
    /// 只承载标题 + 日期：无 emoji/备注/位置/健康原始数据。老快照缺该键时解码为 nil
    /// （可选字段缺失不崩），Widget 回落到旧 `anniversaryDate` 或中性「本机无记录」空态。
    public let anniversaryDateISO: String?
    /// 双城/在场展示字段（脱敏只读，可选，缺省向后兼容）。
    public let companionName: String?
    public let companionCity: String?
    public let companionWeather: String?
    public let companionStatus: String?
    public let userCity: String?
    public let distanceKM: Double?
    /// 最近一次写入时间（Widget 显示相对日）。
    public let updatedAt: Date

    public init(
        schema: Int = WidgetSnapshot.schemaVersion,
        paired: Bool,
        deviceName: String? = nil,
        placeName: String? = nil,
        anniversaryTitle: String? = nil,
        anniversaryDate: Date? = nil,
        anniversaryDateISO: String? = nil,
        companionName: String? = nil,
        companionCity: String? = nil,
        companionWeather: String? = nil,
        companionStatus: String? = nil,
        userCity: String? = nil,
        distanceKM: Double? = nil,
        updatedAt: Date
    ) {
        self.schema = schema
        self.paired = paired
        self.deviceName = deviceName
        self.placeName = placeName
        self.anniversaryTitle = anniversaryTitle
        self.anniversaryDate = anniversaryDate
        self.anniversaryDateISO = anniversaryDateISO
        self.companionName = companionName
        self.companionCity = companionCity
        self.companionWeather = companionWeather
        self.companionStatus = companionStatus
        self.userCity = userCity
        self.distanceKM = distanceKM
        self.updatedAt = updatedAt
    }

    // R6：显式 snake_case，禁用 .convertFromSnakeCase。
    private enum CodingKeys: String, CodingKey {
        case schema = "schema_version"
        case paired
        case deviceName = "device_name"
        case placeName = "place_name"
        case anniversaryTitle = "anniversary_title"
        case anniversaryDate = "anniversary_date"
        case anniversaryDateISO = "anniversary_date_iso"
        case companionName = "companion_name"
        case companionCity = "companion_city"
        case companionWeather = "companion_weather"
        case companionStatus = "companion_status"
        case userCity = "user_city"
        case distanceKM = "distance_km"
        case updatedAt = "updated_at"
    }

    /// 编码为 JSON；失败返回 nil（调用方按不可用处理）。
    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    /// 从 JSON 解码；损坏或 `schema_version` 不符一律返回 nil。
    public static func decode(from data: Data) -> WidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(WidgetSnapshot.self, from: data) else { return nil }
        guard value.schema == WidgetSnapshot.schemaVersion else { return nil }
        return value
    }
}

/// 常用地点 → 快照 `place_name` 的选取规则（纯函数，可单测，R4）。
///
/// 「最近更新的一条」= `updatedAt` 最大者；`updatedAt` 并列时取 `id` 最大者
/// （同一时刻的多次写以最后落库的那行为准）。空名/纯空白名跳过；
/// 没有可用条目返回 nil，**不编造地点**。只返回名称 —— 坐标/别名/半径一概不进快照。
public enum WidgetPlaceSelector {
    /// 从本机常用地点里挑出要写进快照的地点名；无数据返回 nil。
    public static func mostRecentPlaceName(from places: [SavedPlace]) -> String? {
        let candidates: [(place: SavedPlace, name: String)] = places.compactMap { place in
            let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return (place, name)
        }
        guard let latest = candidates.max(by: { lhs, rhs in
            (lhs.place.updatedAt, lhs.place.id) < (rhs.place.updatedAt, rhs.place.id)
        }) else { return nil }
        return latest.name
    }
}

/// 纪念日 → 快照字段的选取结果（只含标题与日期，显示用）。
public struct WidgetAnniversarySelection: Equatable, Sendable {
    public let title: String
    public let targetDateISO: String

    public init(title: String, targetDateISO: String) {
        self.title = title
        self.targetDateISO = targetDateISO
    }
}

/// 从本机纪念日里挑出「下一次最近」的一条（纯函数，可单测，R4）。
///
/// 规则：日期合法（"YYYY-MM-DD"）、标题去空白后非空；按每年同月日的剩余天数取最小，
/// 并列取 id 小者。无有效条目返回 nil，**不编造纪念日**；emoji/备注/时间戳不进快照。
public enum WidgetAnniversarySelector {
    public static func nextSelection(
        from items: [Anniversary],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> WidgetAnniversarySelection? {
        guard let item = AnniversarySchedule.next(from: items, today: now, calendar: calendar) else { return nil }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return WidgetAnniversarySelection(title: title, targetDateISO: item.targetDateISO)
    }
}

/// 小组件展示文案的纯函数（可单测，R4）。
public enum WidgetSnapshotFormatter {
    /// 中性空态（与 `WidgetSnapshot.emptyStateText` 同一真源）。
    public static let emptyStateText = WidgetSnapshot.emptyStateText
    /// 地点缺失时的中性文案。
    public static let unknownPlaceText = "未记录地点"
    /// 纪念日快照没有记录时的空态，不编造日期。
    public static let unwiredAnniversaryText = "纪念日 · 本机无记录"

    /// 相对日：今天 / 昨天 / N 天前 / N 天后（按自然日，不看时分）。
    public static func relativeDay(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let days = dayDistance(from: date, to: now, calendar: calendar)
        switch days {
        case ..<0: return "\(-days) 天后"
        case 0: return "今天"
        case 1: return "昨天"
        default: return "\(days) 天前"
        }
    }

    /// 纪念日倒计时：就是今天 / 还有 N 天 / 已过 N 天（按自然日）。
    public static func countdown(
        to date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let days = dayDistance(from: now, to: date, calendar: calendar)
        switch days {
        case ..<0: return "已过 \(-days) 天"
        case 0: return "就是今天"
        default: return "还有 \(days) 天"
        }
    }

    /// 地点名：去空白后为空则给中性文案，不编造地点。
    public static func placeLine(_ placeName: String?) -> String {
        let trimmed = placeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? unknownPlaceText : trimmed
    }

    /// 配对态文案；断言范围只到「已配对 / 还没有配对」。
    public static func pairedLine(paired: Bool) -> String {
        paired ? "已配对" : "还没有配对"
    }

    /// 纪念日行；无标题或日期时返回 nil（整行不渲染）。
    public static func anniversaryLine(
        title: String?,
        date: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, let date else { return nil }
        return "\(trimmed) · \(countdown(to: date, now: now, calendar: calendar))"
    }

    /// 纪念日「每年同月日」行（P1 本地库接入后的真实文案）：
    /// 有标题且日期合法时返回「标题 · 还有 N 天 / 就是今天」；缺失/非法返回 nil（调用方走空态）。
    public static func annualAnniversaryLine(
        title: String?,
        targetDateISO: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        guard let title, let targetDateISO else { return nil }
        return AnniversarySchedule.displayLine(
            title: title,
            targetDateISO: targetDateISO,
            today: now,
            calendar: calendar
        )
    }

    /// Widget 顶部主文案：快照不可用 → 中性空态；未配对 → 未配对；已配对 → 状态 + 设备 + 最近更新。
    public static func headline(
        for snapshot: WidgetSnapshot?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        guard let snapshot else { return emptyStateText }
        guard snapshot.paired else { return pairedLine(paired: false) }
        var parts = [pairedLine(paired: true)]
        let name = snapshot.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { parts.append(name) }
        parts.append("最近更新 \(relativeDay(snapshot.updatedAt, now: now, calendar: calendar))")
        return parts.joined(separator: " · ")
    }

    /// 两个时刻相隔的自然日数（to - from，按各自 startOfDay）。
    private static func dayDistance(from: Date, to: Date, calendar: Calendar) -> Int {
        calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: from),
            to: calendar.startOfDay(for: to)
        ).day ?? 0
    }
}
