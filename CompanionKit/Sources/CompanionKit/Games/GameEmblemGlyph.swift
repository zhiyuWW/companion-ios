import Foundation

// 上游（只读参考）feature/games/GameEmblemBadge.kt 的 19 个手绘 Canvas 字形（:223-821）
// 无法在纯 Foundation 包内逐笔移植；本文件把「字形」收敛成可判定的稳定标识：
// 首字 / 双字缩写 / 符号名 + 明确兜底，去掉对 catalog emoji（BuiltInGamesCatalog.kt:23-199）
// 的语义依赖。App 层已接：`CompanionApp/Game/GameEmblemBadge.swift` 只渲染本目录的 token。

/// 字形来源。
public enum GameEmblemGlyphSource: String, Sendable, Equatable {
    /// 上游 19 个手绘字形对应的固定双字缩写。
    case bespoke
    /// 未知棋种按显示名推导（首字/双字）。
    case titleDerived
    /// 无可用字母（空串、纯 emoji、纯标点）时的兜底。
    case fallback
}

/// 稳定字形标识：token（<=2 字符）+ ASCII 符号名 + 来源。
public struct GameEmblemGlyph: Sendable, Equatable {
    public let token: String
    public let symbolName: String
    public let source: GameEmblemGlyphSource

    public init(token: String, symbolName: String, source: GameEmblemGlyphSource) {
        self.token = token
        self.symbolName = symbolName
        self.source = source
    }
}

/// 游戏徽章字形目录（纯逻辑，R4：无 UI 依赖）。
public enum GameEmblemGlyphCatalog {
    /// 无法从名字取到字母时的兜底字形（上游无对应；保证非空且非 emoji）。
    public static let fallbackToken = "棋"
    public static let fallbackSymbolName = "piece"

    /// 单字最大长度（双字缩写）。
    public static let maxTokenCharacters = 2

    /// 上游 19 个 bespoke 棋种（GameEmblemBadge.kt:30-57 的 BESPOKE_EMBLEM_KINDS）的固定字形。
    private static let bespoke: [String: (token: String, symbolName: String)] = [
        "gomoku": ("五子", "five-in-a-row"),
        "xiangqi": ("象棋", "xiangqi"),
        "tictactoe": ("井字", "tic-tac-toe"),
        "othello": ("黑白", "othello"),
        "connect4": ("四子", "connect-four"),
        "custom_board": ("棋盘", "custom-board"),
        "battleship": ("海战", "battleship"),
        "ludo": ("飞行", "ludo"),
        "blackjack": ("廿一", "blackjack"),
        "pig_dice": ("掷骰", "pig-dice"),
        "liars_dice": ("大话", "liars-dice"),
        "mastermind": ("密码", "mastermind"),
        "twenty_questions": ("廿问", "twenty-questions"),
        "turtle_soup": ("海龟", "turtle-soup"),
        "liars_bar": ("酒馆", "liars-bar"),
        "fate_roulette": ("转盘", "fate-roulette"),
        "old_maid": ("鬼牌", "old-maid"),
        "truth_or_dare": ("真心", "truth-or-dare"),
        "draw_guess": ("画猜", "draw-guess"),
    ]

    /// bespoke 棋种集合（与 GameEmblemCatalog.bespokeKinds 一致）。
    public static var bespokeKinds: Set<String> { Set(bespoke.keys) }

    /// 取棋种字形：先按 canonicalKind 查 bespoke；未收录则按显示名推导，最后兜底。
    public static func glyph(forGameKind gameKind: String,
                             displayName: String? = nil) -> GameEmblemGlyph {
        let kind = GameLobbyCatalog.canonicalKind(gameKind)
        if let entry = bespoke[kind] {
            return GameEmblemGlyph(token: entry.token,
                                   symbolName: entry.symbolName,
                                   source: .bespoke)
        }
        let name = displayName ?? GameLobbyCatalog.meta(forGameType: gameKind)?.title ?? gameKind
        return glyph(forDisplayName: name)
    }

    /// 未知棋种按显示名推导：取前两个「字母」字符；无字母则兜底。
    public static func glyph(forDisplayName displayName: String) -> GameEmblemGlyph {
        let letters = displayName.filter { $0.isLetter }
        let prefix = String(letters.prefix(maxTokenCharacters))
        if prefix.isEmpty {
            return GameEmblemGlyph(token: fallbackToken,
                                   symbolName: fallbackSymbolName,
                                   source: .fallback)
        }
        let token = prefix.uppercased()
        let symbolName = "title-" + transliteratedSymbol(from: token)
        return GameEmblemGlyph(token: token, symbolName: symbolName, source: .titleDerived)
    }

    /// ASCII 符号名（拉丁字母转小写；非 ASCII 字母用 u 序列保证稳定且无 emoji）。
    private static func transliteratedSymbol(from token: String) -> String {
        var output = ""
        for scalar in token.unicodeScalars {
            if scalar.isASCII {
                output.append(Character(scalar).lowercased())
            } else {
                output += "u"
                output += String(scalar.value, radix: 16)
            }
        }
        return output
    }
}
