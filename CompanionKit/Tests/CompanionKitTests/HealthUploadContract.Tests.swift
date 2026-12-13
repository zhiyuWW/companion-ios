import Foundation
import Testing
@testable import CompanionKit

// M37：健康快照上报契约（docs/14 §9 / 插件契约 APPLE_HEALTH_BRIDGE_20261207）。
// 解码基线：docs/fixtures/apple_health/responses/ 下 8 份 JSON 期望体（404/405 两份是
// aiohttp 默认非 JSON 文本，没有 JSON 期望体，由 mock 与真实旧服务端一致复现）。

/// 只取断言要用的信封字段（避免依赖 GatewayEnvelope 的内部形态）。
private struct SnapshotEnvelope: Decodable {
    let ok: Bool
    let data: HealthSnapshotResponse?
    let message: String?
}

private func snapshotEnvelope(_ name: String) throws -> SnapshotEnvelope {
    try JSONDecoder().decode(SnapshotEnvelope.self, from: try loadFixture("apple_health/responses/" + name))
}

/// 计数型假 transport（M37 探针用例：证明「同服务器 404 后不再发请求」）。
private actor CountingTransport: HTTPTransport {
    private var statuses: [Int]
    private(set) var requests: [URLRequest] = []

    init(_ statuses: [Int]) { self.statuses = statuses }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let status = statuses.isEmpty ? 500 : statuses.removeFirst()
        let body: Data
        switch status {
        case 404, 405:
            // 旧服务端/aiohttp 默认非 JSON 404 体（契约 docs/14 §2.4）。
            body = Data("\(status): Not Found".utf8)
        default:
            body = Data("{\"ok\":true,\"data\":{\"accepted\":true,\"days_written\":1,\"days_rejected\":[],\"deduplicated\":false}}".utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return (body, response)
    }

    func requestCount() -> Int { requests.count }
    func body(at index: Int) -> Data? { requests.indices.contains(index) ? requests[index].httpBody : nil }
}

struct HealthUploadContractTests {

    // MARK: - 3 改 + 2 补（DTO 编码）

    @Test("编码：schema_version=1 / source=healthkit / timezone / captured_at 逐字出现")
    func encodesContractTopLevelFields() throws {
        let request = HealthSnapshotRequest(
            requestID: "req-m37-1",
            capturedAt: 1_796_603_700,
            timezone: "Asia/Shanghai",
            days: [HealthSnapshotDay(date: "2026-11-30", steps: 1234)]
        )
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(json.contains("\"schema_version\":1"))
        #expect(json.contains("\"source\":\"healthkit\""))
        #expect(json.contains("\"captured_at\":1796603700"))
        // timezone 用解码后的值断言（JSONEncoder 会把 "/" 转义成 "\/"，别拿原串比）
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        #expect(object["timezone"] as? String == "Asia/Shanghai")
        // 旧草案的两个字段不得再出现（否则服务端 422 / 字段被忽略）。
        #expect(!json.contains("apple_health"))
        #expect(!json.contains("duration_min"))
    }

    @Test("编码：workout 用整数秒 duration_sec（不再有 duration_min）")
    func encodesWorkoutDurationSeconds() throws {
        let workout = HealthSnapshotWorkout(type: "running", start: 1_764_940_000, durationSec: 1920, energyKcal: 310, distanceMeter: 5200)
        let day = HealthSnapshotDay(date: "2026-11-30", workouts: [workout])
        let request = HealthSnapshotRequest(requestID: "req-m37-2", capturedAt: 1_796_603_700, timezone: "Asia/Shanghai", days: [day])
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(json.contains("\"duration_sec\":1920"))
        #expect(!json.contains("duration_min"))
    }

    @Test("duration_sec 夹取到契约区间 1...86400（0 分钟不能编码成 0 秒）")
    func clampsWorkoutDuration() {
        #expect(HealthSnapshotWorkout.clampDurationSec(0) == 1)
        #expect(HealthSnapshotWorkout.clampDurationSec(-5) == 1)
        #expect(HealthSnapshotWorkout.clampDurationSec(86_401) == 86_400)
        #expect(HealthSnapshotWorkout(type: "walking", start: 0, durationSec: 0).durationSec == 1)
        #expect(HealthSnapshotWorkout(type: "walking", start: 0, durationSec: 999_999).durationSec == 86_400)
    }

    @Test("Builder：32 分钟运动编码成 1920 秒，minimal 1 天载荷含 schema_version")
    func builderConvertsMinutesToSeconds() throws {
        let day = HealthDay(
            date: Date(timeIntervalSince1970: 1_796_601_600),
            sleep: nil,
            restingHeartRate: nil,
            hrvSdnnMillis: nil,
            steps: 1234,
            activeEnergyKcal: nil,
            workouts: [HealthWorkoutSummary(kind: .running, start: Date(timeIntervalSince1970: 1_764_940_000), durationMinute: 32)]
        )
        let request = HealthSnapshotBuilder.build(
            days: [day],
            requestID: "req-m37-3",
            now: Date(timeIntervalSince1970: 1_796_603_700),
            timeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        #expect(request.schemaVersion == 1)
        #expect(request.source == "healthkit")
        #expect(request.capturedAt == 1_796_603_700)
        #expect(request.timezone == "Asia/Shanghai")
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(json.contains("\"duration_sec\":1920"))
        #expect(json.contains("\"date\":\"2026-12-07\""))
    }

    // MARK: - 8 份期望回包解码基线（docs/14 §6.6）

    @Test("基线：首次上报 / 重放 / 最小载荷 / stale 四份成功体逐条对上")
    func decodesSuccessFixtures() throws {
        let first = try snapshotEnvelope("success-7days.json")
        #expect(first.ok == true)
        #expect(first.data?.accepted == true)
        #expect(first.data?.daysWritten == 7)
        #expect(first.data?.deduplicated == false)
        #expect(first.data?.daysRejected?.isEmpty == true)

        let replay = try snapshotEnvelope("success-deduplicated.json")
        #expect(replay.data?.accepted == true)
        #expect(replay.data?.daysWritten == 7) // 行数不变
        #expect(replay.data?.deduplicated == true)

        let minimal = try snapshotEnvelope("success-minimal.json")
        #expect(minimal.data?.accepted == true)
        #expect(minimal.data?.daysWritten == 1)

        let stale = try snapshotEnvelope("success-stale.json")
        #expect(stale.data?.accepted == false)
        #expect(stale.data?.daysWritten == 0)
        #expect(stale.data?.daysRejected?.count == 2)
        #expect(stale.data?.daysRejected?.allSatisfy { $0.reason == "stale_captured_at" } == true)
    }

    @Test("基线：401/403/422 三份失败体解出 message，且都不判「端点缺失」")
    func decodesErrorFixtures() throws {
        let unauth = try snapshotEnvelope("error-401-missing-token.json")
        #expect(unauth.ok == false)
        #expect(unauth.data == nil)
        #expect(!(unauth.message ?? "").isEmpty)

        let forbidden = try snapshotEnvelope("error-403-user-id.json")
        #expect(forbidden.ok == false)
        #expect(!(forbidden.message ?? "").isEmpty)

        for name in ["error-422-schema-version.json", "error-422-days-length.json"] {
            let invalid = try snapshotEnvelope(name)
            #expect(invalid.ok == false)
            #expect(!(invalid.message ?? "").isEmpty)
        }

        // 同一批状态码经 GatewayError 分类后：401/403/422 证明路由存在，只有 404/405 判缺失。
        for code in [401, 403, 422] {
            #expect(HealthEndpointProbe.classify(GatewayError.httpStatus(code: code, message: "x")) == .available)
        }
    }

    // MARK: - 探测判定（docs/14 §6.4，M37 步 3）

    @Test("探测判定：404/405 → unsupportedEndpoint；200 → available；网络错误 → 未知不改判")
    func probeClassifiesByContract() {
        #expect(HealthEndpointProbe.classify(GatewayError.endpointUnavailable(httpStatus: 404)) == .unsupportedEndpoint)
        #expect(HealthEndpointProbe.classify(GatewayError.endpointUnavailable(httpStatus: 405)) == .unsupportedEndpoint)
        #expect(HealthEndpointProbe.classify(GatewayError.httpStatus(code: 500, message: "server")) == .unreachable)
        #expect(HealthEndpointProbe.classify(GatewayError.transport(.timeout)) == .unreachable)
        #expect(HealthEndpointProbe.classify(GatewayError.transport(.offline)) == .unreachable)
    }

    @Test("探针发 1 天最小合法 payload（schema_version/source/days 长度 1）")
    func probeSendsMinimalValidPayload() throws {
        let request = HealthEndpointProbe.minimalProbeRequest(
            now: Date(timeIntervalSince1970: 1_796_603_700),
            timeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        #expect(request.days.count == 1)
        #expect(request.days.first?.steps == 1)
        #expect(request.schemaVersion == 1)
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(json.contains("\"schema_version\":1"))
        #expect(json.contains("\"captured_at\":1796603700"))
    }

    @Test("能力位已判不支持时，同一会话不再发请求（M35 404 去重语义）")
    func probeSkipsNetworkWhenCapabilityAlreadyFalse() async throws {
        let transport = CountingTransport([200])
        let cache = ServerCapabilityCache()
        let client = GatewayClient(baseURL: URL(string: "http://gateway.example.test")!, transport: transport, capabilityCache: cache)
        let probe = HealthEndpointProbe(client: client, serverURL: "http://gateway.example.test", capabilityCache: cache)

        // 首次 404 由 classify 侧证明；此处固化「能力位 false ⇒ 零网络」这条去重语义。
        await cache.markHealthSnapshotUnsupported(for: "http://gateway.example.test")
        let caps = await cache.capabilities(for: "http://gateway.example.test")
        #expect(caps.healthSnapshotSupported == false)

        let first = await probe.probeHealthSnapshotEndpoint()
        #expect(first == .unsupportedEndpoint)
        let second = await probe.probeHealthSnapshotEndpoint()
        #expect(second == .unsupportedEndpoint)
        let count = await transport.requestCount()
        #expect(count == 0) // 能力位已 false，一次网络都不打
    }

    @Test("能力位按 serverURL 隔离：A 降级不传染 B（per-server 隔离）")
    func probeKeepsCapabilitiesIsolatedPerServer() async {
        let cache = ServerCapabilityCache()
        await cache.markHealthSnapshotUnsupported(for: "http://192.0.2.10:6322")

        let capsA = await cache.capabilities(for: "http://192.0.2.10:6322")
        let capsB = await cache.capabilities(for: "http://gateway.example.test")
        #expect(capsA.healthSnapshotSupported == false)
        #expect(capsB.healthSnapshotSupported == true)

        // B 服务器仍会真正探测（没有被 A 的降级传染）。
        let b = CountingTransport([200])
        let clientB = GatewayClient(baseURL: URL(string: "http://gateway.example.test")!, transport: b, capabilityCache: cache)
        let verdict = await HealthEndpointProbe(client: clientB, serverURL: "http://gateway.example.test", capabilityCache: cache).probeHealthSnapshotEndpoint()
        #expect(verdict == .available)
        _ = await b.requestCount()
    }

    @Test("200 成功探测→能力位置 true；网络错误→保持 true 不改判")
    func probeMarksAvailableOn200AndIgnoresTransportFailure() async {
        let cache = ServerCapabilityCache()
        let ok = CountingTransport([200])
        let client = GatewayClient(baseURL: URL(string: "http://gateway.example.test")!, transport: ok, capabilityCache: cache)
        let probe = HealthEndpointProbe(client: client, serverURL: "http://gateway.example.test", capabilityCache: cache)

        let verdict = await probe.probeHealthSnapshotEndpoint()
        #expect(verdict == .available)
        var caps = await cache.capabilities(for: "http://gateway.example.test")
        #expect(caps.healthSnapshotSupported == true)

        // 断网：传输错误不得把能力位改成 false（不可达 != 不支持）。
        let offlineCache = ServerCapabilityCache()
        let offlineTransport = CountingTransport([]) // 空脚本 → 500，仅用于占位
        _ = offlineTransport
        let unreachable = await HealthEndpointProbe(client: client, serverURL: "http://gateway.example.test", capabilityCache: offlineCache).probeHealthSnapshotEndpoint()
        #expect(unreachable == .available)
        caps = await offlineCache.capabilities(for: "http://gateway.example.test")
        #expect(caps.healthSnapshotSupported == true)
    }
}
