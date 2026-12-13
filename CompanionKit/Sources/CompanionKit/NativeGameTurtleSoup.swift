import Foundation

/// 海龟汤快照（turtle_soup.py snapshot :307-330；puzzle 为公开快照，不含汤底）。
public struct NativeTurtleSoupState: Decodable, Sendable, Equatable {
    public let kind: String?
    public let mode: String?
    public let phase: String?
    public let preparing: Bool?
    public let processing: Bool?
    public let failureReason: String?
    /// 公开题面：title/surface/content_level（turtle_soup.py public_snapshot :42-51）。
    public let puzzle: NativeTurtlePuzzle?
    /// 最近 60 条问答（provider.py:428-429，at 字段被移除）。
    public let entries: [NativeTurtleEntry]?
    public let questionCount: Int?
    public let answerAttempts: Int?
    public let hintsUsed: Int?
    public let hintLimit: Int?
    public let discoveredFactCount: Int?
    public let keyFactCount: Int?
    public let solved: Bool?
    public let gaveUp: Bool?
    public let botSolved: Bool?
    public let turnCount: Int?
    public let lastBotAction: String?
    public let lastBotText: String?
    public let finished: Bool?

    enum CodingKeys: String, CodingKey {
        case kind, mode, phase, preparing, processing, puzzle, entries, solved, finished
        case failureReason = "failure_reason"
        case questionCount = "question_count"
        case answerAttempts = "answer_attempts"
        case hintsUsed = "hints_used"
        case hintLimit = "hint_limit"
        case discoveredFactCount = "discovered_fact_count"
        case keyFactCount = "key_fact_count"
        case gaveUp = "gave_up"
        case botSolved = "bot_solved"
        case turnCount = "turn_count"
        case lastBotAction = "last_bot_action"
        case lastBotText = "last_bot_text"
    }
}

public struct NativeTurtlePuzzle: Decodable, Sendable, Equatable {
    public let title: String?
    public let surface: String?
    /// 终局或放弃后服务端揭晓的汤底（turtle_soup.py public_snapshot）。
    public let solution: String?
    /// 服务端为字符串（"normal" / "all_ages"），兼容旧整型。
    public let contentLevel: String?

    enum CodingKeys: String, CodingKey {
        case title, surface, solution
        case contentLevel = "content_level"
    }

    public init(title: String?, surface: String?, solution: String? = nil, contentLevel: String? = nil) {
        self.title = title
        self.surface = surface
        self.solution = solution
        self.contentLevel = contentLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        surface = try? c.decodeIfPresent(String.self, forKey: .surface)
        solution = try? c.decodeIfPresent(String.self, forKey: .solution)
        if let str = try? c.decodeIfPresent(String.self, forKey: .contentLevel) {
            contentLevel = str
        } else if let num = try? c.decodeIfPresent(Int.self, forKey: .contentLevel) {
            contentLevel = String(num)
        } else {
            contentLevel = nil
        }
    }
}

/// entries[] 元素 {kind,prompt,response,source,verdict,player_number,bot_action}（turtle_soup.py:65-75）。
public struct NativeTurtleEntry: Decodable, Sendable, Equatable {
    public let kind: String?
    public let prompt: String?
    public let response: String?
    public let source: String?
    public let verdict: String?
    public let playerNumber: Int?
    public let botAction: String?

    enum CodingKeys: String, CodingKey {
        case kind, prompt, response, source, verdict
        case playerNumber = "player_number"
        case botAction = "bot_action"
    }
}

public extension NativeGame {
    var turtleSoup: NativeTurtleSoupState? { decodedState(NativeTurtleSoupState.self) }
}

/// hint / give_up 请求体：只有 action（provider.py:1798、:1905-1906）。
struct NativeTurtleActionRequest: Encodable, Sendable {
    let action: String
}

public extension NativeGameClient {
    /// 要提示（网页等价按钮，NP:1798、:1248-1253）。
    func turtleHint() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeTurtleActionRequest(action: "hint")))
    }

    /// 放弃本局。
    func turtleGiveUp() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeTurtleActionRequest(action: "give_up")))
    }
}
