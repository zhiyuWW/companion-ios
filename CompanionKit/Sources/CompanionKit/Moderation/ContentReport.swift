import Foundation

/// 举报理由（App Store Guideline 1.2 举报入口的固定枚举）。
///
/// 归一化契约：接受稳定英文 id（rawValue，大小写不敏感、去首尾空白）与中文标题；
/// 其余输入（空串、纯空白、未知词）一律返回 nil，由调用方按「未选择」处理，不猜。
/// 新增理由必须同时补 title 与测试，保证入口选项与记录文案一致。
public enum ContentReportReason: String, CaseIterable, Codable, Sendable {
    /// 骚扰或人身攻击。
    case harassment
    /// 仇恨或歧视。
    case hate
    /// 色情或性暗示。
    case sexual
    /// 暴力或自伤。
    case violence
    /// 垃圾广告或诈骗。
    case spam
    /// 其他（含模型生成内容错误）。
    case other

    /// 入口展示用中文标题（与 AboutView 治理声明同一口径）。
    public var title: String {
        switch self {
        case .harassment: return "骚扰或人身攻击"
        case .hate: return "仇恨或歧视"
        case .sexual: return "色情或性暗示"
        case .violence: return "暴力或自伤"
        case .spam: return "垃圾广告或诈骗"
        case .other: return "其他（含内容有误）"
        }
    }

    /// 一行说明，用于入口副标题与记录备注。
    public var detail: String {
        switch self {
        case .harassment: return "针对个人的辱骂、威胁或纠缠。"
        case .hate: return "针对群体身份的攻击或贬低。"
        case .sexual: return "露骨性内容或不当性暗示。"
        case .violence: return "血腥暴力、自伤或伤害他人的引导。"
        case .spam: return "广告、拉群、诈骗或诱导付费。"
        case .other: return "以上都不贴切，或模型生成了错误内容。"
        }
    }

    /// 归一化：去首尾空白、大小写不敏感；先匹配 rawValue，再匹配中文标题。
    public static func normalize(_ raw: String) -> ContentReportReason? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let byIdentifier = ContentReportReason(rawValue: trimmed.lowercased()) {
            return byIdentifier
        }
        return allCases.first { $0.title == trimmed }
    }
}

/// 举报入口所在位置（记录维度；不新增导航结构）。
public enum ContentReportTargetKind: String, CaseIterable, Codable, Sendable {
    /// 会话/通话界面（通话字幕、陪伴对象）。
    case call = "call"
    /// 地图子面板（地图页内的子面板内容）。
    case mapPanel = "map_panel"

    /// 入口展示用中文标题。
    public var title: String {
        switch self {
        case .call: return "会话/通话界面"
        case .mapPanel: return "地图子面板"
        }
    }

    /// 归一化：去首尾空白、大小写不敏感；只接受稳定 id 与中文标题。
    public static func normalize(_ raw: String) -> ContentReportTargetKind? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let byIdentifier = ContentReportTargetKind(rawValue: trimmed.lowercased()) {
            return byIdentifier
        }
        return allCases.first { $0.title == trimmed }
    }
}

/// 一次本机举报记录（纯值，可编解码后落 UserDefaults）。
///
/// 语义边界（不得改写）：**本机记录，未接入服务端审核**。服务端没有举报端点，
/// 本类型不携带任何网络状态，也不得被表述为「已上报/已提交给平台」。
public struct ContentReport: Identifiable, Codable, Equatable, Sendable {
    /// 记录 id（去重不看 id，看内容指纹）。
    public let id: UUID
    /// 入口所在位置。
    public let targetKind: ContentReportTargetKind
    /// 被举报内容的标签（如陪伴对象显示名或子面板名），已归一化。
    public let targetLabel: String
    /// 举报理由。
    public let reason: ContentReportReason
    /// 用户补充说明，已归一化并截断。
    public let detail: String
    /// 记录时间（本机时钟）。
    public let createdAt: Date

    /// 标签上限（字符）。
    public static let labelLimit = 80
    /// 补充说明上限（字符）。
    public static let detailLimit = 200

    /// 用户可见结果文案：只陈述本机记录，不暗示服务端处理。
    public static let receiptText = "已在本机记录（未接入服务端审核）"

    /// 治理边界声明（AboutView / 面板 footer / 报告共用同一句）。
    public static let boundaryNote = "举报只写入本机记录：服务端没有举报端点，不会提交给平台或人工审核。"

    /// 构造记录；targetLabel 归一化后为空（空串/纯空白）时返回 nil（非法输入不入库）。
    public init?(
        targetKind: ContentReportTargetKind,
        targetLabel: String,
        reason: ContentReportReason,
        detail: String = "",
        createdAt: Date = Date()
    ) {
        guard let label = Self.normalizeLabel(targetLabel) else { return nil }
        self.id = UUID()
        self.targetKind = targetKind
        self.targetLabel = label
        self.reason = reason
        self.detail = Self.normalizeDetail(detail)
        self.createdAt = createdAt
    }

    /// 归一化标签：折叠内部空白、去首尾空白、按 labelLimit 截断；空 → nil。
    public static func normalizeLabel(_ raw: String) -> String? {
        let collapsed = collapseWhitespace(raw)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(labelLimit))
    }

    /// 归一化补充说明：折叠空白、截断；空 → 空串（合法，表示没写补充）。
    public static func normalizeDetail(_ raw: String, limit: Int = ContentReport.detailLimit) -> String {
        let collapsed = collapseWhitespace(raw)
        guard limit > 0 else { return "" }
        return String(collapsed.prefix(limit))
    }

    /// 内容指纹相等（忽略 id 与 createdAt）：同一入口、同一对象、同一理由、同一补充 = 同一次举报。
    public func matches(_ other: ContentReport) -> Bool {
        targetKind == other.targetKind
            && targetLabel == other.targetLabel
            && reason == other.reason
            && detail == other.detail
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// 本机举报记录的纯逻辑容器：去重（幂等）+ 容量上限（保留最新）。
///
/// 持久化由 App 层负责（UserDefaults）；本类型只做可单测的值语义，不碰 IO。
public struct ContentReportLog: Equatable, Sendable {
    /// 追加结果（用于 UI 区分「已记录」与「重复举报」）。
    public enum AppendOutcome: Equatable, Sendable {
        /// 新记录已写入。
        case appended
        /// 同一指纹已存在，未重复写入（幂等）。
        case duplicate
    }

    /// 按时间顺序排列的记录（旧 → 新）。
    public private(set) var reports: [ContentReport]
    /// 容量上限：超出时丢弃最旧的记录。
    public let capacity: Int

    /// 用已有记录构造；capacity 至少为 1，超出容量的旧记录会被丢弃。
    public init(reports: [ContentReport] = [], capacity: Int = 50) {
        let limit = max(1, capacity)
        self.capacity = limit
        self.reports = Array(reports.suffix(limit))
    }

    /// 记录条数。
    public var count: Int { reports.count }

    /// 最新一条记录（UI 展示「最近举报」用）。
    public var latest: ContentReport? { reports.last }

    /// 追加一条记录；同指纹视为重复，返回 .duplicate 且不写入（幂等）。
    @discardableResult
    public mutating func append(_ report: ContentReport) -> AppendOutcome {
        if reports.contains(where: { $0.matches(report) }) {
            return .duplicate
        }
        reports.append(report)
        if reports.count > capacity {
            reports.removeFirst(reports.count - capacity)
        }
        return .appended
    }

    /// 是否已存在同指纹记录。
    public func contains(_ report: ContentReport) -> Bool {
        reports.contains { $0.matches(report) }
    }

    /// 某理由的记录条数。
    public func count(for reason: ContentReportReason) -> Int {
        reports.filter { $0.reason == reason }.count
    }
}
