import Foundation

/// 原生对局页 HTTP 契约 DTO（vendor 7.5.7，只读；字段事实来自源码 file:line）。
///
/// 路由与信封：
/// - GET /api/native/{token}/state, POST .../action, POST .../rematch
///   (native_extensions/game/server.py:97-99, :189-219)；token 规则 [A-Za-z0-9_-]{24,80} (:21)。
/// - 外层信封 {"status":"ok","data":...} / {"status":"error","message":...}
///   (_response :749-751、_error_middleware :651-689)；不是网关的 {ok,data,...} 信封。
/// - state 的 data: {game, result, partner, expires_at}（provider.py web_state :1747-1785）。
///
/// game 公共字段见 provider.py _view :423-476；state 各棋种不同：井字棋/五子棋有 board，
/// 其余按 game_type 由 decodedState 解到各自 DTO。全部字段 decodeIfPresent（R6）；
/// 棋盘结构由 validated() 显式校验，脏数据不渲染。
public struct NativeGameSnapshot: Decodable, Sendable, Equatable {
    public let game: NativeGame?
    public let result: NativeGameResult?
    public let partner: NativeGamePartner?
    public let expiresAt: Double?

    public init(game: NativeGame?, result: NativeGameResult?, partner: NativeGamePartner?, expiresAt: Double?) {
        self.game = game
        self.result = result
        self.partner = partner
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case game, result, partner
        case expiresAt = "expires_at"
    }
}

/// 原生对局棋种。xiangqi 依赖 Pikafish，当前网关不可用（provider.py:1770-1774），只识别不渲染。
public enum NativeGameKind: String, Sendable, Equatable, CaseIterable {
    case tictactoe
    case gomoku
    case pigDice = "pig_dice"
    case blackjack
    case turtleSoup = "turtle_soup"
    case drawGuess = "draw_guess"
    case xiangqi

    /// 标题（与网页对局页一致，native.js:1116-1121 与 docs/05）。
    public var title: String {
        switch self {
        case .tictactoe: return "井字棋"
        case .gomoku: return "五子棋"
        case .pigDice: return "骰子"
        case .blackjack: return "21 点"
        case .turtleSoup: return "海龟汤"
        case .drawGuess: return "你画我猜"
        case .xiangqi: return "中国象棋"
        }
    }

    /// 本 App 可原生对局的棋种（xiangqi 服务端引擎不可用，入口禁用）。
    public var isPlayable: Bool { self != .xiangqi }
}

/// game 视图 (provider.py:423-476)。
public struct NativeGame: Decodable, Sendable, Equatable {
    public let gameId: String?
    public let gameType: String?
    /// active / finished / closed（native v2 只有这三态，provider.py:1158/1218/1273；无 rematch_pending）。
    public let status: String?
    /// 井字棋/五子棋棋盘快照（其余棋种无 board，本字段为 nil）。
    public let state: NativeGameState?
    public let moves: [[Int]]?
    /// 通用行动历史（game.events，供网页对等「最近行动」栏展示）。
    public let events: [JSONValue]?
    /// player（人赢）/ bot（对方赢）/ draw。
    public let outcome: String?
    public let result: NativeGameResult?
    /// 原始 state 对象：按 game_type 解到各棋种 DTO。
    public let rawState: JSONValue?

    enum CodingKeys: String, CodingKey {
        case gameId = "game_id"
        case gameType = "game_type"
        case status, state, moves, events, outcome, result
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gameId = try c.decodeIfPresent(String.self, forKey: .gameId)
        gameType = try c.decodeIfPresent(String.self, forKey: .gameType)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        state = try? c.decodeIfPresent(NativeGameState.self, forKey: .state)
        moves = try c.decodeIfPresent([[Int]].self, forKey: .moves)
        events = try? c.decodeIfPresent([JSONValue].self, forKey: .events)
        outcome = try c.decodeIfPresent(String.self, forKey: .outcome)
        result = try c.decodeIfPresent(NativeGameResult.self, forKey: .result)
        rawState = try? c.decodeIfPresent(JSONValue.self, forKey: .state)
    }

    /// 把原始 state 对象解到指定棋种 DTO；类型不符返回 nil（未知棋种不崩）。
    func decodedState<T: Decodable>(_ type: T.Type) -> T? {
        guard let rawState, let data = try? JSONEncoder().encode(rawState) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// 井字棋棋盘快照 (tictactoe.py TicTacToeGame.snapshot)。
/// 3x3, 值 0 空 / 1 X / 2 O；五子棋另有 NativeGomokuState。
public struct NativeGameState: Decodable, Sendable, Equatable {
    public let board: [[Int]]
    public let turn: Int?
    public let winner: Int?
    public let draw: Bool?
    /// 房主（链接持有者）执的子：1 或 2。
    public let humanMark: Int?
    public let botMark: Int?
    public let difficulty: String?
    public let moveCount: Int?
    public let lastMove: [Int]?

    enum CodingKeys: String, CodingKey {
        case board, turn, winner, draw
        case humanMark = "human_mark"
        case botMark = "bot_mark"
        case difficulty
        case moveCount = "move_count"
        case lastMove = "last_move"
    }
}

/// 终局结构化结果 (provider.py structured_game_result)。字段全可选：
/// 胜负以 state/各棋种 finished 标志/game.outcome 为准，不依赖本结构。
public struct NativeGameResult: Decodable, Sendable, Equatable {
    public let type: String?
    public let gameId: String?
    public let winner: String?
    public let summary: String?

    enum CodingKeys: String, CodingKey {
        case type, winner, summary
        case gameId = "game_id"
    }
}

/// 对方展示元数据 (provider.py _partner_metadata :628-645)。
public struct NativeGamePartner: Decodable, Sendable, Equatable {
    public let name: String?
    public let avatarUrl: String?

    enum CodingKeys: String, CodingKey {
        case name
        case avatarUrl = "avatar_url"
    }

    /// 服务端空串表示无名称，回落「对方」。
    public var displayName: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "对方" : trimmed
    }
}

/// 原生对局信封：{"status":"ok","data":...} / {"status":"error","message":"..."}。
public struct NativeGameEnvelope<T: Decodable>: Decodable {
    public let status: String?
    public let data: T?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case status, data, message
    }

    public var isOK: Bool { status == "ok" }
}

// MARK: - 客户端可判定的对局语义（不猜测服务端行为）

public extension NativeGameSnapshot {
    var kind: NativeGameKind? { game?.gameType.flatMap(NativeGameKind.init(rawValue:)) }

    var isTicTacToe: Bool { game?.gameType == "tictactoe" }
    var myMark: Int? { game?.state?.humanMark }
    var partnerMark: Int? { game?.state?.botMark }

    /// 我的回合（按棋种判定；Bot 应手在同一请求内完成，active 态基本恒为「轮到你」）：
    /// - 井字棋/五子棋：turn == 自己的子/颜色（tictactoe.py place、gomoku.py:182）；
    /// - 骰子：turn == "human" 且未 finished（pig_dice snapshot）；
    /// - 21 点：phase == "player_turns" 且未 finished（blackjack snapshot）；
    /// - 海龟汤/你画我猜：无轮次概念，未终局即可操作（turtle_soup/draw_guess snapshot）。
    var isMyTurn: Bool {
        guard let game, game.status == "active", !isTerminal else { return false }
        guard let kind else { return false }
        switch kind {
        case .tictactoe:
            guard let state = game.state, let mine = state.humanMark, let turn = state.turn else { return false }
            return turn == mine
        case .gomoku:
            guard let g = game.gomoku, let mine = g.humanColor, let turn = g.turn else { return false }
            return turn == mine
        case .pigDice:
            return game.pigDice?.turn == "human"
        case .blackjack:
            guard let b = game.blackjack else { return false }
            return b.phase == "player_turns" && b.finished != true
        case .turtleSoup:
            guard let t = game.turtleSoup else { return false }
            return t.finished != true && t.processing != true && t.preparing != true
        case .drawGuess:
            return game.drawGuess?.finished != true
        case .xiangqi:
            return false
        }
    }

    /// 终局（含服务端 closed）：停止轮询的依据。
    var isTerminal: Bool {
        guard let game else { return true }
        if game.status != "active" { return true }
        if let state = game.state, (state.winner ?? 0) != 0 || state.draw == true { return true }
        switch kind {
        case .gomoku:
            if let g = game.gomoku, (g.winner ?? 0) != 0 || g.draw == true { return true }
        case .pigDice:
            if game.pigDice?.finished == true { return true }
        case .blackjack:
            if game.blackjack?.finished == true { return true }
        case .turtleSoup:
            if game.turtleSoup?.finished == true { return true }
        case .drawGuess:
            if game.drawGuess?.finished == true { return true }
        default:
            break
        }
        return false
    }

    /// 结算文案：优先 game.outcome；你画我猜/海龟汤用网页端专门句式（native.js:551-553），
    /// 其余按 outcome 映射（native.js:553「你赢了 / {partner}赢了 / 本局平局」）。
    var outcomeText: String? {
        guard isTerminal else { return nil }
        switch kind {
        case .drawGuess:
            if game?.outcome == "player" { return "合作猜中了" }
            if game?.drawGuess?.timedOut == true { return "作画超时，本轮未猜中" }
            if game?.drawGuess?.solved == true { return "合作猜中了" }
            return "本轮未猜中"
        case .turtleSoup:
            let solved = game?.turtleSoup?.solved == true
            return (solved || game?.outcome == "player") ? "你解答成功了" : "本局未解答成功"
        default:
            switch game?.outcome {
            case "player": return "你赢了"
            case "bot": return "对方赢了"
            case "draw": return "平局"
            default:
                guard let state = game?.state else { return "对局已结束" }
                if state.draw == true { return "平局" }
                if let winner = state.winner, winner != 0 {
                    return winner == state.humanMark ? "你赢了" : "对方赢了"
                }
                return "对局已结束"
            }
        }
    }

    /// 是否本 App 可原生渲染（xiangqi 引擎不可用 → 入口禁用，docs/05）。
    var isPlayableKind: Bool { kind?.isPlayable == true }

    /// 结构校验：棋盘类逐格校验；失败抛 GatewayError.decoding（脏数据不渲染）。
    func validated() throws -> NativeGameSnapshot {
        guard let game else {
            throw GatewayError.decoding(DecodingFailure(type: "NativeGameSnapshot", path: "game", underlying: "data.game 缺失"))
        }
        switch game.gameType {
        case "tictactoe":
            guard let state = game.state else {
                throw GatewayError.decoding(DecodingFailure(type: "NativeGameSnapshot", path: "game.state", underlying: "game.state 缺失"))
            }
            try Self.validateBoard(state.board, size: 3, path: "game.state.board")
            let marks = [("turn", state.turn), ("winner", state.winner), ("human_mark", state.humanMark), ("bot_mark", state.botMark)]
            for (name, value) in marks {
                if let value, !(0...2).contains(value) {
                    throw GatewayError.decoding(DecodingFailure(type: "NativeGameSnapshot", path: "game.state." + name, underlying: "标记不在 0...2"))
                }
            }
        case "gomoku":
            guard let state = game.gomoku else {
                throw GatewayError.decoding(DecodingFailure(type: "NativeGameSnapshot", path: "game.state", underlying: "五子棋 state 缺失"))
            }
            try Self.validateBoard(state.board, size: 15, path: "game.state.board")
        default:
            break
        }
        return self
    }

    private static func validateBoard(_ board: [[Int]], size: Int, path: String) throws {
        guard board.count == size, board.allSatisfy({ $0.count == size }) else {
            throw GatewayError.decoding(DecodingFailure(type: "NativeGameSnapshot", path: path, underlying: "棋盘尺寸不符"))
        }
        for row in board {
            for value in row where !(0...2).contains(value) {
                throw GatewayError.decoding(DecodingFailure(type: "NativeGameSnapshot", path: path, underlying: "棋子标记不在 0...2"))
            }
        }
    }
}
