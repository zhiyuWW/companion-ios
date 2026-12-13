import Testing
import Foundation
@testable import CompanionKit

@Suite("小组件共享快照（WidgetSnapshot / ADR-0005）")
struct WidgetSnapshotTests {
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func sample(now: Date = Date(timeIntervalSince1970: 0)) -> WidgetSnapshot {
        WidgetSnapshot(
            paired: true,
            deviceName: "iPhone",
            placeName: "图书馆",
            anniversaryTitle: "在一起",
            anniversaryDate: now.addingTimeInterval(86_400 * 3),
            updatedAt: now
        )
    }

    @Test("快照 JSON 字段逐字 snake_case（R6，不依赖 convertFromSnakeCase）")
    func snakeCaseKeys() {
        let data = sample().encoded()
        #expect(data != nil)
        let json = String(decoding: data ?? Data(), as: UTF8.self)
        for key in ["\"schema_version\"", "\"device_name\"", "\"place_name\"",
                    "\"anniversary_title\"", "\"anniversary_date\"", "\"updated_at\"", "\"paired\""] {
            #expect(json.contains(key))
        }
        #expect(!json.contains("schemaVersion"))
        #expect(!json.contains("deviceName"))
    }

    @Test("encode → decode 往返字段一致")
    func roundTrip() {
        let original = sample()
        guard let decoded = original.encoded().flatMap(WidgetSnapshot.decode(from:)) else {
            Issue.record("往返解码失败")
            return
        }
        #expect(decoded == original)
    }

    @Test("损坏 JSON 解码为 nil，不返回半截快照")
    func corruptDataReturnsNil() {
        #expect(WidgetSnapshot.decode(from: Data("{\"schema_version\": 1, ".utf8)) == nil)
        #expect(WidgetSnapshot.decode(from: Data()) == nil)
    }

    @Test("schema_version 不符解码为 nil（宁可空态不猜字段）")
    func versionMismatchReturnsNil() {
        let stale = WidgetSnapshot(schema: WidgetSnapshot.schemaVersion + 1, paired: true,
                                   deviceName: nil, placeName: nil, anniversaryTitle: nil,
                                   anniversaryDate: nil, updatedAt: Date(timeIntervalSince1970: 0))
        guard let data = stale.encoded() else {
            Issue.record("编码失败")
            return
        }
        #expect(WidgetSnapshot.decode(from: data) == nil)
    }

    @Test("相对日：今天 / 昨天 / N 天前 / N 天后（自然日，跨月）")
    func relativeDay() {
        let calendar = utcCalendar()
        let now = date(2026, 3, 1, calendar: calendar)
        #expect(WidgetSnapshotFormatter.relativeDay(date(2026, 3, 1, calendar: calendar), now: now, calendar: calendar) == "今天")
        #expect(WidgetSnapshotFormatter.relativeDay(date(2026, 2, 28, calendar: calendar), now: now, calendar: calendar) == "昨天")
        #expect(WidgetSnapshotFormatter.relativeDay(date(2026, 2, 25, calendar: calendar), now: now, calendar: calendar) == "4 天前")
        #expect(WidgetSnapshotFormatter.relativeDay(date(2026, 3, 4, calendar: calendar), now: now, calendar: calendar) == "3 天后")
    }

    @Test("纪念日倒计时：就是今天 / 还有 N 天 / 已过 N 天")
    func countdown() {
        let calendar = utcCalendar()
        let now = date(2026, 3, 1, calendar: calendar)
        #expect(WidgetSnapshotFormatter.countdown(to: now, now: now, calendar: calendar) == "就是今天")
        #expect(WidgetSnapshotFormatter.countdown(to: date(2026, 3, 11, calendar: calendar), now: now, calendar: calendar) == "还有 10 天")
        #expect(WidgetSnapshotFormatter.countdown(to: date(2026, 2, 19, calendar: calendar), now: now, calendar: calendar) == "已过 10 天")
    }

    @Test("地点名：空白与 nil 都回落中性文案，不编造地点")
    func placeName() {
        #expect(WidgetSnapshotFormatter.placeLine("  图书馆 ") == "图书馆")
        #expect(WidgetSnapshotFormatter.placeLine(nil) == WidgetSnapshotFormatter.unknownPlaceText)
        #expect(WidgetSnapshotFormatter.placeLine("   ") == WidgetSnapshotFormatter.unknownPlaceText)
    }

    @Test("空快照 → 中性空态；未配对不冒充已配对")
    func emptyAndUnpaired() {
        let calendar = utcCalendar()
        #expect(WidgetSnapshotFormatter.headline(for: nil) == "还没有可展示的内容")
        let unpaired = WidgetSnapshot(paired: false, updatedAt: date(2026, 3, 1, calendar: calendar))
        #expect(WidgetSnapshotFormatter.headline(for: unpaired) == "还没有配对")
    }

    @Test("已配对快照 → 主文案含已配对/设备名/最近更新；常量与默认值不漂移")
    func pairedHeadlineAndConstants() {
        let calendar = utcCalendar()
        let now = date(2026, 3, 1, calendar: calendar)
        let snapshot = WidgetSnapshot(paired: true, deviceName: "iPhone",
                                      updatedAt: date(2026, 2, 28, calendar: calendar))
        let headline = WidgetSnapshotFormatter.headline(for: snapshot, now: now, calendar: calendar)
        #expect(headline == "已配对 · iPhone · 最近更新 昨天")
        #expect(WidgetSnapshot.appGroupID == "group.com.companion.space")
        #expect(WidgetSnapshot.defaultsKey == "companion.widget.snapshot.v1")
        #expect(WidgetSnapshot.schemaVersion == 1)
        #expect(WidgetSnapshot.emptyStateText == "还没有可展示的内容")
        #expect(WidgetSnapshot(paired: true, updatedAt: now).schema == WidgetSnapshot.schemaVersion)
    }

    @Test("常用地点 → place_name：取 updated_at 最新一条；并列取 id 大者；空/空白名跳过；无数据 nil")
    func mostRecentPlaceName() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        func place(id: Int64, name: String, updatedAt: Date) -> SavedPlace {
            SavedPlace(id: id, name: name, latitude: 31.2, longitude: 121.5, updatedAt: updatedAt)
        }
        let places = [
            place(id: 1, name: "图书馆", updatedAt: base),
            place(id: 3, name: " 公司 ", updatedAt: base.addingTimeInterval(60)),
            place(id: 2, name: "家", updatedAt: base.addingTimeInterval(-60)),
            // 最“新”但名称为空白：不得当成可展示地点。
            place(id: 9, name: "   ", updatedAt: base.addingTimeInterval(600)),
        ]
        #expect(WidgetPlaceSelector.mostRecentPlaceName(from: places) == "公司")
        // updatedAt 并列时取 id 大者（后落库的行），结果确定、不依赖输入顺序。
        let tied = [place(id: 8, name: "新", updatedAt: base), place(id: 4, name: "旧", updatedAt: base)]
        #expect(WidgetPlaceSelector.mostRecentPlaceName(from: tied) == "新")
        #expect(WidgetPlaceSelector.mostRecentPlaceName(from: tied.reversed()) == "新")
        // 无数据 / 只有空白名 → nil（写 null，不编造）。
        #expect(WidgetPlaceSelector.mostRecentPlaceName(from: []) == nil)
        #expect(WidgetPlaceSelector.mostRecentPlaceName(from: [place(id: 1, name: " ", updatedAt: base)]) == nil)
    }

    @Test("点按深链单一真源：companion://home 常量可被 DeepLinkRouter 解析成 .home")
    func widgetDeepLinkUsesSingleHomeLiteral() {
        #expect(WidgetDeepLink.homeURLString == "companion://home")
        #expect(WidgetDeepLink.homeURL == URL(string: "companion://home"))
        // 主机名与通知目标同一字面量，且小组件 URL 自己能被路由器解析（闭环，不靠约定）。
        #expect(DeepLinkRouter.homeHost == CompanionNotificationTarget.home.rawValue)
        #expect(DeepLinkRouter.route(forURLString: WidgetDeepLink.homeURLString) == .home)
        #expect(DeepLinkRouter.route(for: URL(string: WidgetDeepLink.homeURLString)!) == .home)
    }

    @Test("纪念日本机无记录时用中性「本机无记录」，不冒充已同步/不造假日期")
    func unwiredAnniversaryIsHonest() {
        #expect(WidgetSnapshotFormatter.unwiredAnniversaryText == "纪念日 · 本机无记录")
        #expect(!WidgetSnapshotFormatter.unwiredAnniversaryText.contains("已同步"))
        #expect(WidgetSnapshotFormatter.anniversaryLine(
            title: nil, date: nil, now: Date(timeIntervalSince1970: 0)) == nil)
        // 有标题但无日期同样整行不渲染（沿用既有语义）。
        #expect(WidgetSnapshotFormatter.anniversaryLine(
            title: "在一起", date: nil, now: Date(timeIntervalSince1970: 0)) == nil)
    }

    @Test("place_name 只含地点名：快照 JSON 不含经纬度/令牌类键（不泄漏坐标）")
    func placeNameDoesNotLeakCoordinates() {
        let snapshot = WidgetSnapshot(
            paired: true,
            placeName: "公司",
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        guard let data = snapshot.encoded() else {
            Issue.record("编码失败")
            return
        }
        let json = String(decoding: data, as: UTF8.self)
        for key in ["\"latitude\"", "\"longitude\"", "\"coord_system\"", "\"aliases\"",
                    "\"access_token\"", "\"umo\"", "\"device_id\""] {
            #expect(!json.contains(key))
        }
        #expect(json.contains("\"place_name\":\"公司\""))
    }
}
