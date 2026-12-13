import Foundation

// 上游取证（D8，R8 只读 /tmp/companion_android）：
// - 首页健康卡文案：feature/home/HealthQuickSheet.kt:56-124（HealthCardCopy.formatPrimaryLine /
//   formatSecondaryLine：今日步数用 Locale.US 千分位 + " 步"；无步数时按同步态给「正在同步步数…」
//   「需要计步或健康权限」「今日暂无写入记录」「无内置计步传感器」「健康摘要已同步」等）。
// - sheet 结构：HealthQuickSheet.kt:149-420（标题「健康作息摘要」；hero「今日步数」；
//   三列指标 昨晚睡眠 "%.1f h" / 静息心率 "N bpm" / 最近血压 "S/D"，缺数据显示 "--"；
//   有运动时「最近运动：标题 · N 分钟」；CTA 开启/授权/同步）。
// - 首页挂载：feature/home/HomeScreen.kt:533-547 HealthQuickSheet 由 showHealthQuickSheet 驱动。
// - iOS 数据源复用 M23a：HealthKitReader 只读授权 + HealthDay 聚合（无 entitlement 时走
//   HealthAvailability.unsupportedCapability 中文降级，绝不崩溃、绝不假数据）。

/// 最近一次血压读数（HealthKit systolic/diastolic 两条 quantity 样本配对）。
public struct BloodPressureReading: Sendable, Equatable {
    /// 收缩压 mmHg；缺样本时为 nil。
    public var systolic: Int?
    /// 舒张压 mmHg；缺样本时为 nil。
    public var diastolic: Int?
    public var capturedAt: Date?

    public init(systolic: Int?, diastolic: Int?, capturedAt: Date? = nil) {
        self.systolic = systolic
        self.diastolic = diastolic
        self.capturedAt = capturedAt
    }

    /// 展示值（上游 "S/D"；任一缺失显示 "--"）。
    public var displayText: String {
        guard let systolic, let diastolic else { return HealthQuickComposer.missingValue }
        return "\(systolic)/\(diastolic)"
    }
}

/// sheet 内一列指标（上游 HealthMetricPill）。
public struct HealthQuickMetric: Sendable, Equatable, Identifiable {
    public let label: String
    public let value: String

    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// 首页健康速览快照（纯逻辑合成，App 层只负责布局）。
public struct HealthQuickSummary: Sendable, Equatable {
    public let availability: HealthAvailability
    /// hero 主文案（上游 formatPrimaryLine）。
    public let primaryLine: String
    /// hero 次文案（上游 formatSecondaryLine）。
    public let secondaryLine: String
    /// 三列指标：昨晚睡眠 / 静息心率 / 最近血压（顺序与上游一致）。
    public let metrics: [HealthQuickMetric]
    /// 最近运动行（上游「最近运动：标题 · N 分钟」）；无运动时 nil。
    public let exerciseLine: String?
    /// 最近一次读取时间（sheet 展示 "· HH:mm 更新"）。
    public let lastUpdated: Date?

    public init(
        availability: HealthAvailability,
        primaryLine: String,
        secondaryLine: String,
        metrics: [HealthQuickMetric],
        exerciseLine: String?,
        lastUpdated: Date?
    ) {
        self.availability = availability
        self.primaryLine = primaryLine
        self.secondaryLine = secondaryLine
        self.metrics = metrics
        self.exerciseLine = exerciseLine
        self.lastUpdated = lastUpdated
    }

    /// 是否拿到了真实可展示的数据。
    public var hasMetrics: Bool { availability == .available }
}

/// 健康速览合成器（上游 HealthCardCopy + sheet 指标区口径的纯逻辑搬运）。
public enum HealthQuickComposer {

    /// 缺失值占位（上游 "--"）。
    public static let missingValue = "--"

    /// 合成快照。days 取最近 30 天（HealthAggregator 输出），now 决定「今日」。
    public static func compose(
        availability: HealthAvailability,
        days: [HealthDay],
        bloodPressure: BloodPressureReading? = nil,
        capturedAt: Date? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> HealthQuickSummary {
        // 不可读时从源头排除旧快照，所有展示分支都使用同一判据。
        let sortedDays = availability == .available ? days.sorted { $0.date < $1.date } : []
        let today = calendar.startOfDay(for: now)
        let todayDay = sortedDays.last { calendar.startOfDay(for: $0.date) == today }
        let latestRestingDay = sortedDays.last { $0.restingHeartRate != nil }

        let steps = availability == .available ? todayDay?.steps : nil
        let sleepHours = todayDay?.sleep.map { Double($0.asleepMinute) / 60 }
        let resting = latestRestingDay?.restingHeartRate

        let primaryLine = primaryLine(
            availability: availability,
            steps: steps,
            sleepHours: sleepHours,
            restingHeartRate: resting
        )
        let secondaryLine = secondaryLine(
            availability: availability,
            sleepHours: sleepHours,
            restingHeartRate: resting
        )
        let metrics = [
            HealthQuickMetric(
                label: "昨晚睡眠",
                value: sleepHours.map { String(format: "%.1f h", $0) } ?? missingValue
            ),
            HealthQuickMetric(
                label: "静息心率",
                value: resting.map { "\($0) bpm" } ?? missingValue
            ),
            HealthQuickMetric(
                label: "最近血压",
                value: availability == .available ? (bloodPressure?.displayText ?? missingValue) : missingValue
            ),
        ]
        let exercise = sortedDays.lazy.flatMap(\.workouts).max { $0.start < $1.start }
        let exerciseLine = exercise.map { workout in
            "最近运动：\(workout.kind.title) · \(workout.durationMinute) 分钟"
        }
        return HealthQuickSummary(
            availability: availability,
            primaryLine: primaryLine,
            secondaryLine: secondaryLine,
            metrics: metrics,
            exerciseLine: exerciseLine,
            lastUpdated: availability == .available ? capturedAt : nil
        )
    }

    /// 步数文案：Locale.US 千分位 + " 步"（上游 "$formatted 步"）。
    public static func stepsText(_ steps: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.groupingSeparator = ","
        formatter.maximumFractionDigits = 0
        let text = formatter.string(from: NSNumber(value: steps)) ?? String(steps)
        return "\(text) 步"
    }

    private static func primaryLine(
        availability: HealthAvailability,
        steps: Int?,
        sleepHours: Double?,
        restingHeartRate: Int?
    ) -> String {
        switch availability {
        case .available:
            if let steps { return stepsText(steps) }
            if let sleepHours { return String(format: "昨晚睡 %.1f 小时", sleepHours) }
            if let restingHeartRate { return "心率 \(restingHeartRate) 次/分" }
            return "健康摘要已读取"
        case .notDetermined:
            return "需要健康读取权限"
        case .denied:
            return "健康读取已被拒绝"
        case .noData:
            return "今日暂无健康记录"
        case .unsupportedCapability:
            return "当前签名不支持健康读取"
        }
    }

    private static func secondaryLine(
        availability: HealthAvailability,
        sleepHours: Double?,
        restingHeartRate: Int?
    ) -> String {
        guard availability == .available else {
            switch availability {
            case .notDetermined: return "点此一键授权"
            case .denied: return "点此去系统设置开启"
            case .noData: return "点此重新读取"
            case .unsupportedCapability: return "点此查看兼容说明"
            case .available: return "点此打开健康作息面板"
            }
        }
        var extras: [String] = []
        if let sleepHours { extras.append(String(format: "睡 %.1fh", sleepHours)) }
        if let restingHeartRate { extras.append("\(restingHeartRate) 次/分") }
        if extras.isEmpty { return "点此打开健康作息面板" }
        return extras.joined(separator: " · ")
    }
}
