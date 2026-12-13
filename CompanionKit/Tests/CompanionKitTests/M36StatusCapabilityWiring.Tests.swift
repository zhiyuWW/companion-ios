import Foundation
import Testing
@testable import CompanionKit

private let m36Base = "http://demo-gateway.example.test:6322"
private let m36Alt = "http://alt-gateway.example.test:6322"

private func decodeStatus(_ json: String) throws -> StatusData {
    try JSONDecoder().decode(StatusData.self, from: Data(json.utf8))
}

private func decodeHealth(_ json: String) throws -> HealthResponse {
    try JSONDecoder().decode(HealthResponse.self, from: Data(json.utf8))
}

private func m36Client(_ transport: any HTTPTransport, base: String = m36Base, cache: ServerCapabilityCache) -> GatewayClient {
    GatewayClient(
        baseURL: URL(string: base)!,
        transport: transport,
        capabilityCache: cache,
        tokenProvider: { "sess_demo_fake" }
    )
}

/// M36：`updateFromStatus` 移植 + App 层共享能力位 cache 接线 + UI 降级文案。
/// 服务端 7.5.7/7.5.8 无 V2-only 路由（docs/15 §2），这里只测纯逻辑，不真连网。
@Suite("M36 /status 能力位与共享 cache 接线")
struct M36StatusCapabilityWiringTests {

    /// ① /status 五键（presence / moment / life_signals / travel / qr_pairing）+ map 解析并写入对应位。
    @Test func statusCapabilitiesDriveAllBitsAndStatusProbed() async throws {
        let status = try decodeStatus(#"""
        {"api_version":"2.0","capabilities":{"presence":true,"moment":true,"life_signals":true,"travel":true,"qr_pairing":true,"map":true}}
        """#)
        let cache = ServerCapabilityCache()
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: status), for: m36Base)
        #expect(caps.presenceSupported)
        #expect(caps.momentSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.qrPairingSupported)
        #expect(caps.mapAvailable)
        #expect(caps.statusProbed)
    }

    /// ② 字段缺失不覆盖已有值；显式 false 才覆盖（life_signals / travel / qr_pairing 是 Bool?）。
    @Test func statusMissingKeysKeepOldValuesAndExplicitFalseOverrides() async throws {
        let cache = ServerCapabilityCache()
        let allOn = try decodeStatus(#"""
        {"api_version":"2.0","capabilities":{"presence":true,"moment":true,"life_signals":true,"travel":true,"qr_pairing":true}}
        """#)
        _ = await cache.update(fromStatus: StatusCapabilityFlags(status: allOn), for: m36Base)

        let partial = try decodeStatus(#"{"api_version":"2.0","capabilities":{"life_signals":false,"travel":false}}"#)
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: partial), for: m36Base)
        #expect(caps.lifeSignalsSupported == false)
        #expect(caps.travelEventsSupported == false)
        #expect(caps.travelPlanSupported == false)
        #expect(caps.momentSupported)
        #expect(caps.presenceSupported)
        #expect(caps.qrPairingSupported)
    }

    /// ③ **M38 行为反转**：/status 的 api_version=1.x 且无任何 V2 键 ⇒ **不再**一次全关（上游删除 blanket）；
    /// 位保持乐观默认，只有显式 false / 运行时 404/405 才降级。api_version 缺失同样不再全关。
    @Test func statusV1NoLongerBlanketDisablesV2Bits() async throws {
        let cache = ServerCapabilityCache()
        let status = try decodeStatus(#"{"api_version":"1.0","capabilities":{"room":true,"call":true}}"#)
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: status), for: m36Base)
        #expect(caps.momentSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.presenceSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.qrPairingSupported)
        #expect(caps.statusProbed)

        let missingVersion = try decodeStatus(#"{"capabilities":{}}"#)
        let cache2 = ServerCapabilityCache()
        let noVersionCaps = await cache2.update(fromStatus: StatusCapabilityFlags(status: missingVersion), for: m36Base)
        #expect(noVersionCaps.momentSupported)
        let declared = try decodeStatus(#"{"api_version":"1.0","capabilities":{"presence":true}}"#)
        let declaredCaps = await cache2.update(fromStatus: StatusCapabilityFlags(status: declared), for: m36Base)
        #expect(declaredCaps.presenceSupported)
    }

    /// ④ isV2 三种判据（api_version 2.* / presence / refresh_token），且 execution_path 不参与。
    @Test func healthIsV2UsesExactlyThreeCriteria() throws {
        let byVersion = try decodeHealth(#"{"api_version":"2.0"}"#)
        let byPresence = try decodeHealth(#"{"api_version":"1.0","features":{"presence":true}}"#)
        let byRefresh = try decodeHealth(#"{"api_version":"1.0","features":{"refresh_token":true}}"#)
        #expect(ServerCapabilityCache.isV2(byVersion))
        #expect(ServerCapabilityCache.isV2(byPresence))
        #expect(ServerCapabilityCache.isV2(byRefresh))
        let nativeButV1 = try decodeHealth(#"{"api_version":"1.0","execution_path":"v2_native"}"#)
        #expect(ServerCapabilityCache.isV2(nativeButV1) == false)
        #expect(nativeButV1.isProtocolV2)
    }

    /// ⑤ 切 serverURL 后能力位隔离：A 的降级不继承给 B，切回 A 仍保留 A 自己的位。
    @Test func capabilityBitsAreIsolatedPerServerURL() async throws {
        let cache = ServerCapabilityCache()
        _ = await cache.mark(.moment, false, for: m36Base)
        let a = await cache.capabilities(for: m36Base)
        let b = await cache.capabilities(for: m36Alt)
        #expect(a.momentSupported == false)
        #expect(b.momentSupported)
        let activeB = await cache.setActiveServer(m36Alt)
        #expect(activeB.momentSupported)
        let backToA = await cache.setActiveServer("  HTTP://DEMO-GATEWAY.EXAMPLE.TEST:6322/ ")
        #expect(backToA.momentSupported == false)
        #expect(backToA.serverURL == m36Base)
    }

    /// ⑥ App 层共享 cache 注入路径：同一 cache 的第二个 GatewayClient 直接吃到 404 降级，不再发请求。
    @Test func sharedCacheInjectionSkipsSecondRequest() async throws {
        let transport = ScriptedHTTPTransport([.json(404, #"{"ok":false,"message":"not found"}"#)])
        let cache = ServerCapabilityCache()
        let coordinator = ServerCapabilityCoordinator(cache: cache)
        _ = await coordinator.activate(m36Base)

        let first = m36Client(transport, cache: cache)
        let firstResult = try await first.uploadMoment(
            MomentUploadRequest(kind: "text", capturedAt: 1_700_000_000), idempotencyKey: "idem-m36-1"
        )
        #expect(firstResult.isSavedLocalOnly)
        #expect(firstResult.unsupportedOnServer == true)
        #expect(await transport.recordedRequests().count == 1)

        let second = m36Client(transport, cache: cache)
        let secondResult = try await second.uploadMoment(
            MomentUploadRequest(kind: "text", capturedAt: 1_700_000_001), idempotencyKey: "idem-m36-2"
        )
        #expect(secondResult.isSavedLocalOnly)
        #expect(await transport.recordedRequests().count == 1)
        let snap = await coordinator.snapshot(for: m36Base)
        #expect(snap.momentSupported == false)
    }

    /// ⑦ 降级文案逐字（docs/15 §7）；能力位可用时不产生任何成功态文案。
    @Test func degradationTextsAreHonestAndExact() async {
        var caps = ServerCapabilities(serverURL: m36Base)
        caps.momentSupported = false
        caps.travelPlanSupported = false
        caps.travelEventsSupported = false
        caps.presenceSupported = false
        caps.lifeSignalsSupported = false
        #expect(ServerCapabilityText.degradation(for: .moment, capabilities: caps) == "仅存本机 · 未同步")
        #expect(ServerCapabilityText.degradation(for: .travelEvents, capabilities: caps) == "仅存本机 · 未同步")
        #expect(ServerCapabilityText.degradation(for: .travelPlan, capabilities: caps) == "仅存本机 · 未同步")
        #expect(ServerCapabilityText.degradation(for: .lifeSignals, capabilities: caps) == "仅存本机 · 未同步")
        #expect(ServerCapabilityText.degradation(for: .presence, capabilities: caps) == "本地合成 · 未同步")
        let rows = ServerCapabilityText.degradationRows(for: caps)
        #expect(rows.map(\.title) == ["瞬间", "行程计划", "临场", "生活信号"])
        let optimistic = ServerCapabilities(serverURL: m36Base)
        for kind in [ServerCapabilityKind.moment, .travelEvents, .travelPlan, .lifeSignals, .presence] {
            #expect(ServerCapabilityText.degradation(for: kind, capabilities: optimistic) == nil)
        }
    }

    /// ⑧ map 能力位两种线上形态：裸布尔与 {available|enabled} 对象（Android FlexibleCapabilityFlagSerializer）。
    @Test func mapCapabilityAcceptsPlainBoolAndNestedObject() throws {
        let plain = try decodeStatus(#"{"capabilities":{"map":false}}"#)
        #expect(plain.capabilities?.map == false)
        let nested = try decodeStatus(#"{"capabilities":{"map":{"available":true}}}"#)
        #expect(nested.capabilities?.map == true)
        let enabled = try decodeStatus(#"{"capabilities":{"map":{"enabled":true}}}"#)
        #expect(enabled.capabilities?.map == true)
        let absent = try decodeStatus(#"{"capabilities":{"room":true}}"#)
        #expect(absent.capabilities?.map == nil)
    }

    /// ⑨ status.map.available 也能点亮 mapAvailable（上游 status.map.available || caps.map）。
    @Test func mapAvailabilityComesFromStatusMapOrCapabilities() async throws {
        let cache = ServerCapabilityCache()
        let byStatusMap = try decodeStatus(#"{"map":{"available":true}}"#)
        #expect(await cache.update(fromStatus: StatusCapabilityFlags(status: byStatusMap), for: m36Base).mapAvailable)
        let off = try decodeStatus(#"{"map":{"available":false},"capabilities":{"map":false}}"#)
        #expect(await cache.update(fromStatus: StatusCapabilityFlags(status: off), for: m36Base).mapAvailable == false)
    }
}
