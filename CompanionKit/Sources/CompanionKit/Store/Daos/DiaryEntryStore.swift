import Foundation

/// 日记 / 手记仓储（协议在 CompanionKit，装配由 App 注入；方法全 async）。
///
/// 上游对齐：core/database/Daos.kt 的 DiaryDao（list / upsert / delete）。
/// 本表当前唯一读写方是游戏手记草稿（`Games/GameDiaryDraft.swift`）；V2 `/moment` 手记
/// 编辑页接入时复用同一 DAO（映射口径见 ADR-0006）。
public protocol DiaryEntryRepository: Sendable {
    /// 全部条目，按 id 升序（与 SavedPlace/Anniversary 同口径）。
    func all() async throws -> [DiaryEntry]
    /// id <= 0 时插入并回填新 id；id > 0 时按 id upsert（不产生重复行）。
    func upsert(_ entry: DiaryEntry) async throws -> DiaryEntry
    func delete(id: Int64) async throws
    func count() async throws -> Int
}

/// SQLite 实现。构造时接收已打开并迁移好的 SQLiteDatabase。
/// DB 调用放到后台任务，避免在主线程做同步 IO（M14c）。
public final class SQLiteDiaryEntryRepository: DiaryEntryRepository, @unchecked Sendable {
    /// 16 列（顺序与上游 Room v5 `diary_entries` 一致，不含自增主键 id）。
    static let writableColumns = [
        "title", "content", "mood_emoji", "author_role", "created_at_ms", "updated_at_ms",
        "tags_csv", "weather_label", "location_label", "image_uri", "audio_uri",
        "is_pinned", "is_draft", "synced_at_ms", "sync_moment_id",
    ]

    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all() async throws -> [DiaryEntry] {
        try await offload { try self.loadAll() }
    }

    public func upsert(_ entry: DiaryEntry) async throws -> DiaryEntry {
        try await offload { try self.write(entry) }
    }

    public func delete(id: Int64) async throws {
        try await offload {
            try self.database.execute("DELETE FROM diary_entries WHERE id = ?", [.integer(id)])
        }
    }

    public func count() async throws -> Int {
        try await offload {
            try self.database.query("SELECT COUNT(*) AS c FROM diary_entries").first?.int64("c").map(Int.init) ?? 0
        }
    }

    // MARK: - 同步实现（在后台任务里跑）

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private func loadAll() throws -> [DiaryEntry] {
        let rows = try database.query("SELECT * FROM diary_entries ORDER BY id ASC")
        return try rows.map(Self.entry(from:))
    }

    private func write(_ entry: DiaryEntry) throws -> DiaryEntry {
        let bindings = Self.bindings(for: entry)
        let columns = Self.writableColumns.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: Self.writableColumns.count).joined(separator: ", ")
        if entry.id > 0 {
            let updates = Self.writableColumns.map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
            try database.execute(
                """
                INSERT INTO diary_entries (id, \(columns))
                VALUES (?, \(placeholders))
                ON CONFLICT(id) DO UPDATE SET \(updates)
                """,
                [.integer(entry.id)] + bindings
            )
            return entry
        }
        let result = try database.execute(
            "INSERT INTO diary_entries (\(columns)) VALUES (\(placeholders))",
            bindings
        )
        var saved = entry
        saved.id = result.lastInsertRowID
        return saved
    }

    // MARK: - 列映射

    private static func bindings(for entry: DiaryEntry) -> [SQLiteValue] {
        [
            .text(entry.title),
            .text(entry.content),
            text(entry.moodEmoji),
            .text(entry.authorRole),
            .integer(entry.createdAt.millisecondsSince1970),
            .integer(entry.updatedAt.millisecondsSince1970),
            .text(entry.tagsCSV),
            text(entry.weatherLabel),
            text(entry.locationLabel),
            text(entry.imageURI),
            text(entry.audioURI),
            .integer(entry.isPinned ? 1 : 0),
            .integer(entry.isDraft ? 1 : 0),
            entry.syncedAt.map { .integer($0.millisecondsSince1970) } ?? .null,
            text(entry.syncMomentID),
        ]
    }

    /// 可选文本：nil ↔ NULL（不写空串冒充「没有」）。
    private static func text(_ value: String?) -> SQLiteValue {
        value.map { .text($0) } ?? .null
    }

    /// 可选文本列：NULL 或空串都按 nil 读（兼容上游 '' 哨兵行）。
    private static func optionalString(_ row: Row, _ column: String) -> String? {
        guard let value = row.string(column), !value.isEmpty else { return nil }
        return value
    }

    private static func entry(from row: Row) throws -> DiaryEntry {
        guard let title = row.string("title"), let content = row.string("content") else {
            throw StoreError.invalidData(reason: "diary_entries 行缺少 title/content")
        }
        let syncedAtMilliseconds = row.int64("synced_at_ms")
        return DiaryEntry(
            id: row.int64("id") ?? 0,
            title: title,
            content: content,
            moodEmoji: optionalString(row, "mood_emoji"),
            authorRole: row.string("author_role") ?? "user",
            createdAt: Date(millisecondsSince1970: row.int64("created_at_ms") ?? 0),
            updatedAt: Date(millisecondsSince1970: row.int64("updated_at_ms") ?? 0),
            tagsCSV: row.string("tags_csv") ?? "",
            weatherLabel: optionalString(row, "weather_label"),
            locationLabel: optionalString(row, "location_label"),
            imageURI: optionalString(row, "image_uri"),
            audioURI: optionalString(row, "audio_uri"),
            isPinned: (row.int64("is_pinned") ?? 0) != 0,
            isDraft: (row.int64("is_draft") ?? 0) != 0,
            // 0 是上游的「未同步」哨兵，按 NULL 口径读成 nil，不伪装成 1970 的已同步时间。
            syncedAt: (syncedAtMilliseconds ?? 0) > 0
                ? Date(millisecondsSince1970: syncedAtMilliseconds ?? 0)
                : nil,
            syncMomentID: optionalString(row, "sync_moment_id")
        )
    }
}
