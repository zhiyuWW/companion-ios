import Foundation

/// 本机记住的「上一局」房间（M41 App 层接线：原生棋盘页「再来一局」按 room_id 判可用性）。
///
/// 持久化由 App 层负责（UserDefaults JSON，键 `companion.game.lastRoomMemory.v1`）；
/// 本类型只管编解码与可用性判定，保证零 UI / 零网络，可在 CompanionKit 单测。
public struct GameRoomMemory: Codable, Equatable, Sendable {
    public let roomID: String
    public let gameType: String?
    public let roomURL: String?
    public let savedAt: Date

    public init(roomID: String, gameType: String?, roomURL: String?, savedAt: Date) {
        self.roomID = roomID
        self.gameType = gameType
        self.roomURL = roomURL
        self.savedAt = savedAt
    }

    /// 能否走 `POST /game/room/{room_id}/rematch`：room_id 必须非空且不含路径/查询字符。
    public var canRematch: Bool { GameRematchPolicy.rematchPath(roomID: roomID) != nil }

    /// 建房成功：room_id 优先；服务端未回 room_id 时用房间链接里的房间码。
    public static func fromCreatedRoom(
        roomID: String?, roomCode: String?, gameType: String?, roomURL: String?, savedAt: Date
    ) -> GameRoomMemory? {
        let serverID = roomID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = roomCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = (serverID?.isEmpty == false ? serverID! : nil)
            ?? (code?.isEmpty == false ? code! : nil)
        guard let candidate, GameRematchPolicy.rematchPath(roomID: candidate) != nil else { return nil }
        return GameRoomMemory(roomID: candidate, gameType: normalized(gameType), roomURL: roomURL, savedAt: savedAt)
    }

    /// 用房间码加入成功：房间码本身就是房间标识，写为 room_id。
    public static func fromJoinedCode(
        _ code: String, gameType: String?, roomURL: String?, savedAt: Date
    ) -> GameRoomMemory? {
        fromCreatedRoom(roomID: nil, roomCode: code, gameType: gameType, roomURL: roomURL, savedAt: savedAt)
    }

    /// rematch 成功回包（`RoomCreateResponse`，RoomCreateResult）：room_id 优先，其次链接房间码。
    public static func fromRematchResponse(
        _ response: RoomCreateResponse, gameType: String?, savedAt: Date
    ) -> GameRoomMemory? {
        let code = response.resolvedUrl.flatMap { GameRoomLink(urlString: $0)?.code }
        return fromCreatedRoom(
            roomID: response.roomID,
            roomCode: code,
            gameType: response.gameType ?? gameType,
            roomURL: response.resolvedUrl,
            savedAt: savedAt
        )
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// 固定编码策略（iso8601），App 层与测试都走同一个编码器。
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> GameRoomMemory? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(GameRoomMemory.self, from: data)
    }
}

/// 原生棋盘页「再来一局」的启动决策与失败处理（纯逻辑，M41）。
///
/// 点击顺序：`POST /game/room/{room_id}/rematch` → 404/405 按 `GameRematchPolicy` 回落建房；
/// 其它失败不静默，交给 App 层既有 `GatewayErrorText` 出中文文案。
public enum GameRematchLaunch {
    public struct Prepared: Equatable {
        public let roomID: String
        public let request: GameRoomRematchRequest
        public init(roomID: String, request: GameRoomRematchRequest) {
            self.roomID = roomID
            self.request = request
        }
    }

    public enum Decision: Equatable {
        case enabled(Prepared)
        case disabled(reason: String)
        public var isEnabled: Bool { if case .enabled = self { return true }; return false }
    }

    public enum FailureHandling: Equatable {
        case fallbackCreate(GameRoomCreateRequest)
        case surfaced
    }

    public static let disabledReason = "本机未记录对局房间号，暂时无法再来一局。"

    /// 有合法 room_id 才能出按钮；request_id 每次点击新生成（再来一局是新的建房操作）。
    public static func decision(
        memory: GameRoomMemory?, requestID: String, fallbackGameType: String = "gomoku"
    ) -> Decision {
        guard let memory else { return .disabled(reason: disabledReason) }
        guard GameRematchPolicy.rematchPath(roomID: memory.roomID) != nil else {
            return .disabled(reason: "本机记录的房间号不合法，暂时无法再来一局。")
        }
        let trimmed = memory.gameType?.trimmingCharacters(in: .whitespacesAndNewlines)
        let gameType = (trimmed?.isEmpty == false ? trimmed! : fallbackGameType)
        return .enabled(Prepared(roomID: memory.roomID,
                                 request: GameRoomRematchRequest(gameType: gameType, requestId: requestID)))
    }

    /// 失败分类：404/405（旧后端无 rematch 端点）回落建房；其余原样上抛给 App 层文案。
    public static func failureHandling(for error: Error, gameType: String, requestID: String) -> FailureHandling {
        guard GameRematchPolicy.shouldFallback(after: error) else { return .surfaced }
        return .fallbackCreate(GameRematchPolicy.fallbackCreateRequest(gameType: gameType, requestID: requestID))
    }
}
