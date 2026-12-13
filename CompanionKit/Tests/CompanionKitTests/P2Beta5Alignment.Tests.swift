import Foundation
import Testing
@testable import CompanionKit

private let p2Base = "https://gateway.example.test:6322"
private let p2Now = Date(timeIntervalSince1970: 1_800_000_000)

private func p2Cookie(
    name: String = "mc_map_sid",
    value: String = "fake-session-value-0123456789abcdef",
    domain: String = "gateway.example.test",
    path: String = "/map",
    isSecure: Bool = true,
    expiresAt: Date? = Date(timeIntervalSince1970: 1_800_003_600)
) -> MapCookie {
    MapCookie(name: name, value: value, domain: domain, path: path, isSecure: isSecure, expiresAt: expiresAt)
}

private func p2Outcome(
    refreshSucceeded: Bool = true,
    serverIssued: Bool = true,
    cookies: [MapCookie]
) -> MapSilentRefreshOutcome {
    MapSilentRefreshOutcome(
        refreshSucceeded: refreshSucceeded,
        serverIssuedCookieHeaders: serverIssued,
        cookies: cookies
    )
}

private func p2JSONBool(_ request: MomentUploadRequest, field: String) -> Bool? {
    guard let data = try? JSONEncoder().encode(request),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return object[field] as? Bool
}

private func p2JSONString(_ body: Data?, field: String) -> String? {
    guard let body,
          let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
    return object[field] as? String
}

/// P2 批次（上游 beta.5）：地图静默续签注入门槛 + Moment 幂等契约缺口。
@Suite("P2-beta5 (1) 静默续签注入门槛")
struct P2MapAuthRefreshGateTests {
    @Test func serverIssuedValidCookieAllowsRefreshAndCounterReset() {
        let outcome = p2Outcome(cookies: [p2Cookie()])
        let notification = MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
        #expect(notification == .refreshed(cookieNames: ["mc_map_sid"]))
        #expect(notification.didRefresh)
        #expect(notification.shouldResetRecoveryCounter)
    }

    @Test func thrownRefreshNeverClaimsSuccess() {
        // 即便列表里躺着一个"看起来有效"的 cookie，请求抛异常就不算续签成功。
        let outcome = p2Outcome(refreshSucceeded: false, cookies: [p2Cookie()])
        let notification = MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
        #expect(notification == .failed(reason: .refreshThrew))
        #expect(notification.didRefresh == false)
        #expect(notification.shouldResetRecoveryCounter == false)
    }

    @Test func emptyCookieListIsFailure() {
        let outcome = p2Outcome(cookies: [])
        #expect(MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
            == .failed(reason: .noCookies))
    }

    @Test func synthesizedFallbackAloneIsNotEvidence() {
        // 空 Set-Cookie 时 MapCookiePriming 会合成 mc_map_sid=<刚被 401 拒绝的令牌>；
        // 它是本地猜测，不能当作"服务端已续签"的证据（上游 beta.5 的核心修复点）。
        let fallback = MapCookiePriming.resolveCookies(
            setCookieHeaders: [], baseURL: URL(string: p2Base)!, token: "stale-native-ticket"
        )
        let outcome = p2Outcome(serverIssued: false, cookies: fallback)
        #expect(MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
            == .failed(reason: .serverDidNotIssueCookie))
    }

    @Test func cookieForAnotherDomainIsRejected() {
        let outcome = p2Outcome(cookies: [p2Cookie(domain: "evil.example.test")])
        #expect(MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
            == .failed(reason: .noValidCookie))
    }

    @Test func expiredCookieIsRejected() {
        let expired = p2Cookie(expiresAt: p2Now.addingTimeInterval(-1))
        let outcome = p2Outcome(cookies: [expired])
        #expect(MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
            == .failed(reason: .noValidCookie))
    }

    @Test func pathOutsideMapIsRejectedButRootPathIsAccepted() {
        let base = URL(string: p2Base)!
        let offPath = p2Outcome(cookies: [p2Cookie(path: "/other")])
        #expect(MapAuthRefreshGate.evaluate(offPath, baseURL: base, now: p2Now)
            == .failed(reason: .noValidCookie))
        let rootPath = p2Outcome(cookies: [p2Cookie(path: "/")])
        #expect(MapAuthRefreshGate.evaluate(rootPath, baseURL: base, now: p2Now).didRefresh)
    }

    @Test func blankValueIsRejected() {
        let outcome = p2Outcome(cookies: [p2Cookie(value: "")])
        #expect(MapAuthRefreshGate.evaluate(outcome, baseURL: URL(string: p2Base)!, now: p2Now)
            == .failed(reason: .noValidCookie))
    }

    @Test func failureKeepsBreakerCounterSuccessResetsIt() {
        let base = URL(string: p2Base)!
        let failure = MapAuthRefreshGate.evaluate(
            p2Outcome(serverIssued: false, cookies: [p2Cookie()]), baseURL: base, now: p2Now
        )
        let failedTracker = MapAuthRecoveryTracker()
        #expect(failedTracker.tryAcquire(nowMilliseconds: 0))
        failedTracker.onCompleted(resetCounterOnSuccess: failure.shouldResetRecoveryCounter)
        #expect(failedTracker.recentAttemptCount(nowMilliseconds: 0) == 1)

        let success = MapAuthRefreshGate.evaluate(
            p2Outcome(cookies: [p2Cookie()]), baseURL: base, now: p2Now
        )
        let okTracker = MapAuthRecoveryTracker()
        #expect(okTracker.tryAcquire(nowMilliseconds: 0))
        okTracker.onCompleted(resetCounterOnSuccess: success.shouldResetRecoveryCounter)
        #expect(okTracker.recentAttemptCount(nowMilliseconds: 0) == 0)
    }

    @Test func pageContractScriptsAreDistinctAndGuarded() {
        let refreshed = MapWebScript.authRefreshedScript()
        let failed = MapWebScript.authRefreshFailedScript()
        #expect(refreshed.contains("__MC_ON_AUTH_REFRESHED__"))
        #expect(refreshed.contains("companion:auth-refreshed"))
        #expect(refreshed.contains("AUTH_REFRESH_FAILED") == false)
        #expect(failed.contains("__MC_ON_AUTH_REFRESH_FAILED__"))
        #expect(failed.contains("companion:auth-refresh-failed"))
        #expect(failed.contains("AUTH_REFRESHED") == false)
        // 页面对应函数缺失时也必须无害（try/catch + typeof 守卫）。
        for script in [refreshed, failed] {
            #expect(script.contains("try{"))
            #expect(script.contains("catch(e)"))
            #expect(script.contains("typeof window."))
        }
    }
}

@Suite("P2-beta5 (2) Moment 幂等重放与回执")
struct P2MomentIdempotencyGapTests {
    @Test func outboxRetriesWithSameIdempotencyKeyAfter401Refresh() async {
        let sender = ScriptedOutboxSender([
            .failure(.httpStatus(code: 401, message: "unauthorized")),
            .success,
        ])
        let refreshCount = Counter()
        let outbox = Outbox(sender: sender, refreshAuth: { await refreshCount.increment() })
        let queue = MomentUploadQueue(outbox: outbox)
        let key = UUID().uuidString
        let moment = MomentUploadRequest(kind: "photo", caption: "测试瞬间", capturedAt: 1_800_000_000)

        await queue.enqueue(moment, idempotencyKey: key)
        let report = await outbox.drain()
        let calls = await sender.recordedCalls()

        #expect(report.sent == 1)
        #expect(await refreshCount.value == 1)
        #expect(calls.count == 2)
        #expect(calls[0].idempotencyKey == calls[1].idempotencyKey)
        #expect(calls[1].idempotencyKey == key)
        #expect(key.count >= 32)
        #expect(calls[0].body == calls[1].body)
    }

    @Test func wireBodyCarriesIdenticalIdempotencyKeyOn401Retry() async throws {
        let okBody = #"{"ok":true,"data":{"moment_id":"moment_fake_p2","kind":"photo","delivered_to_chat":true,"received_at":1800000000.5}}"#
        let transport = ScriptedHTTPTransport([
            .json(401, #"{"ok":false,"message":"配对令牌无效"}"#),
            .json(200, okBody),
        ])
        let client = GatewayClient(
            baseURL: URL(string: "http://gateway.example.test:6322")!,
            transport: transport,
            tokenProvider: { "session_token_fake" }
        )
        let key = UUID().uuidString
        let moment = MomentUploadRequest(kind: "photo", caption: "测试瞬间", capturedAt: 1_800_000_000)

        _ = try? await client.uploadMoment(moment, idempotencyKey: key)   // 第一次：401
        let receipt = try await client.uploadMoment(moment, idempotencyKey: key)   // 续签后重试

        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        let keys = requests.map { p2JSONString($0.body, field: "idempotency_key") }
        #expect(keys.count == 2)
        #expect(keys[0] != nil)
        #expect(keys[0] == keys[1])
        #expect(keys[1] == key)
        #expect((keys[1] ?? "").count >= 32)

        // 回执能解出 moment_id / delivered_to_chat / received_at。
        #expect(receipt.momentID == "moment_fake_p2")
        #expect(receipt.deliveredToChat == true)
        #expect(receipt.receivedAt == 1_800_000_000.5)
    }

    @Test func mapUnavailableDegradesPinToMapFalse() async throws {
        let health = try JSONDecoder().decode(
            HealthResponse.self,
            from: Data(#"{"api_version":"2.0","capabilities":{"map":false,"moment":true}}"#.utf8)
        )
        let caps = await ServerCapabilityCache().update(fromHealth: health, for: p2Base)
        #expect(caps.mapAvailable == false)
        // 调用方契约：地图不可用时不置 pin_to_map（字段默认也是 false）。
        let degraded = MomentUploadRequest(
            kind: "photo", capturedAt: 1_800_000_000, pinToMap: caps.mapAvailable
        )
        #expect(p2JSONBool(degraded, field: "pin_to_map") == false)
        let pinned = MomentUploadRequest(
            kind: "photo", capturedAt: 1_800_000_000, pinToMap: true
        )
        #expect(p2JSONBool(pinned, field: "pin_to_map") == true)
    }

    @Test func receiptDecodesMomentIDDeliveredToChatAndReceivedAt() throws {
        let receipt = try JSONDecoder().decode(
            MomentUploadResult.self,
            from: Data(#"{"moment_id":"moment_fake_p2","kind":"photo","delivered_to_chat":true,"received_at":1800000000.5}"#.utf8)
        )
        #expect(receipt.momentID == "moment_fake_p2")
        #expect(receipt.deliveredToChat == true)
        #expect(receipt.receivedAt == 1_800_000_000.5)
    }
}
