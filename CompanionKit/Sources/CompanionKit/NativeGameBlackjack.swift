import Foundation

/// 21 点快照（blackjack.py snapshot；单人 vs 庄家，无下注/分牌/加倍）。
public struct NativeBlackjackState: Decodable, Sendable, Equatable {
    public let kind: String?
    /// player_turns 等；phase == player_turns && !finished 即轮到你。
    public let phase: String?
    public let finished: Bool?
    public let dealerBlackjack: Bool?
    /// 未结算时只给明牌一张（dealer_hidden == true）。
    public let dealerCards: [NativePlayingCard]?
    public let dealerHidden: Bool?
    public let dealerTotal: Int?
    public let dealerSoft: Bool?
    /// hands 以字符串键 "1" 索引（服务端 dict，provider.py:455-456 裁掉 history）。
    public let hands: [String: NativeBlackjackHand]?
    /// results["1"] ∈ win/lose/push/blackjack_win/...；outcome 由服务端换算。
    public let results: [String: String]?

    enum CodingKeys: String, CodingKey {
        case kind, phase, finished, hands, results
        case dealerBlackjack = "dealer_blackjack"
        case dealerCards = "dealer_cards"
        case dealerHidden = "dealer_hidden"
        case dealerTotal = "dealer_total"
        case dealerSoft = "dealer_soft"
    }
}

/// 一张牌 {rank, suit}（rank 为字符串 "A"/"10"/"K" 等，suit 为 hearts/spades/clubs/diamonds）。
public struct NativePlayingCard: Decodable, Sendable, Equatable {
    public let rank: String?
    public let suit: String?

    /// 展示用简短符号；未知花色回落原值。
    public var symbol: String {
        let suitSymbol: String
        switch suit {
        case "hearts": suitSymbol = "♥"
        case "spades": suitSymbol = "♠"
        case "clubs": suitSymbol = "♣"
        case "diamonds": suitSymbol = "♦"
        default: suitSymbol = ""
        }
        return (rank ?? "?") + suitSymbol
    }
}

public struct NativeBlackjackHand: Decodable, Sendable, Equatable {
    public let number: Int?
    public let cards: [NativePlayingCard]?
    public let value: Int?
    public let soft: Bool?
    public let status: String?
    public let result: String?
    public let blackjack: Bool?
    public let bust: Bool?

    enum CodingKeys: String, CodingKey {
        case number, cards, value, soft, status, result, blackjack, bust
    }
}

public extension NativeGame {
    var blackjack: NativeBlackjackState? { decodedState(NativeBlackjackState.self) }
}

/// hit / stand 请求体：只有 action（provider.py:1905-1906）。
struct NativeBlackjackActionRequest: Encodable, Sendable {
    let action: String
}

public extension NativeGameClient {
    func blackjackHit() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeBlackjackActionRequest(action: "hit")))
    }

    func blackjackStand() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeBlackjackActionRequest(action: "stand")))
    }
}
