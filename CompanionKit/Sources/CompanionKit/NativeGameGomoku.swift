import Foundation

/// 五子棋快照（gomoku.py:8-11 棋盘 15x15、BLACK=1 WHITE=2；snapshot :182）。
public struct NativeGomokuState: Decodable, Sendable, Equatable {
    /// 15x15，board[row][column]，row 0 为服务端索引第 0 行；值 0 空 / 1 黑 / 2 白。
    public let board: [[Int]]
    public let turn: Int?
    public let winner: Int?
    public let draw: Bool?
    public let humanColor: Int?
    public let botColor: Int?
    public let difficulty: String?
    public let moveCount: Int?
    public let lastMove: [Int]?
    public let pieces: [NativeGomokuPiece]?

    enum CodingKeys: String, CodingKey {
        case board, turn, winner, draw, difficulty, pieces
        case humanColor = "human_color"
        case botColor = "bot_color"
        case moveCount = "move_count"
        case lastMove = "last_move"
    }
}

/// 棋子（gomoku snapshot pieces[]，网页 drag/click 用；本 App 只读渲染棋盘）。
public struct NativeGomokuPiece: Decodable, Sendable, Equatable {
    public let pieceId: String?
    public let color: Int?
    public let row: Int?
    public let column: Int?
    public let x: Double?
    public let y: Double?

    enum CodingKeys: String, CodingKey {
        case color, row, column, x, y
        case pieceId = "piece_id"
    }
}

public extension NativeGame {
    /// 五子棋 state（game_type == gomoku 时可用）。
    var gomoku: NativeGomokuState? { decodedState(NativeGomokuState.self) }
}

/// move 请求体：服务端精确键集 {action,row,column}，0..14（provider.py:1794、:1818-1825）。
struct NativeGomokuMoveRequest: Encodable, Sendable {
    let action = "move"
    let row: Int
    let column: Int

    enum CodingKeys: String, CodingKey { case action, row, column }
}

public extension NativeGameClient {
    /// 五子棋落子（0..14）。服务端同请求内让 Bot 应手（provider.py:1370-1393 同 tictactoe 路径）。
    func gomokuMove(row: Int, column: Int) async throws -> NativeGameSnapshot {
        guard (0...14).contains(row), (0...14).contains(column) else {
            throw NativeGameError(code: "invalid_game_arguments", httpStatus: 400)
        }
        let body = try JSONEncoder().encode(NativeGomokuMoveRequest(row: row, column: column))
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }
}
