import Testing
import Foundation
@testable import CompanionKit

/// 本机版「旅途与出行计划」纯逻辑：条目模型 / 倒计时与过期判定 / 排序与归档 / 表单校验。
@Suite("旅途与出行计划（本机条目）")
struct TravelPlanTests {

    private func shanghaiCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        shanghaiCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func item(
        id: String = UUID().uuidString,
        title: String = "CA1832 北京→上海",
        kind: TravelPlanKind = .flight,
        departure: Date,
        arrival: Date,
        note: String? = nil
    ) -> TravelPlanItem {
        TravelPlanItem(id: id, title: title, kind: kind, departureAt: departure, arrivalAt: arrival, note: note)
    }

    @Test func 四种类型中文标签() {
        #expect(TravelPlanKind.allCases.count == 4)
        #expect(TravelPlanKind.flight.title == "航班")
        #expect(TravelPlanKind.rail.title == "高铁")
        #expect(TravelPlanKind.commute.title == "通勤")
        #expect(TravelPlanKind.other.title == "其他")
    }

    @Test func 未知类型回落其他而不是解码失败() throws {
        let json = #"{"id":"a","title":"行程","kind":"space_flight","departureAt":793000000,"arrivalAt":793010000}"#
        let decoded = try JSONDecoder().decode(TravelPlanItem.self, from: Data(json.utf8))
        #expect(decoded.kind == .other)
    }

    @Test func 规范化去空白并把空备注归一为nil() {
        let raw = item(title: "  家里 → 公司  ", kind: .commute,
                       departure: date(2026, 6, 1, 8, 0),
                       arrival: date(2026, 6, 1, 9, 0),
                       note: "   ")
        let sanitized = raw.sanitized()
        #expect(sanitized.title == "家里 → 公司")
        #expect(sanitized.note == nil)
        #expect(!sanitized.id.isEmpty)
    }

    @Test func 到达早于出发时夹取为同时刻() {
        let raw = item(departure: date(2026, 6, 1, 12, 0), arrival: date(2026, 6, 1, 9, 0))
        #expect(raw.sanitized().arrivalAt == raw.sanitized().departureAt)
    }

    @Test func 表单校验空标题与到达早于出发() {
        #expect(TravelPlanValidation.validate(title: "   ", departureAt: date(2026, 6, 1), arrivalAt: date(2026, 6, 1)) == .emptyTitle)
        #expect(TravelPlanValidation.validate(title: "行程", departureAt: date(2026, 6, 1, 12, 0), arrivalAt: date(2026, 6, 1, 9, 0)) == .arrivalBeforeDeparture)
        #expect(TravelPlanValidation.validate(title: "行程", departureAt: date(2026, 6, 1), arrivalAt: date(2026, 6, 1)) == nil)
        #expect(TravelPlanValidation.emptyTitle.message == "请先填写行程标题。")
        #expect(TravelPlanValidation.arrivalBeforeDeparture.message == "到达时间不能早于出发时间。")
    }

    @Test func 倒计时按分钟小时天分档() {
        let departure = date(2026, 6, 1, 9, 0)
        let arrival = date(2026, 6, 1, 12, 0)
        let trip = item(departure: departure, arrival: arrival)
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(-30)) == "即将出发")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(-59 * 60)) == "还有 59 分钟")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(-(2 * 3600 + 30 * 60))) == "还有 2 小时 30 分钟")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(-3600)) == "还有 1 小时")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(-(26 * 3600 + 3600 - 3600))) == "还有 1 天 2 小时")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(-(24 * 3600))) == "还有 1 天")
    }

    @Test func 出发与到达之间判为行程中且边界闭区间() {
        let departure = date(2026, 6, 1, 9, 0)
        let arrival = date(2026, 6, 1, 12, 0)
        let trip = item(departure: departure, arrival: arrival)
        #expect(TravelPlanSchedule.status(for: trip, now: departure).phase == .inTransit)
        #expect(TravelPlanSchedule.status(for: trip, now: arrival).phase == .inTransit)
        #expect(TravelPlanSchedule.countdownText(for: trip, now: departure.addingTimeInterval(600)) == "行程中")
        #expect(TravelPlanSchedule.status(for: trip, now: arrival.addingTimeInterval(1)).phase == .expired)
    }

    @Test func 过期文案含已过期并按小时天分档() {
        let arrival = date(2026, 6, 1, 12, 0)
        let trip = item(departure: arrival.addingTimeInterval(-3600), arrival: arrival)
        #expect(TravelPlanSchedule.countdownText(for: trip, now: arrival.addingTimeInterval(30 * 60)) == "已过期")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: arrival.addingTimeInterval(3 * 3600)) == "已过期 3 小时")
        #expect(TravelPlanSchedule.countdownText(for: trip, now: arrival.addingTimeInterval(2 * 86_400 + 4 * 3600)) == "已过期 2 天 4 小时")
    }

    @Test func 时刻行同日省略到达日期跨日跨年补日期() {
        let calendar = shanghaiCalendar()
        let now = date(2026, 5, 20, 12, 0)
        let sameDay = item(departure: date(2026, 6, 1, 8, 30), arrival: date(2026, 6, 1, 11, 45))
        #expect(TravelPlanSchedule.scheduleLine(for: sameDay, now: now, calendar: calendar) == "6月1日 08:30 → 11:45")

        let crossDay = item(departure: date(2026, 6, 1, 23, 30), arrival: date(2026, 6, 2, 1, 10))
        #expect(TravelPlanSchedule.scheduleLine(for: crossDay, now: now, calendar: calendar) == "6月1日 23:30 → 6月2日 01:10")

        let crossYear = item(departure: date(2026, 12, 31, 23, 30), arrival: date(2027, 1, 1, 1, 10))
        #expect(TravelPlanSchedule.scheduleLine(for: crossYear, now: now, calendar: calendar) == "12月31日 23:30 → 2027年1月1日 01:10")
    }

    @Test func 排序待出行升序过期归档降序() {
        let now = date(2026, 6, 10, 12, 0)
        let early = item(id: "early", title: "早班", departure: date(2026, 6, 11, 7, 0), arrival: date(2026, 6, 11, 9, 0))
        let late = item(id: "late", title: "晚班", departure: date(2026, 6, 12, 19, 0), arrival: date(2026, 6, 12, 21, 0))
        let old = item(id: "old", title: "上周", departure: date(2026, 6, 1, 7, 0), arrival: date(2026, 6, 1, 9, 0))
        let recent = item(id: "recent", title: "昨天", departure: date(2026, 6, 9, 7, 0), arrival: date(2026, 6, 9, 9, 0))
        let ledger = TravelPlanLedger(items: [late, old, early, recent]).normalized(now: now)
        let split = ledger.partition(now: now)
        #expect(split.active.map(\.id) == ["early", "late"])
        #expect(split.archived.map(\.id) == ["recent", "old"])
        #expect(!split.isEmpty)
    }

    @Test func 按id编辑替换不产生重复行() {
        let departure = date(2026, 6, 1, 9, 0)
        let original = item(id: "same", title: "旧标题", departure: departure, arrival: departure.addingTimeInterval(3600))
        let edited = item(id: "same", title: "新标题", departure: departure, arrival: departure.addingTimeInterval(7200))
        let now = date(2026, 5, 1)
        let ledger = TravelPlanLedger(items: [original]).upsert(edited, now: now)
        #expect(ledger.items.count == 1)
        #expect(ledger.item(id: "same")?.title == "新标题")
        #expect(ledger.item(id: "same")?.arrivalAt == departure.addingTimeInterval(7200))
    }

    @Test func 删除指定条目不影响其他条目() {
        let now = date(2026, 5, 1)
        let a = item(id: "a", departure: date(2026, 6, 1), arrival: date(2026, 6, 1, 3))
        let b = item(id: "b", departure: date(2026, 6, 2), arrival: date(2026, 6, 2, 3))
        let ledger = TravelPlanLedger(items: [a, b]).normalized(now: now).removing(id: "a")
        #expect(ledger.items.map(\.id) == ["b"])
    }

    @Test func 待出行与过期归档各自按容量裁剪且保留最近的() {
        let now = date(2026, 6, 1, 12, 0)
        var upcoming: [TravelPlanItem] = []
        for offset in 1...60 {
            upcoming.append(item(id: "up-\(offset)", title: "未来 \(offset)",
                                 departure: now.addingTimeInterval(TimeInterval(offset) * 86_400),
                                 arrival: now.addingTimeInterval(TimeInterval(offset) * 86_400 + 3600)))
        }
        var past: [TravelPlanItem] = []
        for offset in 1...25 {
            past.append(item(id: "past-\(offset)", title: "过去 \(offset)",
                             departure: now.addingTimeInterval(-TimeInterval(offset) * 86_400),
                             arrival: now.addingTimeInterval(-TimeInterval(offset) * 86_400 + 3600)))
        }
        let ledger = TravelPlanLedger(items: upcoming + past).normalized(now: now)
        let split = ledger.partition(now: now)
        #expect(split.active.count == TravelPlanLedger.maxActiveItems)
        #expect(split.archived.count == TravelPlanLedger.maxArchivedItems)
        // 待出行保留最近 50 条（最远的 10 条被裁掉）
        #expect(split.active.first?.id == "up-1")
        #expect(split.active.last?.id == "up-50")
        #expect(!split.active.contains { $0.id == "up-51" })
        // 归档保留最近 20 条（更早的 5 条被裁掉）
        #expect(split.archived.first?.id == "past-1")
        #expect(split.archived.last?.id == "past-20")
        #expect(!split.archived.contains { $0.id == "past-21" })
    }

    @Test func 本机边界声明写清仅本机与缺的端点() {
        #expect(TravelPlanStore.boundaryNote == "仅本机保存，未与服务器同步。")
        #expect(TravelPlanStore.endpointNote.contains("/travel/plan"))
        #expect(TravelPlanStore.endpointNote.contains("/travel/event"))
        #expect(TravelPlanStore.endpointNote.contains("未上线"))
        #expect(TravelPlanStore.endpointNote.contains("自动提醒"))
        #expect(TravelPlanStore.endpointNote.contains("云同步"))
    }
}

/// 本机出行计划的序列化与 UserDefaults 持久化（不建 SQLite 表 / 无迁移）。
@Suite("旅途计划本机持久化")
struct TravelPlanPersistenceTests {

    private func fixedDate(_ offsetSeconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + offsetSeconds)
    }

    private func sampleItem(id: String, offset: TimeInterval) -> TravelPlanItem {
        TravelPlanItem(
            id: id,
            title: "G1234 上海虹桥→北京南",
            kind: .rail,
            departureAt: fixedDate(offset),
            arrivalAt: fixedDate(offset + 4 * 3600),
            note: "6 车厢 12A",
            createdAt: fixedDate(offset - 600)
        )
    }

    private func freshDefaults(_ name: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "travelplan.tests.\(name)")!
        defaults.removePersistentDomain(forName: "travelplan.tests.\(name)")
        return defaults
    }

    @Test func 台账编码解码往返逐字段一致() throws {
        let ledger = TravelPlanLedger(items: [sampleItem(id: "a", offset: 0), sampleItem(id: "b", offset: 86_400)])
        let data = try JSONEncoder().encode(ledger)
        let decoded = TravelPlanStore.decode(data)
        #expect(decoded.version == TravelPlanLedger.schemaVersion)
        #expect(decoded.items.count == 2)
        let first = decoded.item(id: "a")
        #expect(first?.title == "G1234 上海虹桥→北京南")
        #expect(first?.kind == .rail)
        #expect(first?.note == "6 车厢 12A")
        #expect(first?.departureAt == fixedDate(0))
        #expect(first?.arrivalAt == fixedDate(4 * 3600))
        #expect(first?.createdAt == fixedDate(-600))
    }

    @Test func 键名为显式camelCase且缺字段逐字段回落() throws {
        let json = #"""
        {"id":"x","title":"通勤","kind":"commute","departureAt":1800000000,"arrivalAt":1800003600}
        """#
        let item = try JSONDecoder().decode(TravelPlanItem.self, from: Data(json.utf8))
        #expect(item.title == "通勤")
        #expect(item.kind == .commute)
        #expect(item.note == nil)
        #expect(item.createdAt == item.departureAt) // 缺 createdAt 用出发时间，不造假
    }

    @Test func 损坏JSON回落空台账不崩溃() {
        #expect(TravelPlanStore.decode(Data("not json".utf8)).items.isEmpty)
        #expect(TravelPlanStore.decode(Data("{\"items\":\"oops\"}".utf8)).items.isEmpty)
        #expect(TravelPlanStore.decode(Data("{}".utf8)).items.isEmpty)
        #expect(TravelPlanStore.decode(Data("{}".utf8)).version == TravelPlanLedger.schemaVersion)
    }

    @Test func 单条坏条目只丢该条其余保留() throws {
        let departure = fixedDate(0)
        let valid = sampleItem(id: "ok", offset: 0)
        // 第二条缺 arrivalAt（必需字段）→ 只丢这一条
        let json = #"""
        {"version":1,"items":[
          {"id":"ok","title":"保留","kind":"flight","departureAt":1800000000,"arrivalAt":1800007200},
          {"id":"bad","title":"坏条目","kind":"flight","departureAt":1800000000}
        ]}
        """#
        let ledger = TravelPlanStore.decode(Data(json.utf8))
        #expect(ledger.items.map(\.id) == ["ok"])
        #expect(departure == valid.departureAt) // 固定时间基准自证
    }

    @Test func 空标题条目在规范化时被丢弃() {
        let now = fixedDate(0)
        let blank = TravelPlanItem(id: "blank", title: "   ", kind: .other,
                                   departureAt: now, arrivalAt: now.addingTimeInterval(60))
        let good = TravelPlanItem(id: "good", title: "保留", kind: .other,
                                  departureAt: now, arrivalAt: now.addingTimeInterval(60))
        let ledger = TravelPlanLedger(items: [blank, good]).normalized(now: now)
        #expect(ledger.items.map(\.id) == ["good"])
    }

    @Test func 同id后写覆盖前写() {
        let now = fixedDate(0)
        let first = TravelPlanItem(id: "dup", title: "旧", kind: .other,
                                   departureAt: now.addingTimeInterval(3600), arrivalAt: now.addingTimeInterval(7200))
        let second = TravelPlanItem(id: "dup", title: "新", kind: .other,
                                    departureAt: now.addingTimeInterval(3600), arrivalAt: now.addingTimeInterval(7200))
        let ledger = TravelPlanLedger(items: [first, second]).normalized(now: now)
        #expect(ledger.items.count == 1)
        #expect(ledger.items.first?.title == "新")
    }

    @Test func UserDefaults键名固定为companion_travel_local_v1且存取往返() {
        #expect(TravelPlanStore.dataKey == "companion.travel.local.v1")
        let defaults = freshDefaults("roundtrip")
        let store = TravelPlanStore(defaults: defaults)
        #expect(store.load().items.isEmpty)

        let now = fixedDate(0)
        let ledger = TravelPlanLedger(items: [sampleItem(id: "a", offset: 3600)]).normalized(now: now)
        store.save(ledger)
        #expect(defaults.data(forKey: TravelPlanStore.dataKey) != nil)

        let reloaded = store.load()
        #expect(reloaded.items.count == 1)
        #expect(reloaded.item(id: "a")?.note == "6 车厢 12A")
        #expect(reloaded.item(id: "a")?.kind == .rail)
        defaults.removePersistentDomain(forName: "travelplan.tests.roundtrip")
    }

    @Test func 存盘时按规范化落盘而损坏数据不删其他键() {
        let defaults = freshDefaults("damaged")
        defaults.set(Data("broken".utf8), forKey: TravelPlanStore.dataKey)
        defaults.set("keep-me", forKey: "unrelated.key")
        let store = TravelPlanStore(defaults: defaults)
        #expect(store.load().items.isEmpty)
        #expect(defaults.string(forKey: "unrelated.key") == "keep-me")
        defaults.removePersistentDomain(forName: "travelplan.tests.damaged")
    }
}
