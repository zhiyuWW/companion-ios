import Foundation
import Testing
@testable import CompanionKit

/// P1 缺口收尾：纪念日本地库（v3 迁移 + DAO）与「每年同月日」倒数口径。
/// 纯 Kit，`swift test` 可跑，不需要模拟器。
@Suite("纪念日本地库")
struct AnniversaryLocalStoreTests {
    private func makeDatabase() throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: nil)
        try StoreMigrator.migrate(database)
        return database
    }

    @Test func 迁移到最新版建表建索引且幂等() throws {
        let database = try makeDatabase()
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
        let tables = try database.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'anniversaries'"
        )
        #expect(tables.count == 1)
        let indexes = try database.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'index_anniversaries_%'"
        )
        #expect(indexes.count == 2)
        // 重复迁移零副作用（幂等）。
        try StoreMigrator.migrate(database)
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
        #expect(try database.query("SELECT COUNT(*) AS c FROM anniversaries").first?.int64("c") == 0)
    }

    @Test func 旧库从v2升级到最新版保留saved_places数据() async throws {
        let database = try SQLiteDatabase(path: nil)
        try StoreMigrator.migrate(database, migrations: Array(StoreMigrator.migrations.prefix(2)))
        #expect(try database.readUserVersion() == 2)
        _ = try await SQLiteSavedPlaceRepository(database: database)
            .upsert(SavedPlace(name: "家", latitude: 31.23, longitude: 121.47))
        try StoreMigrator.migrate(database)
        #expect(try database.readUserVersion() == StoreMigrator.currentVersion)
        #expect(try await SQLiteSavedPlaceRepository(database: database).count() == 1)
        #expect(try database.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'anniversaries'").count == 1)
    }

    @Test func DAO往返保留中文标题与毫秒时间戳() async throws {
        let database = try makeDatabase()
        let repository = SQLiteAnniversaryRepository(database: database)
        let created = Date(millisecondsSince1970: 1_735_000_000_123)
        let updated = Date(millisecondsSince1970: 1_735_000_600_456)
        let saved = try await repository.upsert(Anniversary(
            title: "相识纪念日",
            targetDateISO: "2020-12-07",
            emoji: "🌿",
            note: "第一次一起看电影",
            createdAt: created,
            updatedAt: updated
        ))
        #expect(saved.id > 0)
        let restored = try #require(try await repository.all().first)
        #expect(restored.id == saved.id)
        #expect(restored.title == "相识纪念日")
        #expect(restored.targetDateISO == "2020-12-07")
        #expect(restored.emoji == "🌿")
        #expect(restored.note == "第一次一起看电影")
        #expect(restored.createdAt.millisecondsSince1970 == 1_735_000_000_123)
        #expect(restored.updatedAt.millisecondsSince1970 == 1_735_000_600_456)
        #expect(try await repository.count() == 1)
    }

    @Test func upsert按id更新不产生重复行() async throws {
        let repository = SQLiteAnniversaryRepository(database: try makeDatabase())
        let saved = try await repository.upsert(Anniversary(title: "旧名", targetDateISO: "2020-01-01"))
        var edited = saved
        edited.title = "新名"
        edited.targetDateISO = "2021-02-03"
        _ = try await repository.upsert(edited)
        #expect(try await repository.count() == 1)
        let restored = try #require(try await repository.all().first)
        #expect(restored.id == saved.id)
        #expect(restored.title == "新名")
        #expect(restored.targetDateISO == "2021-02-03")
    }

    @Test func 删除与计数() async throws {
        let repository = SQLiteAnniversaryRepository(database: try makeDatabase())
        let first = try await repository.upsert(Anniversary(title: "A", targetDateISO: "2020-01-01"))
        _ = try await repository.upsert(Anniversary(title: "B", targetDateISO: "2020-02-02"))
        #expect(try await repository.count() == 2)
        try await repository.delete(id: first.id)
        #expect(try await repository.count() == 1)
        #expect(try await repository.all().first?.title == "B")
    }

    @Test func 内存实现与SQLite行为一致() async throws {
        let repository = InMemoryAnniversaryRepository()
        let first = try await repository.upsert(Anniversary(title: "A", targetDateISO: "2020-01-01"))
        #expect(first.id > 0)
        var edited = first
        edited.title = "A2"
        _ = try await repository.upsert(edited)
        #expect(try await repository.count() == 1)
        try await repository.delete(id: first.id)
        #expect(try await repository.count() == 0)
    }

    @Test func 编码逐字snake_case() throws {
        let item = Anniversary(title: "生日", targetDateISO: "1998-02-29", emoji: "🎂", note: "n")
        let data = try JSONEncoder().encode(item)
        let json = String(decoding: data, as: UTF8.self)
        for key in ["\"target_date_iso\"", "\"created_at_ms\"", "\"updated_at_ms\"", "\"title\"", "\"emoji\"", "\"note\""] {
            #expect(json.contains(key))
        }
        let decoded = try JSONDecoder().decode(Anniversary.self, from: data)
        #expect(decoded.targetDateISO == "1998-02-29")
        #expect(decoded.note == "n")
    }
}

@Suite("纪念日倒数口径")
struct AnniversaryScheduleTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = dayOfMonth
        components.hour = 12
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    @Test func 每年同月日跨年倒数() {
        // 2026-12-31 → 2027-01-02 = 2 天。
        #expect(AnniversarySchedule.daysUntil(targetDateISO: "2020-01-02", today: day(2026, 12, 31), calendar: calendar) == 2)
        #expect(AnniversarySchedule.daysUntil(targetDateISO: "2020-12-30", today: day(2026, 12, 31), calendar: calendar) == 364)
    }

    @Test func 闰日非闰年回落到二月二十八() {
        // 2026 不是闰年：2/29 的纪念日按 2/28 倒数。
        #expect(AnniversarySchedule.daysUntil(targetDateISO: "2024-02-29", today: day(2026, 2, 27), calendar: calendar) == 1)
        #expect(AnniversarySchedule.countdownText(targetDateISO: "2024-02-29", today: day(2026, 2, 28), calendar: calendar) == "就是今天")
        // 2028 是闰年：按真正的 2/29 倒数。
        #expect(AnniversarySchedule.daysUntil(targetDateISO: "2024-02-29", today: day(2028, 2, 28), calendar: calendar) == 1)
    }

    @Test func 今天与非法日期() {
        #expect(AnniversarySchedule.countdownText(targetDateISO: "2020-12-07", today: day(2026, 12, 7), calendar: calendar) == "就是今天")
        #expect(AnniversarySchedule.countdownText(targetDateISO: "2020-12-10", today: day(2026, 12, 7), calendar: calendar) == "还有 3 天")
        for invalid in ["", "2020-13-01", "2020-02-30", "不是日期", "2020/12/07"] {
            #expect(AnniversarySchedule.daysUntil(targetDateISO: invalid, today: day(2026, 12, 7), calendar: calendar) == nil)
            #expect(AnniversarySchedule.countdownText(targetDateISO: invalid, today: day(2026, 12, 7), calendar: calendar) == nil)
        }
    }

    @Test func 最近一条取天数最小并列取id小() {
        let items = [
            Anniversary(id: 3, title: "C", targetDateISO: "2000-12-20"),
            Anniversary(id: 2, title: "B", targetDateISO: "2000-12-08"),
            Anniversary(id: 1, title: "A", targetDateISO: "2000-12-08"),
        ]
        let nearest = AnniversarySchedule.next(from: items, today: day(2026, 12, 7), calendar: calendar)
        #expect(nearest?.id == 1)
        #expect(AnniversarySchedule.next(from: [], today: day(2026, 12, 7), calendar: calendar) == nil)
    }

    @Test func 展示行文案与空标题() {
        #expect(AnniversarySchedule.displayLine(title: "相识纪念日", targetDateISO: "2020-12-10", today: day(2026, 12, 7), calendar: calendar) == "相识纪念日 · 还有 3 天")
        #expect(AnniversarySchedule.displayLine(title: "  ", targetDateISO: "2020-12-10", today: day(2026, 12, 7), calendar: calendar) == nil)
        #expect(WidgetSnapshotFormatter.annualAnniversaryLine(title: "相识纪念日", targetDateISO: "2020-12-07", now: day(2026, 12, 7), calendar: calendar) == "相识纪念日 · 就是今天")
        #expect(WidgetSnapshotFormatter.annualAnniversaryLine(title: nil, targetDateISO: "2020-12-07", now: day(2026, 12, 7), calendar: calendar) == nil)
    }

    @Test func 小组件选取只含标题与日期() {
        let items = [
            Anniversary(id: 1, title: "相识纪念日", targetDateISO: "2020-12-08", emoji: "🌿", note: "私密备注"),
            Anniversary(id: 2, title: "生日", targetDateISO: "1998-12-20", emoji: "🎂"),
        ]
        let selection = WidgetAnniversarySelector.nextSelection(from: items, now: day(2026, 12, 7), calendar: calendar)
        #expect(selection == WidgetAnniversarySelection(title: "相识纪念日", targetDateISO: "2020-12-08"))
        // 空标题不入快照；无有效条目返回 nil，不编造。
        #expect(WidgetAnniversarySelector.nextSelection(from: [Anniversary(title: "  ", targetDateISO: "2020-12-08")], now: day(2026, 12, 7), calendar: calendar) == nil)
        #expect(WidgetAnniversarySelector.nextSelection(from: [], now: day(2026, 12, 7), calendar: calendar) == nil)
    }

    @Test func 快照新增字段向后兼容解码() throws {
        // 老快照（schema 1）没有 anniversary_date_iso，解码为 nil 不崩。
        let legacy = "{\"schema_version\":1,\"paired\":true,\"updated_at\":\"2026-01-01T00:00:00Z\"}"
        let old = WidgetSnapshot.decode(from: Data(legacy.utf8))
        #expect(old?.anniversaryDateISO == nil)
        #expect(old?.paired == true)
        // 新快照带标题 + ISO 日期，编码/解码往返；只承载显示字段。
        let value = WidgetSnapshot(
            paired: true,
            anniversaryTitle: "相识纪念日",
            anniversaryDateISO: "2020-12-07",
            updatedAt: Date(timeIntervalSince1970: 1_767_225_600)
        )
        let data = try #require(value.encoded())
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"anniversary_date_iso\""))
        #expect(json.contains("\"anniversary_title\""))
        let restored = try #require(WidgetSnapshot.decode(from: data))
        #expect(restored.anniversaryDateISO == "2020-12-07")
        #expect(restored.anniversaryTitle == "相识纪念日")
    }
}
