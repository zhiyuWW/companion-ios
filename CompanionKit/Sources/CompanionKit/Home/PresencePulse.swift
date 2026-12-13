import Foundation

// 上游取证（D8，R8 只读 /tmp/companion_android）：
// - 倒计时算法与文案：feature/home/PresencePulsePill.kt:84-128（computeDaysUntil / toCountdown：
//   每年同月日取下一次发生；2/29 非闰年落到 2/28；days=今天到下次的日历日差，下限 0；
//   当天文案「今天是『X』」，否则「距离『X』还有 N 天」；角标「就是今天」/「还有 N 天」）。
// - 药丸文案降级顺序：PresencePulsePill.kt:139-165（纪念日 → 未配对 → 正在听 → 节奏高亮 → 在线 → 安静时光）。
// - 呼吸动效：PresencePulsePill.kt:213-232（halo 1.0→1.6，tween 2200ms，FastOutSlowIn，RepeatMode.Reverse）。
// - 首页挂载：feature/home/HomeScreen.kt:886-913（纯陪伴模式显示 PresencePulsePill，点开纪念日面板）。
// - 纯本地无网络：输入只有纪念日记录与当前时间。

/// 一条纪念日记录（上游 AnniversaryItem 的最小子集；iOS 暂无本地存储）。
public struct AnniversaryItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let emoji: String
    /// ISO 日期串 "YYYY-MM-DD"（上游 targetDateIso；每年自动循环倒数）。
    public let targetDateISO: String

    public init(id: String, title: String, emoji: String, targetDateISO: String) {
        self.id = id
        self.title = title
        self.emoji = emoji
        self.targetDateISO = targetDateISO
    }
}

/// 计算后的倒计时描述（上游 AnniversaryCountdown）。
public struct AnniversaryCountdown: Sendable, Equatable {
    public let item: AnniversaryItem
    public let daysUntil: Int
    public let isToday: Bool
    public let formattedPillText: String
    public let formattedBadgeText: String

    public init(item: AnniversaryItem, daysUntil: Int) {
        self.item = item
        self.daysUntil = daysUntil
        self.isToday = daysUntil == 0
        let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanTitle.isEmpty ? "重要纪念日" : cleanTitle
        let cleanEmoji = item.emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        let emoji = cleanEmoji.isEmpty ? "✨" : cleanEmoji
        self.formattedPillText = isToday
            ? "\(emoji) 今天是「\(title)」"
            : "\(emoji) 距离「\(title)」还有 \(daysUntil) 天"
        self.formattedBadgeText = isToday ? "就是今天" : "还有 \(daysUntil) 天"
    }
}

/// 纪念日倒数纯计算 + 药丸文案（上游 AnniversaryCountdownMath）。
public enum AnniversaryCountdownMath {

    /// 上游可选表情（PresencePulsePill.kt:90）。
    public static let emojiChoices: [String] = ["✨", "🌿", "🎂", "💐", "🌙", "🎵", "☕", "🎉"]

    /// ISO "YYYY-MM-DD" 校验（上游 isValidIsoDate）。
    public static func isValidISODate(_ raw: String) -> Bool {
        parseISODate(raw) != nil
    }

    /// 到下一次同月日的天数；非法日期返回 nil，下限 0。
    public static func computeDaysUntil(
        targetDateISO: String,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> Int? {
        guard let parts = parseISODate(targetDateISO) else { return nil }
        let todayComponents = calendar.dateComponents([.year, .month, .day], from: today)
        guard let todayYear = todayComponents.year,
              let todayStart = calendar.date(from: DateComponents(
                  year: todayYear,
                  month: todayComponents.month,
                  day: todayComponents.day
              )) else { return nil }
        guard var next = occurrence(year: todayYear, month: parts.month, day: parts.day, calendar: calendar) else {
            return nil
        }
        if next < todayStart {
            guard let following = occurrence(
                year: todayYear + 1,
                month: parts.month,
                day: parts.day,
                calendar: calendar
            ) else { return nil }
            next = following
        }
        let days = calendar.dateComponents([.day], from: todayStart, to: next).day ?? 0
        return max(0, days)
    }

    /// 单条记录 → 倒计时；日期非法返回 nil。
    public static func toCountdown(
        item: AnniversaryItem,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> AnniversaryCountdown? {
        guard let days = computeDaysUntil(targetDateISO: item.targetDateISO, today: today, calendar: calendar) else {
            return nil
        }
        return AnniversaryCountdown(item: item, daysUntil: days)
    }

    /// 最近一条（天数最小）。
    public static func resolveNearest(
        items: [AnniversaryItem],
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> AnniversaryCountdown? {
        items.compactMap { toCountdown(item: $0, today: today, calendar: calendar) }
            .min { $0.daysUntil < $1.daysUntil }
    }

    /// 药丸文案（降级顺序逐字对齐 PresencePulsePill.kt:139-165）。
    public static func formatPresencePillLabel(
        isPaired: Bool,
        isOnline: Bool,
        roleName: String,
        nearestAnniversary: AnniversaryCountdown?,
        nowPlayingTitle: String? = nil,
        rhythmHighlight: String? = nil
    ) -> String {
        if let nearestAnniversary { return nearestAnniversary.formattedPillText }
        if !isPaired { return "🌿 连上电脑端陪伴小屋，开启同频时光" }
        let trackTitle = nowPlayingTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trackTitle.isEmpty { return "🎧 此刻同频 · 正在听《\(trackTitle)》" }
        let highlight = rhythmHighlight?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !highlight.isEmpty { return highlight }
        let cleanRole = roleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = cleanRole.isEmpty ? "伙伴" : cleanRole
        return isOnline
            ? "✨ 此刻同频在线 · 点此记下纪念日"
            : "🌿 和\(role)的安静时光 · 记下纪念日"
    }

    /// 解析 "YYYY-MM-DD" 为月日；非法（非数字/越界/不存在的日期）返回 nil。
    static func parseISODate(_ raw: String) -> (month: Int, day: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year > 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        let gregorian = Calendar(identifier: .gregorian)
        guard let date = gregorian.date(from: components) else { return nil }
        let resolved = gregorian.dateComponents([.year, .month, .day], from: date)
        guard resolved.year == year, resolved.month == month, resolved.day == day else { return nil }
        return (month, day)
    }

    /// 同月日在指定年份的日期；2/29 遇非闰年回落到 2/28（上游 safeDateForYear）。
    static func occurrence(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard month == 2, day == 29 else {
            return calendar.date(from: components)
        }
        if let date = calendar.date(from: components),
           calendar.component(.month, from: date) == 2,
           calendar.component(.day, from: date) == 29 {
            return date
        }
        components.day = 28
        return calendar.date(from: components)
    }
}

/// 呼吸动效常量（PresencePulsePill.kt:213-232）。
public enum PresencePulseMotion {
    public static let breathDurationMilliseconds = 2200
    public static let haloInitialScale = 1.0
    public static let haloTargetScale = 1.6
}
