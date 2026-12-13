import Foundation

/// 游戏大厅分类与内置游戏目录（纯逻辑，R4：无 UI 依赖）。
///
/// 上游证据（/tmp/companion_android，只读，均为逐行核对）：
/// - `feature/games/GamesViewModel.kt:41-47`：`GameCategory` 枚举五值，标签依次为
///   全部 / 棋类 / 策略 / 推理 / 派对（ALL / BOARD / STRATEGY / DEDUCTION / PARTY）。
/// - `feature/games/GamesViewModel.kt:56-59`：`GameCatalogItem.category` 默认 `.BOARD`、`categoryTag` 默认「棋类」。
/// - `feature/games/GamesViewModel.kt:90-95`：`filteredGames` = 选中 ALL 时原样返回 games，否则按 category 过滤（保持原顺序）。
/// - `feature/games/GamesViewModel.kt:221`：服务端游戏在目录里查不到时 `category` 回落 `.PARTY`、`categoryTag` 回落「派对」。
/// - `feature/games/GamesViewModel.kt:243-248`：`selectCategory` 同值直接返回（不播触觉），换值才发 TAB_TICK 并更新。
/// - `feature/games/BuiltInGamesCatalog.kt:23-199`：19 个内置游戏 type/title/subtitle/emoji/category/categoryTag。
/// - `feature/games/GamesScreen.kt:169-175,503-541`：分类 pill 行逐 `GameCategory.entries` 渲染（五枚等宽 chip）。
///
/// 注意：`GamesScreen.kt:169` 的注释写作「全部 · 棋类 · 互动 · 休闲」，与枚举真实标签不符，属上游陈旧注释；
/// D8 以代码枚举为准（五值 / 四档 + 全部）。
public enum GameCategory: String, CaseIterable, Sendable, Equatable {
    case all
    case board
    case strategy
    case deduction
    case party

    /// 上游 `GameCategory.label`（GamesViewModel.kt:42-47）。
    public var label: String {
        switch self {
        case .all: return "全部"
        case .board: return "棋类"
        case .strategy: return "策略"
        case .deduction: return "推理"
        case .party: return "派对"
        }
    }

    /// 上游 `GameCatalogItem.categoryTag`；ALL 不是任何游戏的分类，回落 label。
    public var categoryTag: String { label }

    /// 非 ALL 的四档（UI 计数/测试用）。
    public static var filterable: [GameCategory] { allCases.filter { $0 != .all } }
}

/// 上游 `BuiltInGameMeta`（BuiltInGamesCatalog.kt:9-20）的 Swift 投影。
public struct BuiltInGameMeta: Sendable, Equatable {
    public let type: String
    public let title: String
    public let subtitle: String
    public let emoji: String
    public let category: GameCategory
    public let categoryTag: String

    public init(
        type: String,
        title: String,
        subtitle: String,
        emoji: String,
        category: GameCategory,
        categoryTag: String
    ) {
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.emoji = emoji
        self.category = category
        self.categoryTag = categoryTag
    }
}

/// 上游 `BuiltInGamesCatalog.all` 的逐条投影（顺序与上游一致）。
public enum GameLobbyCatalog {
    public static let all: [BuiltInGameMeta] = [
        BuiltInGameMeta(type: "gomoku", title: "五子棋", subtitle: "木纹棋盘，默契对弈", emoji: "⚫", category: .board, categoryTag: "棋类"),
        BuiltInGameMeta(type: "xiangqi", title: "中国象棋", subtitle: "楚河汉界，慢弈对决", emoji: "♟️", category: .board, categoryTag: "棋类"),
        BuiltInGameMeta(type: "tictactoe", title: "井字棋", subtitle: "三连轻量，随时开局", emoji: "⭕", category: .board, categoryTag: "棋类"),
        BuiltInGameMeta(type: "othello", title: "黑白棋", subtitle: "反转格局，角落博弈翻盘", emoji: "⚪", category: .board, categoryTag: "棋类"),
        BuiltInGameMeta(type: "connect4", title: "四子棋", subtitle: "重力落子，斜直四连角逐", emoji: "🔴", category: .board, categoryTag: "棋类"),
        BuiltInGameMeta(type: "custom_board", title: "自由棋盘", subtitle: "自定棋局，随心摆阵共弈", emoji: "♟️", category: .board, categoryTag: "棋类"),
        BuiltInGameMeta(type: "battleship", title: "海战棋", subtitle: "迷雾布阵，精准炮火试探", emoji: "🚢", category: .strategy, categoryTag: "策略"),
        BuiltInGameMeta(type: "ludo", title: "飞行棋", subtitle: "掷骰起飞，航线竞速冲刺", emoji: "✈️", category: .strategy, categoryTag: "策略"),
        BuiltInGameMeta(type: "blackjack", title: "21 点", subtitle: "轻松牌局，小试手气", emoji: "🃏", category: .strategy, categoryTag: "策略"),
        BuiltInGameMeta(type: "pig_dice", title: "掷骰竞分", subtitle: "步步为营，掷骰比拼", emoji: "🎲", category: .strategy, categoryTag: "策略"),
        BuiltInGameMeta(type: "liars_dice", title: "大话骰", subtitle: "虚实叫点，心算与胆量交锋", emoji: "🎲", category: .deduction, categoryTag: "推理"),
        BuiltInGameMeta(type: "mastermind", title: "密码破译", subtitle: "四色推理，层层逼近密码", emoji: "🔐", category: .deduction, categoryTag: "推理"),
        BuiltInGameMeta(type: "twenty_questions", title: "二十问", subtitle: "是非追问，层层锁定谜底", emoji: "❓", category: .deduction, categoryTag: "推理"),
        BuiltInGameMeta(type: "turtle_soup", title: "海龟汤", subtitle: "情境推理，还原真相", emoji: "🥣", category: .deduction, categoryTag: "推理"),
        BuiltInGameMeta(type: "liars_bar", title: "骗子酒馆", subtitle: "真假出牌，微表情心理博弈", emoji: "🃏", category: .party, categoryTag: "派对"),
        BuiltInGameMeta(type: "fate_roulette", title: "命运转盘", subtitle: "心跳定格，随机惊喜轮盘", emoji: "🎡", category: .party, categoryTag: "派对"),
        BuiltInGameMeta(type: "old_maid", title: "抽鬼牌", subtitle: "成对消牌，巧避最后鬼牌", emoji: "🃏", category: .party, categoryTag: "派对"),
        BuiltInGameMeta(type: "truth_or_dare", title: "真心话大冒险", subtitle: "暖心问答，拉近彼此距离", emoji: "💫", category: .party, categoryTag: "派对"),
        BuiltInGameMeta(type: "draw_guess", title: "你画我猜", subtitle: "灵魂画手，默契考验", emoji: "🎨", category: .party, categoryTag: "派对"),
    ]

    private static let byType: [String: BuiltInGameMeta] = {
        Dictionary(all.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })
    }()

    /// 上游 `GamesViewModel.kt:61-63` 的 `canonicalKind`：
    /// `gameType.substringAfter(':').ifBlank { gameType }.lowercase()`。
    /// 例："native:gomoku" → "gomoku"；"Gomoku" → "gomoku"；"native:" → "native"。
    public static func canonicalKind(_ gameType: String) -> String {
        let afterColon = gameType.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .dropFirst().first.map(String.init) ?? gameType
        let trimmed = afterColon.trimmingCharacters(in: .whitespaces)
        let base = trimmed.isEmpty ? gameType : trimmed
        return base.lowercased()
    }

    /// 按 gameType（可带前缀）查内置目录；查不到返回 nil。
    public static func meta(forGameType gameType: String) -> BuiltInGameMeta? {
        byType[canonicalKind(gameType)]
    }

    /// 上游 `GamesViewModel.kt:221`：目录命中用目录分类，否则回落 `.party`。
    public static func category(forGameType gameType: String) -> GameCategory {
        meta(forGameType: gameType)?.category ?? .party
    }

    /// 上游 `GamesViewModel.kt:221`：目录命中用目录 tag，否则回落「派对」。
    public static func categoryTag(forGameType gameType: String) -> String {
        meta(forGameType: gameType)?.categoryTag ?? GameCategory.party.categoryTag
    }

    /// 上游 `GamesViewModel.kt:90-95` 的 `filteredGames`：ALL 原样返回，其余按分类过滤且保持原顺序。
    public static func filtered<T>(
        _ items: [T],
        category: GameCategory,
        gameType: (T) -> String
    ) -> [T] {
        guard category != .all else { return items }
        return items.filter { Self.category(forGameType: gameType($0)) == category }
    }
}
