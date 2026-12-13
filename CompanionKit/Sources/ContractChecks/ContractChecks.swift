import Foundation
import CompanionKit

/// 契约断言运行器：不依赖 XCTest / swift-testing。
///
/// 本机 CommandLineTools 的 SwiftPM 因 PackageDescription dylib 与前端版本不匹配而无法编 manifest，
/// swift build / swift test 均不可用；此目标保证同一批断言仍能真跑（见 Scripts/verify.sh）。
struct Checker {
    var passed = 0
    var failures: [String] = []

    mutating func check(_ condition: Bool, _ name: String) {
        if condition {
            passed += 1
            print("PASS  " + name)
        } else {
            failures.append(name)
            print("FAIL  " + name)
        }
    }

    mutating func finish() -> Int32 {
        print("---- " + String(passed) + " passed, " + String(failures.count) + " failed ----")
        if !failures.isEmpty {
            print("FAILED: " + failures.joined(separator: ", "))
            return 1
        }
        return 0
    }
}

@main
struct ContractChecks {
    static func main() {
        // Sources/ContractChecks/ContractChecks.swift -> CompanionKit -> companion-ios
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixturesDirectory = packageRoot
            .deletingLastPathComponent()
            .appendingPathComponent("docs")
            .appendingPathComponent("fixtures")

        func fixtureData(_ name: String) throws -> Data {
            try Data(contentsOf: fixturesDirectory.appendingPathComponent(name))
        }
        func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
            try JSONDecoder().decode(type, from: try fixtureData(name))
        }
        func inline<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
            try JSONDecoder().decode(type, from: Data(json.utf8))
        }

        var checker = Checker()

        // 1. 成功信封 + /status 完整解码
        let success = try! decode(GatewayEnvelope<StatusData>.self, "envelope-success.json")
        checker.check(success.ok && success.isSuccess && !success.uncertain
            && success.data?.userID == "user_demo_0001"
            && success.data?.apiVersion == "1.0"
            && success.data?.together?.modes == ["call", "watch", "novel", "work"], "envelope-success")

        // 2. 失败信封（带 code）
        let failure = try! decode(GatewayEnvelope<StatusData>.self, "envelope-failure-code.json")
        checker.check(!failure.ok && !failure.isSuccess
            && failure.code == "mobile_together_request_conflict"
            && failure.data == nil
            && GatewayFailure(envelope: failure).code == failure.code, "envelope-failure-code")

        // 3. uncertain 标志原样解码（真实形态是 ok:false + 409；ok:true+uncertain 已按死代码删除）
        let uncertain = try! decode(GatewayEnvelope<JSONValue>.self, "envelope-uncertain.json")
        checker.check(uncertain.uncertain
            && uncertain.code == "mobile_together_result_unknown"
            && uncertain.data?.objectValue?["room_id"]?.stringValue == "room_demo_0001", "envelope-uncertain")

        // 4. snake_case 逐字（不依赖 convertFromSnakeCase）
        let pair = try! decode(GatewayEnvelope<PairResponse>.self, "pair-response.json")
        checker.check(pair.data?.sessionToken == "sess_demo_FAKE_DO_NOT_USE_0001"
            && pair.data?.sessionExpiresAt == 1799999999.0
            && pair.data?.deviceID == "ios-demo0001"
            && pair.data?.roleName == "演示角色"
            && pair.data?.capabilities?.games == false, "pair-response-snake-case")

        // 5. 未知字段被忽略（status 内含 connections/reality/telemetry/screen 等未登记项）
        let status = try! decode(GatewayEnvelope<StatusData>.self, "status.json")
        checker.check(status.isSuccess
            && status.data?.capabilities?.screenUpload == true
            && status.data?.map == nil, "unknown-fields-ignored")

        // 6. 可选字段缺失不抛
        let minimal = try! inline(GatewayEnvelope<StatusData>.self, "{\"ok\":true,\"data\":{}}")
        checker.check(minimal.ok && minimal.data != nil && minimal.data?.paired == nil
            && minimal.message == nil && minimal.code == nil && !minimal.uncertain, "optional-fields-missing")

        // 7. 数值 / bool 类型容错
        let numeric = try! inline(GatewayEnvelope<StatusData>.self, "{\"ok\":1,\"uncertain\":0,\"data\":{}}")
        let stringly = try! inline(GatewayEnvelope<StatusData>.self, "{\"ok\":\"true\",\"data\":{}}")
        checker.check(numeric.ok && !numeric.uncertain && !stringly.ok
            && status.data?.device?.batteryPercent == 55.5
            && status.data?.location?.updatedAt == 0.0, "number-and-bool-types")

        // 8. call_frame base64 往返
        let callFrame = try! decode(CallFrame.self, "call-frame.json")
        let jpeg = callFrame.jpegData
        let reencoded = try! JSONEncoder().encode(CallFrame(active: true, jpegData: jpeg))
        let callFrame2 = try! JSONDecoder().decode(CallFrame.self, from: reencoded)
        checker.check(callFrame.active && jpeg != nil && jpeg!.count > 100
            && callFrame2.frame == callFrame.frame && callFrame2.jpegData == jpeg, "call-frame-base64-roundtrip")

        // 9. 44 字节 WAV 头 + base64 往返（40ms @16kHz = 640 样本 = 1280 字节 PCM）
        let pcm = Data(repeating: 0, count: 1280)
        let wav = WAVCodec.wrapPCM16(pcm)
        let utterance = AudioUtterance(pcm16: pcm)
        let utterance2 = try! JSONDecoder().decode(AudioUtterance.self, from: try! JSONEncoder().encode(utterance))
        checker.check(wav.count == WAVCodec.headerByteCount + 1280
            && wav.prefix(4) == Data("RIFF".utf8)
            && WAVCodec.pcm(fromWAV: wav)?.count == 1280
            && utterance.pcmByteCount == 1280
            && utterance.sampleRate == 16000
            && utterance2.audio == utterance.audio
            && utterance2.mimeType == "audio/wav", "wav-44-byte-header")

        // 10. WS event_id 幂等
        let wsEvent = try! decode(WSEvent.self, "ws-event.json")
        var deduplicator = EventDeduplicator()
        let first = deduplicator.accept(wsEvent)
        let again = deduplicator.accept(wsEvent)
        let other = try! inline(WSEvent.self, "{\"type\":\"presence_update\",\"event_id\":\"evt_demo_0002\",\"data\":{}}")
        let third = deduplicator.accept(other)
        let unknownEvent = try! inline(WSEvent.self, "{\"type\":\"unknown_type\",\"data\":{}}")
        checker.check(first && !again && third
            && wsEvent.eventID == "evt_demo_0001"
            && wsEvent.dedupKey.hasPrefix("presence_update#evt_demo_0001")
            && wsEvent.isKnownType
            && unknownEvent.isKnownType == false, "ws-event-idempotency")

        // 11. 404/405 静默降级判定
        let unavailable = try! decode(GatewayEnvelope<StatusData>.self, "unavailable-404.json")
        checker.check(isEndpointUnavailable(httpStatus: 404)
            && isEndpointUnavailable(httpStatus: 405)
            && !isEndpointUnavailable(httpStatus: 400)
            && !unavailable.isSuccess
            && GatewayError.endpointUnavailable(httpStatus: 404).isEndpointUnavailable
            && GatewayError.httpStatus(code: 405, message: nil).isEndpointUnavailable
            && !GatewayError.httpStatus(code: 500, message: nil).isEndpointUnavailable, "404-405-degrade")

        // 12. 全量 fixtures 喂进 decode（任一解不出即失败）
        let fixtureNames = ((try? FileManager.default.contentsOfDirectory(atPath: fixturesDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .sorted()
        var allDecoded = fixtureNames.count == 9
        for name in fixtureNames {
            do {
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
                    allDecoded = false
                    print("UNMAPPED fixture: " + name)
                }
            } catch {
                allDecoded = false
                print("DECODE FAILED: " + name + " -> " + String(describing: error))
            }
        }
        checker.check(allDecoded && fixtureNames.count == 9, "all-fixtures-decode")

        // 13. 双认证头
        let headers = AuthHeaders(token: "  sess_demo  ")
        checker.check(headers.dictionary.count == 2
            && headers.dictionary["Authorization"] == "Bearer sess_demo"
            && headers.dictionary["X-Companion-Mobile-Token"] == "sess_demo"
            && AuthHeaders(token: "   ").dictionary.isEmpty
            && !AuthHeaders(token: "").isValid, "dual-auth-headers")

        // 14. /auth/devices 两种 data 形态
        let deviceArray = try! inline(DevicesPayload.self, "[{\"device_id\":\"ios-demo0001\",\"current\":true}]")
        let deviceWrapped = try! inline(DevicesPayload.self, "{\"devices\":[{\"device_id\":\"ios-demo0001\"},{}]}")
        checker.check(deviceArray.devices.count == 1
            && deviceArray.devices[0].current == true
            && deviceWrapped.devices.count == 2
            && deviceWrapped.devices[1].deviceID == nil, "devices-payload-two-shapes")

        // 15. /travel/plan 两种包裹形态
        let planWrapped = try! inline(TravelPlanPayload.self, "{\"plan\":{\"plan_id\":\"plan_demo_1\",\"title\":\"示例行程\",\"delay_minutes\":15}}")
        let planBare = try! inline(TravelPlanPayload.self, "{\"plan_id\":\"plan_demo_2\",\"title\":\"裸结构\"}")
        checker.check(planWrapped.plan?.planID == "plan_demo_1"
            && planWrapped.plan?.delayMinutes == 15
            && planBare.plan?.planID == "plan_demo_2", "travel-plan-two-wrappings")

        // 16. 端点表：V2-only 标记与旧前缀回退规则
        checker.check(Endpoints.authPair.isV2Only
            && Endpoints.eventsWebSocket.isV2Only
            && Endpoints.webSockets == [Endpoints.roomWebSocket]
            && Endpoints.currentPrefix == "/astrbot_plugin_private_companion.reality/mobile"
            && Endpoints.path(Endpoints.health) == "/health"
            && !Endpoints.health.isV2Only
            && Endpoints.all.count == 38
            && !Endpoints.shouldRetryWithLegacyPrefix(Endpoints.authPair)
            && !Endpoints.shouldRetryWithLegacyPrefix(Endpoints.mapScene)
            && Endpoints.shouldRetryWithLegacyPrefix(Endpoints.health)
            && Endpoints.endpoint(forPath: "/pair") == Endpoints.pair, "endpoint-registry-v2-only")

        // 17. /health 判定 V2：看 execution_path（7.5.7 返回 api_version="1.0" 且 execution_path="v2_native"）
        let v2Health = try! inline(HealthResponse.self, "{\"api_version\":\"1.0\",\"execution_path\":\"v2_native\"}")
        let v1Health = try! inline(HealthResponse.self, "{\"api_version\":\"1.0\",\"features\":{\"presence\":false}}")
        let prefixOnly = try! inline(HealthResponse.self, "{\"api_version\":\"2.0\"}")
        checker.check(v2Health.isProtocolV2 && !v1Health.isProtocolV2 && !prefixOnly.isProtocolV2, "health-v2-detection")

        // 18. 时光流分页（本地聚合，非网关端点）
        let page = try! decode(TimelinePage.self, "timeline-page.json")
        checker.check(page.items.count == 2
            && page.nextCursor == "1799998000000"
            && page.hasMore == true
            && page.items[0].isPinned == true
            && page.items[1].isDraft == true
            && page.items[0].createdAtMs == 1799999000000, "timeline-page-decode")

        exit(checker.finish())
    }
}
