import Foundation
import Testing
@testable import CompanionKit

// M14c 启动性能审计：PerformanceTrace 纯逻辑（阶段累计 / 排序 / 未打点容错 / 可关闭 / 序列化）。

/// 可注入的假单调时钟（毫秒）。
private final class FakeClock: @unchecked Sendable {
    var milliseconds: Double
    init(_ value: Double = 0) { milliseconds = value }
}

@Suite("PerformanceTrace 启动计时")
struct PerformanceTraceTests {
    private func makeTrace(enabled: Bool = true, clock: FakeClock) -> PerformanceTrace {
        PerformanceTrace(enabled: enabled, now: { clock.milliseconds })
    }

    @Test func stageOffsetsAreCumulative() {
        let clock = FakeClock(1000)
        let trace = makeTrace(clock: clock)
        trace.begin()
        clock.milliseconds = 1012
        trace.mark(.firstFrame)
        clock.milliseconds = 1100
        trace.mark(.pairingReady)

        let snapshot = trace.snapshot()
        #expect(snapshot.marks.map(\.stage) == [.processStart, .firstFrame, .pairingReady])
        #expect(snapshot.marks.map(\.offsetMilliseconds) == [0, 12, 100])
        #expect(snapshot.marks.map(\.deltaMilliseconds) == [nil, 12, 88])
        #expect(snapshot.totalMilliseconds == 100)
    }

    @Test func snapshotSortsMarksByOffset() {
        let trace = makeTrace(clock: FakeClock(1000))
        trace.mark(.processStart, at: 1000)
        trace.mark(.pairingReady, at: 1100)
        trace.mark(.firstFrame, at: 1050) // 乱序打点：仍按真实偏移排序

        let snapshot = trace.snapshot()
        #expect(snapshot.marks.map(\.stage) == [.processStart, .firstFrame, .pairingReady])
        #expect(snapshot.marks.map(\.offsetMilliseconds) == [0, 50, 100])
    }

    @Test func missingStagesAreTolerated() {
        let trace = makeTrace(clock: FakeClock(500))
        trace.begin()
        let onlyStart = trace.snapshot()
        #expect(onlyStart.marks.count == 1)
        #expect(onlyStart.offsetMilliseconds(for: .firstFrame) == nil)
        #expect(onlyStart.offsetMilliseconds(for: .pairingReady) == nil)
        #expect(onlyStart.totalMilliseconds == 0)
        #expect(onlyStart.formatted == "启动 0 ms")

        let clock = FakeClock(500)
        let partial = makeTrace(clock: clock)
        partial.mark(.firstFrame) // 未 begin：隐式以本次为起点
        #expect(partial.snapshot().marks.map(\.stage) == [.firstFrame])
        #expect(partial.snapshot().marks.first?.deltaMilliseconds == nil)
        #expect(partial.snapshot().totalMilliseconds == 0)
    }

    @Test func emptyTraceHasNoSnapshotData() {
        let trace = makeTrace(clock: FakeClock(0))
        let snapshot = trace.snapshot()
        #expect(snapshot.isEmpty)
        #expect(snapshot.totalMilliseconds == nil)
        #expect(snapshot.formatted == nil)
        #expect(trace.formattedSummary() == nil)
    }

    @Test func disabledTraceRecordsNothing() {
        let clock = FakeClock(42)
        let trace = makeTrace(enabled: false, clock: clock)
        trace.begin()
        trace.mark(.firstFrame, at: 50)
        trace.mark(.pairingReady, at: 60)
        #expect(trace.isEnabled == false)
        #expect(trace.snapshot().isEmpty)

        trace.isEnabled = true
        clock.milliseconds = 100
        trace.mark(.firstFrame)
        #expect(trace.snapshot().marks.map(\.stage) == [.firstFrame])
        #expect(trace.snapshot().totalMilliseconds == 0)
    }

    @Test func duplicateStageKeepsFirstMark() {
        let trace = makeTrace(clock: FakeClock(0))
        trace.mark(.processStart, at: 0)
        trace.mark(.firstFrame, at: 10)
        trace.mark(.firstFrame, at: 999)
        #expect(trace.snapshot().offsetMilliseconds(for: .firstFrame) == 10)
    }

    @Test func timestampBeforeOriginClampsToZero() {
        let trace = makeTrace(clock: FakeClock(100))
        trace.mark(.processStart, at: 100)
        trace.mark(.firstFrame, at: 40) // 早于起点：按 0 偏移容错，不产生负值
        #expect(trace.snapshot().offsetMilliseconds(for: .firstFrame) == 0)
    }

    @Test func snapshotSerializationRoundTrip() throws {
        let clock = FakeClock(2000)
        let trace = makeTrace(clock: clock)
        trace.begin()
        clock.milliseconds = 2043
        trace.mark(.firstFrame)
        clock.milliseconds = 2150
        trace.mark(.pairingReady)

        let snapshot = trace.snapshot()
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(LaunchTraceSnapshot.self, from: data)
        #expect(decoded == snapshot)
        #expect(decoded.formatted == "启动 150 ms（首帧 43 ms · 配对就绪 150 ms）")
    }

    @Test func formattedSummaryIsStable() {
        let clock = FakeClock(10)
        let trace = makeTrace(clock: clock)
        trace.begin()
        clock.milliseconds = 22
        trace.mark(.firstFrame)
        clock.milliseconds = 110
        trace.mark(.pairingReady)
        #expect(trace.formattedSummary() == "启动 100 ms（首帧 12 ms · 配对就绪 100 ms）")
        #expect(LaunchTraceSnapshot.format(12.34) == "12.3")
    }

    @Test func resetClearsRecordedMarks() {
        let clock = FakeClock(0)
        let trace = makeTrace(clock: clock)
        trace.begin()
        clock.milliseconds = 30
        trace.mark(.firstFrame)
        trace.reset()
        #expect(trace.snapshot().isEmpty)

        clock.milliseconds = 500
        trace.begin()
        clock.milliseconds = 560
        trace.mark(.firstFrame)
        #expect(trace.snapshot().totalMilliseconds == 60)
    }
}
