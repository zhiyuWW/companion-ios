import Foundation

/// 游戏大厅搜索（M41）：中文标题/id 直匹配；全拼与首字母由注入的 `GamePinyinMatcher` 负责。
///
/// 注：设置页的 623 字拼音表只覆盖设置词条，不覆盖棋种名（五子棋/围棋…），因此
/// `defaultPinyin()` 用 Foundation 的汉语拼音转写（`StringTransform.mandarinToLatin`）现算，
/// 不引入第二份拼音表副本。
public enum GameLobbySearch {
    public static let placeholder = "搜索游戏（中文 / 全拼 / 首字母）"
    public static let emptyResultText = "没有找到匹配的游戏。"
    public static let emptyCatalogText = "服务端未上报可玩游戏。"

    /// 单条命中判定：查询为空视为命中（空查询保留全部条目）。
    public static func matches(
        query: String, title: String, id: String, subtitle: String? = nil,
        tags: [String] = [], pinyin: GamePinyinMatcher? = nil
    ) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        if title.lowercased().contains(q) { return true }
        if id.lowercased().contains(q) { return true }
        if let subtitle, subtitle.lowercased().contains(q) { return true }
        if tags.contains(where: { $0.lowercased().contains(q) }) { return true }
        if let pinyin, pinyin(SettingsSearchNormalizer.compact(q), title) { return true }
        return false
    }

    /// 对当前目录列表做即时过滤（保序，不重排、不补条目）。
    public static func filter<Item>(
        _ items: [Item], query: String,
        title: (Item) -> String, id: (Item) -> String,
        subtitle: ((Item) -> String?)? = nil,
        tags: ((Item) -> [String])? = nil,
        pinyin: GamePinyinMatcher? = nil,
        limit: Int = 50
    ) -> [Item] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(items.prefix(limit)) }
        let hits = items.filter { item in
            matches(query: q, title: title(item), id: id(item),
                    subtitle: subtitle?(item), tags: tags?(item) ?? [], pinyin: pinyin)
        }
        return Array(hits.prefix(limit))
    }

    /// 默认拼音匹配器：全拼与首字母都命中（`wuziqi` / `wzq` → 五子棋）。
    public static func defaultPinyin() -> GamePinyinMatcher { { query, candidate in
        let q = GamePinyinText.compact(query)
        guard !q.isEmpty else { return false }
        let (full, initials) = GamePinyinText.syllables(candidate)
        return full.contains(q) || initials.contains(q)
    } }
}

/// 汉字 → 拼音（全拼 + 首字母），纯 Foundation、零 UI。
public enum GamePinyinText {
    /// `五子棋 → ("wuziqi", "wzq")`；非汉字按字母/数字原样保留（小写）。
    public static func syllables(_ text: String) -> (full: String, initials: String) {
        let latin = text.applyingTransform(.mandarinToLatin, reverse: false) ?? text
        let folded = latin.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "zh_CN")
        )
        var full = ""
        var initials = ""
        for token in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let piece = String(token).lowercased()
            full += piece
            if let first = piece.first { initials.append(first) }
        }
        return (full, initials)
    }

    /// 查询词压缩：去空白、去声调、小写。
    public static func compact(_ text: String) -> String {
        let folded = text.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "zh_CN")
        )
        return folded.filter { $0.isLetter || $0.isNumber }.lowercased()
    }
}
