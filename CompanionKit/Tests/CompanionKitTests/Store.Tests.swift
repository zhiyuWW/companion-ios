import Foundation
import Testing
@testable import CompanionKit

/// P1 本地持久层（saved_places）测试：纯 Kit，swift test 可跑，不需要模拟器。
@Suite("Store")
struct StoreTests {
    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CompanionKitStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeDatabase() throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: nil)
        try StoreMigrator.migrate(database)
        return database
    }

    @Test func emptyDatabaseMigratesToLatestVersion() throws {
        let database = try makeDatabase()
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
        let tables = try database.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'saved_places'"
        )
        #expect(tables.count == 1)
        let indexes = try database.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'index_saved_places_%'"
        )
        #expect(indexes.count == 2)
    }

    @Test func migrationIsIdempotent() async throws {
        let database = try makeDatabase()
        let before = try database.readUserVersion()
        let place = SavedPlace(name: "家", latitude: 31.23, longitude: 121.47)
        _ = try await SQLiteSavedPlaceRepository(database: database).upsert(place)
        try StoreMigrator.migrate(database)
        #expect(try database.readUserVersion() == before)
        #expect(try database.query("SELECT COUNT(*) AS c FROM saved_places").first?.int64("c") == 1)
    }

    @Test func failedMigrationRollsBackAndKeepsVersion() throws {
        let database = try SQLiteDatabase(path: nil)
        let v1 = StoreMigrator.migrations[0]
        let broken = StoreMigration(version: 2, name: "broken") { database in
            try database.execute("CREATE TABLE migration_marker (id INTEGER)")
            try database.execute("INSERT INTO migration_marker (id) VALUES (1)")
            try database.execute("THIS IS NOT VALID SQL")
        }
        #expect(throws: StoreError.self) {
            try StoreMigrator.migrate(database, migrations: [v1, broken])
        }
        #expect(try database.readUserVersion() == 1)
        let markers = try database.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'migration_marker'"
        )
        #expect(markers.isEmpty)
    }

    @Test func savedPlaceCRUDRoundTripPreservesMillisecondsAndChineseText() async throws {
        let database = try makeDatabase()
        let repository = SQLiteSavedPlaceRepository(database: database)
        let created = Date(millisecondsSince1970: 1_735_000_000_123)
        let updated = Date(millisecondsSince1970: 1_735_000_600_456)
        let place = SavedPlace(
            name: "上海的家",
            kind: "home",
            latitude: 31.230_416,
            longitude: 121.473_701,
            radiusMeters: 150,
            aliases: [],
            parentName: "大学城",
            coordSystem: .wgs84,
            createdAt: created,
            updatedAt: updated
        )
        let saved = try await repository.upsert(place)
        #expect(saved.id > 0)
        let loaded = try await repository.all()
        #expect(loaded.count == 1)
        let restored = try #require(loaded.first)
        #expect(restored.id == saved.id)
        #expect(restored.name == "上海的家")
        #expect(restored.aliases.isEmpty)
        #expect(restored.createdAt.millisecondsSince1970 == 1_735_000_000_123)
        #expect(restored.updatedAt.millisecondsSince1970 == 1_735_000_600_456)
        #expect(restored.latitude == 31.230_416)
        #expect(restored.parentName == "大学城")
        #expect(try await repository.count() == 1)
    }

    @Test func aliasesCSVRoundTrips() async throws {
        let repository = SQLiteSavedPlaceRepository(database: try makeDatabase())
        let place = SavedPlace(
            name: "公司",
            latitude: 31.2,
            longitude: 121.4,
            aliases: ["办公室", " 工位 ", ""],
            parentName: ""
        )
        let saved = try await repository.upsert(place)
        let restored = try #require(try await repository.all().first)
        #expect(restored.aliases == ["办公室", "工位"])
        #expect(restored.id == saved.id)
    }

    @Test func upsertUpdatesInsteadOfInsertingDuplicate() async throws {
        let repository = SQLiteSavedPlaceRepository(database: try makeDatabase())
        let saved = try await repository.upsert(SavedPlace(name: "旧名", latitude: 1, longitude: 2))
        var edited = saved
        edited.name = "新名"
        edited.radiusMeters = 300
        _ = try await repository.upsert(edited)
        #expect(try await repository.count() == 1)
        let restored = try #require(try await repository.all().first)
        #expect(restored.id == saved.id)
        #expect(restored.name == "新名")
        #expect(restored.radiusMeters == 300)
    }

    @Test func deleteRemovesRow() async throws {
        let repository = SQLiteSavedPlaceRepository(database: try makeDatabase())
        let saved = try await repository.upsert(SavedPlace(name: "机场", latitude: 3, longitude: 4))
        try await repository.delete(id: saved.id)
        #expect(try await repository.count() == 0)
        #expect(try await repository.all().isEmpty)
    }

    @Test func updateStyleMigrationNormalizesInvalidCoordSystem() throws {
        let database = try SQLiteDatabase(path: nil)
        try StoreMigrator.migrate(database, migrations: [StoreMigrator.migrations[0]])
        #expect(try database.readUserVersion() == 1)
        try database.execute(
            "INSERT INTO saved_places (name, latitude, longitude, coord_system) VALUES (?, ?, ?, ?)",
            [.text("非法坐标"), .real(1), .real(2), .text("unknown-system")]
        )
        try database.execute(
            "INSERT INTO saved_places (name, latitude, longitude, coord_system) VALUES (?, ?, ?, ?)",
            [.text("GCJ 行"), .real(3), .real(4), .text("gcj-02")]
        )
        // 只迁到 v2：本用例验证 UPDATE 型迁移本身，v3 的 anniversaries 建表与它无关。
        try StoreMigrator.migrate(database, migrations: Array(StoreMigrator.migrations.prefix(2)))
        #expect(try database.readUserVersion() == 2)
        let rows = try database.query("SELECT name, coord_system FROM saved_places ORDER BY id ASC")
        #expect(rows.count == 2)
        #expect(rows[0].string("coord_system") == "wgs84")
        #expect(rows[1].string("coord_system") == "gcj-02")
    }

    @Test func inMemoryDatabaseRunsWholeFlow() async throws {
        let repository = SQLiteSavedPlaceRepository(database: try makeDatabase())
        let first = try await repository.upsert(SavedPlace(name: "一", latitude: 1, longitude: 1))
        let second = try await repository.upsert(SavedPlace(name: "二", latitude: 2, longitude: 2))
        #expect(first.id != second.id)
        #expect(try await repository.all().map(\.name) == ["一", "二"])
        try await repository.delete(id: first.id)
        #expect(try await repository.all().map(\.name) == ["二"])
    }

    @Test func corruptDatabaseFileFailsWithReadableErrorInsteadOfCrashing() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("broken.sqlite")
        try Data("this is definitely not a sqlite database".utf8).write(to: file)
        let appDatabase = AppDatabase(path: file.path)
        #expect(appDatabase.isReady == false)
        let reason = try #require(appDatabase.unavailableReason)
        #expect(reason.contains("打不开") || reason.contains("database"))
        #expect(appDatabase.database == nil)
    }

    @Test func transactionRollsBackOnThrow() throws {
        let database = try makeDatabase()
        #expect(throws: StoreError.self) {
            try database.transaction {
                try database.execute("INSERT INTO saved_places (name, latitude, longitude) VALUES ('临时', 0, 0)")
                throw StoreError.invalidData(reason: "故意失败")
            }
        }
        #expect(try database.query("SELECT COUNT(*) AS c FROM saved_places").first?.int64("c") == 0)
    }

    @Test func nullableAndMissingColumnsReturnNil() throws {
        let database = try makeDatabase()
        let row = try #require(try database.query("SELECT 1 AS one, NULL AS missing_value").first)
        #expect(row.int64("one") == 1)
        #expect(row.string("one") == nil)
        #expect(row.int64("missing_value") == nil)
        #expect(row.string("missing") == nil)
        #expect(row.blob("missing") == nil)
    }

    @Test func inMemoryRepositorySupportsDegradedMode() async throws {
        let repository = InMemorySavedPlaceRepository()
        let saved = try await repository.upsert(SavedPlace(name: "内存", latitude: 1, longitude: 2))
        #expect(saved.id == 1)
        #expect(try await repository.count() == 1)
        try await repository.delete(id: saved.id)
        #expect(try await repository.count() == 0)
    }

    @Test func appDatabaseInMemoryIsReady() {
        let appDatabase = AppDatabase(path: nil)
        #expect(appDatabase.isReady)
        #expect(appDatabase.unavailableReason == nil)
    }

    // MARK: - Android Room v5 对齐守护（2026-12-10 逐表盘点：10 张表里只有这两张有本机读写方）

    /// 枚举 PRAGMA table_info，按列名索引（列名 → 原始行）。
    private func tableInfo(_ table: String, in database: SQLiteDatabase) throws -> [String: Row] {
        var columns: [String: Row] = [:]
        for row in try database.query("PRAGMA table_info(\(table))") {
            if let name = row.string("name") {
                columns[name] = row
            }
        }
        return columns
    }

    @Test func migrationVersionSequenceIsContiguousFromOne() {
        let versions = StoreMigrator.migrations.map(\.version)
        #expect(versions == Array(1...versions.count))
        #expect(StoreMigrator.currentVersion == (versions.last ?? -1))
        #expect(Set(StoreMigrator.migrations.map(\.name)).count == versions.count)
    }

    @Test func onlyAlignedTablesAreCreated() throws {
        // v4 起 diary_entries 也有了真实读写方（游戏手记草稿），已建 3 张；其余 7 张仍按「不建死表」不建。
        let tables = try makeDatabase().query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name"
        ).compactMap { $0.string("name") }
        #expect(tables == ["anniversaries", "diary_entries", "game_stats", "local_books", "location_trail", "saved_places", "watch_resume"])
    }

    @Test func savedPlacesColumnsAreSupersetOfAndroidRoomV5() throws {
        let database = try makeDatabase()
        let columns = try tableInfo("saved_places", in: database)
        let android: [String: String] = [
            "id": "INTEGER", "name": "TEXT", "kind": "TEXT", "latitude": "REAL",
            "longitude": "REAL", "radius_meters": "REAL", "aliases_csv": "TEXT",
            "parent_name": "TEXT", "coord_system": "TEXT",
        ]
        for (name, type) in android {
            let column = try #require(columns[name])
            #expect(column.string("type") == type, "列 \(name) 类型应与上游 Room v5 一致")
            #expect(column.int64("notnull") == 1, "列 \(name) 应为 NOT NULL")
        }
        // iOS 附加列（本地列表排序/编辑时间，上游 Room v5 没有；见 Migrations.swift v1 注释）
        #expect(columns["created_at_ms"]?.string("type") == "INTEGER")
        #expect(columns["updated_at_ms"]?.string("type") == "INTEGER")
        #expect(columns.count == android.count + 2)
    }

    @Test func anniversariesColumnsAreSupersetOfAndroidRoomV5() throws {
        let database = try makeDatabase()
        let columns = try tableInfo("anniversaries", in: database)
        let android: [String: String] = [
            "id": "INTEGER", "title": "TEXT", "target_date_iso": "TEXT",
            "emoji": "TEXT", "note": "TEXT",
        ]
        for (name, type) in android {
            let column = try #require(columns[name])
            #expect(column.string("type") == type, "列 \(name) 类型应与上游 Room v5 一致")
            #expect(column.int64("notnull") == 1, "列 \(name) 应为 NOT NULL")
        }
        #expect(columns["created_at_ms"]?.string("type") == "INTEGER")
        #expect(columns["updated_at_ms"]?.string("type") == "INTEGER")
        #expect(columns.count == android.count + 2)
    }

    @Test func declaredIndexesExistOnAllTables() throws {
        let database = try makeDatabase()
        let savedPlaceIndexes = try database.query("PRAGMA index_list(saved_places)")
            .compactMap { $0.string("name") }
            .sorted()
        #expect(savedPlaceIndexes == ["index_saved_places_name", "index_saved_places_updated_at_ms"])
        let anniversaryIndexes = try database.query("PRAGMA index_list(anniversaries)")
            .compactMap { $0.string("name") }
            .sorted()
        #expect(anniversaryIndexes == ["index_anniversaries_target_date_iso", "index_anniversaries_updated_at_ms"])
        let diaryIndexes = try database.query("PRAGMA index_list(diary_entries)")
            .compactMap { $0.string("name") }
            .sorted()
        #expect(diaryIndexes == ["index_diary_entries_created_at_ms", "index_diary_entries_updated_at_ms"])
    }

    @Test func columnDefaultsMatchAndroidKotlinDefaults() throws {
        let database = try makeDatabase()
        try database.execute("INSERT INTO saved_places (name, latitude, longitude) VALUES ('默认', 1.5, 2.5)")
        let place = try #require(try database.query("SELECT * FROM saved_places").first)
        #expect(place.string("kind") == "custom")
        #expect(place.double("radius_meters") == 150)
        #expect(place.string("aliases_csv") == "")
        #expect(place.string("parent_name") == "")
        #expect(place.string("coord_system") == "wgs84")
        #expect(place.int64("created_at_ms") == 0)
        #expect(place.int64("updated_at_ms") == 0)

        try database.execute("INSERT INTO anniversaries (title, target_date_iso) VALUES ('默认', '2020-01-01')")
        let anniversary = try #require(try database.query("SELECT * FROM anniversaries").first)
        #expect(anniversary.string("emoji") == "✨")
        #expect(anniversary.string("note") == "")
        #expect(anniversary.int64("created_at_ms") == 0)
        #expect(anniversary.int64("updated_at_ms") == 0)
    }

    // MARK: - v4 diary_entries（游戏手记草稿迁入本机库）

    @Test func diaryEntriesTableHas16ColumnsInAndroidOrder() throws {
        let database = try makeDatabase()
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
        let columns = try database.query("PRAGMA table_info(diary_entries)")
        #expect(columns.compactMap { $0.string("name") } == [
            "id", "title", "content", "mood_emoji", "author_role", "created_at_ms", "updated_at_ms",
            "tags_csv", "weather_label", "location_label", "image_uri", "audio_uri",
            "is_pinned", "is_draft", "synced_at_ms", "sync_moment_id",
        ])
        #expect(columns.compactMap { $0.string("type") } == [
            "INTEGER", "TEXT", "TEXT", "TEXT", "TEXT", "INTEGER", "INTEGER", "TEXT",
            "TEXT", "TEXT", "TEXT", "TEXT", "INTEGER", "INTEGER", "INTEGER", "TEXT",
        ])
        let byName: [String: Row] = Dictionary(uniqueKeysWithValues: columns.compactMap { row in
            row.string("name").map { ($0, row) }
        })
        // iOS 的刻意差异（ADR-0006）：可空列用 NULL 表示「未设置 / 未同步」，不写空串/0 哨兵。
        for nullable in ["mood_emoji", "weather_label", "location_label", "image_uri", "audio_uri", "synced_at_ms", "sync_moment_id"] {
            #expect(byName[nullable]?.int64("notnull") == 0, "\(nullable) 应可空")
        }
        for required in ["id", "title", "content", "author_role", "created_at_ms", "updated_at_ms", "tags_csv", "is_pinned", "is_draft"] {
            #expect(byName[required]?.int64("notnull") == 1, "\(required) 应 NOT NULL")
        }
    }

    @Test func v3ToV4UpgradeKeepsExistingDataAndAddsDiaryEntries() async throws {
        let database = try SQLiteDatabase(path: nil)
        try StoreMigrator.migrate(database, migrations: Array(StoreMigrator.migrations.prefix(3)))
        #expect(try database.readUserVersion() == 3)
        _ = try await SQLiteSavedPlaceRepository(database: database)
            .upsert(SavedPlace(name: "家", latitude: 31.23, longitude: 121.47))
        _ = try await SQLiteAnniversaryRepository(database: database)
            .upsert(Anniversary(title: "相识", targetDateISO: "2020-12-07"))
        try StoreMigrator.migrate(database)
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
        #expect(try await SQLiteSavedPlaceRepository(database: database).count() == 1)
        #expect(try await SQLiteAnniversaryRepository(database: database).count() == 1)
        let tables = try database.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'diary_entries'")
        #expect(tables.count == 1)
        // 幂等：再迁一次仍是 v4、不重复建表。
        try StoreMigrator.migrate(database)
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
    }

    @Test func diaryEntryRoundTripPreservesAllColumnsIncludingNulls() async throws {
        let database = try makeDatabase()
        let repository = SQLiteDiaryEntryRepository(database: database)
        let created = Date(millisecondsSince1970: 1_735_000_000_123)
        let updated = Date(millisecondsSince1970: 1_735_000_600_456)
        let synced = Date(millisecondsSince1970: 1_735_001_000_789)
        let saved = try await repository.upsert(DiaryEntry(
            title: "手记",
            content: "正文\n第二行",
            moodEmoji: "🌿",
            authorRole: "user",
            createdAt: created,
            updatedAt: updated,
            tagsCSV: "game:gomoku,outcome:win,draft:d1",
            weatherLabel: "晴",
            locationLabel: "家",
            imageURI: "file:///tmp/a.jpg",
            audioURI: "file:///tmp/a.m4a",
            isPinned: true,
            isDraft: true,
            syncedAt: synced,
            syncMomentID: "moment-1"
        ))
        #expect(saved.id > 0)
        let restored = try #require(try await repository.all().first)
        #expect(restored == saved, "16 列值应逐列往返")
        #expect(restored.syncedAt?.millisecondsSince1970 == 1_735_001_000_789)
        // 只写必填列的第二行：可空列读回仍是 nil（NULL 而不是空串/0 哨兵）。
        _ = try await repository.upsert(DiaryEntry(title: "草稿", content: "只有必填", isDraft: true))
        let drafts = try await repository.all()
        let onlyRequired = try #require(drafts.first { $0.title == "草稿" })
        #expect(onlyRequired.moodEmoji == nil)
        #expect(onlyRequired.weatherLabel == nil)
        #expect(onlyRequired.locationLabel == nil)
        #expect(onlyRequired.imageURI == nil)
        #expect(onlyRequired.audioURI == nil)
        #expect(onlyRequired.syncedAt == nil)
        #expect(onlyRequired.syncMomentID == nil)
        #expect(onlyRequired.isPinned == false)
        #expect(onlyRequired.isDraft == true)
        // R6：编码键逐字 snake_case（16 列一一对应）。
        let data = try JSONEncoder().encode(restored)
        let json = String(decoding: data, as: UTF8.self)
        for key in [
            "\"mood_emoji\"", "\"author_role\"", "\"created_at_ms\"", "\"updated_at_ms\"", "\"tags_csv\"",
            "\"weather_label\"", "\"location_label\"", "\"image_uri\"", "\"audio_uri\"",
            "\"is_pinned\"", "\"is_draft\"", "\"synced_at_ms\"", "\"sync_moment_id\"",
        ] {
            #expect(json.contains(key), "缺少 snake_case 键 \(key)")
        }
    }

    @Test func gameDraftTagsCSVRoundTripsGameTypeAndOutcome() {
        let outcomes: [GameDiaryOutcome?] = [.win, .loss, .draw, nil]
        for outcome in outcomes {
            let csv = GameDiaryDraftTags.encode(id: "diary-x", gameType: "chess", outcome: outcome)
            #expect(GameDiaryDraftTags.gameType(from: csv) == "chess")
            #expect(GameDiaryDraftTags.outcome(from: csv) == outcome)
            #expect(GameDiaryDraftTags.draftID(from: csv) == "diary-x")
        }
        #expect(GameDiaryDraftTags.gameType(from: "") == nil)
        #expect(GameDiaryDraftTags.outcome(from: "game:gomoku,draft:d") == nil)
        #expect(GameDiaryDraftTags.draftID(from: "game:gomoku,outcome:win") == nil)
        #expect(GameDiaryDraftTags.outcome(from: "game:gomoku,outcome:unknown,draft:d") == nil)
    }

    @Test func gameDiaryDraftStoreMapsIntoDiaryEntriesWithoutFakeSync() async throws {
        let database = try makeDatabase()
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endedAt = Date(millisecondsSince1970: 1_735_000_000_000)
        let store = GameDiaryDraftStore(directory: directory, database: database)
        let draft = GameDiaryDraftBuilder.build(gameType: "gomoku", gameTitle: "五子棋", outcome: .win,
                                                partnerName: "小满", moves: 3, endedAt: endedAt, draftID: "diary-a")
        _ = try await store.save(draft)
        let row = try #require(try database.query("SELECT * FROM diary_entries").first)
        #expect(row.int64("is_draft") == 1)
        #expect(row.int64("is_pinned") == 0)
        #expect(row.int64("synced_at_ms") == nil, "本机草稿绝不写假的已同步时间")
        #expect(row.string("sync_moment_id") == nil)
        #expect(row.string("author_role") == "user")
        #expect(row.string("title") == draft.title)
        #expect(row.string("content") == draft.body)
        #expect(row.int64("created_at_ms") == 1_735_000_000_000)
        #expect(row.int64("updated_at_ms") == 1_735_000_000_000)
        #expect(row.string("mood_emoji") == nil)
        #expect(row.string("tags_csv") == "game:gomoku,outcome:win,draft:diary-a")
        // 同 id 再存：覆盖同一行而不是新增；gameType/outcome/id 往返不丢。
        let redraw = GameDiaryDraftBuilder.build(gameType: "gomoku", gameTitle: "五子棋", outcome: .draw,
                                                 partnerName: nil, moves: nil, endedAt: endedAt, draftID: "diary-a")
        _ = try await store.save(redraw)
        #expect(try await store.count() == 1)
        #expect(try database.query("SELECT COUNT(*) AS c FROM diary_entries").first?.int64("c") == 1)
        let restored = try #require(try await store.drafts().first)
        #expect(restored.id == "diary-a")
        #expect(restored.gameType == "gomoku")
        #expect(restored.outcome == .draw)
    }

    @Test func legacyJSONImportsOnceAndBacksUpOriginalFile() async throws {
        let database = try makeDatabase()
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let endedAt = Date(millisecondsSince1970: 1_735_000_000_000)
        let legacy = [
            GameDiaryDraftBuilder.build(gameType: "gomoku", gameTitle: "五子棋", outcome: .win,
                                        partnerName: nil, moves: 3, endedAt: endedAt, draftID: "diary-a"),
            GameDiaryDraftBuilder.build(gameType: "chess", gameTitle: "象棋", outcome: nil,
                                        partnerName: nil, moves: nil, endedAt: endedAt, draftID: "diary-b"),
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let legacyURL = directory.appendingPathComponent(GameDiaryDraftStore.fileName)
        try encoder.encode(legacy).write(to: legacyURL)
        let store = GameDiaryDraftStore(directory: directory, database: database)
        #expect(try await store.count() == 2)
        let backupURL = directory.appendingPathComponent(GameDiaryDraftStore.fileName + GameDiaryDraftStore.migratedBackupSuffix)
        #expect(FileManager.default.fileExists(atPath: backupURL.path), "旧 JSON 应改名备份而不是删除")
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
        // 模拟重启：旧文件已备份，不会二次导入、不重复插入。
        let restarted = GameDiaryDraftStore(directory: directory, database: database)
        #expect(try await restarted.count() == 2)
        #expect(try database.query("SELECT COUNT(*) AS c FROM diary_entries").first?.int64("c") == 2)
        // 旧草稿字段往返：id / gameType / title / body / outcome / 时间。
        let drafts = try await restarted.drafts()
        let restored = try #require(drafts.first { $0.id == "diary-a" })
        #expect(restored.gameType == "gomoku")
        #expect(restored.title == legacy[0].title)
        #expect(restored.body == legacy[0].body)
        #expect(restored.outcome == .win)
        #expect(restored.createdAt.millisecondsSince1970 == 1_735_000_000_000)
        // 旧 JSON 里的 outcome=nil 也应原样回来（省略 outcome: 段）。
        let withoutOutcome = try #require(drafts.first { $0.id == "diary-b" })
        #expect(withoutOutcome.outcome == nil)
    }

    @Test func corruptLegacyJSONIsPreservedAndTreatedAsEmpty() async throws {
        let database = try makeDatabase()
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacyURL = directory.appendingPathComponent(GameDiaryDraftStore.fileName)
        try Data("not-json".utf8).write(to: legacyURL)
        let store = GameDiaryDraftStore(directory: directory, database: database)
        #expect(try await store.drafts().isEmpty)
        // 损坏文件不猜、不删、不改名；不产生任何行。
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))
        #expect(try database.query("SELECT COUNT(*) AS c FROM diary_entries").first?.int64("c") == 0)
    }
}
