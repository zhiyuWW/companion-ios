import Testing
import Foundation
@testable import CompanionKit

@Suite("首页健康速览 A9")
struct HealthQuickSummaryTests {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private var today: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10))! }

    private func day(_ offset: Int, steps: Int? = nil, resting: Int? = nil,
                     sleepMinutes: Int? = nil, workouts: [HealthWorkoutSummary] = []) -> HealthDay {
        let date = calendar.date(byAdding: .day, value: offset, to: today)!
        var result = HealthDay(date: date)
        result.steps = steps
        result.restingHeartRate = resting
        if let sleepMinutes {
            result.sleep = HealthSleepSummary(inBedMinute: sleepMinutes, asleepMinute: sleepMinutes)
        }
        result.workouts = workouts
        return result
    }

    @Test func 今日步数千分位与三列指标() {
        let summary = HealthQuickComposer.compose(
            availability: .available,
            days: [day(0, steps: 12345, resting: 62, sleepMinutes: 450)],
            bloodPressure: BloodPressureReading(systolic: 118, diastolic: 76),
            capturedAt: today, now: today, calendar: calendar
        )
        #expect(summary.primaryLine == "12,345 步")
        #expect(summary.metrics.map(\.label) == ["昨晚睡眠", "静息心率", "最近血压"])
        #expect(summary.metrics.map(\.value) == ["7.5 h", "62 bpm", "118/76"])
        #expect(summary.secondaryLine == "睡 7.5h · 62 次/分")
        #expect(summary.lastUpdated == today)
    }

    @Test func 缺数据显示双横线() {
        let summary = HealthQuickComposer.compose(
            availability: .available, days: [], bloodPressure: nil, now: today, calendar: calendar
        )
        #expect(summary.metrics.map(\.value) == ["--", "--", "--"])
        #expect(summary.primaryLine == "健康摘要已读取")
        #expect(summary.secondaryLine == "点此打开健康作息面板")
        #expect(summary.exerciseLine == nil)
    }

    @Test func olderWakeDayIsNotLastNight() {
        let summary = HealthQuickComposer.compose(availability: .available,
            days: [day(-1, sleepMinutes: 420)], now: today, calendar: calendar)
        #expect(summary.metrics.first?.value == "--")
        #expect(summary.primaryLine == "健康摘要已读取")
        #expect(!summary.secondaryLine.contains("7.0"))
    }

    @Test func 无今日步数时回落到睡眠与心率() {
        let sleepOnly = HealthQuickComposer.compose(
            availability: .available, days: [day(0, sleepMinutes: 420)], now: today, calendar: calendar
        )
        #expect(sleepOnly.primaryLine == "昨晚睡 7.0 小时")
        let restingOnly = HealthQuickComposer.compose(
            availability: .available, days: [day(-2, resting: 66)], now: today, calendar: calendar
        )
        #expect(restingOnly.primaryLine == "心率 66 次/分")
    }

    @Test func 不可用态中文降级且不显示假数据() {
        let unsupported = HealthQuickComposer.compose(
            availability: .unsupportedCapability, days: [day(0, steps: 9000)], now: today, calendar: calendar
        )
        #expect(unsupported.primaryLine == "当前签名不支持健康读取")
        #expect(unsupported.secondaryLine == "点此查看兼容说明")
        #expect(unsupported.metrics.allSatisfy { $0.value == "--" })
        #expect(unsupported.lastUpdated == nil)
        #expect(HealthQuickComposer.compose(availability: .notDetermined, days: [], now: today, calendar: calendar)
            .primaryLine == "需要健康读取权限")
        #expect(HealthQuickComposer.compose(availability: .denied, days: [], now: today, calendar: calendar)
            .secondaryLine == "点此去系统设置开启")
        #expect(HealthQuickComposer.compose(availability: .noData, days: [], now: today, calendar: calendar)
            .primaryLine == "今日暂无健康记录")
    }

    @Test func unavailableHidesAllPreviouslyReadMetrics() {
        let workout = HealthWorkoutSummary(kind: .running, start: today, durationMinute: 42)
        for state: HealthAvailability in [.denied, .notDetermined, .noData, .unsupportedCapability] {
            let summary = HealthQuickComposer.compose(availability: state,
                days: [day(0, steps: 100, resting: 62, sleepMinutes: 420, workouts: [workout])],
                bloodPressure: BloodPressureReading(systolic: 120, diastolic: 80),
                capturedAt: today, now: today, calendar: calendar)
            #expect(summary.metrics.allSatisfy { $0.value == HealthQuickComposer.missingValue })
            #expect(summary.exerciseLine == nil)
            #expect(summary.lastUpdated == nil)
        }
    }

    @Test func 最近运动行取最新一条() {
        let older = HealthWorkoutSummary(kind: .walking, start: today.addingTimeInterval(-86400), durationMinute: 20)
        let newer = HealthWorkoutSummary(kind: .running, start: today.addingTimeInterval(-3600), durationMinute: 42)
        let summary = HealthQuickComposer.compose(
            availability: .available, days: [day(0, workouts: [older, newer])], now: today, calendar: calendar
        )
        #expect(summary.exerciseLine == "最近运动：跑步 · 42 分钟")
    }

    @Test func latestWorkoutSurvivesNewerStepsOnlyDay() {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let walk = HealthWorkoutSummary(kind: .walking, start: yesterday, durationMinute: 25)
        let summary = HealthQuickComposer.compose(availability: .available,
            days: [day(0, steps: 123), day(-1, workouts: [walk])], now: today, calendar: calendar)
        #expect(summary.primaryLine == "123 步")
        #expect(summary.exerciseLine == "最近运动：步行 · 25 分钟")
    }

    @Test func 血压缺一侧显示双横线() {
        #expect(BloodPressureReading(systolic: 120, diastolic: nil).displayText == "--")
        #expect(BloodPressureReading(systolic: 120, diastolic: 80).displayText == "120/80")
        #expect(HealthQuickComposer.stepsText(0) == "0 步")
        #expect(HealthQuickComposer.stepsText(1000) == "1,000 步")
    }
}
