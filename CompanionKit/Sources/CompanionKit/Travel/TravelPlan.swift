import Foundation

// MARK: - 首页「旅途与出行计划」的本机版条目（可见面补洞切片 D）
//
// 上游对照（只读 /tmp/companion_android）：feature/home/TravelPlanSheet.kt（724 行）+
// core/travel/TravelStateMachine.kt（1328 行）——上游把「航班/高铁/通勤计划」交给服务端
// 行程状态机，靠 /travel/plan 与 /travel/event 做自动提醒。本机版只做**用户手动记录**的
// 一层条目（标题 / 类型 / 出发与到达时间 / 可选备注），不预测、不减、不自动识别行程。
//
// 诚实边界（ADR-0004 §4 第 6 条 / 本批口径）：服务端 /travel/plan、/travel/event 属 V2
// 端点、当前网关 7.5.7 未提供，因此本机版：
// - 没有自动提醒（不会在起落时通知）；
// - 没有云同步（伙伴端看不到，换机不迁移）；
// - 不新建 SQLite 表 / 迁移（R2 矩阵：加表必须改 01 数据流图，本切片不做），
//   持久化走 UserDefaults（键 companion.travel.local.v1）。
//
// 纯逻辑放本文件（R4：只 import Foundation，无 SwiftUI/UIKit/AppKit），UI 在
// CompanionApp/Home/TravelPlanPanelView.swift。

/// 本机出行条目类型（本机版只区分一层，不对齐服务端 travel_plan 的行程字段）。
public enum TravelPlanKind: String, CaseIterable, Sendable, Codable {
    case flight
    case rail
    case commute
    case other

    /// 中文标签（UI 选择器与行内徽标共用）。
    public var title: String {
        switch self {
        case .flight: return "航班"
        case .rail: return "高铁"
        case .commute: return "通勤"
        case .other: return "其他"
        }
    }

    /// 未知/缺省值回落「其他」：本机旧数据与未来新增类型都不让整份记录解码失败。
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TravelPlanKind(rawValue: raw) ?? .other
    }
}

/// 本机出行条目（标题 / 类型 / 出发与到达时间 / 可选备注）。
///
/// 本机 JSON 键按既有本地偏好口径用 camelCase（非协议字段，与 CallPreferences 一致），
/// 但显式写 CodingKeys，不依赖任何编码策略（R6 的「不靠策略、显式键」同样适用于本机数据）。
public struct TravelPlanItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var kind: TravelPlanKind
    public var departureAt: Date
    public var arrivalAt: Date
    /// 可选备注；空字符串在 sanitized() 里归一为 nil。
    public var note: String?
    public var createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case kind
        case departureAt
        case arrivalAt
        case note
        case createdAt
    }

    public init(
        id: String = UUID().uuidString,
        title: String,
        kind: TravelPlanKind,
        departureAt: Date,
        arrivalAt: Date,
        note: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.departureAt = departureAt
        self.arrivalAt = arrivalAt
        self.note = note
        self.createdAt = createdAt
    }

    /// 容错解码：缺 id → 新生成（不让一条记录因缺主键整条丢失）；缺 title → 空串
    /// （后续 normalized 会丢弃空标题条目）；缺 kind → 「其他」；缺 createdAt → 用出发时间。
    /// 出发/到达时间是条目语义的必需字段，缺失时让这条解码失败（由 ledger 的 lossy 解码丢弃该条）。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decodedID = (try? container.decodeIfPresent(String.self, forKey: .id)) ?? nil,
           !decodedID.isEmpty {
            id = decodedID
        } else {
            id = UUID().uuidString
        }
        title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        kind = (try? container.decodeIfPresent(TravelPlanKind.self, forKey: .kind)) ?? nil ?? .other
        departureAt = try container.decode(Date.self, forKey: .departureAt)
        arrivalAt = try container.decode(Date.self, forKey: .arrivalAt)
        note = (try? container.decodeIfPresent(String.self, forKey: .note)) ?? nil
        createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil ?? departureAt
    }

    /// 规范化副本：标题去首尾空白、id 去空白（空则补新 id）、备注空白归一为 nil、
    /// 到达早于出发时夹取为等于出发（不丢条目、不制造负时长）。
    public func sanitized() -> TravelPlanItem {
        var copy = self
        copy.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.id.isEmpty { copy.id = UUID().uuidString }
        copy.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.arrivalAt < copy.departureAt { copy.arrivalAt = copy.departureAt }
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.note = (trimmedNote?.isEmpty ?? true) ? nil : trimmedNote
        return copy
    }
}

/// 表单校验失败原因（中文文案与 UI 共用一处）。
public enum TravelPlanValidation: Equatable, Sendable {
    case emptyTitle
    case arrivalBeforeDeparture

    /// 给用户看的中文说明。
    public var message: String {
        switch self {
        case .emptyTitle: return "请先填写行程标题。"
        case .arrivalBeforeDeparture: return "到达时间不能早于出发时间。"
        }
    }

    /// 保存前校验（UI 调用；纯逻辑只判真假，不碰 Data/Date()）。
    public static func validate(title: String, departureAt: Date, arrivalAt: Date) -> TravelPlanValidation? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .emptyTitle
        }
        if arrivalAt < departureAt {
            return .arrivalBeforeDeparture
        }
        return nil
    }
}

/// 条目在某一时刻的状态：待出发（倒计时）/ 行程中 / 已过期。
public struct TravelPlanStatus: Equatable, Sendable {
    public enum Phase: String, Sendable, Equatable {
        case upcoming
        case inTransit
        case expired
    }

    public let phase: Phase
    /// 剩余或已过去的秒数（upcoming = 距出发；inTransit = 距到达；expired = 距到达已过）。
    public let seconds: TimeInterval

    public init(phase: Phase, seconds: TimeInterval) {
        self.phase = phase
        self.seconds = seconds
    }
}

/// 时间格式化与倒计时判定（纯函数，now/calendar 由调用方注入以便单测）。
public enum TravelPlanSchedule {

    /// 状态判定：出发前 = upcoming；出发 ≤ now ≤ 到达 = inTransit；到达之后 = expired。
    /// 边界取闭区间（恰好到点算行程中），避免「到点瞬间」既不算出发又不算到达的空档。
    public static func status(for item: TravelPlanItem, now: Date) -> TravelPlanStatus {
        if now < item.departureAt {
            return TravelPlanStatus(phase: .upcoming, seconds: item.departureAt.timeIntervalSince(now))
        }
        if now <= item.arrivalAt {
            return TravelPlanStatus(phase: .inTransit, seconds: item.arrivalAt.timeIntervalSince(now))
        }
        return TravelPlanStatus(phase: .expired, seconds: now.timeIntervalSince(item.arrivalAt))
    }

    /// 倒计时/状态文案（中文）。
    public static func countdownText(for item: TravelPlanItem, now: Date) -> String {
        let status = status(for: item, now: now)
        switch status.phase {
        case .upcoming:
            return upcomingText(seconds: status.seconds)
        case .inTransit:
            return "行程中"
        case .expired:
            return expiredText(seconds: status.seconds)
        }
    }

    /// 出发/到达时刻行：同日只写一次日期，跨日补到达日期，跨年补年份。
    public static func scheduleLine(
        for item: TravelPlanItem,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let departure = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.departureAt)
        let arrival = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.arrivalAt)
        let nowYear = calendar.component(.year, from: now)
        let departureYear = departure.year ?? 1970
        let arrivalYear = arrival.year ?? departureYear

        let departurePart = dayAndTime(departure, includeYear: departureYear != nowYear)
        let sameDay = departureYear == arrivalYear
            && (departure.month ?? 1) == (arrival.month ?? 1)
            && (departure.day ?? 1) == (arrival.day ?? 1)
        let arrivalPart: String
        if sameDay {
            arrivalPart = String(format: "%02d:%02d", arrival.hour ?? 0, arrival.minute ?? 0)
        } else {
            arrivalPart = dayAndTime(arrival, includeYear: arrivalYear != nowYear)
        }
        return departurePart + " → " + arrivalPart
    }

    // MARK: - 内部

    private static func upcomingText(seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "即将出发" }
        if total < 3600 { return "还有 \(max(1, total / 60)) 分钟" }
        if total < 86_400 {
            let hours = total / 3600
            let minutes = (total % 3600) / 60
            return minutes == 0 ? "还有 \(hours) 小时" : "还有 \(hours) 小时 \(minutes) 分钟"
        }
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        return hours == 0 ? "还有 \(days) 天" : "还有 \(days) 天 \(hours) 小时"
    }

    private static func expiredText(seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 3600 { return "已过期" }
        if total < 86_400 { return "已过期 \(total / 3600) 小时" }
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        return hours == 0 ? "已过期 \(days) 天" : "已过期 \(days) 天 \(hours) 小时"
    }

    private static func dayAndTime(_ components: DateComponents, includeYear: Bool) -> String {
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let dayText = includeYear ? "\(year)年\(month)月\(day)日" : "\(month)月\(day)日"
        return String(format: "%@ %02d:%02d", dayText, hour, minute)
    }
}

/// 一次渲染需要的分区：待出行（按出发升序）与过期归档（按出发降序，最近的在前）。
public struct TravelPlanPartition: Equatable, Sendable {
    public let active: [TravelPlanItem]
    public let archived: [TravelPlanItem]

    public init(active: [TravelPlanItem], archived: [TravelPlanItem]) {
        self.active = active
        self.archived = archived
    }

    public var isEmpty: Bool { active.isEmpty && archived.isEmpty }
}

/// 本机出行计划台账（全部条目的序列化载体；版本号留给未来迁移）。
public struct TravelPlanLedger: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    /// 待出行最多保留条数（超出按出发时间从早到晚裁掉最远的未来条目）。
    public static let maxActiveItems = 50
    /// 过期归档最多保留条数（超出按出发时间保留最近的）。
    public static let maxArchivedItems = 20

    public var version: Int
    public var items: [TravelPlanItem]

    private enum CodingKeys: String, CodingKey {
        case version
        case items
    }

    public init(items: [TravelPlanItem] = []) {
        self.version = Self.schemaVersion
        self.items = items
    }

    /// lossy 解码：单条坏数据（缺出发/到达时间、类型畸形）只丢这一条，其余保留；
    /// 整份 JSON 坏掉由 TravelPlanStore.decode 回落空台账。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? nil ?? Self.schemaVersion
        let wrapped = try container.decodeIfPresent([LossyItem].self, forKey: .items) ?? []
        items = Self.normalizedItems(wrapped.compactMap { $0.item }, now: Date())
    }

    public func item(id: String) -> TravelPlanItem? {
        items.first { $0.id == id }
    }

    /// 新增或按 id 替换同一条（不产生重复行），然后规范化。
    public func upsert(_ item: TravelPlanItem, now: Date = Date()) -> TravelPlanLedger {
        var next = items.filter { $0.id != item.id }
        next.append(item)
        return TravelPlanLedger(items: next).normalized(now: now)
    }

    /// 删除一条（不改动其他条目）。
    public func removing(id: String) -> TravelPlanLedger {
        TravelPlanLedger(items: items.filter { $0.id != id })
    }

    /// 规范化：sanitized → 按 id 去重（后写覆盖）→ 丢弃空标题 → 分区 → 按容量裁剪。
    /// 不改调用方数据，返回新台账。
    public func normalized(now: Date = Date()) -> TravelPlanLedger {
        TravelPlanLedger(items: Self.normalizedItems(items, now: now))
    }

    /// 分区：待出行升序、过期归档降序（纯排序，不做裁剪）。
    public func partition(now: Date = Date()) -> TravelPlanPartition {
        Self.partition(items: items, now: now)
    }

    // MARK: - 内部

    private struct LossyItem: Decodable {
        let item: TravelPlanItem?
        init(from decoder: any Decoder) throws {
            item = try? TravelPlanItem(from: decoder)
        }
    }

    private static func normalizedItems(_ raw: [TravelPlanItem], now: Date) -> [TravelPlanItem] {
        var seen = Set<String>()
        var unique: [TravelPlanItem] = []
        for candidate in raw.reversed() { // 后写覆盖：同 id 以数组更靠后的那条为准
            let item = candidate.sanitized()
            guard !item.title.isEmpty, !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            unique.append(item)
        }
        unique.reverse()
        let split = partition(items: unique, now: now)
        return Array(split.active.prefix(maxActiveItems)) + Array(split.archived.prefix(maxArchivedItems))
    }

    private static func partition(items: [TravelPlanItem], now: Date) -> TravelPlanPartition {
        var active: [TravelPlanItem] = []
        var archived: [TravelPlanItem] = []
        for item in items {
            switch TravelPlanSchedule.status(for: item, now: now).phase {
            case .upcoming, .inTransit:
                active.append(item)
            case .expired:
                archived.append(item)
            }
        }
        active.sort { $0.departureAt < $1.departureAt }
        archived.sort { $0.departureAt > $1.departureAt }
        return TravelPlanPartition(active: active, archived: archived)
    }
}

/// TravelPlanLedger 的 UserDefaults 仓储（非敏感本机数据；键 companion.travel.local.v1）。
///
/// 不新建 SQLite 表、不做迁移（本切片口径）：条目量小、只本机用，UserDefaults + Codable 足够；
/// 损坏数据回落空台账（不崩溃、不清空其他键）。
public final class TravelPlanStore {
    public static let dataKey = "companion.travel.local.v1"

    /// UI 常驻边界声明（必须原样展示，避免被读成服务端能力）。
    public static let boundaryNote = "仅本机保存，未与服务器同步。"

    /// 缺什么、卡在哪一端（补充说明，禁止用「暂未接入」糊过去）。
    public static let endpointNote = "服务端 /travel/plan、/travel/event 未上线（V2 端点、网关 7.5.7 未提供），因此没有自动提醒、没有云同步，伙伴端也看不到这些记录。"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> TravelPlanLedger {
        guard let data = defaults.data(forKey: Self.dataKey) else { return TravelPlanLedger() }
        return Self.decode(data)
    }

    public func save(_ ledger: TravelPlanLedger) {
        let normalized = ledger.normalized()
        guard let data = try? JSONEncoder().encode(normalized) else { return }
        defaults.set(data, forKey: Self.dataKey)
    }

    /// 损坏数据回落空台账（不抛错、不清其他键）。
    public static func decode(_ data: Data) -> TravelPlanLedger {
        (try? JSONDecoder().decode(TravelPlanLedger.self, from: data)) ?? TravelPlanLedger()
    }
}
