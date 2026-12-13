import Foundation

/// 目录条目来源：服务端目录优先、内置 19 条兜底。
public enum GameCatalogSource: String, Sendable, Equatable { case server, builtIn }

/// 大厅一行（服务端元数据投影；缺字段按内置目录补齐）。
public struct GameCatalogItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let emoji: String
    public let category: GameCategory
    public let categoryTag: String
    public let engine: String?
    public let tags: [String]
    public let icon: String?
    public let source: GameCatalogSource
    public init(id: String, title: String, subtitle: String?, emoji: String, category: GameCategory,
                categoryTag: String, engine: String? = nil, tags: [String] = [], icon: String? = nil,
                source: GameCatalogSource) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.emoji = emoji
        self.category = category; self.categoryTag = categoryTag; self.engine = engine
        self.tags = tags; self.icon = icon; self.source = source
    }
}

/// 拼音层匹配钩子：复用设置页拼音引擎（SettingsPinyinTable），本文件不复刻拼音表。
public typealias GamePinyinMatcher = (_ query: String, _ candidate: String) -> Bool

/// 动态游戏目录解析（上游 GameCatalogMetadataResolver.kt:12-52 + GatewayModels.kt:191-209）。
///
/// ★ 注意「兜底」的实际范围（避免误读成用户可见行为）：App 层大厅**没有**调用本类型——
/// GameLobbyModel 在 /status 未返回游戏时隐藏大厅并给 blocker 文案（不给假入口，D8）。
/// 内置 19 条兜底目前只被测试（M40VisibleIncrement.Tests.swift）与将来的显式入口使用。
public enum GameCatalog {
    /// 服务端有可用条目 → 全用服务端目录（保序、去重、跳过无 id/显式 disabled）；
    /// 服务端没有 → 返回 fallback（默认内置 19 条）。两者不混排（beta.3 已拆掉客户端词表）。
    /// ★ 调用方若要把结果当「用户可见目录」，必须自己先判断服务端是否真的为空；空清单时
    /// App 现行做法是隐藏大厅（GameLobbyModel.swift:152-158），不是展示内置目录。
    public static func resolve(descriptors: [GameDescriptor],
                              fallback: [BuiltInGameMeta] = GameLobbyCatalog.all) -> [GameCatalogItem] {
        var seen = Set<String>()
        var server: [GameCatalogItem] = []
        for d in descriptors {
            let rawID = d.resolvedID
            guard !rawID.isEmpty else { continue }
            if d.enabled == false { continue }
            guard seen.insert(GameLobbyCatalog.canonicalKind(rawID)).inserted else { continue }
            let builtin = GameLobbyCatalog.meta(forGameType: rawID)
            let category = category(fromServer: d.category) ?? builtin?.category ?? .party
            server.append(GameCatalogItem(
                id: rawID, title: d.resolvedTitle,
                subtitle: d.description ?? builtin?.subtitle,
                emoji: resolvedEmoji(icon: d.icon, builtin: builtin),
                category: category, categoryTag: category.categoryTag,
                engine: d.engine, tags: d.tags ?? [], icon: d.icon, source: .server))
        }
        if !server.isEmpty { return server }
        return fallback.map { m in
            GameCatalogItem(id: m.type, title: m.title, subtitle: m.subtitle, emoji: m.emoji,
                            category: m.category, categoryTag: m.categoryTag, source: .builtIn)
        }
    }

    /// 服务端 category → 五值枚举；接受英文枚举名与中文标签，未知 nil。
    public static func category(fromServer raw: String?) -> GameCategory? {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else { return nil }
        switch v {
        case "board", "棋类", "棋": return .board
        case "strategy", "策略": return .strategy
        case "deduction", "推理": return .deduction
        case "party", "派对": return .party
        default: return nil
        }
    }

    static func resolvedEmoji(icon: String?, builtin: BuiltInGameMeta?) -> String {
        if let icon, !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return icon }
        return builtin?.emoji ?? "\u{1F3B2}"
    }

    /// 秒搜：标题 / id / 副标题 / tags 文本命中；拼音由注入匹配器负责。
    public static func search(_ query: String, in items: [GameCatalogItem],
                              pinyin: GamePinyinMatcher? = nil, limit: Int = 20) -> [GameCatalogItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(items.prefix(limit)) }
        let hits = items.filter { item in
            if item.title.lowercased().contains(q) { return true }
            if item.id.lowercased().contains(q) { return true }
            if let s = item.subtitle?.lowercased(), s.contains(q) { return true }
            if item.tags.contains(where: { $0.lowercased().contains(q) }) { return true }
            if let pinyin, pinyin(q, item.title) { return true }
            return false
        }
        return Array(hits.prefix(limit))
    }
}