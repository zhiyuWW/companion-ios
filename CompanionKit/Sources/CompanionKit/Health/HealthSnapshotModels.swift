import Foundation

// MARK: - 可用性（M23a：iOS 本地只读，不上报）

/// 健康数据可用性。页面按此三态展示：未授权/被拒绝/不可用 → 说明 + 引导；可用 → 摘要卡片。
///
/// 文案与 docs/13-healthkit-bridge.md §5「降级」口径一致：未授权、无数据、无健康能力都必须
/// 明确说明，不得崩溃、不得假装有数据。
public enum HealthAvailability: String, Sendable, CaseIterable, Equatable {
    /// 已授权且最近 30 天读到了至少一天的记录。
    case available
    /// 还没有请求过读取授权（或用户关掉了授权弹窗）。
    case notDetermined
    /// 用户在系统设置里拒绝了健康数据读取。
    case denied
    /// 当前构建不具备 HealthKit 能力：设备不支持、缺 entitlement、或缺用途说明。
    case unsupportedCapability
    /// 已授权但最近 30 天没有可用的健康记录。
    case noData

    /// 状态短标题（页面状态卡/角标）。
    public var title: String {
        switch self {
        case .available: return "可用"
        case .notDetermined: return "尚未授权"
        case .denied: return "已拒绝"
        case .unsupportedCapability: return "当前签名不支持"
        case .noData: return "暂无数据"
        }
    }

    /// 给用户看的中文说明（说明发生了什么 + 下一步能做什么）。
    public var message: String {
        switch self {
        case .available:
            return "已读取最近 30 天健康数据，仅在本机展示，未上传任何服务端。"
        case .notDetermined:
            return "还没有授权读取健康数据。授权后只读（不写入你的健康数据），且只在本机展示。"
        case .denied:
            return "健康数据读取已被拒绝。可在「设置 → 隐私与安全性 → 健康 → 陪伴」里重新开启读取权限。"
        case .unsupportedCapability:
            return "当前构建没有 HealthKit 能力（缺 entitlement 或缺少用途说明），无法读取健康数据。"
        case .noData:
            return "已获得读取授权，但最近 30 天没有可用的健康记录（或这些数据类型在本机没有样本）。"
        }
    }

    /// 是否应展示「打开系统设置」按钮（只有被拒绝时用户才知道该去哪里改）。
    public var needsSettingsRedirect: Bool {
        switch self {
        case .denied: return true
        case .available, .notDetermined, .unsupportedCapability, .noData: return false
        }
    }
}

// MARK: - 睡眠

/// 一夜睡眠摘要。
///
/// 数值字段的 0 语义：0 表示该指标在样本里没有记录，不是「睡了 0 分钟」。
/// 聚合器只在至少有一个睡眠样本时产出本结构，因此 asleepMinute == 0 只可能出现在
/// 「只有 inBed 样本、没有分阶段睡眠」的情况。
public struct HealthSleepSummary: Sendable, Equatable {
    /// 卧床分钟。没有 inBed 样本时退化为整段睡眠会话的跨度（见 HealthAggregator）。
    public var inBedMinute: Int
    /// 总睡眠分钟（asleepCore + asleepDeep + asleepREM + asleepUnspecified）。
    public var asleepMinute: Int
    /// 深睡分钟。
    public var deepMinute: Int
    /// REM 分钟。
    public var remMinute: Int
    /// 夜间醒来次数（awake 样本条数；0 = 未检测到醒来样本）。
    public var awakeCount: Int
    /// 入睡时刻（会话第一个样本的起点）；无样本时为 nil。
    public var bedtime: Date?
    /// 醒来时刻（会话最后一个样本的终点）；无样本时为 nil。
    public var waketime: Date?

    public init(
        inBedMinute: Int = 0,
        asleepMinute: Int = 0,
        deepMinute: Int = 0,
        remMinute: Int = 0,
        awakeCount: Int = 0,
        bedtime: Date? = nil,
        waketime: Date? = nil
    ) {
        self.inBedMinute = inBedMinute
        self.asleepMinute = asleepMinute
        self.deepMinute = deepMinute
        self.remMinute = remMinute
        self.awakeCount = awakeCount
        self.bedtime = bedtime
        self.waketime = waketime
    }
}

// MARK: - 运动

/// 运动类型（映射自 HealthKit HKWorkoutActivityType；未知类型归 other）。
public enum HealthWorkoutKind: String, Sendable, CaseIterable, Equatable {
    case running
    case walking
    case cycling
    case strength
    case other

    /// 中文名称（页面展示用）。
    public var title: String {
        switch self {
        case .running: return "跑步"
        case .walking: return "步行"
        case .cycling: return "骑行"
        case .strength: return "力量训练"
        case .other: return "其他运动"
        }
    }

    /// 稳定排序序（相同开始时刻时保证输出顺序确定）。
    var sortOrder: Int {
        switch self {
        case .running: return 0
        case .walking: return 1
        case .cycling: return 2
        case .strength: return 3
        case .other: return 4
        }
    }
}

/// 单次运动摘要。可选字段缺失即 nil（不同设备提供的字段不一样）。
public struct HealthWorkoutSummary: Sendable, Equatable {
    public var kind: HealthWorkoutKind
    public var start: Date
    public var durationMinute: Int
    /// 活动能量（千卡）；设备未记录时为 nil。
    public var energyKcal: Double?
    /// 距离（米）；力量训练等无距离的运动为 nil。
    public var distanceMeter: Double?

    public init(
        kind: HealthWorkoutKind,
        start: Date,
        durationMinute: Int,
        energyKcal: Double? = nil,
        distanceMeter: Double? = nil
    ) {
        self.kind = kind
        self.start = start
        self.durationMinute = durationMinute
        self.energyKcal = energyKcal
        self.distanceMeter = distanceMeter
    }
}

// MARK: - 单日健康数据

/// 一个自然日（本地时区 0 点切分）的健康数据。任何字段都可能缺失。
public struct HealthDay: Sendable, Equatable {
    /// 当地时区的当日 0 点。
    public var date: Date
    public var sleep: HealthSleepSummary?
    public var restingHeartRate: Int?
    public var hrvSdnnMillis: Double?
    public var steps: Int?
    public var activeEnergyKcal: Double?
    public var workouts: [HealthWorkoutSummary]

    public init(
        date: Date,
        sleep: HealthSleepSummary? = nil,
        restingHeartRate: Int? = nil,
        hrvSdnnMillis: Double? = nil,
        steps: Int? = nil,
        activeEnergyKcal: Double? = nil,
        workouts: [HealthWorkoutSummary] = []
    ) {
        self.date = date
        self.sleep = sleep
        self.restingHeartRate = restingHeartRate
        self.hrvSdnnMillis = hrvSdnnMillis
        self.steps = steps
        self.activeEnergyKcal = activeEnergyKcal
        self.workouts = workouts
    }

    /// 是否至少有一项数据（用于过滤没有任何指标的日期）。
    public var hasAnyMetric: Bool {
        sleep != nil || restingHeartRate != nil || hrvSdnnMillis != nil
            || steps != nil || activeEnergyKcal != nil || !workouts.isEmpty
    }
}

// MARK: - 原始样本（HealthKitReader 的输出 → 纯逻辑聚合的输入）

/// 睡眠样本阶段（映射自 HKCategoryValueSleepAnalysis）。
public enum RawSleepStage: String, Sendable, CaseIterable, Equatable {
    case inBed
    case asleepCore
    case asleepDeep
    case asleepREM
    case asleepUnspecified
    case awake
}

/// 一条睡眠样本。只保留聚合必需字段，原始样本不落盘（M23a）。
public struct RawSleepSample: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var stage: RawSleepStage

    public init(start: Date, end: Date, stage: RawSleepStage) {
        self.start = start
        self.end = end
        self.stage = stage
    }
}

/// 心率类样本的指标种类。
public enum RawHeartMetric: String, Sendable, CaseIterable, Equatable {
    /// 静息心率（次/分）。
    case restingHeartRate
    /// 心率变异性 SDNN（毫秒）。
    case hrvSdnn
}

/// 一条心率类样本（静息心率 / HRV SDNN）。date 取样本开始时刻。
public struct RawHeartSample: Sendable, Equatable {
    public var date: Date
    public var value: Double
    public var metric: RawHeartMetric

    public init(date: Date, value: Double, metric: RawHeartMetric) {
        self.date = date
        self.value = value
        self.metric = metric
    }
}

/// 一条运动样本（durationMinute 由平台层换算成整数分钟）。
public struct RawWorkoutSample: Sendable, Equatable {
    public var kind: HealthWorkoutKind
    public var start: Date
    public var durationMinute: Int
    public var energyKcal: Double?
    public var distanceMeter: Double?

    public init(
        kind: HealthWorkoutKind,
        start: Date,
        durationMinute: Int,
        energyKcal: Double? = nil,
        distanceMeter: Double? = nil
    ) {
        self.kind = kind
        self.start = start
        self.durationMinute = durationMinute
        self.energyKcal = energyKcal
        self.distanceMeter = distanceMeter
    }
}

/// 累计量样本的指标种类（步数 / 活动能量）。
public enum RawQuantityMetric: String, Sendable, CaseIterable, Equatable {
    case stepCount
    case activeEnergyBurned
}

/// 一条累计量样本。date 取样本开始时刻，聚合时按日求和。
public struct RawQuantitySample: Sendable, Equatable {
    public var date: Date
    public var value: Double
    public var metric: RawQuantityMetric

    public init(date: Date, value: Double, metric: RawQuantityMetric) {
        self.date = date
        self.value = value
        self.metric = metric
    }
}

// MARK: - 聚合器（纯逻辑，可单测）

/// 把原始样本聚合成 [HealthDay]。
///
/// 口径（docs/13-healthkit-bridge.md §2）：
/// - 日期按本地时区 0 点切分；心率/累计量/运动按各自样本时刻归属当天。
/// - 睡眠按夜聚合：相邻睡眠样本间隔 > 4 小时视为新的一夜；一夜归属醒来时刻（waketime）所在日
///   （跨夜 23:30→07:00 算到起床那天）。同一天有多夜（午睡 + 夜睡）时取 asleepMinute 最大的一夜，
///   相同则取入睡更早的一夜，保证结果确定。
/// - 心率取日均（静息心率四舍五入为整数，HRV 保留一位小数）；步数按日求和，活动能量按日求和保留一位小数。
/// - 输出按日期升序；同一天的运动按「开始时刻 → 类型 → 时长」排序，输入乱序不影响输出。
public enum HealthAggregator {

    /// 相邻睡眠样本间隔超过该值即视为新的一夜。
    public static let nightGapSeconds: TimeInterval = 4 * 60 * 60

    /// 聚合入口。
    public static func aggregate(
        sleep: [RawSleepSample] = [],
        heart: [RawHeartSample] = [],
        workouts: [RawWorkoutSample] = [],
        quantities: [RawQuantitySample] = [],
        calendar: Calendar = .current
    ) -> [HealthDay] {

        var sleepByDay: [Date: HealthSleepSummary] = [:]
        for night in nights(from: sleep) {
            guard let waketime = night.waketime else { continue }
            let day = calendar.startOfDay(for: waketime)
            if let existing = sleepByDay[day] {
                // 同一天多夜：取睡眠更长的；长度相同取入睡更早的（结果与输入顺序无关）。
                if night.asleepMinute > existing.asleepMinute
                    || (night.asleepMinute == existing.asleepMinute
                        && (night.bedtime ?? .distantFuture) < (existing.bedtime ?? .distantFuture)) {
                    sleepByDay[day] = night
                }
            } else {
                sleepByDay[day] = night
            }
        }

        var restingByDay: [Date: [Double]] = [:]
        var hrvByDay: [Date: [Double]] = [:]
        for sample in heart {
            let day = calendar.startOfDay(for: sample.date)
            switch sample.metric {
            case .restingHeartRate: restingByDay[day, default: []].append(sample.value)
            case .hrvSdnn: hrvByDay[day, default: []].append(sample.value)
            }
        }

        var stepsByDay: [Date: Double] = [:]
        var energyByDay: [Date: Double] = [:]
        for sample in quantities {
            let day = calendar.startOfDay(for: sample.date)
            switch sample.metric {
            case .stepCount: stepsByDay[day, default: 0] += sample.value
            case .activeEnergyBurned: energyByDay[day, default: 0] += sample.value
            }
        }

        var workoutsByDay: [Date: [HealthWorkoutSummary]] = [:]
        let workoutSummaries = workouts.map { raw in
            HealthWorkoutSummary(
                kind: raw.kind,
                start: raw.start,
                durationMinute: raw.durationMinute,
                energyKcal: raw.energyKcal,
                distanceMeter: raw.distanceMeter
            )
        }
        for workout in workoutSummaries {
            workoutsByDay[calendar.startOfDay(for: workout.start), default: []].append(workout)
        }

        let allDays = Set(sleepByDay.keys)
            .union(restingByDay.keys)
            .union(hrvByDay.keys)
            .union(stepsByDay.keys)
            .union(energyByDay.keys)
            .union(workoutsByDay.keys)

        return allDays.sorted().compactMap { day in
            var result = HealthDay(date: day)
            result.sleep = sleepByDay[day]
            if let values = restingByDay[day], !values.isEmpty {
                result.restingHeartRate = Int((values.reduce(0, +) / Double(values.count)).rounded())
            }
            if let values = hrvByDay[day], !values.isEmpty {
                result.hrvSdnnMillis = roundToTenths(values.reduce(0, +) / Double(values.count))
            }
            if let steps = stepsByDay[day] {
                result.steps = Int(steps.rounded())
            }
            if let energy = energyByDay[day] {
                result.activeEnergyKcal = roundToTenths(energy)
            }
            if let dailyWorkouts = workoutsByDay[day] {
                result.workouts = dailyWorkouts.sorted { lhs, rhs in
                    if lhs.start != rhs.start { return lhs.start < rhs.start }
                    if lhs.kind.sortOrder != rhs.kind.sortOrder { return lhs.kind.sortOrder < rhs.kind.sortOrder }
                    return lhs.durationMinute < rhs.durationMinute
                }
            }
            return result.hasAnyMetric ? result : nil
        }
    }

    /// 把睡眠样本合并成「夜」并换算成分钟。跨夜样本由调用方按 waketime 归属日期。
    static func nights(from samples: [RawSleepSample]) -> [HealthSleepSummary] {
        let sorted = samples.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        var sessions: [[RawSleepSample]] = []
        for sample in sorted {
            if var current = sessions.last, let last = current.last,
               sample.start.timeIntervalSince(last.end) <= nightGapSeconds {
                current.append(sample)
                sessions[sessions.count - 1] = current
            } else {
                sessions.append([sample])
            }
        }
        return sessions.map { session in
            var inBedIntervals: [(Date, Date)] = []
            var asleepIntervals: [(Date, Date)] = []
            var deepIntervals: [(Date, Date)] = []
            var remIntervals: [(Date, Date)] = []
            var awakeCount = 0
            for sample in session {
                guard sample.end > sample.start else { continue }
                let span = (sample.start, sample.end)
                switch sample.stage {
                case .inBed:
                    inBedIntervals.append(span)
                case .asleepCore:
                    asleepIntervals.append(span)
                case .asleepDeep:
                    asleepIntervals.append(span)
                    deepIntervals.append(span)
                case .asleepREM:
                    asleepIntervals.append(span)
                    remIntervals.append(span)
                case .asleepUnspecified:
                    asleepIntervals.append(span)
                case .awake:
                    awakeCount += 1
                }
            }
            // beta.6 扫描线区间去重合并：避免 Apple Watch + iPhone 多源重叠睡眠样本双倍计数。
            var inBedSeconds = mergeOverlappingSeconds(inBedIntervals)
            let asleepSeconds = mergeOverlappingSeconds(asleepIntervals)
            let deepSeconds = mergeOverlappingSeconds(deepIntervals)
            let remSeconds = mergeOverlappingSeconds(remIntervals)
            let bedtime = session.first?.start
            let waketime = session.map(\.end).max()
            if inBedSeconds == 0, let bedtime, let waketime, waketime > bedtime {
                // 没有 inBed 样本时用整段会话跨度兜底，避免把卧床显示成 0。
                inBedSeconds = waketime.timeIntervalSince(bedtime)
            }
            return HealthSleepSummary(
                inBedMinute: minuteCount(inBedSeconds),
                asleepMinute: minuteCount(asleepSeconds),
                deepMinute: minuteCount(deepSeconds),
                remMinute: minuteCount(remSeconds),
                awakeCount: awakeCount,
                bedtime: bedtime,
                waketime: waketime
            )
        }
    }

    /// 扫描线合并重叠时间区间，返回去重总秒数（对齐 Android beta.6 `mergeOverlappingSleepMinutes`）。
    public static func mergeOverlappingSeconds(_ intervals: [(Date, Date)]) -> TimeInterval {
        let valid = intervals
            .filter { $0.1 > $0.0 }
            .sorted { $0.0 < $1.0 }
        guard let first = valid.first else { return 0 }
        var total: TimeInterval = 0
        var curStart = first.0
        var curEnd = first.1
        for (start, end) in valid.dropFirst() {
            if start <= curEnd {
                if end > curEnd { curEnd = end }
            } else {
                total += curEnd.timeIntervalSince(curStart)
                curStart = start
                curEnd = end
            }
        }
        total += curEnd.timeIntervalSince(curStart)
        return max(0, total)
    }

    static func minuteCount(_ seconds: TimeInterval) -> Int {
        max(0, Int((seconds / 60).rounded()))
    }

    static func roundToTenths(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}

// MARK: - 中文摘要（页面卡片；M23b 上报前不生成服务端文案）

/// 中文摘要行集合。空数据时 lines == [HealthSummary.noDataText]，绝不拼出「0 次 / 0 分钟」。
public struct HealthSummary: Sendable, Equatable {
    /// 每条都是一句可直接展示的中文。
    public let lines: [String]

    /// 空数据的明确文案。
    public static let noDataText = "暂无数据：最近 7 天没有可用的健康记录。"

    public init(lines: [String]) {
        self.lines = lines
    }

    /// 明确表示「暂无数据」的摘要。
    public static let empty = HealthSummary(lines: [noDataText])

    /// 是否没有任何可用数据。
    public var isEmpty: Bool {
        lines.isEmpty || lines == [Self.noDataText]
    }
}

/// 把近 7 天 [HealthDay] 合成中文摘要行（睡眠均值/深睡占比、静息心率趋势、HRV 区间、运动次数与时长）。
///
/// 调用方传入的 days 可以是最近 30 天；合成器只取日期最大的 7 天。
/// 某类指标完全没有记录时不输出该行（不写「0 次」）；四类全无则返回 HealthSummary.empty。
public enum HealthSummaryComposer {

    /// 参与合成的天数。
    public static let windowDays = 7

    /// 合成中文摘要。
    public static func compose(days: [HealthDay], calendar: Calendar = .current) -> HealthSummary {
        let window = Array(days.sorted { $0.date < $1.date }.suffix(windowDays))
        guard !window.isEmpty else { return .empty }

        var lines: [String] = []

        // 睡眠均值 + 深睡占比
        let sleepDays = window.compactMap(\.sleep)
        let asleepDays = sleepDays.filter { $0.asleepMinute > 0 }
        if !asleepDays.isEmpty {
            let totalAsleep = asleepDays.reduce(0) { $0 + $1.asleepMinute }
            let average = Int((Double(totalAsleep) / Double(asleepDays.count)).rounded())
            var line = "睡眠：近 7 天平均 \(durationText(average))（\(asleepDays.count) 天有记录）"
            let totalDeep = asleepDays.reduce(0) { $0 + $1.deepMinute }
            if totalDeep > 0, totalAsleep > 0 {
                line += "，深睡占比 \(Int((Double(totalDeep) / Double(totalAsleep) * 100).rounded()))%"
            }
            lines.append(line)
        } else {
            let inBedDays = sleepDays.filter { $0.inBedMinute > 0 }
            if !inBedDays.isEmpty {
                let totalInBed = inBedDays.reduce(0) { $0 + $1.inBedMinute }
                let average = Int((Double(totalInBed) / Double(inBedDays.count)).rounded())
                lines.append("睡眠：近 7 天平均卧床 \(durationText(average))（\(inBedDays.count) 天有记录），未记录分阶段睡眠")
            }
        }

        // 静息心率均值 + 趋势
        let restingValues = window.compactMap(\.restingHeartRate).map(Double.init)
        if !restingValues.isEmpty {
            let average = Int((restingValues.reduce(0, +) / Double(restingValues.count)).rounded())
            var line = "静息心率：平均 \(average) 次/分（\(restingValues.count) 天有记录）"
            if let trend = restingHeartRateTrend(restingValues) {
                line += "，\(trend)"
            }
            lines.append(line)
        }

        // HRV 区间
        let hrvValues = window.compactMap(\.hrvSdnnMillis).sorted()
        if let min = hrvValues.first, let max = hrvValues.last {
            if min == max {
                lines.append("HRV（SDNN）：\(numberText(min)) 毫秒（\(hrvValues.count) 天有记录）")
            } else {
                lines.append("HRV（SDNN）：\(numberText(min))–\(numberText(max)) 毫秒（\(hrvValues.count) 天有记录）")
            }
        }

        // 本周运动次数与时长
        let workouts = window.flatMap(\.workouts)
        if !workouts.isEmpty {
            let totalMinute = workouts.reduce(0) { $0 + $1.durationMinute }
            lines.append("运动：近 7 天 \(workouts.count) 次，合计 \(durationText(totalMinute))")
        }

        return lines.isEmpty ? .empty : HealthSummary(lines: lines)
    }

    /// 分钟数 → 中文时长（7 小时 10 分 / 45 分钟 / 2 小时）。
    public static func durationText(_ minutes: Int) -> String {
        let total = max(0, minutes)
        if total < 60 { return "\(total) 分钟" }
        let hours = total / 60
        let remainder = total % 60
        return remainder == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainder) 分"
    }

    /// 静息心率趋势：前后两半均值差 ≥ 2 次/分才算上升/下降，否则「基本平稳」。
    /// 少于 4 天不给趋势（样本太少，不下结论）。
    static func restingHeartRateTrend(_ values: [Double]) -> String? {
        guard values.count >= 4 else { return nil }
        let half = values.count / 2
        let earlier = Array(values.prefix(half))
        let later = Array(values.suffix(half))
        let earlierAverage = earlier.reduce(0, +) / Double(earlier.count)
        let laterAverage = later.reduce(0, +) / Double(later.count)
        let delta = laterAverage - earlierAverage
        if abs(delta) < 2 { return "基本平稳" }
        let magnitude = numberText(abs(delta))
        return delta > 0 ? "近几日上升约 \(magnitude) 次/分" : "近几日下降约 \(magnitude) 次/分"
    }

    static func numberText(_ value: Double) -> String {
        if value.rounded() == value { return String(Int(value.rounded())) }
        return String(format: "%.1f", value)
    }
}
