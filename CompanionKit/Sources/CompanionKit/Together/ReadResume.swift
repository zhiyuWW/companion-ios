import Foundation

/// 一起读的本机续读位置（书 / 章 / 段），只写本机 UserDefaults，不进 SQLite、不动迁移。
///
/// bookKey 口径与 ReadTogetherModel.bookID 一致：本机书为 local:<书名>，在线书为服务端书 id。
/// 本机只记位置、**不保存书籍文件**：重进后需先导入同一本书才能恢复（App 层如实提示）。
public struct ReadResumeEntry: Codable, Equatable, Sendable {
    public let bookKey: String
    public let bookTitle: String
    public let chapterIndex: Int
    public let paragraphIndex: Int
    /// 最近一次记录时间（Unix 秒，用于最近优先排序与跨书入口选最近一条）。
    public let updatedAt: TimeInterval

    public init(
        bookKey: String,
        bookTitle: String = "",
        chapterIndex: Int,
        paragraphIndex: Int,
        updatedAt: TimeInterval = 0
    ) {
        self.bookKey = bookKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bookTitle = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        self.chapterIndex = max(0, chapterIndex)
        self.paragraphIndex = max(0, paragraphIndex)
        self.updatedAt = updatedAt.isFinite ? max(0, updatedAt) : 0
    }

    /// 防御旧数据：负数章节/段落归零，空白 bookKey 保持空白（清洗时丢弃）。
    public var sanitized: ReadResumeEntry {
        ReadResumeEntry(
            bookKey: bookKey,
            bookTitle: bookTitle,
            chapterIndex: chapterIndex,
            paragraphIndex: paragraphIndex,
            updatedAt: updatedAt
        )
    }

    /// 中文位置摘要（如「第 3 章 · 第 12 段」）。
    public var locationSummary: String {
        "第 \(chapterIndex + 1) 章 · 第 \(paragraphIndex + 1) 段"
    }
}

/// 续读记录的清洗、写入与越界校验规则（越界一律返回 nil，调用方静默回退默认位置）。
public enum ReadResumePolicy {
    /// 保留条数上限（最近读过的几本书，不承担完整历史）。
    public static let maxEntries = 5

    /// 读取时清洗：丢弃空 bookKey、同一本书只留最新一条、按 updatedAt 倒序、截断到上限。
    public static func sanitized(_ entries: [ReadResumeEntry], limit: Int = maxEntries) -> [ReadResumeEntry] {
        let boundedLimit = max(0, limit)
        guard boundedLimit > 0 else { return [] }
        var latestByBook: [String: ReadResumeEntry] = [:]
        for entry in entries {
            let normalized = entry.sanitized
            guard !normalized.bookKey.isEmpty else { continue }
            if let existing = latestByBook[normalized.bookKey], existing.updatedAt >= normalized.updatedAt {
                continue
            }
            latestByBook[normalized.bookKey] = normalized
        }
        let sorted = latestByBook.values.sorted { lhs, rhs in
            if lhs.updatedAt == rhs.updatedAt { return lhs.bookKey < rhs.bookKey }
            return lhs.updatedAt > rhs.updatedAt
        }
        return Array(sorted.prefix(boundedLimit))
    }

    /// 记录一条：空 bookKey 返回原列表（不记录）；同书替换并置顶；截断到上限。
    public static func recording(
        _ entry: ReadResumeEntry,
        into entries: [ReadResumeEntry],
        limit: Int = maxEntries
    ) -> [ReadResumeEntry] {
        let normalized = entry.sanitized
        guard !normalized.bookKey.isEmpty else { return sanitized(entries, limit: limit) }
        var next = sanitized(entries, limit: limit).filter { $0.bookKey != normalized.bookKey }
        next.insert(normalized, at: 0)
        if next.count > max(0, limit) { next = Array(next.prefix(max(0, limit))) }
        return next
    }

    /// 章节越界校验：chapterCount <= 0 或 chapterIndex 越界返回 nil（调用方回退默认位置）。
    public static func resolvedChapter(_ entry: ReadResumeEntry, chapterCount: Int) -> Int? {
        guard chapterCount > 0, entry.chapterIndex < chapterCount, entry.chapterIndex >= 0 else { return nil }
        return entry.chapterIndex
    }

    /// 段落夹取：目标章段落数未知/为空时回落 0；越界夹到末段，绝不返回负数。
    public static func clampedParagraph(_ paragraphIndex: Int, paragraphCount: Int) -> Int {
        guard paragraphCount > 0 else { return 0 }
        return min(max(0, paragraphIndex), paragraphCount - 1)
    }
}

/// ReadResumeEntry 的 UserDefaults 仓储（非敏感偏好；键 companion.read.resume.v1）。
public final class ReadResumeStore {
    public static let dataKey = "companion.read.resume.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> [ReadResumeEntry] {
        guard let data = defaults.data(forKey: Self.dataKey) else { return [] }
        return Self.decode(data)
    }

    public func save(_ entries: [ReadResumeEntry]) {
        let sanitized = ReadResumePolicy.sanitized(entries)
        guard let data = try? JSONEncoder().encode(sanitized) else { return }
        defaults.set(data, forKey: Self.dataKey)
    }

    /// 一键清除续读记录。
    public func clear() {
        defaults.removeObject(forKey: Self.dataKey)
    }

    /// 损坏数据回落空列表（不抛错、不清库）。
    public static func decode(_ data: Data) -> [ReadResumeEntry] {
        guard let raw = try? JSONDecoder().decode([ReadResumeEntry].self, from: data) else { return [] }
        return ReadResumePolicy.sanitized(raw)
    }
}
