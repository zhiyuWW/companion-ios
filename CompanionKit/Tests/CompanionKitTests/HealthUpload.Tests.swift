import Foundation
import Testing
@testable import CompanionKit

// MARK: - 替身

private struct StubProbe: HealthEndpointProbing {
    let result: HealthEndpointAvailability
    func probeHealthSnapshotEndpoint() async -> HealthEndpointAvailability { result }
}

/// 记录探测次数：验证「开关关闭 / 未启用重放」时连探测都不发生。
private actor ProbeSpy: HealthEndpointProbing {
    private(set) var calls = 0
    let result: HealthEndpointAvailability
    init(result: HealthEndpointAvailability) { self.result = result }
    func probeHealthSnapshotEndpoint() async -> HealthEndpointAvailability {
        calls += 1
        return result
    }
    func callCount() -> Int { calls }
}

private actor RecordingEnqueuer: HealthSnapshotEnqueuing {
    private(set) var calls: [(requestID: String, body: Data)] = []
    func enqueueHealthSnapshot(body: Data, requestID: String) async {
        calls.append((requestID, body))
    }
    func requestIDs() -> [String] { calls.map(\.requestID) }
    func bodies() -> [Data] { calls.map(\.body) }
}

// MARK: - 测试数据

private func day(
    _ date: String,
    sleep: HealthSleepSummary? = nil,
    restingHeartRate: Int? = nil,
    hrv: Double? = nil,
    steps: Int? = nil,
    energy: Double? = nil,
    workouts: [HealthWorkoutSummary] = []
) -> HealthDay {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let parts = date.split(separator: "-").compactMap { Int($0) }
    let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))!
    return HealthDay(
        date: start,
        sleep: sleep,
        restingHeartRate: restingHeartRate,
        hrvSdnnMillis: hrv,
        steps: steps,
        activeEnergyKcal: energy,
        workouts: workouts
    )
}

private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

@Suite("健康快照上报（M33）")
struct HealthUploadTests {

    @Test("请求体逐字 snake_case：request_id / captured_at / in_bed_min / duration_min")
    func requestUsesSnakeCaseKeys() throws {
        let sleep = HealthSleepSummary(inBedMinute: 470, asleepMinute: 431, deepMinute: 92, remMinute: 78, awakeCount: 3)
        let workout = HealthWorkoutSummary(kind: .running, start: Date(timeIntervalSince1970: 1_764_940_000), durationMinute: 32, energyKcal: 310, distanceMeter: 5200)
        let request = HealthSnapshotBuilder.build(
            days: [day("2026-12-07", sleep: sleep, restingHeartRate: 57, hrv: 42.5, steps: 8213, energy: 512, workouts: [workout])],
            requestID: "req-1",
            now: Date(timeIntervalSince1970: 1_765_000_000),
            timeZone: shanghai
        )
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String: Any]
        #expect(object["request_id"] as? String == "req-1")
        #expect(object["source"] as? String == "healthkit")
        #expect(object["captured_at"] as? Int == 1_765_000_000)
        #expect(object["timezone"] as? String == "Asia/Shanghai")
        let rows = object["days"] as! [[String: Any]]
        #expect(rows.count == 1)
        #expect(rows[0]["date"] as? String == "2026-12-07")
        #expect(rows[0]["resting_hr"] as? Int == 57)
        #expect(rows[0]["hrv_sdnn_ms"] as? Double == 42.5)
        let sleepObject = rows[0]["sleep"] as! [String: Any]
        #expect(sleepObject["in_bed_min"] as? Int == 470)
        #expect(sleepObject["asleep_min"] as? Int == 431)
        #expect(sleepObject["deep_min"] as? Int == 92)
        #expect(sleepObject["rem_min"] as? Int == 78)
        #expect(sleepObject["awake_count"] as? Int == 3)
        let workoutObject = (rows[0]["workouts"] as! [[String: Any]])[0]
        #expect(workoutObject["type"] as? String == "running")
        #expect(workoutObject["duration_sec"] as? Int == 1920) // M37：契约用整数秒（32 分钟 → 1920）
        #expect(workoutObject["energy_kcal"] as? Double == 310)
        #expect(workoutObject["distance_m"] as? Double == 5200)
    }

    @Test("缺失指标不编码成 0：没有 resting_hr / steps 键")
    func missingMetricsAreOmitted() throws {
        let request = HealthSnapshotBuilder.build(days: [day("2026-12-07", steps: 100)], requestID: "r", timeZone: shanghai)
        let rows = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String: Any])["days"] as! [[String: Any]]
        #expect(rows[0]["steps"] as? Int == 100)
        #expect(rows[0]["resting_hr"] == nil)
        #expect(rows[0]["hrv_sdnn_ms"] == nil)
        #expect(rows[0]["sleep"] == nil)
    }

    @Test("裁剪无指标的天：hasAnyMetric == false 不上报")
    func dropsEmptyDays() {
        let request = HealthSnapshotBuilder.build(days: [day("2026-12-07"), day("2026-12-06", steps: 9)], requestID: "r", timeZone: shanghai)
        #expect(request.days.map(\.date) == ["2026-12-06"])
    }

    @Test("最新在前、最多 30 天")
    func sortsDescendingAndCapsThirtyDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7))!
        let strings = (0..<35).map {
            HealthSnapshotBuilder.dayString(base.addingTimeInterval(Double(-$0) * 86_400), timeZone: shanghai)
        }
        let days = strings.enumerated().map { day($0.element, steps: $0.offset + 1) }
        let request = HealthSnapshotBuilder.build(days: days, requestID: "r", timeZone: shanghai)
        #expect(request.days.count == 30)
        #expect(request.days.first?.date == "2026-12-07")
        #expect(request.days.last?.date == strings[29])
    }

    @Test("同一天只留一条（按日期字符串去重）")
    func dedupesSameLocalDate() {
        let request = HealthSnapshotBuilder.build(days: [day("2026-12-07", steps: 1), day("2026-12-07", steps: 2)], requestID: "r", timeZone: shanghai)
        #expect(request.days.count == 1)
    }

    @Test("日期用传入时区格式化为 YYYY-MM-DD")
    func dateStringRespectsTimeZone() {
        // 2026-12-06T17:00:00Z = 上海 2026-12-07 01:00
        let instant = Date(timeIntervalSince1970: 1_796_586_000)
        #expect(HealthSnapshotBuilder.dayString(instant, timeZone: shanghai) == "2026-12-07")
        #expect(HealthSnapshotBuilder.dayString(instant, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-06")
    }

    @Test("source 固定、request_id 原样进 body")
    func sourceAndRequestIDAreFixed() throws {
        let request = HealthSnapshotBuilder.build(days: [day("2026-12-07", steps: 1)], requestID: "r-42", timeZone: shanghai)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String: Any]
        #expect(object["source"] as? String == "healthkit")
        #expect(object["request_id"] as? String == "r-42")
    }

    @Test("响应解码：缺失字段容忍、未知字段忽略")
    func responseDecodingToleratesMissingAndUnknown() throws {
        let json = #"{"accepted":true,"days_written":2,"future_field":"x"}"#
        let response = try JSONDecoder().decode(HealthSnapshotResponse.self, from: Data(json.utf8))
        #expect(response.accepted == true)
        #expect(response.daysWritten == 2)
        #expect(response.daysRejected == nil)
        let empty = try JSONDecoder().decode(HealthSnapshotResponse.self, from: Data("{}".utf8))
        #expect(empty.accepted == nil)
    }

    @Test("端点登记：V2-only、进 all、幂等键字段是 request_id")
    func endpointRegistration() {
        #expect(Endpoints.healthSnapshot.path == "/health/snapshot")
        #expect(Endpoints.healthSnapshot.isV2Only)
        #expect(Endpoints.all.contains(Endpoints.healthSnapshot))
        #expect(Endpoints.idempotencyKeyField(forPath: Endpoints.healthSnapshot.path) == "request_id")
    }

    @Test("探测分类：端点缺失 → unsupportedEndpoint（不可重试）")
    func probeClassifiesUnavailableEndpoint() {
        #expect(HealthEndpointProbe.classify(GatewayError.endpointUnavailable(httpStatus: 404)) == .unsupportedEndpoint)
    }

    @Test("探测分类：500 可重试 → unreachable；422 证明路由存在 → available")
    func probeClassifiesOtherStatuses() {
        #expect(HealthEndpointProbe.classify(GatewayError.httpStatus(code: 500, message: "server")) == .unreachable)
        #expect(HealthEndpointProbe.classify(GatewayError.httpStatus(code: 422, message: "schema")) == .available)
        #expect(HealthEndpointProbe.classify(GatewayError.httpStatus(code: 401, message: "auth")) == .available)
    }

    @Test("端点可用 → 入 Outbox，且 request_id 作幂等键")
    func uploadEnqueuesWhenAvailable() async {
        let enqueuer = RecordingEnqueuer()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .available), enqueuer: enqueuer, store: InMemoryHealthSnapshotStore())
        let outcome = await coordinator.upload([day("2026-12-07", steps: 5)], requestID: "req-a", timeZone: shanghai)
        #expect(outcome == .enqueued)
        #expect(await enqueuer.requestIDs() == ["req-a"])
    }

    @Test("7.5.7 缺端点 → 只本地留存，不入 Outbox")
    func uploadHoldsLocallyWhenUnsupported() async {
        let enqueuer = RecordingEnqueuer()
        let store = InMemoryHealthSnapshotStore()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .unsupportedEndpoint), enqueuer: enqueuer, store: store)
        let outcome = await coordinator.upload([day("2026-12-07", steps: 5)], requestID: "req-b", timeZone: shanghai)
        #expect(outcome == .heldLocallyOnly)
        #expect(await enqueuer.calls.isEmpty)
        #expect(await store.load().map(\.requestID) == ["req-b"])
    }

    @Test("网络不可达 → retryLater + 本地留存")
    func uploadRetriesLaterWhenUnreachable() async {
        let store = InMemoryHealthSnapshotStore()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .unreachable), enqueuer: RecordingEnqueuer(), store: store)
        #expect(await coordinator.upload([day("2026-12-07", steps: 5)], requestID: "req-c", timeZone: shanghai) == .retryLater)
        #expect(await store.load().count == 1)
    }

    @Test("空数据不产生请求、也不入队")
    func uploadSkipsEmptyDays() async {
        let enqueuer = RecordingEnqueuer()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .available), enqueuer: enqueuer, store: InMemoryHealthSnapshotStore())
        #expect(await coordinator.upload([day("2026-12-07")], requestID: "req-d", timeZone: shanghai) == .nothingToUpload)
        #expect(await enqueuer.calls.isEmpty)
    }

    @Test("重放：端点恢复后复用同一 request_id 入队并清空本地留存")
    func flushReplaysWithSameRequestID() async {
        let enqueuer = RecordingEnqueuer()
        let store = InMemoryHealthSnapshotStore()
        let held = HealthUploadCoordinator(probe: StubProbe(result: .unsupportedEndpoint), enqueuer: enqueuer, store: store)
        _ = await held.upload([day("2026-12-07", steps: 5)], requestID: "req-e", timeZone: shanghai)
        let recovered = HealthUploadCoordinator(probe: StubProbe(result: .available), enqueuer: enqueuer, store: store)
        #expect(await recovered.flushPendingSnapshots() == 1)
        #expect(await enqueuer.requestIDs() == ["req-e"])
        #expect(await store.load().isEmpty)
    }

    @Test("重放：端点仍缺失时保持留存、不发请求")
    func flushKeepsPendingWhenStillUnsupported() async {
        let store = InMemoryHealthSnapshotStore()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .unsupportedEndpoint), enqueuer: RecordingEnqueuer(), store: store)
        _ = await coordinator.upload([day("2026-12-07", steps: 5)], requestID: "req-f", timeZone: shanghai)
        #expect(await coordinator.flushPendingSnapshots() == 0)
        #expect(await store.load().count == 1)
    }

    @Test("开关关闭 → 不探测端点、不入队，返回 .disabled")
    func disabledSwitchSkipsProbeAndEnqueue() async {
        let probe = ProbeSpy(result: .available)
        let enqueuer = RecordingEnqueuer()
        let store = InMemoryHealthSnapshotStore()
        let coordinator = HealthUploadCoordinator(probe: probe, enqueuer: enqueuer, store: store)
        #expect(await coordinator.upload([day("2026-12-07", steps: 5)], isEnabled: false, requestID: "req-g", timeZone: shanghai) == .disabled)
        #expect(await probe.callCount() == 0)
        #expect(await enqueuer.calls.isEmpty)
        #expect(await store.load().isEmpty)
    }

    @Test("关闭投递 → 清空本机待发快照；重放也不探测不入队")
    func disabledDiscardsPendingAndSkipsFlush() async {
        let probe = ProbeSpy(result: .available)
        let enqueuer = RecordingEnqueuer()
        let store = InMemoryHealthSnapshotStore()
        await store.save(HealthPendingSnapshot(requestID: "req-h", body: Data("held".utf8), createdAt: Date()))
        let coordinator = HealthUploadCoordinator(probe: probe, enqueuer: enqueuer, store: store)
        #expect(await coordinator.discardPendingSnapshots() == 1)
        #expect(await store.load().isEmpty)
        #expect(await coordinator.flushPendingSnapshots(isEnabled: false) == 0)
        #expect(await probe.callCount() == 0)
        #expect(await enqueuer.calls.isEmpty)
    }

    @Test("开关打开（默认） → 按原逻辑探测并入队")
    func enabledSwitchKeepsOriginalBehavior() async {
        let enqueuer = RecordingEnqueuer()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .available), enqueuer: enqueuer, store: InMemoryHealthSnapshotStore())
        #expect(await coordinator.upload([day("2026-12-07", steps: 5)], requestID: "req-i", timeZone: shanghai) == .enqueued)
        #expect(await enqueuer.requestIDs() == ["req-i"])
    }

    @Test("打开但端点不可用 → 仍只留本机，不入队")
    func enabledButUnavailableStillHeldLocally() async {
        let enqueuer = RecordingEnqueuer()
        let store = InMemoryHealthSnapshotStore()
        let coordinator = HealthUploadCoordinator(probe: StubProbe(result: .unsupportedEndpoint), enqueuer: enqueuer, store: store)
        #expect(await coordinator.upload([day("2026-12-07", steps: 5)], isEnabled: true, requestID: "req-j", timeZone: shanghai) == .heldLocallyOnly)
        #expect(await enqueuer.calls.isEmpty)
        #expect(await store.load().map(\.requestID) == ["req-j"])
    }

    @Test("默认开关 = 开：AppSettings 默认值与旧设置缺键都补齐为 true")
    func defaultSwitchIsOn() throws {
        #expect(HealthUploadPolicy.defaultEnabled)
        #expect(AppSettings().healthUploadEnabled)
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"themeMode":"system","hapticsEnabled":false,"mapDisplay":"full","customAvatarPath":"","dayWallpaperPath":"","nightWallpaperPath":""}"#.utf8))
        #expect(legacy.healthUploadEnabled)
        #expect(legacy.hapticsEnabled == false)
    }
}
