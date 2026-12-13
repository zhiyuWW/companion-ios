import Foundation
import Testing
@testable import CompanionKit

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
private let fixturesDirectory = repoRoot.appendingPathComponent("docs").appendingPathComponent("fixtures")

private func fixtureData(_ name: String) throws -> Data {
    try Data(contentsOf: fixturesDirectory.appendingPathComponent(name))
}
private func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try JSONDecoder().decode(type, from: try fixtureData(name))
}
private func inline<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

@Test func envelopeSuccess() throws {
    let env = try decode(GatewayEnvelope<StatusData>.self, "envelope-success.json")
    #expect(env.ok && env.isSuccess && !env.uncertain)
    #expect(env.data?.userID == "user_demo_0001")
    #expect(env.data?.apiVersion == "1.0")
    #expect(env.data?.together?.modes == ["call", "watch", "novel", "work"])
}

@Test func envelopeFailureWithCode() throws {
    let env = try decode(GatewayEnvelope<StatusData>.self, "envelope-failure-code.json")
    #expect(!env.ok && !env.isSuccess)
    #expect(env.code == "mobile_together_request_conflict")
    #expect(env.data == nil)
    #expect(GatewayFailure(envelope: env).code == env.code)
}

@Test func envelopeUncertain() throws {
    // 旧断言 `isUncertainSuccess`（ok && uncertain）已被真实契约证伪并删除：
    // 7.5.7 的 uncertain 只随 ok:false + HTTP 409 出现（docs/12 §6），按标志位原样解码即可。
    let env = try decode(GatewayEnvelope<JSONValue>.self, "envelope-uncertain.json")
    #expect(env.uncertain)
    #expect(env.code == "mobile_together_result_unknown")
    #expect(env.data?.objectValue?["room_id"]?.stringValue == "room_demo_0001")
}

@Test func snakeCaseVerbatim() throws {
    let env = try decode(GatewayEnvelope<PairResponse>.self, "pair-response.json")
    #expect(env.data?.sessionToken == "sess_demo_FAKE_DO_NOT_USE_0001")
    #expect(env.data?.sessionExpiresAt == 1799999999.0)
    #expect(env.data?.deviceID == "ios-demo0001")
    #expect(env.data?.roleName == "演示角色")
    #expect(env.data?.capabilities?.screenUpload == nil)
}

@Test func unknownFieldsIgnored() throws {
    let env = try decode(GatewayEnvelope<StatusData>.self, "status.json")
    #expect(env.isSuccess)
    #expect(env.data?.capabilities?.screenUpload == true)
    #expect(env.data?.map == nil)
}

@Test func missingOptionalFieldsDoNotThrow() throws {
    let env = try inline(GatewayEnvelope<StatusData>.self, "{\"ok\":true,\"data\":{}}")
    #expect(env.ok && env.data != nil)
    #expect(env.data?.paired == nil)
    #expect(env.message == nil && env.code == nil)
}

@Test func numberAndBoolTypes() throws {
    let numeric = try inline(GatewayEnvelope<StatusData>.self, "{\"ok\":1,\"uncertain\":0,\"data\":{}}")
    let stringly = try inline(GatewayEnvelope<StatusData>.self, "{\"ok\":\"true\",\"data\":{}}")
    let status = try decode(GatewayEnvelope<StatusData>.self, "status.json")
    #expect(numeric.ok && !numeric.uncertain)
    #expect(!stringly.ok)
    #expect(status.data?.device?.batteryPercent == 55.5)
    #expect(status.data?.location?.updatedAt == 0.0)
}

@Test func callFrameBase64RoundTrip() throws {
    let frame = try decode(CallFrame.self, "call-frame.json")
    let jpeg = try #require(frame.jpegData)
    let reencoded = try JSONEncoder().encode(CallFrame(active: true, jpegData: jpeg))
    let frame2 = try JSONDecoder().decode(CallFrame.self, from: reencoded)
    #expect(frame.active && jpeg.count > 100)
    #expect(frame2.frame == frame.frame)
    #expect(frame2.jpegData == jpeg)
}

@Test func wavHeader44Bytes16kHz() throws {
    let pcm = Data(repeating: 0, count: 1280)
    let wav = WAVCodec.wrapPCM16(pcm)
    let utterance = AudioUtterance(pcm16: pcm)
    let utterance2 = try JSONDecoder().decode(AudioUtterance.self, from: try JSONEncoder().encode(utterance))
    #expect(wav.count == 44 + 1280)
    #expect(wav.prefix(4) == Data("RIFF".utf8))
    #expect(WAVCodec.pcm(fromWAV: wav)?.count == 1280)
    #expect(utterance.pcmByteCount == 1280)
    #expect(utterance.sampleRate == 16000)
    #expect(utterance2.audio == utterance.audio)
}

@Test func wsEventIdempotency() throws {
    let event = try decode(WSEvent.self, "ws-event.json")
    var deduplicator = EventDeduplicator()
    let firstDelivery = deduplicator.accept(event)
    let duplicateDelivery = deduplicator.accept(event)
    #expect(firstDelivery)
    #expect(!duplicateDelivery)
    #expect(event.eventID == "evt_demo_0001")
    #expect(event.dedupKey == "presence_update#evt_demo_0001")
    #expect(event.isKnownType)
    #expect(!(try inline(WSEvent.self, "{\"type\":\"nope\",\"data\":{}}")).isKnownType)
}

@Test func endpointUnavailable404And405() throws {
    let env = try decode(GatewayEnvelope<StatusData>.self, "unavailable-404.json")
    #expect(!env.isSuccess)
    #expect(isEndpointUnavailable(httpStatus: 404))
    #expect(isEndpointUnavailable(httpStatus: 405))
    #expect(!isEndpointUnavailable(httpStatus: 400))
    #expect(GatewayError.endpointUnavailable(httpStatus: 404).isEndpointUnavailable)
    #expect(GatewayError.httpStatus(code: 405, message: nil).isEndpointUnavailable)
    #expect(!GatewayError.httpStatus(code: 500, message: nil).isEndpointUnavailable)
}

@Test func allFixturesDecode() throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: fixturesDirectory.path)
        .filter { $0.hasSuffix(".json") }.sorted()
    #expect(names.count == 9)
    for name in names {
        switch name {
        case "envelope-success.json", "status.json", "unavailable-404.json", "envelope-failure-code.json":
            _ = try decode(GatewayEnvelope<StatusData>.self, name)
        case "envelope-uncertain.json":
            _ = try decode(GatewayEnvelope<JSONValue>.self, name)
        case "pair-response.json":
            _ = try decode(GatewayEnvelope<PairResponse>.self, name)
        case "timeline-page.json":
            _ = try decode(TimelinePage.self, name)
        case "call-frame.json":
            _ = try decode(CallFrame.self, name)
        case "ws-event.json":
            _ = try decode(WSEvent.self, name)
        default:
            Issue.record("unmapped fixture: \(name)")
        }
    }
}

@Test func dualAuthHeaders() {
    let headers = AuthHeaders(token: "  sess_demo  ")
    #expect(headers.dictionary.count == 2)
    #expect(headers.dictionary["Authorization"] == "Bearer sess_demo")
    #expect(headers.dictionary["X-Companion-Mobile-Token"] == "sess_demo")
    #expect(AuthHeaders(token: "   ").dictionary.isEmpty)
    #expect(!AuthHeaders(token: "").isValid)
}

@Test func devicesPayloadTwoShapes() throws {
    let array = try inline(DevicesPayload.self, "[{\"device_id\":\"ios-demo0001\",\"current\":true}]")
    let wrapped = try inline(DevicesPayload.self, "{\"devices\":[{\"device_id\":\"ios-demo0001\"},{}]}")
    #expect(array.devices.count == 1)
    #expect(array.devices[0].current == true)
    #expect(wrapped.devices.count == 2)
    #expect(wrapped.devices[1].deviceID == nil)
}

@Test func travelPlanTwoWrappings() throws {
    let wrapped = try inline(TravelPlanPayload.self, "{\"plan\":{\"plan_id\":\"plan_demo_1\",\"delay_minutes\":15}}")
    let bare = try inline(TravelPlanPayload.self, "{\"plan_id\":\"plan_demo_2\"}")
    #expect(wrapped.plan?.planID == "plan_demo_1")
    #expect(wrapped.plan?.delayMinutes == 15)
    #expect(bare.plan?.planID == "plan_demo_2")
}

@Test func timelinePageDecode() throws {
    let page = try decode(TimelinePage.self, "timeline-page.json")
    #expect(page.items.count == 2)
    #expect(page.nextCursor == "1799998000000")
    #expect(page.hasMore == true)
    #expect(page.items[0].isPinned == true)
    #expect(page.items[1].isDraft == true)
    #expect(page.items[0].createdAtMs == 1799999000000)
}

@Test func endpointRegistryV2Only() {
    #expect(Endpoints.authPair.isV2Only)
    #expect(Endpoints.eventsWebSocket.isV2Only)
    #expect(!Endpoints.health.isV2Only)
    #expect(Endpoints.all.count == 39)
    #expect(!Endpoints.shouldRetryWithLegacyPrefix(Endpoints.authPair))
    #expect(!Endpoints.shouldRetryWithLegacyPrefix(Endpoints.mapScene))
    #expect(Endpoints.shouldRetryWithLegacyPrefix(Endpoints.health))
    #expect(Endpoints.endpoint(forPath: "/pair") == Endpoints.pair)
    // 前缀与 WS 按 7.5.7 实况（docs/12 §1/§3）：
    #expect(Endpoints.currentPrefix == "/astrbot_plugin_private_companion.reality/mobile")
    #expect(Endpoints.path(Endpoints.health) == "/health")
    #expect(Endpoints.webSockets == [Endpoints.roomWebSocket])
    #expect(!Endpoints.webSockets.contains(Endpoints.eventsWebSocket))
}

@Test func healthV2Detection() throws {
    // 真实 7.5.7：api_version="1.0" + execution_path="v2_native" ⇒ V2；api_version 前缀不再是判据。
    let real = try inline(HealthResponse.self, "{\"api_version\":\"1.0\",\"execution_path\":\"v2_native\"}")
    let prefixOnly = try inline(HealthResponse.self, "{\"api_version\":\"2.0\"}")
    let v1 = try inline(HealthResponse.self, "{\"api_version\":\"1.0\",\"features\":{\"presence\":false}}")
    #expect(real.isProtocolV2)
    #expect(!prefixOnly.isProtocolV2)
    #expect(!v1.isProtocolV2)
}

// MARK: - 真实网关抓包（docs/fixtures/captures/，子目录，不破坏 allFixturesDecode 的 count == 9）

private let capturesDirectory = fixturesDirectory.appendingPathComponent("captures")
private func captureData(_ relative: String) throws -> Data {
    try Data(contentsOf: capturesDirectory.appendingPathComponent(relative))
}

@Suite("realGatewayFixturesDecode")
struct RealGatewayFixturesDecode {
    @Test func statusRealGatewaySuccessDecodes() throws {
        let env = try JSONDecoder().decode(GatewayEnvelope<StatusData>.self, from: try captureData("status/status-success.json"))
        #expect(env.ok && !env.uncertain)
        #expect(env.message == nil && env.code == nil)
        let status = try #require(env.data, "真实 /status 必须完整解码（games 对象数组是硬阻塞）")
        #expect(status.isV2Native)
        #expect(status.connections?.executionPath == "v2_native")
        #expect(status.connections?.devices?.count == 1)
        #expect(status.connections?.devices?.first?.deviceName == "iPhone Demo Device")
        #expect(status.reality?.managedByV2 == true)
        #expect(status.reality?.mobile?.sessionTTLHours == 168)
        #expect(status.games?.games?.count == 7)
        #expect(status.games?.games?.first?.gameType == "native_v2:tictactoe")
        #expect(status.games?.enabled == true)
        #expect(status.location?.available == false)
        #expect(status.location?.reason == "no_recent_location")
        #expect(status.screen?.available == true)
        #expect(status.screen?.streaming == false)
        #expect(status.telemetry?.available == false)
        #expect(status.activity?.available == false)
        #expect(status.together?.modes?.count == 4)
        #expect(status.capabilities != nil)
    }

    @Test func pairRealGatewaySuccessDecodes() throws {
        let env = try JSONDecoder().decode(GatewayEnvelope<PairResponse>.self, from: try captureData("pairing/pair-success.json"))
        #expect(env.ok)
        let pair = try #require(env.data)
        #expect(pair.paired == true)
        #expect(pair.sessionToken?.count == 43)
        #expect(pair.sessionExpiresAt != nil)
        #expect(pair.refreshToken == nil)
        #expect(pair.deviceID == nil)
        #expect(pair.roleName == nil)
        #expect(pair.apiVersion == "1.0")
        // 配对瞬间能力位未就绪：必须再拉 /status（fixtures README §4-6）。
        #expect(pair.games?.games?.isEmpty == true)
        #expect(pair.capabilities?.games == false)
    }

    @Test func gamesDecodeBothShapes() throws {
        let objectShape = try JSONDecoder().decode(GamesStatus.self, from: Data(#"{"available":true,"games":[{"game_type":"native_v2:tictactoe","label":"井字棋","enabled":true,"mode":"native_v2"}]}"#.utf8))
        let legacyShape = try JSONDecoder().decode(GamesStatus.self, from: Data(#"{"available":true,"games":["tictactoe"]}"#.utf8))
        #expect(objectShape.games?.first?.gameType == "native_v2:tictactoe")
        #expect(objectShape.gameTypes == ["native_v2:tictactoe"])
        #expect(legacyShape.games?.first?.gameType == "tictactoe")
    }

    @Test func pairRequestOmitsUnreadDeviceID() throws {
        let body = PairRequest(deviceName: "iPhone Demo Device", deviceID: "ios-demo0001", userID: "")
        let json = try #require(String(data: JSONEncoder().encode(body), encoding: .utf8))
        #expect(json.contains("device_name"))
        #expect(!json.contains("device_id"))
    }

    @Test func bareAndPrefixedPaths() {
        #expect(Endpoints.path(Endpoints.health) == "/health")
        #expect(Endpoints.path(Endpoints.status, basePath: Endpoints.currentPrefix) == "/astrbot_plugin_private_companion.reality/mobile/status")
        #expect(Endpoints.legacyPrefix == "/astrbot_plugin_reality_companion/mobile")
    }
}
