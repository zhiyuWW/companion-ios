import Foundation
import Testing
@testable import CompanionKit

private let demoBase = "http://demo-gateway.example.test:6322"
private let altBase = "http://alt-gateway.example.test:6322"

private func makeClient(
    transport: any HTTPTransport,
    base: String = demoBase,
    cache: ServerCapabilityCache
) -> GatewayClient {
    GatewayClient(
        baseURL: URL(string: base)!,
        transport: transport,
        capabilityCache: cache,
        tokenProvider: { "sess_demo_fake" }
    )
}

private func bodyText(_ request: RecordedRequest) -> String {
    guard let body = request.body else { return "" }
    return String(data: body, encoding: .utf8) ?? ""
}

/// M35：V2-only 端点（/moment、/travel/*、/device/life-signals、/companion/presence）
/// 的能力位门控与 404/405 优雅降级。服务端 7.5.7/7.5.8 无这些路由（docs/15 §2）。
@Suite("V2 能力位门控与优雅降级")
struct V2CapabilityGatingTests {

    /// ① 7.5.7 实测 /health 样本（api_version=1.0、无 features）：M38 起**不再**是 explicitV1Pure，
    /// 五个 V2 位保持乐观默认（等运行时 404/405 才降级）。旧口径的一次性全关已按上游删除。
    @Test func v757HealthSampleNoLongerBlanketDisablesV2Capabilities() async throws {
        let healthJSON = #"{"ok":true,"data":{"service":"companion-reality","api_version":"1.0","min_supported_api_version":"1.0","pairing_required":true,"owner":"user_demo_0001","execution_path":"v2_native","gateway_version":"7.5.7"}}"#
        let transport = ScriptedHTTPTransport([.json(200, healthJSON)])
        let cache = ServerCapabilityCache()
        let client = makeClient(transport: transport, cache: cache)

        let health = try await client.health()
        #expect(health.features == nil)

        let caps = await cache.update(fromHealth: health, for: demoBase)
        #expect(caps.momentSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.presenceSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.qrPairingSupported)
    }

    /// V2 host 的 /health（features 声明能力）⇒ 不判纯 V1，能力位保持可用。
    @Test func v2HealthFeaturesKeepCapabilitiesEnabled() async throws {
        let healthJSON = #"{"ok":true,"data":{"api_version":"2.0","execution_path":"v2_native","features":{"moment":true,"presence":true,"travel":true,"life_signals":true,"qr_pairing":true}}}"#
        let transport = ScriptedHTTPTransport([.json(200, healthJSON)])
        let cache = ServerCapabilityCache()
        let client = makeClient(transport: transport, cache: cache)
        let health = try await client.health()
        let caps = await cache.update(fromHealth: health, for: demoBase)
        #expect(caps.momentSupported)
        #expect(caps.presenceSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.qrPairingSupported)
    }

    /// ② 404 后同一实例再调：能力位翻 false，第二次**不发网络请求**；降级是「仅本地留存」语义。
    @Test func momentNotFoundIsMarkedAndSecondCallSendsNoRequest() async throws {
        let transport = ScriptedHTTPTransport([.json(404, #"{"ok":false,"code":"not_found","message":"未找到"}"#)])
        let cache = ServerCapabilityCache()
        let client = makeClient(transport: transport, cache: cache)

        let first = try await client.uploadMoment(
            MomentUploadRequest(kind: "image", capturedAt: 1_700_000_000), idempotencyKey: "idem-m1"
        )
        #expect(first.isSavedLocalOnly)
        #expect(first.savedLocalOnly == true)
        #expect(first.unsupportedOnServer == true)
        #expect(first.mapPinReason == "saved_local_only")
        #expect(first.momentID == "") // 不伪造服务端 id
        #expect(first.deliveredToChat == false)

        let caps = await cache.capabilities(for: demoBase)
        #expect(caps.momentSupported == false)

        let second = try await client.uploadMoment(
            MomentUploadRequest(kind: "text", capturedAt: 1_700_000_001), idempotencyKey: "idem-m2"
        )
        #expect(second.isSavedLocalOnly)

        let requests = await transport.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests[0].method == "POST")
        #expect(requests[0].url.hasSuffix("/moment"))
        #expect(bodyText(requests[0]).contains(#""idempotency_key":"idem-m1""#))
    }

    /// ③ 能力位按 serverURL 隔离：A 降级不影响 B。
    @Test func capabilitiesAreIsolatedPerServerURL() async throws {
        let transport = ScriptedHTTPTransport([
            .json(404, #"{"ok":false}"#),
            .json(200, #"{"ok":true,"data":{"role_name":"小满","source":"v2"}}"#),
        ])
        let cache = ServerCapabilityCache()
        let a = makeClient(transport: transport, base: demoBase, cache: cache)
        let b = makeClient(transport: transport, base: altBase, cache: cache)

        _ = try await a.uploadMoment(MomentUploadRequest(kind: "text", capturedAt: 1), idempotencyKey: "idem-a")
        let capsA = await cache.capabilities(for: demoBase)
        let capsB = await cache.capabilities(for: altBase)
        #expect(capsA.momentSupported == false)
        #expect(capsB.momentSupported) // B 仍是乐观默认

        let presence = try await b.fetchCompanionPresence()
        #expect(presence.roleName == "小满")
        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[1].url.contains("alt-gateway.example.test"))
    }

    /// ④ 行程计划四方法：GET/POST/DELETE 契约 + 幂等键字段 + 降级。
    @Test func travelPlanMethodsCarryContractAndDegrade() async throws {
        let planJSON = #"{"ok":true,"data":{"plan":{"plan_id":"plan_1","title":"回家","mode":"rail","origin_city":"杭州","dest_city":"上海"}}}"#
        let transport = ScriptedHTTPTransport([
            .json(200, planJSON),
            .json(200, planJSON),
            .json(200, #"{"ok":true,"data":{}}"#),
            .json(200, planJSON),
            .json(404, #"{"ok":false}"#),
            .json(200, #"{"ok":true,"data":{}}"#),
        ])
        let cache = ServerCapabilityCache()
        let client = makeClient(transport: transport, cache: cache)
        let plan = try! JSONDecoder().decode(
            TripPlan.self,
            from: Data(#"{"plan_id":"plan_1","title":"回家","mode":"rail"}"#.utf8)
        )

        let created = try await client.createTravelPlan(plan, idempotencyKey: "idem-plan-1")
        #expect(created.planID == "plan_1")
        let updated = try await client.updateTravelPlan(plan, idempotencyKey: "idem-plan-2")
        #expect(updated.title == "回家")
        let deleted = try await client.deleteTravelPlan(planID: "plan_1")
        #expect(deleted)
        let listed = try await client.listTravelPlan()
        #expect(listed?.destCity == "上海")

        let requests = await transport.recordedRequests()
        #expect(requests.count == 4)
        #expect(requests[0].method == "POST")
        #expect(requests[0].url.hasSuffix("/travel/plan"))
        #expect(bodyText(requests[0]).contains(#""idempotency_key":"idem-plan-1""#))
        #expect(bodyText(requests[1]).contains(#""idempotency_key":"idem-plan-2""#))
        #expect(requests[2].method == "DELETE")
        #expect(requests[2].url.contains("/travel/plan?plan_id=plan_1"))
        #expect(requests[3].method == "GET")

        // 404 后降级：nil / 本地 plan 回显 / true，且能力位翻 false、不再发请求
        let degradedList = try await client.listTravelPlan()
        #expect(degradedList == nil)
        let caps = await cache.capabilities(for: demoBase)
        #expect(caps.travelPlanSupported == false)
        let degradedCreate = try await client.createTravelPlan(plan, idempotencyKey: "idem-plan-3")
        #expect(degradedCreate.planID == "plan_1")
        let degradedDelete = try await client.deleteTravelPlan(planID: "plan_1")
        #expect(degradedDelete)
        let after = await transport.recordedRequests()
        #expect(after.count == 5) // 只有那一次 GET 404，之后的调用全被能力位拦住
    }

    /// ⑤ 旅途事件：请求归一（六位小数 + 轨迹点 64 上限）+ 404 回显降级。
    @Test func travelEventDegradesWithEchoAndNormalizesPayload() async throws {
        let transport = ScriptedHTTPTransport([.json(404, #"{"ok":false}"#)])
        let cache = ServerCapabilityCache()
        let client = makeClient(transport: transport, cache: cache)
        let trail = (0..<70).map { [Double($0) / 3.0, 120.123456789] }
        let response = try await client.sendTravelEvent(
            TravelEventRequest(
                eventID: "evt-echo-1", eventType: "arrive", occurredAt: 1_700_000_000,
                lat: 30.123456789, lng: 120.987654321, trailPoints: trail
            )
        )
        #expect(response.accepted == false)
        #expect(response.eventID == "evt-echo-1") // 回显，不伪造
        #expect(response.serverUnsupported == true)

        let requests = await transport.recordedRequests()
        #expect(requests.count == 1)
        let body = bodyText(requests[0])
        #expect(body.contains(#""event_id":"evt-echo-1""#))
        #expect(body.contains(#""type":"arrive""#))       // 冗余字段与 event_type 同值
        #expect(body.contains(#""lat":30.123457"#))        // 六位小数
        #expect(body.contains(#""lng":120.987654"#))
        let trailSegment = body.components(separatedBy: #""trail_points":["#).last ?? ""
        #expect(trailSegment.filter { $0 == "[" }.count == 64) // 只保留最后 64 个点
        let caps = await cache.capabilities(for: demoBase)
        #expect(caps.travelEventsSupported == false)
    }

    /// ⑥ companion presence：成功解码 / 404 降级两路。
    @Test func companionPresenceDecodesAndFallsBack() async throws {
        let json = #"{"ok":true,"data":{"role_name":"小满","avatar_url":"https://cdn.example.test/a.png","mood":"happy_warm","mood_label":"开心陪伴中","mood_emoji":"☀️","local_city":"杭州","weather":{"condition":"clear","label":"晴","icon":"clear","temperature_c":18.5,"is_night":false},"companion_coords":{"latitude":30.2741,"longitude":120.1551},"distance_km":3.2,"map_available":true,"world_mode":"real","source":"v2"}}"#
        let transport = ScriptedHTTPTransport([.json(200, json), .json(404, #"{"ok":false}"#)])
        let cache = ServerCapabilityCache()
        let client = makeClient(transport: transport, cache: cache)

        let presence = try await client.fetchCompanionPresence()
        #expect(presence.roleName == "小满")
        #expect(presence.moodEmoji == "☀️")
        #expect(presence.weather?.temperatureC == 18.5)
        #expect(presence.companionCoords?.latitude == 30.2741)
        #expect(presence.isFallback == false)

        let degraded = try await client.fetchCompanionPresence()
        #expect(degraded.isFallback)
        #expect(degraded.source == "fallback")
        #expect(degraded.moodLabel == "安静陪伴中")
        let caps = await cache.capabilities(for: demoBase)
        #expect(caps.presenceSupported == false)

        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.hasSuffix("/companion/presence"))
    }

    /// ⑦ /moment 本地留存队列：复用既有 Outbox；404/405 转 unsupported 终态、不无限重试。
    @Test func momentQueueReusesOutboxAndStopsOnUnsupported() async throws {
        let sender = ScriptedOutboxSender([.failure(.endpointUnavailable(httpStatus: 404))])
        let outbox = Outbox(sender: sender)
        let queue = MomentUploadQueue(outbox: outbox)

        let item = await queue.enqueue(
            MomentUploadRequest(kind: "text", capturedAt: 1_700_000_000), idempotencyKey: "idem-outbox-1"
        )
        #expect(item?.path == "/moment")
        #expect(item?.idempotencyKey == "idem-outbox-1")

        let report = await queue.replayPending()
        #expect(report.unsupported == 1)
        let remaining = await outbox.items()
        #expect(remaining.count == 1)
        #expect(remaining.first?.state == .unsupported)
        let calls = await sender.recordedCalls()
        #expect(calls.count == 1)
        #expect(calls[0].idempotencyKey == "idem-outbox-1")
    }
}
