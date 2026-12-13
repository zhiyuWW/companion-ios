import Foundation

/// 一起看媒体直链的合法性、去重键与展示名规则（纯函数，便于单测）。
public enum WatchMediaLink {
    /// 直链合法性：http/https 且 host 非空（与 WatchTogetherModel.loadMedia 同口径）。
    public static func isValid(_ raw: String) -> Bool {
        normalizedKey(raw) != nil
    }

    /// 去重键：scheme/host 不区分大小写，path/query 原样保留（不改变 URL 语义）；非法返回 nil。
    public static func normalizedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        let path = url.path
        var key = scheme + "://" + host.lowercased()
        if let port = url.port { key += ":\(port)" }
        key += path
        if let query = url.query, !query.isEmpty { key += "?" + query }
        return key
    }

    /// 列表展示名：优先记录时的片名，其次 URL 末段文件名，再次 host。
    public static func displayName(title: String, url: String) -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = URL(string: trimmedURL) {
            let last = parsed.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !last.isEmpty, last != "/" { return last }
            if let host = parsed.host, !host.isEmpty { return host }
        }
        return trimmedURL
    }
}

/// 一起看「最近用过的媒体直链」条目（只落本机 UserDefaults，不同步服务端）。
public struct WatchRecentMediaEntry: Codable, Equatable, Sendable {
    /// 原始直链（去首尾空白后原样保存，不重写 URL）。
    public let url: String
    /// 记录时的片名（可为空；服务端 media_ready 未到时为空）。
    public let title: String
    /// 最近一次载入时间（Unix 秒，用于最近优先排序）。
    public let lastUsedAt: TimeInterval

    public init(url: String, title: String = "", lastUsedAt: TimeInterval = 0) {
        self.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lastUsedAt = lastUsedAt.isFinite ? max(0, lastUsedAt) : 0
    }

    /// 去重键（非法直链为 nil）。
    public var normalizedKey: String? { WatchMediaLink.normalizedKey(url) }

    /// 列表展示名（片名 → 文件名 → host）。
    public var displayName: String { WatchMediaLink.displayName(title: title, url: url) }
}

/// 最近媒体直链的清洗与记录规则（去重、最近优先、上限）。
public enum WatchRecentMediaPolicy {
    /// 保留条数上限（本机只为复用入口，不承担历史）。
    public static let maxEntries = 5

    /// 播放不受影响。历史不保存可能携带账号、签名或令牌的 URL，也不截断后生成无效直链。
    private static func historyKey(_ raw: String) -> String? {
        guard let parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        return WatchMediaLink.normalizedKey(raw)
    }

    /// 读取时清洗：丢弃非法直链、按 lastUsedAt 倒序、按去重键去重、截断到上限。
    public static func sanitized(_ entries: [WatchRecentMediaEntry], limit: Int = maxEntries) -> [WatchRecentMediaEntry] {
        let boundedLimit = max(0, limit)
        guard boundedLimit > 0 else { return [] }
        var seen = Set<String>()
        var kept: [WatchRecentMediaEntry] = []
        for entry in entries.sorted(by: { $0.lastUsedAt > $1.lastUsedAt }) {
            guard let key = historyKey(entry.url), !seen.contains(key) else { continue }
            seen.insert(key)
            kept.append(entry)
            if kept.count == boundedLimit { break }
        }
        return kept
    }

    /// 记录一条：非法直链返回原列表（不记录、不报错）；同键替换并置顶；截断到上限。
    public static func record(
        url: String,
        title: String = "",
        now: TimeInterval,
        in entries: [WatchRecentMediaEntry],
        limit: Int = maxEntries
    ) -> [WatchRecentMediaEntry] {
        let existing = sanitized(entries, limit: limit)
        guard let key = historyKey(url) else { return existing }
        let boundedLimit = max(0, limit)
        guard boundedLimit > 0 else { return [] }
        var next = existing.filter { $0.normalizedKey != key }
        next.insert(WatchRecentMediaEntry(url: url, title: title, lastUsedAt: now), at: 0)
        if next.count > boundedLimit { next = Array(next.prefix(boundedLimit)) }
        return next
    }
}

/// WatchRecentMediaEntry 的 UserDefaults 仓储（非敏感偏好；键 companion.watch.recentMedia.v1）。
public final class WatchRecentMediaStore {
    public static let dataKey = "companion.watch.recentMedia.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> [WatchRecentMediaEntry] {
        guard let data = defaults.data(forKey: Self.dataKey) else { return [] }
        guard let raw = try? JSONDecoder().decode([WatchRecentMediaEntry].self, from: data) else {
            clear()
            return []
        }
        let safe = WatchRecentMediaPolicy.sanitized(raw)
        if safe != raw { save(safe) }
        return safe
    }

    public func save(_ entries: [WatchRecentMediaEntry]) {
        let sanitized = WatchRecentMediaPolicy.sanitized(entries)
        guard let data = try? JSONEncoder().encode(sanitized) else { return }
        defaults.set(data, forKey: Self.dataKey)
    }

    /// 一键清除（清空偏好并把键写为空数组，可重复调用）。
    public func clear() {
        defaults.removeObject(forKey: Self.dataKey)
    }

    /// 损坏数据回落空列表（不抛错、不清库）。
    public static func decode(_ data: Data) -> [WatchRecentMediaEntry] {
        guard let raw = try? JSONDecoder().decode([WatchRecentMediaEntry].self, from: data) else { return [] }
        return WatchRecentMediaPolicy.sanitized(raw)
    }
}
