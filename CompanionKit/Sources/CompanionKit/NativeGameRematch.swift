import Foundation

/// 再来一局（原生对局同步端点）：POST /api/native/{ticket}/rematch，必须带 Origin
/// （game/server.py:99、:203-219）。
///
/// body 可为空 {}，可选 force / difficulty / human_side（provider.py:2033-2063）；
/// 返回新 ticket，且旧 ticket 就地重绑到新局（provider.py:2137-2141），旧局置 closed（:2096-2101）。
public struct NativeGameRematch: Decodable, Sendable, Equatable {
    public let rematched: Bool?
    public let previousGameId: String?
    /// 新 ticket（43 字符 URL-safe）；用它重建 GameRoomLink 最干净。
    public let ticket: String?
    /// 相对路径 /native/{new_ticket}；iOS 不直接用，用 ticket 重建同源链接。
    public let roomUrl: String?
    public let game: NativeGame?
    public let result: NativeGameResult?
    public let partner: NativeGamePartner?
    public let expiresAt: Double?

    enum CodingKeys: String, CodingKey {
        case rematched, ticket, game, result, partner
        case previousGameId = "previous_game_id"
        case roomUrl = "room_url"
        case expiresAt = "expires_at"
    }

    /// 新局快照（复用 /state 的同一 game/partner/expires 结构）。
    public var snapshot: NativeGameSnapshot {
        NativeGameSnapshot(game: game, result: result, partner: partner, expiresAt: expiresAt)
    }
}

/// rematch 请求体：三个字段全可选，nil 不编码（服务端只读这三键，其它键被忽略）。
struct NativeGameRematchRequest: Encodable, Sendable {
    let force: Bool?
    let difficulty: String?
    let humanSide: String?

    enum CodingKeys: String, CodingKey {
        case force, difficulty
        case humanSide = "human_side"
    }
}

public extension NativeGameClient {
    /// 再来一局；成功后用返回的新 ticket 重建 GameRoomLink（旧 ticket 虽被重绑，换新更干净）。
    func rematch(force: Bool? = nil, difficulty: String? = nil, humanSide: String? = nil) async throws -> NativeGameRematch {
        if let difficulty, !["easy", "normal", "hard"].contains(difficulty) {
            throw NativeGameError(code: "invalid_game_arguments", httpStatus: 400)
        }
        let body = try JSONEncoder().encode(NativeGameRematchRequest(force: force, difficulty: difficulty, humanSide: humanSide))
        let result: NativeGameRematch = try await send(method: "POST", path: rematchPath, body: body)
        return result
    }
}
