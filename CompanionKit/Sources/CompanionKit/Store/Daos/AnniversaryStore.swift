import Foundation

/// 纪念日仓储（协议在 CompanionKit，目录/装配由 App 注入；方法全 async）。
///
/// 上游对齐：core/database/Daos.kt 的 AnniversaryDao（list/upsert/delete）。
public protocol AnniversaryRepository: Sendable {
    /// 全部条目，按 id 升序（与 SavedPlaceRepository 同口径）。
    func all() async throws -> [Anniversary]
    /// id <= 0 时插入并回填新 id；id > 0 时按 id upsert（不产生重复行）。
    func upsert(_ anniversary: Anniversary) async throws -> Anniversary
    func delete(id: Int64) async throws
    func count() async throws -> Int
}

/// SQLite 实现。构造时接收已打开并迁移好的 SQLiteDatabase。
/// DB 调用放到后台任务，避免在主线程做同步 IO（M14c）。
public final class SQLiteAnniversaryRepository: AnniversaryRepository, @unchecked Sendable {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all() async throws -> [Anniversary] {
        try await offload { try self.loadAll() }
    }

    public func upsert(_ anniversary: Anniversary) async throws -> Anniversary {
        try await offload { try self.write(anniversary) }
    }

    public func delete(id: Int64) async throws {
        try await offload {
            try self.database.execute("DELETE FROM anniversaries WHERE id = ?", [.integer(id)])
        }
    }

    public func count() async throws -> Int {
        try await offload {
            try self.database.query("SELECT COUNT(*) AS c FROM anniversaries").first?.int64("c").map(Int.init) ?? 0
        }
    }

    // MARK: - 同步实现（在后台任务里跑）

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private func loadAll() throws -> [Anniversary] {
        let rows = try database.query("SELECT * FROM anniversaries ORDER BY id ASC")
        return try rows.map(Self.anniversary(from:))
    }

    private func write(_ anniversary: Anniversary) throws -> Anniversary {
        let bindings: [SQLiteValue] = [
            .text(anniversary.title),
            .text(anniversary.targetDateISO),
            .text(anniversary.emoji.isEmpty ? "✨" : anniversary.emoji),
            .text(anniversary.note),
            .integer(anniversary.createdAt.millisecondsSince1970),
            .integer(anniversary.updatedAt.millisecondsSince1970),
        ]
        let columns = "title, target_date_iso, emoji, note, created_at_ms, updated_at_ms"
        let placeholders = "?, ?, ?, ?, ?, ?"
        if anniversary.id > 0 {
            try database.execute(
                """
                INSERT INTO anniversaries (id, \(columns))
                VALUES (?, \(placeholders))
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    target_date_iso = excluded.target_date_iso,
                    emoji = excluded.emoji,
                    note = excluded.note,
                    created_at_ms = excluded.created_at_ms,
                    updated_at_ms = excluded.updated_at_ms
                """,
                [.integer(anniversary.id)] + bindings
            )
            return anniversary
        }
        let result = try database.execute(
            "INSERT INTO anniversaries (\(columns)) VALUES (\(placeholders))",
            bindings
        )
        var saved = anniversary
        saved.id = result.lastInsertRowID
        return saved
    }

    private static func anniversary(from row: Row) throws -> Anniversary {
        guard let title = row.string("title"),
              let targetDateISO = row.string("target_date_iso") else {
            throw StoreError.invalidData(reason: "anniversaries 行缺少 title/target_date_iso")
        }
        return Anniversary(
            id: row.int64("id") ?? 0,
            title: title,
            targetDateISO: targetDateISO,
            emoji: row.string("emoji") ?? "✨",
            note: row.string("note") ?? "",
            createdAt: Date(millisecondsSince1970: row.int64("created_at_ms") ?? 0),
            updatedAt: Date(millisecondsSince1970: row.int64("updated_at_ms") ?? 0)
        )
    }
}

/// 内存实现（测试与库打不开时的降级态）。actor 保证并发安全。
public actor InMemoryAnniversaryRepository: AnniversaryRepository {
    private var items: [Int64: Anniversary] = [:]
    private var nextID: Int64 = 1

    public init(seed: [Anniversary] = []) {
        for item in seed {
            var stored = item
            if stored.id <= 0 {
                stored.id = nextID
                nextID += 1
            } else {
                nextID = max(nextID, stored.id + 1)
            }
            items[stored.id] = stored
        }
    }

    public func all() async throws -> [Anniversary] {
        items.values.sorted { $0.id < $1.id }
    }

    public func upsert(_ anniversary: Anniversary) async throws -> Anniversary {
        var saved = anniversary
        if saved.id <= 0 {
            saved.id = nextID
            nextID += 1
        }
        items[saved.id] = saved
        return saved
    }

    public func delete(id: Int64) async throws {
        items[id] = nil
    }

    public func count() async throws -> Int {
        items.count
    }
}
