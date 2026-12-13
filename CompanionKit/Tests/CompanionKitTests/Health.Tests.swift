import Foundation
import Testing
@testable import CompanionKit

/// M23a iOS 本地健康读取纯逻辑测试：可用性文案 / 睡眠跨夜聚合 / 缺失字段容错 / HRV 区间 /
/// 运动时长合计 / 7 天均值 / 空数据 / 0 点日期边界 / 聚合顺序稳定。全部打生产类型。
@Suite("Health 可用性与摘要")
struct HealthSnapshotTests {

    // MARK: - 工具

    private func cal() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func dt(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        cal().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func sleep(_ start: Date, _ end: Date, _ stage: RawSleepStage) -> RawSleepSample {
        RawSleepSample(start: start, end: end, stage: stage)
    }

    // MARK: - 可用性文案（5 态，全部有中文、互不相同）

    @Test("五种可用性都有中文标题与说明，且被拒绝时需要引导系统设置")
    func availabilityTexts() {
        #expect(HealthAvailability.allCases.count == 5)
        #expect(HealthAvailability.available.title == "可用")
        #expect(HealthAvailability.notDetermined.title == "尚未授权")
        #expect(HealthAvailability.denied.title == "已拒绝")
        #expect(HealthAvailability.unsupportedCapability.title == "当前签名不支持")
        #expect(HealthAvailability.noData.title == "暂无数据")
        let titles = Set(HealthAvailability.allCases.map(\.title))
        let messages = Set(HealthAvailability.allCases.map(\.message))
        #expect(titles.count == 5)
        #expect(messages.count == 5)
        #expect(HealthAvailability.allCases.allSatisfy { !$0.message.isEmpty })
        #expect(HealthAvailability.denied.needsSettingsRedirect)
        #expect(!HealthAvailability.notDetermined.needsSettingsRedirect)
        #expect(!HealthAvailability.noData.needsSettingsRedirect)
        #expect(!HealthAvailability.available.needsSettingsRedirect)
    }

    // MARK: - 睡眠跨夜聚合

    @Test("跨夜睡眠归到醒来那天，总睡眠/深睡/REM/醒来次数正确")
    func sleepCrossMidnight() {
        let samples = [
            sleep(dt(2026, 12, 6, 23, 0), dt(2026, 12, 7, 7, 0), .inBed),
            sleep(dt(2026, 12, 6, 23, 15), dt(2026, 12, 7, 1, 0), .asleepCore),
            sleep(dt(2026, 12, 7, 1, 0), dt(2026, 12, 7, 2, 30), .asleepDeep),
            sleep(dt(2026, 12, 7, 2, 30), dt(2026, 12, 7, 3, 30), .asleepREM),
            sleep(dt(2026, 12, 7, 3, 30), dt(2026, 12, 7, 3, 40), .awake),
            sleep(dt(2026, 12, 7, 3, 40), dt(2026, 12, 7, 7, 0), .asleepCore),
        ]
        let days = HealthAggregator.aggregate(sleep: samples, calendar: cal())
        #expect(days.count == 1)
        #expect(days[0].date == dt(2026, 12, 7))
        let summary = days[0].sleep
        #expect(summary?.inBedMinute == 480)
        #expect(summary?.asleepMinute == 105 + 90 + 60 + 200)
        #expect(summary?.deepMinute == 90)
        #expect(summary?.remMinute == 60)
        #expect(summary?.awakeCount == 1)
        #expect(summary?.bedtime == dt(2026, 12, 6, 23, 0))
        #expect(summary?.waketime == dt(2026, 12, 7, 7, 0))
    }

    @Test("没有 inBed 样本时卧床用整段会话跨度兜底，不显示 0")
    func inBedFallback() {
        let samples = [sleep(dt(2026, 12, 7, 23, 0), dt(2026, 12, 8, 6, 0), .asleepCore)]
        let days = HealthAggregator.aggregate(sleep: samples, calendar: cal())
        #expect(days.count == 1)
        #expect(days[0].date == dt(2026, 12, 8))
        #expect(days[0].sleep?.inBedMinute == 420)
        #expect(days[0].sleep?.asleepMinute == 420)
    }

    @Test("同一天多夜（午睡 + 夜睡）取睡眠更长的一夜，日期去重")
    func multipleNightsSameDay() {
        let samples = [
            sleep(dt(2026, 12, 7, 13, 0), dt(2026, 12, 7, 14, 30), .asleepCore),  // 90 分钟
            sleep(dt(2026, 12, 7, 23, 0), dt(2026, 12, 8, 6, 0), .asleepCore),    // 420 分钟，归到 12-08
            sleep(dt(2026, 12, 8, 0, 30), dt(2026, 12, 8, 1, 0), .asleepDeep),    // 与上一段会话重叠 → 同一夜
        ]
        let days = HealthAggregator.aggregate(sleep: samples, calendar: cal())
        #expect(days.count == 2)
        #expect(days[0].date == dt(2026, 12, 7))
        #expect(days[0].sleep?.asleepMinute == 90)
        #expect(days[1].date == dt(2026, 12, 8))
        // beta.6 扫描线重叠睡眠去重：[23:00, 06:00] ∪ [00:30, 01:00] 总睡眠为 420 分钟（深睡 30 分钟），不再重复累加。
        #expect(days[1].sleep?.asleepMinute == 420)
        #expect(days[1].sleep?.deepMinute == 30)
    }

    // MARK: - 缺失字段容错

    @Test("只有 HRV 样本时其余字段保持 nil，不编造 0")
    func missingFields() {
        let heart = [RawHeartSample(date: dt(2026, 12, 7, 8, 0), value: 42.5, metric: .hrvSdnn)]
        let days = HealthAggregator.aggregate(heart: heart, calendar: cal())
        #expect(days.count == 1)
        #expect(days[0].sleep == nil)
        #expect(days[0].restingHeartRate == nil)
        #expect(days[0].steps == nil)
        #expect(days[0].activeEnergyKcal == nil)
        #expect(days[0].workouts.isEmpty)
        #expect(days[0].hrvSdnnMillis == 42.5)
        #expect(days[0].hasAnyMetric)
    }

    @Test("静息心率按日均四舍五入，HRV 取日均保留一位小数")
    func heartAverages() {
        let heart = [
            RawHeartSample(date: dt(2026, 12, 7, 7, 0), value: 57.4, metric: .restingHeartRate),
            RawHeartSample(date: dt(2026, 12, 7, 23, 0), value: 58.6, metric: .restingHeartRate),
            RawHeartSample(date: dt(2026, 12, 7, 8, 0), value: 40.0, metric: .hrvSdnn),
            RawHeartSample(date: dt(2026, 12, 7, 9, 0), value: 43.3, metric: .hrvSdnn),
        ]
        let days = HealthAggregator.aggregate(heart: heart, calendar: cal())
        #expect(days[0].restingHeartRate == 58)
        #expect(days[0].hrvSdnnMillis == 41.7)
    }

    // MARK: - 日期边界（当天 0 点切分）

    @Test("23:59:59 与 00:00:00 分属两天，0 点样本归当天")
    func dateBoundary() {
        let workouts = [
            RawWorkoutSample(kind: .walking, start: dt(2026, 12, 6, 23, 59, 59), durationMinute: 10),
            RawWorkoutSample(kind: .running, start: dt(2026, 12, 7, 0, 0, 0), durationMinute: 20),
        ]
        let quantities = [
            RawQuantitySample(date: dt(2026, 12, 6, 23, 59), value: 100, metric: .stepCount),
            RawQuantitySample(date: dt(2026, 12, 7, 0, 0), value: 900, metric: .stepCount),
        ]
        let days = HealthAggregator.aggregate(workouts: workouts, quantities: quantities, calendar: cal())
        #expect(days.count == 2)
        #expect(days[0].date == dt(2026, 12, 6))
        #expect(days[0].steps == 100)
        #expect(days[0].workouts.first?.kind == .walking)
        #expect(days[1].date == dt(2026, 12, 7))
        #expect(days[1].steps == 900)
        #expect(days[1].workouts.first?.kind == .running)
    }

    // MARK: - 累计量求和

    @Test("步数与活动能量按日求和，能量保留一位小数")
    func quantitySums() {
        let quantities = [
            RawQuantitySample(date: dt(2026, 12, 7, 8, 0), value: 1000, metric: .stepCount),
            RawQuantitySample(date: dt(2026, 12, 7, 18, 0), value: 2500, metric: .stepCount),
            RawQuantitySample(date: dt(2026, 12, 7, 9, 0), value: 100.5, metric: .activeEnergyBurned),
            RawQuantitySample(date: dt(2026, 12, 7, 19, 0), value: 40.5, metric: .activeEnergyBurned),
        ]
        let days = HealthAggregator.aggregate(quantities: quantities, calendar: cal())
        #expect(days[0].steps == 3500)
        #expect(days[0].activeEnergyKcal == 141.0)
    }

    // MARK: - 聚合顺序稳定

    @Test("输入乱序不影响输出（日期升序、运动按开始时刻/类型排序）")
    func stableOrder() {
        let baseSleep = [
            sleep(dt(2026, 12, 7, 23, 0), dt(2026, 12, 8, 6, 0), .asleepCore),
            sleep(dt(2026, 12, 6, 23, 0), dt(2026, 12, 7, 6, 0), .asleepCore),
        ]
        let baseWorkouts = [
            RawWorkoutSample(kind: .cycling, start: dt(2026, 12, 7, 9, 0), durationMinute: 30),
            RawWorkoutSample(kind: .running, start: dt(2026, 12, 7, 8, 0), durationMinute: 20),
        ]
        let baseHeart = [
            RawHeartSample(date: dt(2026, 12, 7, 8, 0), value: 58, metric: .restingHeartRate),
            RawHeartSample(date: dt(2026, 12, 6, 8, 0), value: 60, metric: .restingHeartRate),
        ]
        let forward = HealthAggregator.aggregate(
            sleep: baseSleep, heart: baseHeart, workouts: baseWorkouts, calendar: cal())
        let shuffled = HealthAggregator.aggregate(
            sleep: baseSleep.reversed(), heart: baseHeart.reversed(),
            workouts: baseWorkouts.reversed(), calendar: cal())
        #expect(forward == shuffled)
        #expect(forward.map(\.date) == [dt(2026, 12, 6), dt(2026, 12, 7), dt(2026, 12, 8)])
        #expect(forward[1].workouts.map(\.kind) == [.running, .cycling])
    }

    @Test("没有任何原始样本时返回空数组")
    func aggregateEmpty() {
        #expect(HealthAggregator.aggregate(calendar: cal()).isEmpty)
    }

    // MARK: - 中文摘要

    @Test("空数据返回明确的「暂无数据」，不拼出 0")
    func emptySummary() {
        #expect(HealthSummaryComposer.compose(days: []).isEmpty)
        #expect(HealthSummaryComposer.compose(days: []).lines == [HealthSummary.noDataText])
        #expect(HealthSummary.noDataText.contains("暂无数据"))
        // 只有空壳日（无任何指标）也算空
        let emptyDays = [HealthDay(date: dt(2026, 12, 7)), HealthDay(date: dt(2026, 12, 8))]
        #expect(HealthSummaryComposer.compose(days: emptyDays).isEmpty)
    }

    @Test("近 7 天睡眠均值与深睡占比")
    func sevenDaySleepAverage() {
        var days: [HealthDay] = []
        for offset in 0..<7 {
            let day = cal().date(byAdding: .day, value: -offset, to: dt(2026, 12, 8))!
            days.append(HealthDay(
                date: cal().startOfDay(for: day),
                sleep: HealthSleepSummary(inBedMinute: 480, asleepMinute: 420, deepMinute: 84)
            ))
        }
        let summary = HealthSummaryComposer.compose(days: days)
        #expect(summary.lines.count == 1)
        #expect(summary.lines[0].contains("平均 7 小时"))
        #expect(summary.lines[0].contains("7 天有记录"))
        #expect(summary.lines[0].contains("深睡占比 20%"))
        #expect(!summary.isEmpty)
    }

    @Test("超过 7 天时只取最近 7 天")
    func summaryUsesLastSevenDays() {
        var days: [HealthDay] = []
        for offset in 0..<10 {
            let day = cal().date(byAdding: .day, value: -offset, to: dt(2026, 12, 8))!
            days.append(HealthDay(date: cal().startOfDay(for: day), steps: 1000 + offset))
        }
        days.append(HealthDay(date: dt(2026, 11, 1), restingHeartRate: 99))
        let summary = HealthSummaryComposer.compose(days: days)
        #expect(!summary.lines.contains { $0.contains("99") })
        #expect(summary.isEmpty)
    }

    @Test("静息心率趋势：上升/下降/基本平稳都成句")
    func restingTrend() {
        func days(_ values: [Int]) -> [HealthDay] {
            values.enumerated().map { index, value in
                HealthDay(date: dt(2026, 12, 1 + index), restingHeartRate: value)
            }
        }
        let rising = HealthSummaryComposer.compose(days: days([58, 59, 60, 66, 67, 68]))
        #expect(rising.lines.contains { $0.contains("上升约 8 次/分") })
        let falling = HealthSummaryComposer.compose(days: days([70, 69, 68, 60, 59, 58]))
        #expect(falling.lines.contains { $0.contains("下降约 10 次/分") })
        let stable = HealthSummaryComposer.compose(days: days([60, 60, 61, 60, 61, 60]))
        #expect(stable.lines.contains { $0.contains("基本平稳") })
        // 少于 4 天不给趋势
        let few = HealthSummaryComposer.compose(days: days([60, 62, 64]))
        #expect(few.lines.contains { $0.contains("平均 62 次/分") })
        #expect(!few.lines.contains { $0.contains("平稳") || $0.contains("上升") || $0.contains("下降") })
    }

    @Test("HRV 区间输出 min–max，单值时只写一个数")
    func hrvRange() {
        let range = HealthSummaryComposer.compose(days: [
            HealthDay(date: dt(2026, 12, 1), hrvSdnnMillis: 47),
            HealthDay(date: dt(2026, 12, 2), hrvSdnnMillis: 38),
            HealthDay(date: dt(2026, 12, 3), hrvSdnnMillis: 42.5),
        ])
        #expect(range.lines.contains { $0.contains("HRV（SDNN）：38–47 毫秒") })
        let single = HealthSummaryComposer.compose(days: [HealthDay(date: dt(2026, 12, 1), hrvSdnnMillis: 42)])
        #expect(single.lines.contains { $0.contains("HRV（SDNN）：42 毫秒") })
    }

    @Test("运动次数与时长合计")
    func workoutTotals() {
        let summary = HealthSummaryComposer.compose(days: [
            HealthDay(date: dt(2026, 12, 6), workouts: [
                HealthWorkoutSummary(kind: .running, start: dt(2026, 12, 6, 8, 0), durationMinute: 32),
            ]),
            HealthDay(date: dt(2026, 12, 7), workouts: [
                HealthWorkoutSummary(kind: .cycling, start: dt(2026, 12, 7, 8, 0), durationMinute: 63),
                HealthWorkoutSummary(kind: .strength, start: dt(2026, 12, 7, 20, 0), durationMinute: 0),
            ]),
        ])
        #expect(summary.lines.contains { $0.contains("近 7 天 3 次") && $0.contains("1 小时 35 分") })
    }

    @Test("某类指标缺失时不输出该行（不写 0 次 / 0 分钟）")
    func noZeroPlaceholders() {
        let days = (0..<5).map { offset in
            HealthDay(date: dt(2026, 12, 1 + offset), sleep: HealthSleepSummary(asleepMinute: 400))
        }
        let summary = HealthSummaryComposer.compose(days: days)
        #expect(summary.lines.count == 1)
        #expect(summary.lines[0].contains("睡眠"))
        #expect(!summary.lines.contains { $0.contains("运动") || $0.contains("0 次") })
        #expect(!summary.lines.contains { $0.contains("静息心率") || $0.contains("HRV") })
    }

    @Test("时长文案与运动类型中文名")
    func durationTextAndWorkoutTitles() {
        #expect(HealthSummaryComposer.durationText(0) == "0 分钟")
        #expect(HealthSummaryComposer.durationText(45) == "45 分钟")
        #expect(HealthSummaryComposer.durationText(60) == "1 小时")
        #expect(HealthSummaryComposer.durationText(90) == "1 小时 30 分")
        #expect(HealthSummaryComposer.durationText(-5) == "0 分钟")
        #expect(HealthWorkoutKind.running.title == "跑步")
        #expect(HealthWorkoutKind.walking.title == "步行")
        #expect(HealthWorkoutKind.cycling.title == "骑行")
        #expect(HealthWorkoutKind.strength.title == "力量训练")
        #expect(HealthWorkoutKind.other.title == "其他运动")
    }

    @Test("运动可选字段按原样保留（能量/距离缺失为 nil）")
    func workoutOptionalFields() {
        let days = HealthAggregator.aggregate(workouts: [
            RawWorkoutSample(kind: .running, start: dt(2026, 12, 7, 8, 0), durationMinute: 32,
                             energyKcal: 310, distanceMeter: 5200),
            RawWorkoutSample(kind: .strength, start: dt(2026, 12, 7, 20, 0), durationMinute: 40),
        ], calendar: cal())
        #expect(days[0].workouts.count == 2)
        #expect(days[0].workouts[0].energyKcal == 310)
        #expect(days[0].workouts[0].distanceMeter == 5200)
        #expect(days[0].workouts[1].energyKcal == nil)
        #expect(days[0].workouts[1].distanceMeter == nil)
    }

    @Test("聚合出的 HealthDay 日期都是当地 0 点")
    func aggregatedDatesAreMidnight() {
        let days = HealthAggregator.aggregate(
            heart: [RawHeartSample(date: dt(2026, 12, 7, 15, 42), value: 60, metric: .restingHeartRate)],
            calendar: cal())
        #expect(days[0].date == dt(2026, 12, 7))
        let components = cal().dateComponents([.hour, .minute, .second], from: days[0].date)
        #expect(components.hour == 0 && components.minute == 0 && components.second == 0)
    }
}
