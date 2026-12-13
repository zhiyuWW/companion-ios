import Foundation

/// 骰子（掷骰竞分，先到 target_score 胜）快照（pig_dice.py snapshot）。
public struct NativePigDiceState: Decodable, Sendable, Equatable {
    public let kind: String?
    /// 默认 50，服务端可配 20..200（provider.py:1163-1173）。
    public let targetScore: Int?
    /// human / bot；一次 action 内 Bot 走完回合，active 态基本恒为 human。
    public let turn: String?
    public let humanScore: Int?
    public let botScore: Int?
    public let turnTotal: Int?
    public let turnRolls: [Int]?
    public let lastRoll: Int?
    public let winner: String?
    public let finished: Bool?
    public let riskStyle: String?
    public let botHoldThreshold: Int?
    public let actionCount: Int?
    public let history: [NativePigDiceEvent]?

    enum CodingKeys: String, CodingKey {
        case kind, turn, winner, finished, history
        case targetScore = "target_score"
        case humanScore = "human_score"
        case botScore = "bot_score"
        case turnTotal = "turn_total"
        case turnRolls = "turn_rolls"
        case lastRoll = "last_roll"
        case riskStyle = "risk_style"
        case botHoldThreshold = "bot_hold_threshold"
        case actionCount = "action_count"
    }
}

/// history 元素同时兼容两种服务端形态：
/// 1. 字典形态 {sequence, actor, action, value, lost, banked, ...}（pig_dice.py:118）；
/// 2. 数组形态 [actor, kind, value]（provider.py:1341-1360）。
public struct NativePigDiceEvent: Decodable, Sendable, Equatable {
    public let actor: String?
    public let kind: String?
    public let valueText: String?

    private enum CodingKeys: String, CodingKey {
        case actor, action, kind, value, banked, lost
    }

    public init(actor: String?, kind: String?, valueText: String?) {
        self.actor = actor
        self.kind = kind
        self.valueText = valueText
    }

    public init(from decoder: Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: CodingKeys.self) {
            self.actor = try? keyed.decodeIfPresent(String.self, forKey: .actor)
            self.kind = (try? keyed.decodeIfPresent(String.self, forKey: .action))
                ?? (try? keyed.decodeIfPresent(String.self, forKey: .kind))
            if let v = try? keyed.decodeIfPresent(Int.self, forKey: .value) {
                self.valueText = String(v)
            } else if let s = try? keyed.decodeIfPresent(String.self, forKey: .value) {
                self.valueText = s
            } else if let arr = try? keyed.decodeIfPresent([Int].self, forKey: .value) {
                self.valueText = arr.map(String.init).joined(separator: "→")
            } else if let banked = try? keyed.decodeIfPresent(Int.self, forKey: .banked), banked > 0 {
                self.valueText = String(banked)
            } else {
                self.valueText = nil
            }
            return
        }
        if var c = try? decoder.unkeyedContainer() {
            self.actor = try? c.decode(String.self)
            self.kind = try? c.decode(String.self)
            if let int = try? c.decode(Int.self) {
                self.valueText = String(int)
            } else if let double = try? c.decode(Double.self) {
                self.valueText = String(double)
            } else if let first = try? c.decode([Int].self) {
                self.valueText = first.map(String.init).joined(separator: "→")
            } else if let str = try? c.decode(String.self) {
                self.valueText = str
            } else {
                self.valueText = nil
            }
            return
        }
        self.actor = nil
        self.kind = nil
        self.valueText = nil
    }
}

public extension NativeGame {
    var pigDice: NativePigDiceState? { decodedState(NativePigDiceState.self) }
}

/// roll 请求体：{"action":"roll"} 或 {"action":"roll","method":"table"|"cup"}（provider.py:1872-1877）。
struct NativePigRollRequest: Encodable, Sendable {
    let action = "roll"
    let method: String?

    enum CodingKeys: String, CodingKey { case action, method }
}

/// hold 请求体：只有 action（provider.py:1905-1906）。
struct NativePigHoldRequest: Encodable, Sendable {
    let action = "hold"
}

public extension NativeGameClient {
    /// 掷骰；method 缺省 table（服务端缺省同为 table）。
    func pigDiceRoll(method: String? = nil) async throws -> NativeGameSnapshot {
        if let method, method != "table", method != "cup" {
            throw NativeGameError(code: "invalid_game_arguments", httpStatus: 400)
        }
        let body = try JSONEncoder().encode(NativePigRollRequest(method: method))
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }

    /// 存分并让回合。
    func pigDiceHold() async throws -> NativeGameSnapshot {
        let body = try JSONEncoder().encode(NativePigHoldRequest())
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }
}
