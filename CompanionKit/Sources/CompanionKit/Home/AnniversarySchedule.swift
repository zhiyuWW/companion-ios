import Foundation

/// 纪念日「每年同月日」倒数的展示口径（纯逻辑，R4）。
///
/// 复用 `AnniversaryCountdownMath`（上游 PresencePulsePill.kt:84-128 的 computeDaysUntil /
/// safeDateForYear）：每年同月日取下一次发生；2/29 在非闰年回落到 2/28；非法日期返回 nil。
/// 不做农历、不做复杂重复规则（上游同一口径）。
public enum AnniversarySchedule {
    /// 距离下一次同月日的自然日数；日期非法返回 nil（下限 0）。
    public static func daysUntil(
        targetDateISO: String,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> Int? {
        AnniversaryCountdownMath.computeDaysUntil(targetDateISO: targetDateISO, today: today, calendar: calendar)
    }

    /// 倒数文案：就是今天 / 还有 N 天；日期非法返回 nil（调用方给中性空态，不伪造数字）。
    public static func countdownText(
        targetDateISO: String,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        guard let days = daysUntil(targetDateISO: targetDateISO, today: today, calendar: calendar) else { return nil }
        return days == 0 ? "就是今天" : "还有 \(days) 天"
    }

    /// 一行展示：「标题 · 还有 N 天」；空标题/非法日期返回 nil（整行不渲染）。
    public static func displayLine(
        title: String,
        targetDateISO: String,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let text = countdownText(targetDateISO: targetDateISO, today: today, calendar: calendar) else {
            return nil
        }
        return "\(trimmed) · \(text)"
    }

    /// 最近的一条（天数最小；并列取 id 小者，不静默丢行）；无有效日期返回 nil。
    public static func next(
        from items: [Anniversary],
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> Anniversary? {
        items.compactMap { item -> (item: Anniversary, days: Int)? in
            guard let days = daysUntil(targetDateISO: item.targetDateISO, today: today, calendar: calendar) else {
                return nil
            }
            return (item, days)
        }
        .min { lhs, rhs in
            if lhs.days != rhs.days { return lhs.days < rhs.days }
            return lhs.item.id < rhs.item.id
        }?
        .item
    }
}
