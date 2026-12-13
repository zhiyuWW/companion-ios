import ActivityKit
import AppIntents
import WidgetKit
import SwiftUI
import CompanionKit

/// 小组件入口（ADR-0005 + ADR-0004 §11）：
/// 全新 Apple HIG 纯浅色/深色光学玻璃小组件 + 灵动岛实时活动 + iOS 18 控制中心一键直达，零第三方 SDK。
@main
struct CompanionWidgetBundle: WidgetBundle {
    var body: some Widget {
        CompanionStatusWidget()
        CompanionDualCityWidget()
        CompanionAnniversaryWidget()
        if #available(iOS 16.2, *) {
            CompanionLiveActivityWidget()
        }
        if #available(iOS 18.0, *) {
            CompanionControlCenterWidget()
        }
    }
}

enum WidgetSnapshotReader {
    static func current() -> WidgetSnapshot? {
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.appGroupID),
              let data = defaults.data(forKey: WidgetSnapshot.defaultsKey) else { return nil }
        return WidgetSnapshot.decode(from: data)
    }
}

struct CompanionWidgetEntry: WidgetKit.TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct CompanionWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> CompanionWidgetEntry {
        CompanionWidgetEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (CompanionWidgetEntry) -> Void) {
        completion(CompanionWidgetEntry(date: Date(), snapshot: WidgetSnapshotReader.current()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CompanionWidgetEntry>) -> Void) {
        let now = Date()
        let entry = CompanionWidgetEntry(date: now, snapshot: WidgetSnapshotReader.current())
        // 省电友好：小组件每 30 分钟由系统合并刷新一次，主 App 写入 App Group 时即时 reloadTimelines
        let next = now.addingTimeInterval(30 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

/// 纯浅色 / 纯深色 Apple iOS 光学玻璃色板（对齐主应用 IOSApplePalette）。
private struct AppleWidgetTheme {
    let isDark: Bool

    var accent: Color { isDark ? Color(red: 0.04, green: 0.52, blue: 1.0) : Color(red: 0.0, green: 0.48, blue: 1.0) }
    var indigo: Color { isDark ? Color(red: 0.37, green: 0.36, blue: 0.90) : Color(red: 0.35, green: 0.34, blue: 0.84) }
    var cyan: Color { isDark ? Color(red: 0.39, green: 0.82, blue: 1.0) : Color(red: 0.20, green: 0.68, blue: 0.90) }
    var bgTop: Color { isDark ? Color(red: 0.06, green: 0.08, blue: 0.13) : Color(red: 0.97, green: 0.98, blue: 1.0) }
    var bgBottom: Color { isDark ? Color(red: 0.10, green: 0.14, blue: 0.22) : Color(red: 0.92, green: 0.95, blue: 0.99) }
    var tileFill: Color { isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.76) }
    var stroke: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.07) }
    var ink: Color { isDark ? Color(red: 0.96, green: 0.97, blue: 1.0) : Color(red: 0.05, green: 0.08, blue: 0.15) }
    var secondaryInk: Color { isDark ? Color(red: 0.64, green: 0.70, blue: 0.80) : Color(red: 0.34, green: 0.40, blue: 0.50) }

    var backgroundGradient: LinearGradient {
        LinearGradient(colors: [bgTop, bgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - 1. 陪伴在场与快捷直达小组件（主屏小/中/大 + 锁屏矩形/行内）

struct CompanionStatusWidget: Widget {
    let kind: String = "CompanionStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CompanionWidgetProvider()) { entry in
            CompanionWidgetView(entry: entry)
                .widgetURL(WidgetDeepLink.homeURL)
        }
        .configurationDisplayName("陪伴在场")
        .description("一屏查看伙伴动态、彼此地点与纪念日倒数，支持轻点直达。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

struct CompanionWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: CompanionWidgetEntry

    private var theme: AppleWidgetTheme { AppleWidgetTheme(isDark: colorScheme == .dark) }
    private var snapshot: WidgetSnapshot? { entry.snapshot }
    private var partnerName: String { snapshot?.companionName ?? "伙伴" }
    private var statusSummary: String {
        if let st = snapshot?.companionStatus?.trimmingCharacters(in: .whitespacesAndNewlines), !st.isEmpty {
            return st
        }
        guard let snapshot else { return "等待连接伙伴" }
        return snapshot.paired ? "随时都在你身边" : "点击完成配对"
    }

    private var anniversaryText: String {
        if let annual = WidgetSnapshotFormatter.annualAnniversaryLine(
            title: snapshot?.anniversaryTitle, targetDateISO: snapshot?.anniversaryDateISO, now: entry.date
        ) { return annual }
        return WidgetSnapshotFormatter.anniversaryLine(
            title: snapshot?.anniversaryTitle, date: snapshot?.anniversaryDate, now: entry.date
        ) ?? "记录属于彼此的日子"
    }

    private var placeLabel: String {
        if let p = snapshot?.placeName?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            return p
        }
        return snapshot?.userCity ?? "同频陪伴中"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("\(partnerName) · \(statusSummary)", systemImage: "sparkles")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.caption2.weight(.semibold))
                    Text(partnerName).font(.caption.weight(.bold)).lineLimit(1)
                }
                Text(statusSummary).font(.caption2).lineLimit(1)
                Text(anniversaryText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .containerBackground(.clear, for: .widget)
        default:
            homeBody
                .padding(family == .systemSmall ? 14 : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .containerBackground(for: .widget) {
                    ZStack {
                        theme.backgroundGradient
                        Circle()
                            .fill(theme.accent.opacity(theme.isDark ? 0.20 : 0.10))
                            .frame(width: 150, height: 150)
                            .offset(x: 65, y: -55)
                            .blur(radius: 18)
                    }
                }
        }
    }

    @ViewBuilder
    private var homeBody: some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    badgeDot
                    Text(partnerName)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }
                Text(statusSummary)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accent)
                    Text(placeLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.secondaryInk)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(theme.tileFill, in: Capsule())
            }

        case .systemLarge:
            VStack(alignment: .leading, spacing: 12) {
                headerBar
                Text(statusSummary)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)

                VStack(spacing: 8) {
                    infoTile(icon: "mappin.and.ellipse", tint: theme.accent, label: "当前位置", value: placeLabel)
                    infoTile(icon: "heart.fill", tint: .pink, label: "重要日子", value: anniversaryText)
                    if let city = snapshot?.companionCity, !city.isEmpty {
                        let weather = snapshot?.companionWeather ?? "晴朗"
                        infoTile(icon: "cloud.sun.fill", tint: theme.cyan, label: "\(partnerName)的城市", value: "\(city) · \(weather)")
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    actionChip(icon: "waveform.and.person.filled", title: "进入「与你」", tint: theme.accent)
                    actionChip(icon: "book.closed.fill", title: "手记与瞬间", tint: theme.indigo)
                }
            }

        default:
            // systemMedium：左信息右数据卡片，实用且极具现代感
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    headerBar
                    Text(statusSummary)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.and.person.filled")
                            .font(.caption2.weight(.bold))
                        Text("轻点进入「与你」")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(theme.accent, in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 8) {
                    compactMetric(icon: "mappin.and.ellipse", tint: theme.accent, label: "地点", value: placeLabel)
                    compactMetric(icon: "heart.fill", tint: .pink, label: "纪念日", value: anniversaryText)
                }
                .frame(width: 132)
            }
        }
    }

    private var badgeDot: some View {
        Circle()
            .fill(snapshot?.paired == true ? Color.green : Color.orange)
            .frame(width: 7, height: 7)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            badgeDot
            Text(partnerName)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(theme.ink)
            if let updated = snapshot?.updatedAt {
                Text("· \(WidgetSnapshotFormatter.relativeDay(updated, now: entry.date))")
                    .font(.caption2)
                    .foregroundStyle(theme.secondaryInk)
            }
            Spacer(minLength: 0)
        }
    }

    private func compactMetric(icon: String, tint: Color, label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.secondaryInk)
            }
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.tileFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(theme.stroke, lineWidth: 0.6))
    }

    private func infoTile(icon: String, tint: Color, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption2).foregroundStyle(theme.secondaryInk)
                Text(value).font(.footnote.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(theme.tileFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(theme.stroke, lineWidth: 0.6))
    }

    private func actionChip(icon: String, title: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.caption.weight(.semibold))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(theme.isDark ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 2. 双城气象与距离小组件

struct CompanionDualCityWidget: Widget {
    let kind: String = "CompanionDualCityWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CompanionWidgetProvider()) { entry in
            DualCityWidgetView(entry: entry)
                .widgetURL(WidgetDeepLink.homeURL)
        }
        .configurationDisplayName("双城晴雨")
        .description("实时对称呈现你与伙伴所在的城市、天气与距离。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct DualCityWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: CompanionWidgetEntry

    var body: some View {
        let theme = AppleWidgetTheme(isDark: colorScheme == .dark)
        let snap = entry.snapshot
        let partner = snap?.companionName ?? "伙伴"
        let partnerCity = snap?.companionCity ?? "同城陪伴"
        let weather = snap?.companionWeather ?? "晴朗"
        let userCity = snap?.userCity ?? snap?.placeName ?? "我的位置"
        let distText: String = {
            if let km = snap?.distanceKM, km.isFinite {
                return km < 1 ? String(format: "%.0f m", km * 1000) : String(format: "%.1f km", km)
            }
            return snap?.paired == true ? "同频在线" : "待配对"
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("双城晴雨", systemImage: "globe.asia.australia.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.accent)
                Spacer()
                Text(distText)
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(theme.indigo)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.indigo.opacity(theme.isDark ? 0.22 : 0.12), in: Capsule())
            }

            if family == .systemMedium {
                HStack(spacing: 10) {
                    cityCard(theme: theme, role: partner, city: partnerCity, detail: weather, symbol: "cloud.sun.fill", tint: theme.cyan)
                    cityCard(theme: theme, role: "我", city: userCity, detail: snap?.companionStatus ?? "此刻相伴", symbol: "location.fill", tint: theme.accent)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(partnerCity)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Text("\(partner) · \(weather)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "location.fill").font(.system(size: 10)).foregroundStyle(theme.secondaryInk)
                    Text(userCity).font(.caption2).foregroundStyle(theme.secondaryInk).lineLimit(1)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) { theme.backgroundGradient }
    }

    private func cityCard(theme: AppleWidgetTheme, role: String, city: String, detail: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.caption2.weight(.semibold)).foregroundStyle(tint)
                Text(role).font(.caption2.weight(.semibold)).foregroundStyle(theme.secondaryInk)
            }
            Text(city)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.tileFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(theme.stroke, lineWidth: 0.6))
    }
}

// MARK: - 3. 纪念日数字倒数小组件（Apple Editorial 巨幅 SF Rounded 数字 + 锁屏圆形/行内）

struct CompanionAnniversaryWidget: Widget {
    let kind: String = "CompanionAnniversaryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CompanionWidgetProvider()) { entry in
            AnniversaryWidgetView(entry: entry)
                .widgetURL(WidgetDeepLink.homeURL)
        }
        .configurationDisplayName("重要日子")
        .description("以醒目数字倒数呈现下一个纪念日，支持锁屏小组件。")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

private struct AnniversaryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: CompanionWidgetEntry

    private var line: String {
        if let annual = WidgetSnapshotFormatter.annualAnniversaryLine(
            title: entry.snapshot?.anniversaryTitle,
            targetDateISO: entry.snapshot?.anniversaryDateISO,
            now: entry.date
        ) { return annual }
        return WidgetSnapshotFormatter.unwiredAnniversaryText
    }

    private var daysRemainingNumber: Int? {
        guard let iso = self.entry.snapshot?.anniversaryDateISO else { return nil }
        return AnniversarySchedule.daysUntil(targetDateISO: iso, today: self.entry.date)
    }

    var body: some View {
        let theme = AppleWidgetTheme(isDark: colorScheme == .dark)
        switch family {
        case .accessoryCircular:
            VStack(spacing: 1) {
                Image(systemName: "heart.fill").font(.caption2)
                if let days = daysRemainingNumber {
                    Text(days == 0 ? "今天" : "\(days)天")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .lineLimit(1)
                } else {
                    Text("纪念")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .containerBackground(.clear, for: .widget)
        case .accessoryInline:
            Label(line, systemImage: "heart.fill")
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "heart.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.pink)
                    Text("重要日子")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.secondaryInk)
                    Spacer(minLength: 0)
                }

                if let days = daysRemainingNumber {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(days == 0 ? "今天" : "\(days)")
                            .font(.system(size: days == 0 ? 30 : 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(theme.ink)
                        if days > 0 {
                            Text("天")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.secondaryInk)
                        }
                    }
                } else {
                    Image(systemName: "calendar.badge.plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .padding(.vertical, 6)
                }

                Spacer(minLength: 0)

                Text(entry.snapshot?.anniversaryTitle ?? "添加第一个纪念日")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text(entry.snapshot?.anniversaryDateISO ?? "在首页轻点纪念日记录")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(theme.secondaryInk)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                ZStack {
                    theme.backgroundGradient
                    Circle()
                        .fill(Color.pink.opacity(theme.isDark ? 0.16 : 0.08))
                        .frame(width: 110, height: 110)
                        .offset(x: 48, y: -42)
                        .blur(radius: 14)
                }
            }
        }
    }
}

// MARK: - 4. 灵动岛 & 锁屏实时活动（iOS 独有：与你 / 语音 / 一起看 / 电脑操作 / 牵手互动 / 此刻状态）

@available(iOS 16.2, *)
struct CompanionLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompanionLiveActivityAttributes.self) { context in
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Self.tint(for: context.state.mode).opacity(0.22))
                        .frame(width: 44, height: 44)
                    Image(systemName: context.state.symbolName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Self.tint(for: context.state.mode))
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(context.attributes.companionName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(.white.opacity(0.45))
                        Text(context.state.headline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.tint(for: context.state.mode))
                            .lineLimit(1)
                    }
                    Text(context.state.detail)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if let endsAt = context.state.endsAt, endsAt > Date() {
                    Text(timerInterval: context.state.startedAt...endsAt, countsDown: true)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 48, alignment: .trailing)
                } else {
                    Text(context.state.startedAt, style: .timer)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 48, alignment: .trailing)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .activityBackgroundTint(Color(red: 0.06, green: 0.08, blue: 0.14).opacity(0.90))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(WidgetDeepLink.homeURL)
        } dynamicIsland: { context in
            let accent = Self.tint(for: context.state.mode)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: context.state.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                        Text(context.attributes.companionName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let endsAt = context.state.endsAt, endsAt > Date() {
                        Text(timerInterval: context.state.startedAt...endsAt, countsDown: true)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.trailing, 4)
                    } else {
                        Text(context.state.startedAt, style: .timer)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        Text(context.state.headline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.18), in: Capsule())
                        Text(context.state.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: context.state.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                if let endsAt = context.state.endsAt, endsAt > Date() {
                    Text(timerInterval: context.state.startedAt...endsAt, countsDown: true)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: 42)
                } else {
                    Text(context.state.startedAt, style: .timer)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: 42)
                }
            } minimal: {
                Image(systemName: context.state.symbolName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }
            .widgetURL(WidgetDeepLink.homeURL)
        }
    }

    private static func tint(for mode: CompanionLiveActivitySnapshot.Mode) -> Color {
        switch mode {
        case .voiceActive: return .green
        case .watchTogether: return .indigo
        case .cuaDesktop: return .teal
        case .userPresence: return .orange
        case .touchCompanion: return .pink
        case .withYou: return Color(red: 0.04, green: 0.52, blue: 1.0)
        }
    }
}

// MARK: - 5. iOS 18+ 控制中心 & 锁屏底角「一键打开陪伴空间」控件

@available(iOS 18.0, *)
struct OpenCompanionControlIntent: AppIntent {
    static let title: LocalizedStringResource = "打开陪伴空间"
    static let description = IntentDescription("从控制中心或锁屏角标一键打开陪伴空间。")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

@available(iOS 18.0, *)
struct CompanionControlCenterWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.companion.space.control.open") {
            ControlWidgetButton(action: OpenCompanionControlIntent()) {
                Label("陪伴空间", systemImage: "sparkles")
            }
        }
        .displayName("陪伴空间")
        .description("从控制中心或锁屏角标一键回到伙伴身边。")
    }
}
