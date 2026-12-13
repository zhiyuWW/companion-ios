import Foundation
import Testing
@testable import CompanionKit

private func makeClient(_ transport: any HTTPTransport, token: String? = "sess_demo") -> GatewayClient {
    GatewayClient(
        baseURL: URL(string: "http://demo-gateway:6322/astrbot_plugin_private_companion/mobile")!,
        transport: transport,
        tokenProvider: { token }
    )
}

// T1：200 + {ok:true,data} 正确解码；/status 带双鉴权头。
@Test func statusSuccessDecodesAndCarriesDualAuthHeaders() async throws {
    let transport = ScriptedHTTPTransport([.respond(status: 200, body: try loadFixture("envelope-success.json"))])
    let status = try await makeClient(transport).status()
    #expect(status.userID == "user_demo_0001")
    #expect(status.apiVersion == "1.0")

    let requests = await transport.recordedRequests()
    let request = try #require(requests.first)
    #expect(requests.count == 1)
    #expect(request.method == "GET")
    #expect(request.url == "http://demo-gateway:6322/astrbot_plugin_private_companion/mobile/status")
    #expect(request.headers["Authorization"] == "Bearer sess_demo")
    #expect(request.headers["X-Companion-Mobile-Token"] == "sess_demo")
    #expect(request.headers["Content-Type"] == "application/json")
    #expect(request.headers["Accept"] == "application/json")
}

// /health 与 /pair 不带令牌（P1 口径）。
@Test func healthAndPairDoNotCarryAccessToken() async throws {
    let transport = ScriptedHTTPTransport([
        .json(200, #"{"ok":true,"data":{"api_version":"1.0","pairing_required":true}}"#),
        .respond(status: 200, body: try loadFixture("pair-response.json")),
    ])
    let client = makeClient(transport)
    let health = try await client.health()
    #expect(health.apiVersion == "1.0")
    #expect(health.pairingRequired == true)

    let pair = try await client.pair(
        PairRequest(deviceName: "iPhone Demo", deviceID: "ios-demo0001", userID: "user_demo_0001")
    )
    #expect(pair.sessionToken == "sess_demo_FAKE_DO_NOT_USE_0001")

    let requests = await transport.recordedRequests()
    #expect(requests.count == 2)
    for request in requests {
        #expect(request.headers["Authorization"] == nil)
        #expect(request.headers["X-Companion-Mobile-Token"] == nil)
    }
    #expect(requests[1].method == "POST")
    #expect(requests[1].body != nil)
}

// T2：{ok:false, code, message, uncertain} → 错误字段原样透传。
@Test func failureEnvelopePassesThroughFields() async throws {
    let transport = ScriptedHTTPTransport([
        .json(200, #"{"ok":false,"code":"mobile_together_request_conflict","message":"当前状态不允许","uncertain":true}"#),
    ])
    do {
        _ = try await makeClient(transport).status()
        Issue.record("ok:false 不应成功")
    } catch let error as GatewayError {
        guard case .envelope(let failure) = error else {
            Issue.record("应为 envelope 错误，实际 \(error)")
            return
        }
        #expect(failure.code == "mobile_together_request_conflict")
        #expect(failure.message == "当前状态不允许")
        #expect(failure.uncertain)
    }
}

// T3：V2-only 端点 404/405 → 静默降级（isEndpointUnavailable），不抛「网络失败」。
@Test func v2OnlyEndpointNotFoundDegradesSilently() async throws {
    for status in [404, 405] {
        let transport = ScriptedHTTPTransport([
            .respond(status: status, body: try loadFixture("unavailable-404.json")),
        ])
        do {
            _ = try await makeClient(transport).request(EmptyPayload.self, path: Endpoints.moment.path)
            Issue.record("HTTP \(status) 不应成功")
        } catch let error as GatewayError {
            #expect(error.isEndpointUnavailable)
            #expect(error.httpStatus == status)
            #expect(!error.isRetryable)
        }
    }
}

// major 4：V1 端点 404 → 换旧前缀重试一次；第二次成功即成功。
@Test func v1NotFoundRetriesLegacyPrefixOnce() async throws {
    let transport = ScriptedHTTPTransport([
        .respond(status: 404, body: try loadFixture("unavailable-404.json")),
        .respond(status: 200, body: try loadFixture("envelope-success.json")),
    ])
    let status = try await makeClient(transport).status()
    #expect(status.userID == "user_demo_0001")
    let requests = await transport.recordedRequests()
    #expect(requests.count == 2)
    #expect(requests[1].url == "http://demo-gateway:6322/astrbot_plugin_reality_companion/mobile/status")
}

// major 4：V1 端点连旧前缀都 404 → 配置错误（可弹错），不得静默降级。
@Test func v1NotFoundAfterLegacyRetryIsConfigurationMismatch() async throws {
    let transport = ScriptedHTTPTransport([
        .respond(status: 404, body: try loadFixture("unavailable-404.json")),
        .respond(status: 404, body: try loadFixture("unavailable-404.json")),
    ])
    do {
        _ = try await makeClient(transport).status()
        Issue.record("配置错误不应成功")
    } catch let error as GatewayError {
        #expect(error.isConfigurationMismatch)
        #expect(!error.isEndpointUnavailable)
    }
}

// minor 7（实测 7.5.7）：/pair 401 = 配对令牌无效，映射到 PairError 而不是通用 httpStatus。
@Test func pairRejectsInvalidPairingToken() async throws {
    let transport = ScriptedHTTPTransport([
        .json(401, #"{"ok":false,"message":"配对令牌无效"}"#),
    ])
    do {
        _ = try await makeClient(transport).pair(
            PairRequest(deviceName: "iPhone Demo", deviceID: "ios-demo0001", userID: ""),
            pairingToken: "pair-demo-invalid"
        )
        Issue.record("401 配对应失败")
    } catch let error as PairError {
        guard case .invalidPairingToken(let message, _) = error else {
            Issue.record("应为 invalidPairingToken，实际 \(error)")
            return
        }
        #expect(message == "配对令牌无效")
    }
}

// 真实 uncertain 形态（docs/12 §6）：ok:false + HTTP 409 → GatewayError.uncertain，必须原样重试同一 request_id。
@Test func uncertainConflict409MustRetryVerbatim() {
    let failure = GatewayFailure(message: "结果未知", code: "mobile_together_result_unknown", uncertain: true)
    let mapped = GatewayClient.gatewayError(from: GatewayHTTPFailure(
        statusCode: 409, failure: failure, message: nil,
        configurationMismatch: false, path: Endpoints.roomCreate.path
    ))
    #expect(mapped.isUncertain)
    #expect(mapped.isRetryable)
    #expect(mapped.failure?.code == "mobile_together_result_unknown")
    #expect(!mapped.isEndpointUnavailable)
}

// 旧假设「ok:true + uncertain:true = 待核对」被真实契约证伪：7.5.7 从不出现该形态（docs/12 §6），按普通成功解码。
@Test func okTrueWithUncertainFlagIsPlainSuccess() async throws {
    let transport = ScriptedHTTPTransport([
        .json(200, #"{"ok":true,"uncertain":true,"data":{"user_id":"user_demo_0001"}}"#),
    ])
    let status = try await makeClient(transport).status()
    #expect(status.userID == "user_demo_0001")
}

// minor 6：非 2xx 失败分支保留 code（401 也要带）。
@Test func unauthorizedKeepsCodeFromEnvelope() async throws {
    let transport = ScriptedHTTPTransport([
        .json(401, #"{"ok":false,"code":"session_expired","message":"expired"}"#),
    ])
    do {
        _ = try await makeClient(transport).status()
        Issue.record("401 不应成功")
    } catch let error as GatewayError {
        #expect(error.httpStatus == 401)
        #expect(error.failure?.code == "session_expired")
    }
}

// minor 10：refreshAuth 走 /auth/refresh 且解码 session 字段。
@Test func refreshAuthDecodesSession() async throws {
    let transport = ScriptedHTTPTransport([
        .json(200, #"{"ok":true,"data":{"session_token":"sess_new","session_expires_at":1800000300,"refresh_token":"refresh_new"}}"#),
    ])
    let session = try await makeClient(transport).refreshAuth(refreshToken: "refresh-1", deviceID: "ios-demo0001")
    #expect(session.sessionToken == "sess_new")
    #expect(session.refreshToken == "refresh_new")
    let requests = await transport.recordedRequests()
    #expect(requests.first?.url == "http://demo-gateway:6322/astrbot_plugin_private_companion/mobile/auth/refresh")
}

// 连接被拒（transport 抛错）→ 映射为网关不可达错误，不吞成空数据。
@Test func transportFailureSurfacesAsUnreachable() async throws {
    let transport = ScriptedHTTPTransport([.fail(.transport(.connectionRefused))])
    do {
        _ = try await makeClient(transport).status()
        Issue.record("transport 失败不应成功")
    } catch let error as GatewayError {
        guard case .transport(let kind) = error else {
            Issue.record("应为 transport 错误，实际 \(error)")
            return
        }
        #expect(kind == .connectionRefused)
        #expect(kind.isGatewayUnreachable)
    }
}

// /pair 的 429/403/400/503 → 可区分分支；message/code 原样透传。
@Test func pairRejectionsAreDistinguishable() async throws {
    let expectations: [(Int, (PairError) -> Bool)] = [
        (429, { if case .rateLimited = $0 { return true }; return false }),
        (403, { if case .userMismatch = $0 { return true }; return false }),
        (400, { if case .missingTargetUser = $0 { return true }; return false }),
        (503, { if case .contextValidationFailed = $0 { return true }; return false }),
    ]
    for (status, matches) in expectations {
        let transport = ScriptedHTTPTransport([
            .json(status, #"{"ok":false,"code":"pair_code","message":"配对被拒绝"}"#),
        ])
        do {
            _ = try await makeClient(transport).pair(
                PairRequest(deviceName: "iPhone Demo", deviceID: "ios-demo0001", userID: "user_demo_0001")
            )
            Issue.record("HTTP \(status) 配对应失败")
        } catch let error as PairError {
            #expect(matches(error))
            let payload: (message: String?, code: String?)
            switch error {
            case .rateLimited(let message, let code),
                 .userMismatch(let message, let code),
                 .missingTargetUser(let message, let code),
                 .contextValidationFailed(let message, let code),
                 .invalidPairingToken(let message, let code):
                payload = (message, code)
            }
            #expect(payload.message == "配对被拒绝")
            #expect(payload.code == "pair_code")
        }
    }
}

// ok=true 但 data 缺失/解不出 → 解码错误，不能当空数据成功。
@Test func successWithoutDataIsDecodingFailure() async throws {
    let transport = ScriptedHTTPTransport([.json(200, #"{"ok":true}"#)])
    do {
        _ = try await makeClient(transport).status()
        Issue.record("ok=true 但无 data 不应成功")
    } catch let error as GatewayError {
        guard case .decoding = error else {
            Issue.record("应为 decoding 错误，实际 \(error)")
            return
        }
    }
}
