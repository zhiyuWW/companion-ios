import Testing
import Foundation
@testable import CompanionKit

@Suite("临场脉冲 A8")
struct PresencePulseTests {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    @Test func 当天倒数为零() {
        let item = AnniversaryItem(id: "a", title: "相识纪念日", emoji: "🌿", targetDateISO: "2020-12-07")
        let countdown = AnniversaryCountdownMath.toCountdown(item: item, today: date(2026, 12, 7), calendar: calendar)
        #expect(countdown?.daysUntil == 0)
        #expect(countdown?.isToday == true)
        #expect(countdown?.formattedPillText == "🌿 今天是「相识纪念日」")
        #expect(countdown?.formattedBadgeText == "就是今天")
    }

    @Test func 未来与已过去都取下一次同月日() {
        let future = AnniversaryItem(id: "f", title: "生日", emoji: "🎂", targetDateISO: "1998-12-20")
        #expect(AnniversaryCountdownMath.computeDaysUntil(targetDateISO: future.targetDateISO,
            today: date(2026, 12, 7), calendar: calendar) == 13)
        let past = AnniversaryItem(id: "p", title: "生日", emoji: "🎂", targetDateISO: "1998-12-01")
        let countdown = AnniversaryCountdownMath.toCountdown(item: past, today: date(2026, 12, 7), calendar: calendar)
        #expect(countdown?.daysUntil == 359)
        #expect(countdown?.formattedPillText == "🎂 距离「生日」还有 359 天")
        #expect(countdown?.formattedBadgeText == "还有 359 天")
    }

    @Test func 闰日非闰年按二月二十八日() {
        let item = AnniversaryItem(id: "l", title: "闰日", emoji: "✨", targetDateISO: "2024-02-29")
        #expect(AnniversaryCountdownMath.computeDaysUntil(targetDateISO: item.targetDateISO,
            today: date(2027, 2, 27), calendar: calendar) == 1)
        #expect(AnniversaryCountdownMath.computeDaysUntil(targetDateISO: item.targetDateISO,
            today: date(2028, 2, 27), calendar: calendar) == 2)
    }

    @Test func 非法日期不产生倒计时() {
        for raw in ["", "2024-13-01", "2024-02-30", "abc", "2024/12/07", "2024-12"] {
            #expect(!AnniversaryCountdownMath.isValidISODate(raw))
            #expect(AnniversaryCountdownMath.computeDaysUntil(targetDateISO: raw,
                today: date(2026, 12, 7), calendar: calendar) == nil)
        }
        #expect(AnniversaryCountdownMath.isValidISODate(" 2024-12-07 "))
    }

    @Test func 最近一条按天数最小() {
        let items = [
            AnniversaryItem(id: "1", title: "A", emoji: "✨", targetDateISO: "2000-12-20"),
            AnniversaryItem(id: "2", title: "B", emoji: "🌿", targetDateISO: "2000-12-08"),
            AnniversaryItem(id: "3", title: "C", emoji: "🎂", targetDateISO: "2000-12-01"),
        ]
        let nearest = AnniversaryCountdownMath.resolveNearest(items: items, today: date(2026, 12, 7), calendar: calendar)
        #expect(nearest?.item.id == "2")
        #expect(nearest?.daysUntil == 1)
        #expect(AnniversaryCountdownMath.resolveNearest(items: [], today: date(2026, 12, 7), calendar: calendar) == nil)
    }

    @Test func 空标题与空表情回落() {
        let item = AnniversaryItem(id: "x", title: " ", emoji: "", targetDateISO: "2020-12-07")
        let countdown = AnniversaryCountdownMath.toCountdown(item: item, today: date(2026, 12, 7), calendar: calendar)
        #expect(countdown?.formattedPillText == "✨ 今天是「重要纪念日」")
    }

    @Test func 药丸文案降级顺序() {
        let nearest = AnniversaryCountdownMath.toCountdown(
            item: AnniversaryItem(id: "a", title: "相识", emoji: "🌿", targetDateISO: "2020-12-07"),
            today: date(2026, 12, 7), calendar: calendar
        )
        #expect(AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: true, isOnline: true, roleName: "小满",
            nearestAnniversary: nearest, nowPlayingTitle: "夜航", rhythmHighlight: "🎧"
        ) == "🌿 今天是「相识」")
        #expect(AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: false, isOnline: false, roleName: "小满", nearestAnniversary: nil
        ) == "🌿 连上电脑端陪伴小屋，开启同频时光")
        #expect(AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: true, isOnline: true, roleName: "小满",
            nearestAnniversary: nil, nowPlayingTitle: "夜航"
        ) == "🎧 此刻同频 · 正在听《夜航》")
        #expect(AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: true, isOnline: true, roleName: "小满",
            nearestAnniversary: nil, rhythmHighlight: "🏠 已连上家里的 Wi-Fi"
        ) == "🏠 已连上家里的 Wi-Fi")
        #expect(AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: true, isOnline: true, roleName: "小满", nearestAnniversary: nil
        ) == "✨ 此刻同频在线 · 点此记下纪念日")
        #expect(AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: true, isOnline: false, roleName: " ", nearestAnniversary: nil
        ) == "🌿 和伙伴的安静时光 · 记下纪念日")
    }

    @Test func 呼吸常量对齐上游() {
        #expect(PresencePulseMotion.breathDurationMilliseconds == 2200)
        #expect(PresencePulseMotion.haloInitialScale == 1.0)
        #expect(PresencePulseMotion.haloTargetScale == 1.6)
        #expect(AnniversaryCountdownMath.emojiChoices.count == 8)
    }
}
