import Foundation

/// 本机屏蔽名单（App Store Guideline 1.2 的屏蔽能力，最小实现）。
///
/// 语义边界（不得改写）：**本机屏蔽，不是服务端封禁**。名单只存在于本机
/// （App 层落 UserDefaults），不发起网络请求、不通知服务端、不封禁账号；
/// 过滤点由 UI 层接线（当前：通话字幕与本地通知）。
public struct BlockList: Equatable, Sendable {
    /// 已归一化的屏蔽标识集合。
    public private(set) var identifiers: Set<String>

    /// 标识长度上限（字符）。
    public static let identifierLimit = 120

    /// 治理边界声明（AboutView / 屏蔽确认弹窗共用同一句）。
    public static let boundaryNote = "本机屏蔽：只在本机隐藏该用户的内容与通知，不会提交给服务端，也不是封禁账号。"

    /// 用已有标识构造；非法（归一化后为空）的条目被丢弃。
    public init(identifiers: Set<String> = []) {
        self.identifiers = Set(identifiers.compactMap(Self.normalizeIdentifier))
    }

    /// 归一化标识：折叠空白、去首尾空白、小写（大小写不敏感）、按 identifierLimit 截断；空 → nil。
    public static func normalizeIdentifier(_ raw: String) -> String? {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(identifierLimit)).lowercased()
    }

    /// 名单是否为空。
    public var isEmpty: Bool { identifiers.isEmpty }

    /// 屏蔽人数。
    public var count: Int { identifiers.count }

    /// 已归一化标识的稳定排序（持久化 / 展示用）。
    public var sortedIdentifiers: [String] { identifiers.sorted() }

    /// 该标识是否在屏蔽名单里；非法输入视为未屏蔽（返回 false）。
    public func isBlocked(_ raw: String) -> Bool {
        guard let identifier = Self.normalizeIdentifier(raw) else { return false }
        return identifiers.contains(identifier)
    }

    /// 加入名单；返回是否真的新增（重复屏蔽返回 false，幂等）。
    @discardableResult
    public mutating func block(_ raw: String) -> Bool {
        guard let identifier = Self.normalizeIdentifier(raw) else { return false }
        return identifiers.insert(identifier).inserted
    }

    /// 移出名单；返回是否真的移除（本来不在名单返回 false）。
    @discardableResult
    public mutating func unblock(_ raw: String) -> Bool {
        guard let identifier = Self.normalizeIdentifier(raw) else { return false }
        return identifiers.remove(identifier) != nil
    }

    /// 过滤点语义：返回 true 表示该来源的消息/来信**可以展示**（未被屏蔽）。
    public func allowsIncoming(from authorID: String) -> Bool {
        !isBlocked(authorID)
    }

    /// 按作者标识过滤消息列表（过滤点：屏蔽后本机不再显示其消息）。
    public func filterMessages<Item>(_ items: [Item], authorID: (Item) -> String) -> [Item] {
        items.filter { allowsIncoming(from: authorID($0)) }
    }
}
