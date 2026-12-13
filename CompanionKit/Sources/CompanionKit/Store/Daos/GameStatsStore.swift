import Foundation

/// 本机游戏战绩仓储（对齐上游 Room v5 `game_stats`，R4 纯 Foundation）。
public protocol GameStatsRepository: Sendable {
    func all() async throws -> [GameStatRecord]
    @discardableResult
    func recordMatch(gameType: String, outcome: GameDiaryOutcome, gameID: String, playedAt: Date) async throws -> GameStatRecord
    func reset() async throws
}

/// SQLite 实现：同 `game_id` 幂等不重复累加，DB 调用放后台线程避免阻塞主线程。
public final class SQLiteGameStatsRepository: GameStatsRepository, @unchecked Sendable {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all() async throws -> [GameStatRecord] {
        try await offload {
            let rows = try self.database.query("SELECT * FROM game_stats ORDER BY last_played_at_ms DESC, game_type ASC")
            return rows.compactMap(Self.record(from:))
        }
    }

    @discardableResult
    public func recordMatch(
        gameType: String,
        outcome: GameDiaryOutcome,
        gameID: String,
        playedAt: Date = Date()
    ) async throws -> GameStatRecord {
        let normalizedType = gameType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanType = normalizedType.isEmpty ? "unknown" : normalizedType
        let cleanGameID = gameID.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await offload {
            var current = try self.fetchOne(gameType: cleanType) ?? GameStatRecord(gameType: cleanType)
            // 同一对局 ID 已记录过则幂等返回，避免页面刷新或重进重复计数。
            if !cleanGameID.isEmpty, current.lastGameID == cleanGameID {
                return current
            }
            current.totalPlayed += 1
            switch outcome {
            case .win: current.wins += 1
            case .loss: current.losses += 1
            case .draw: current.draws += 1
            }
            if !cleanGameID.isEmpty { current.lastGameID = cleanGameID }
            current.lastPlayedAt = playedAt
            try self.database.execute(
                """
                INSERT INTO game_stats (game_type, total_played, wins, losses, draws, last_game_id, last_played_at_ms)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(game_type) DO UPDATE SET
                    total_played = excluded.total_played,
                    wins = excluded.wins,
                    losses = excluded.losses,
                    draws = excluded.draws,
                    last_game_id = excluded.last_game_id,
                    last_played_at_ms = excluded.last_played_at_ms
                """,
                [
                    .text(current.gameType),
                    .integer(Int64(current.totalPlayed)),
                    .integer(Int64(current.wins)),
                    .integer(Int64(current.losses)),
                    .integer(Int64(current.draws)),
                    .text(current.lastGameID),
                    .integer(current.lastPlayedAt.millisecondsSince1970),
                ]
            )
            return current
        }
    }

    public func reset() async throws {
        _ = try await offload {
            try self.database.execute("DELETE FROM game_stats")
        }
    }

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private func fetchOne(gameType: String) throws -> GameStatRecord? {
        let rows = try database.query("SELECT * FROM game_stats WHERE game_type = ? LIMIT 1", [.text(gameType)])
        return rows.first.flatMap(Self.record(from:))
    }

    private static func record(from row: Row) -> GameStatRecord? {
        guard let type = row.string("game_type"), !type.isEmpty else { return nil }
        return GameStatRecord(
            gameType: type,
            totalPlayed: Int(row.int64("total_played") ?? 0),
            wins: Int(row.int64("wins") ?? 0),
            losses: Int(row.int64("losses") ?? 0),
            draws: Int(row.int64("draws") ?? 0),
            lastGameID: row.string("last_game_id") ?? "",
            lastPlayedAt: Date(millisecondsSince1970: row.int64("last_played_at_ms") ?? 0)
        )
    }
}
