import Foundation
import Testing
@testable import CompanionKit

private let p1Base = "http://gateway.example.test:6322"
private let p1Alt = "http://192.0.2.10:6322"

private func p1DecodeHealth(_ json: String) throws -> HealthResponse {
    try JSONDecoder().decode(HealthResponse.self, from: Data(json.utf8))
}

private func p1DecodeStatus(_ json: String) throws -> StatusData {
    try JSONDecoder().decode(StatusData.self, from: Data(json.utf8))
}

/// P1 批次：对齐上游 companion_android v1.0.0-beta.5 的四项 P1 变更 + Moment 幂等契约。
@Suite("P1-beta5 (1) /health.capabilities 并集")
struct P1HealthCapabilitiesTests {
    @Test func capabilitiesOnlySetBitsAndV2() async throws {
        let health = try p1DecodeHealth(#"""
        {"api_version":"2.0","capabilities":{"presence":true,"moment":true,"map":true,"life_signals":true,"travel":true,"qr_pairing":true}}
        """#)
        #expect(health.capabilities?.presence == true)
        let caps = await ServerCapabilityCache().update(fromHealth: health, for: p1Base)
        #expect(caps.presenceSupported)
        #expect(caps.momentSupported)
        #expect(caps.mapAvailable)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.qrPairingSupported)
        #expect(ServerCapabilityCache.isV2(health))
    }

    @Test func featuresOnlyStillSetBits() async throws {
        let health = try p1DecodeHealth(#"""
        {"api_version":"1.0","features":{"presence":true,"moment":true,"map_proxy":true}}
        """#)
        let caps = await ServerCapabilityCache().update(fromHealth: health, for: p1Base)
        #expect(caps.presenceSupported)
        #expect(caps.momentSupported)
        #expect(caps.mapAvailable)
        #expect(ServerCapabilityCache.isV2(health))
    }

    @Test func conflictingSidesAnyTrueWins() async throws {
        let health = try p1DecodeHealth(#"""
        {"api_version":"2.0","features":{"presence":false,"moment":true},"capabilities":{"presence":true,"moment":false}}
        """#)
        let caps = await ServerCapabilityCache().update(fromHealth: health, for: p1Base)
        #expect(caps.presenceSupported)
        #expect(caps.momentSupported)
    }

    @Test func missingBothSidesKeepsExistingBits() async throws {
        let cache = ServerCapabilityCache()
        _ = await cache.update(
            fromHealth: try p1DecodeHealth(#"{"api_version":"2.0","features":{"presence":true}}"#),
            for: p1Base
        )
        let caps = await cache.update(
            fromHealth: try p1DecodeHealth(#"{"api_version":"2.0","capabilities":{}}"#),
            for: p1Base
        )
        #expect(caps.presenceSupported)
    }

    @Test func missingOrWrongTypeCapabilitiesDoesNotThrow() throws {
        let missing = try p1DecodeHealth(#"{"api_version":"2.0"}"#)
        #expect(missing.capabilities == nil)
        let wrongType = try p1DecodeHealth(#"{"api_version":"2.0","capabilities":"unexpected"}"#)
        #expect(wrongType.capabilities == nil)
        #expect(wrongType.apiVersion == "2.0")
    }
}

@Suite("P1-beta5 (2) 地图兜底 cookie 与 /map 前缀幂等")
struct P1MapCookieAndPrefixTests {
    private let token = "fake-native-ticket-0123456789abcdef"

    @Test func synthesizedFallbackCookieIsMcMapSid() {
        let base = URL(string: "https://gateway.example.test:6322")!
        let cookies = MapCookiePriming.resolveCookies(setCookieHeaders: [], baseURL: base, token: token)
        #expect(cookies.count == 1)
        #expect(cookies[0].name == "mc_map_sid")
        #expect(cookies[0].value == token)
        #expect(cookies[0].path == "/map")
        #expect(cookies[0].httpCookie?.name == "mc_map_sid")
    }

    @Test func mapPrefixIsIdempotentAndNeverDoubles() throws {
        let bases = [
            "http://192.0.2.10:6322",
            "http://192.0.2.10:6322/map",
            "http://192.0.2.10:6322/map/",
            "http://192.0.2.10:6322/map/map",
        ]
        for text in bases {
            let url = try MapPageURL.build(baseURL: URL(string: text)!, token: token, theme: .dark)
            let absolute = url.absoluteString
            #expect(absolute.contains("/map/?"))
            #expect(!absolute.lowercased().contains("/map/map"))
        }
        let health = try MapCookiePriming.healthRequest(
            baseURL: URL(string: "http://192.0.2.10:6322/map")!,
            token: token,
            sessionToken: "sess_demo_fake"
        )
        #expect(health.url?.path == "/map/health")
    }
}

@Suite("P1-beta5 (3) presence_update 回写地图可用态")
struct P1PresenceUpdateTests {
    @Test func unprobedServerWritesBackMapAvailability() async {
        let cache = ServerCapabilityCache()
        let result = await cache.applyPresenceUpdate(serverURL: p1Base, mapAvailable: true, gating: true)
        #expect(result?.mapAvailable == true)
        let stored = await cache.capabilities(for: p1Base)
        #expect(stored.mapAvailable)
        #expect(stored.statusProbed == false)
    }

    @Test func probedServerIsNotOverwritten() async throws {
        let cache = ServerCapabilityCache()
        let status = try p1DecodeStatus(#"{"api_version":"2.0","capabilities":{"map":false}}"#)
        _ = await cache.update(fromStatus: StatusCapabilityFlags(status: status), for: p1Base)
        let result = await cache.applyPresenceUpdate(serverURL: p1Base, mapAvailable: true, gating: true)
        #expect(result == nil)
        let stored = await cache.capabilities(for: p1Base)
        #expect(stored.mapAvailable == false)
        #expect(stored.statusProbed)
    }

    @Test func gatingFalseForcesFalse() async {
        let cache = ServerCapabilityCache()
        let result = await cache.applyPresenceUpdate(serverURL: p1Base, mapAvailable: true, gating: false)
        #expect(result?.mapAvailable == false)
    }

    @Test func missingMapKeyDoesNotOverwrite() async {
        let cache = ServerCapabilityCache()
        _ = await cache.applyPresenceUpdate(serverURL: p1Base, mapAvailable: true, gating: true)
        let result = await cache.applyPresenceUpdate(serverURL: p1Base, mapAvailable: nil, gating: true)
        #expect(result?.mapAvailable == true)
    }

    @Test func differentServersAreIsolated() async {
        let cache = ServerCapabilityCache()
        _ = await cache.applyPresenceUpdate(serverURL: p1Base, mapAvailable: true, gating: true)
        let other = await cache.capabilities(for: p1Alt)
        #expect(other.mapAvailable == false)
        #expect(other.statusProbed == false)
    }
}

@Suite("P1-beta5 (4) GeoPoint 长/短键兼容")
struct P1GeoPointTests {
    private func decode(_ json: String) throws -> GeoPoint {
        try JSONDecoder().decode(GeoPoint.self, from: Data(json.utf8))
    }

    @Test func longKeys() throws {
        let point = try decode(#"{"latitude":31.25,"longitude":121.5}"#)
        #expect(point.latitude == 31.25)
        #expect(point.longitude == 121.5)
    }

    @Test func shortKeys() throws {
        let point = try decode(#"{"lat":31.25,"lng":121.5}"#)
        #expect(point.latitude == 31.25)
        #expect(point.longitude == 121.5)
    }

    @Test func mixedKeys() throws {
        let first = try decode(#"{"latitude":31.25,"lng":121.5}"#)
        #expect(first.latitude == 31.25)
        #expect(first.longitude == 121.5)
        let second = try decode(#"{"lat":31.25,"longitude":121.5}"#)
        #expect(second.latitude == 31.25)
        #expect(second.longitude == 121.5)
    }

    @Test func missingBothKeysIsTolerated() throws {
        let point = try decode("{}")
        #expect(point.latitude == nil)
        #expect(point.longitude == nil)
    }
}

private struct P1NoopOutboxSender: OutboxSending {
    func send(path: String, method: String, body: Data?, requiresAuth: Bool, idempotencyKey: String) async throws {}
}

@Suite("P1-beta5 (5) Moment 幂等契约")
struct P1MomentIdempotencyTests {
    @Test func replayingSamePayloadKeepsOneRowAndStableKey() async throws {
        let outbox = Outbox(sender: P1NoopOutboxSender())
        let queue = MomentUploadQueue(outbox: outbox)
        let moment = MomentUploadRequest(kind: "photo", caption: "测试瞬间", capturedAt: 1_800_000_000)
        let key = "idem-moment-fixed-1"

        let first = await queue.enqueue(moment, idempotencyKey: key)
        let second = await queue.enqueue(moment, idempotencyKey: key)
        let items = await outbox.items()

        #expect(items.count == 1)
        #expect(first?.id == second?.id)
        #expect(items[0].idempotencyKey == key)
        #expect(first?.body == second?.body)
        #expect(items[0].path == Endpoints.moment.path)
        #expect(Endpoints.idempotencyKeyField(forPath: Endpoints.moment.path) == "idempotency_key")
    }
}
