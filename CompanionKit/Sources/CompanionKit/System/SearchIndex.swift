import Foundation

/// 一条可搜索条目（App 层构造：页面入口、设置项等；不含任何网络/UI 依赖）。
public struct SearchEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let keywords: [String]
    public let group: String

    public init(id: String, title: String, subtitle: String? = nil, keywords: [String] = [], group: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.group = group
    }
}

/// 命中字段（用于 UI 显示「按标题/关键词/说明/分组命中」）。
public enum SearchMatchField: String, Sendable, Equatable {
    case title
    case keyword
    case subtitle
    case group
}

/// 一条命中结果。
public struct SearchMatch: Equatable, Sendable {
    public let entry: SearchEntry
    public let score: Int
    public let field: SearchMatchField
}

/// 纯本地搜索索引：分字段权重 + 前缀/子串命中 + 中文不分词子串命中 + 确定性排序。
///
/// 上游出处：Android `core/search/CompanionSearchEngine.kt`（统一检索与命中打分，`:83 search`、
/// `:160 scoreSingleToken`、`:144` 按分数降序）；本实现是其「标题/关键词/说明/分组 + 前缀优先」子集，
/// 不含拼音表（`CompanionPinyinTable.kt`）与模糊纠错（`CompanionSearchEngine.kt:512` Damerau-Levenshtein）——未实现项见 docs。
public struct CompanionSearchIndex: Sendable {
    private let entries: [SearchEntry]

    public init(entries: [SearchEntry]) {
        self.entries = entries
    }

    public var allEntries: [SearchEntry] { entries }

    /// 空查询（空串/纯空白）返回空数组：由 UI 显示「输入关键词」提示，不返回全量。
    public func search(_ rawQuery: String, limit: Int = 20) -> [SearchMatch] {
        let query = Self.normalized(rawQuery)
        guard !query.isEmpty, limit > 0 else { return [] }
        let terms = query.split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }

        var matches: [SearchMatch] = []
        for entry in entries {
            if let match = Self.match(entry: entry, query: query, terms: terms) {
                matches.append(match)
            }
        }
        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.title.count != rhs.entry.title.count { return lhs.entry.title.count < rhs.entry.title.count }
            return lhs.entry.id < rhs.entry.id
        }
        return Array(matches.prefix(limit))
    }

    /// 归一化：去首尾空白、转小写、连续空白折叠为单个空格。
    public static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func score(
        _ text: String,
        query: String,
        exact: Int,
        prefix: Int,
        contains: Int
    ) -> Int? {
        let haystack = text.lowercased()
        guard !haystack.isEmpty else { return nil }
        if haystack == query { return exact }
        if haystack.hasPrefix(query) { return prefix }
        if haystack.contains(query) { return contains }
        return nil
    }

    private static func match(entry: SearchEntry, query: String, terms: [String]) -> SearchMatch? {
        var totalScore = 0
        var bestScore = 0
        var bestField: SearchMatchField?

        for term in terms {
            var termBest = 0
            var termField: SearchMatchField?
            func consider(_ value: Int?, _ field: SearchMatchField) {
                guard let value, value > termBest else { return }
                termBest = value
                termField = field
            }

            consider(score(entry.title, query: term, exact: 100, prefix: 85, contains: 65), .title)
            for keyword in entry.keywords {
                consider(score(keyword, query: term, exact: 70, prefix: 55, contains: 40), .keyword)
            }
            if let subtitle = entry.subtitle {
                consider(score(subtitle, query: term, exact: 35, prefix: 30, contains: 20), .subtitle)
            }
            consider(score(entry.group, query: term, exact: 25, prefix: 20, contains: 15), .group)

            // 多词查询按 AND 语义：任一词未命中即整条不入选。
            guard let matchedField = termField else { return nil }
            totalScore += termBest
            if termBest >= bestScore {
                bestScore = termBest
                bestField = matchedField
            }
        }

        // 整串命中标题额外加成：短标题比长标题更直接（确定性排序依靠分数而非字符串比较）。
        let titleLower = entry.title.lowercased()
        if titleLower == query {
            totalScore += 30
        } else if titleLower.hasPrefix(query) {
            totalScore += 20
        }

        return SearchMatch(entry: entry, score: totalScore, field: bestField ?? .title)
    }
}
