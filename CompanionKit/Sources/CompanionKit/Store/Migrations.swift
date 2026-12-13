import Foundation

/// 一步迁移。migrate 里可以执行任意 SQL/DML（建表、ALTER、UPDATE 回填都行），
/// 由 StoreMigrator 负责事务、版本号与失败回滚。
public struct StoreMigration: Sendable {
    public let version: Int
    public let name: String
    public let migrate: @Sendable (SQLiteDatabase) throws -> Void

    public init(version: Int, name: String, migrate: @escaping @Sendable (SQLiteDatabase) throws -> Void) {
        self.version = version
        self.name = name
        self.migrate = migrate
    }
}

/// 迁移器：按版本 1..N 顺序执行，每步一个事务，成功后写 PRAGMA user_version。
///
/// 为什么不用 SwiftData：本地库要 1:1 对齐上游 Room 的 10 张表与版本化迁移，
/// SwiftData 无法表达 UPDATE 回填与任意 SQL（ADR-0002 的结论；ADR-0003 记录本轮因
/// 网络不可达把 GRDB 降级为系统 SQLite3）。
public enum StoreMigrator {
    /// 当前最新版本。新增迁移时 +1，并追加到 migrations 末尾。
    public static let currentVersion = 6

    /// 全部迁移（顺序即版本顺序）。
    public static let migrations: [StoreMigration] = [v1SavedPlaces, v2NormalizeCoordSystem, v3Anniversaries, v4DiaryEntries, v5GameStats, v6PersistenceTrio]

    /// 迁移到 migrations 中的最新版本。已是最新则零副作用（幂等）。
    /// 单步失败时该步事务回滚、user_version 停在上一版；错误带版本号与可读原因。
    public static func migrate(_ database: SQLiteDatabase, migrations: [StoreMigration] = StoreMigrator.migrations) throws {
        let ordered = migrations.sorted { $0.version < $1.version }
        var version = try database.readUserVersion()
        for migration in ordered where migration.version > version {
            do {
                try database.transaction {
                    try migration.migrate(database)
                    try database.writeUserVersion(migration.version)
                }
            } catch let error as StoreError {
                throw StoreError.migrationFailed(version: migration.version, reason: error.description)
            } catch {
                throw StoreError.migrationFailed(version: migration.version, reason: error.localizedDescription)
            }
            version = migration.version
        }
    }

    // MARK: - v1：saved_places

    /// v1 建 saved_places 表 + 索引。
    ///
    /// 列与上游 Room v5 saved_places 对齐（core/database/Entities.kt:17-55 /
    /// app/schemas/.../5.json）：id/name/kind/latitude/longitude/radius_meters/
    /// aliases_csv/parent_name/coord_system；另有本轮新增的 created_at_ms/updated_at_ms
    /// 两列（上游 Room 表没有时间戳，iOS 本地列表需要稳定排序与编辑时间，作为附加列，
    /// 不影响与上游字段的逐列对应）。
    static let v1SavedPlaces = StoreMigration(version: 1, name: "create_saved_places") { database in
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS saved_places (
                id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                name TEXT NOT NULL,
                kind TEXT NOT NULL DEFAULT 'custom',
                latitude REAL NOT NULL,
                longitude REAL NOT NULL,
                radius_meters REAL NOT NULL DEFAULT 150,
                aliases_csv TEXT NOT NULL DEFAULT '',
                parent_name TEXT NOT NULL DEFAULT '',
                coord_system TEXT NOT NULL DEFAULT 'wgs84',
                created_at_ms INTEGER NOT NULL DEFAULT 0,
                updated_at_ms INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_saved_places_name ON saved_places (name)")
        try database.execute("CREATE INDEX IF NOT EXISTS index_saved_places_updated_at_ms ON saved_places (updated_at_ms)")
    }

    // MARK: - v2：坐标系统归一（UPDATE 型迁移演示）

    /// v2：把 coord_system 的非法值归一为 wgs84。
    ///
    /// 对应上游 Room 4→5 迁移的机制（core/database/CompanionDatabase.kt:114-150）：
    /// 4→5 先 ALTER TABLE ... ADD COLUMN coord_system，再用 SELECT + 循环 UPDATE 把
    /// GCJ02/BD09 行转换成 WGS84。这里用一个纯 UPDATE 步演示「迁移里可执行任意 DML」
    /// 与事务/版本语义；真正的 GCJ02→WGS84 坐标换算需要上游
    /// CoordinateSystemDetector.toCanonicalWgs84 算法，属于后续切片，不在本轮伪造。
    static let v2NormalizeCoordSystem = StoreMigration(version: 2, name: "normalize_coord_system") { database in
        try database.execute(
            """
            UPDATE saved_places
            SET coord_system = 'wgs84'
            WHERE LOWER(TRIM(coord_system)) NOT IN ('wgs84', 'gcj02', 'gcj-02', 'bd09', 'bd-09', 'bd09ll')
            """
        )
    }

    // MARK: - v3：anniversaries

    /// v3 建 anniversaries 表 + 索引。
    ///
    /// 列与上游 Room v5 anniversaries 对齐（core/database/Entities.kt:208-215 /
    /// app/schemas/.../5.json:302）：id/title/target_date_iso/emoji/note；另有本轮新增的
    /// created_at_ms/updated_at_ms 两列（与 saved_places v1 同口径：本地列表稳定排序与编辑时间）。
    /// 幂等：CREATE TABLE/INDEX IF NOT EXISTS；版本号由 StoreMigrator 事务写入，重复执行零副作用。
    static let v3Anniversaries = StoreMigration(version: 3, name: "create_anniversaries") { database in
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS anniversaries (
                id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                title TEXT NOT NULL,
                target_date_iso TEXT NOT NULL,
                emoji TEXT NOT NULL DEFAULT '✨',
                note TEXT NOT NULL DEFAULT '',
                created_at_ms INTEGER NOT NULL DEFAULT 0,
                updated_at_ms INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_anniversaries_updated_at_ms ON anniversaries (updated_at_ms)")
        try database.execute("CREATE INDEX IF NOT EXISTS index_anniversaries_target_date_iso ON anniversaries (target_date_iso)")
    }

    // MARK: - v4：diary_entries

    /// v4 建 diary_entries 表 + created_at_ms/updated_at_ms 两索引（游戏手记草稿从单 JSON 文件迁入本机库）。
    ///
    /// 16 列、列序与类型对齐上游 Room v5 diary_entries（app/schemas/.../5.json 的 createSql：
    /// id/title/content/mood_emoji/author_role/created_at_ms/updated_at_ms/tags_csv/weather_label/
    /// location_label/image_uri/audio_uri/is_pinned/is_draft/synced_at_ms/sync_moment_id；
    /// 索引 index_diary_entries_created_at_ms / index_diary_entries_updated_at_ms）。
    /// 与上游的唯一差异是**可空性**：Android 用 ''/0 哨兵表示「未设置/未同步」，iOS 允许这些列
    /// 存 NULL——尤其 synced_at_ms=NULL 表示「从未同步」，不写 0（1970 会被读成假的已同步时间，
    /// 违背 ADR-0004 的「不得出现已同步类虚假状态」）。草稿语义由 author_role 与 is_draft 表达。
    /// 幂等：CREATE TABLE/INDEX IF NOT EXISTS；版本号由 StoreMigrator 事务写入，重复执行零副作用。
    static let v4DiaryEntries = StoreMigration(version: 4, name: "create_diary_entries") { database in
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS diary_entries (
                id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                title TEXT NOT NULL,
                content TEXT NOT NULL,
                mood_emoji TEXT,
                author_role TEXT NOT NULL,
                created_at_ms INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL DEFAULT 0,
                tags_csv TEXT NOT NULL DEFAULT '',
                weather_label TEXT,
                location_label TEXT,
                image_uri TEXT,
                audio_uri TEXT,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                is_draft INTEGER NOT NULL DEFAULT 0,
                synced_at_ms INTEGER,
                sync_moment_id TEXT
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_diary_entries_created_at_ms ON diary_entries (created_at_ms)")
        try database.execute("CREATE INDEX IF NOT EXISTS index_diary_entries_updated_at_ms ON diary_entries (updated_at_ms)")
    }

    // MARK: - v5：game_stats

    /// v5 建 game_stats 表：按棋种持久化胜/负/平与最近对局 ID（用于同一局幂等防重复记账）。
    static let v5GameStats = StoreMigration(version: 5, name: "create_game_stats") { database in
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS game_stats (
                game_type TEXT PRIMARY KEY NOT NULL,
                total_played INTEGER NOT NULL DEFAULT 0,
                wins INTEGER NOT NULL DEFAULT 0,
                losses INTEGER NOT NULL DEFAULT 0,
                draws INTEGER NOT NULL DEFAULT 0,
                last_game_id TEXT NOT NULL DEFAULT '',
                last_played_at_ms INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_game_stats_last_played_at_ms ON game_stats (last_played_at_ms)")
    }

    // MARK: - v6：watch_resume + local_books + location_trail

    static let v6PersistenceTrio = StoreMigration(version: 6, name: "create_watch_resume_local_books_location_trail") { database in
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS watch_resume (
                media_key TEXT PRIMARY KEY NOT NULL,
                url TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                position_seconds REAL NOT NULL DEFAULT 0,
                duration_seconds REAL NOT NULL DEFAULT 0,
                updated_at_ms INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_watch_resume_updated_at_ms ON watch_resume (updated_at_ms)")

        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS local_books (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                author TEXT NOT NULL DEFAULT '',
                format TEXT NOT NULL DEFAULT 'txt',
                file_name TEXT NOT NULL,
                chapter_index INTEGER NOT NULL DEFAULT 0,
                paragraph_index INTEGER NOT NULL DEFAULT 0,
                chapter_count INTEGER NOT NULL DEFAULT 0,
                updated_at_ms INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_local_books_updated_at_ms ON local_books (updated_at_ms)")

        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS location_trail (
                id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                latitude REAL NOT NULL,
                longitude REAL NOT NULL,
                horizontal_accuracy REAL NOT NULL DEFAULT 0,
                place_label TEXT NOT NULL DEFAULT '',
                recorded_at_ms INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        try database.execute("CREATE INDEX IF NOT EXISTS index_location_trail_recorded_at_ms ON location_trail (recorded_at_ms)")
    }
}
