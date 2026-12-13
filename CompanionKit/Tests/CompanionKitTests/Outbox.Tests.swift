import Foundation
import Testing
@testable import CompanionKit

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

// T5a：503 指数退避（注入时钟/抖动），重试前后幂等键不变，成功后出队。
@Test func retryKeepsIdempotencyKeyAndBacksOff() async throws {
    let clock = MutableClock(epoch)
    let sender = ScriptedOutboxSender([.failure(.httpStatus(code: 503, message: nil)), .success])
    let outbox = Outbox(
        storage: InMemoryOutboxStorage(),
        sender: sender,
        clock: { clock.now },
        jitter: { 0.5 }
    )
    let body = jsonData(#"{"text":"hi"}"#)
    await outbox.enqueue(path: "/moment", body: body, idempotencyKey: "idem-stable-1")

    let first = await outbox.drain()
    #expect(first.retried == 1)
    let items = await outbox.items()
    #expect(items.count == 1)
    #expect(items[0].attempts == 1)
    #expect(items[0].idempotencyKey == "idem-stable-1")
    #expect(items[0].nextAttemptAt == epoch.addingTimeInterval(30))
    #expect(items[0].body == body)

    // 未到期：跳过，不重复发送。
    let skipped = await outbox.drain()
    #expect(skipped.skipped == 1)
    #expect((await sender.recordedCalls()).count == 1)

    // 推进虚拟时钟到期 → 成功出队，幂等键仍未变（同一条目）。
    clock.advance(30)
    let second = await outbox.drain()
    #expect(second.sent == 1)
    #expect(await outbox.items().isEmpty)
    let calls = await sender.recordedCalls()
    #expect(calls.count == 2)
    #expect(calls[0].body == body)
    #expect(calls[1].body == body)
    // blocker 1：幂等键真的到了 transport，且重试不变。
    #expect(calls[0].idempotencyKey == "idem-stable-1")
    #expect(calls[1].idempotencyKey == "idem-stable-1")
}

// blocker 1：写请求的幂等键进请求体协议字段（gateway 7.5.7 stable_retry：url + request_id 稳定）。
@Test func gatewayClientPutsIdempotencyKeyIntoBody() async throws {
    let transport = ScriptedHTTPTransport([.json(200, #"{"ok":true}"#)])
    let client = GatewayClient(baseURL: URL(string: "http://demo-gateway:6322/astrbot_plugin_private_companion/mobile")!, transport: transport, tokenProvider: { "sess_demo" })
    try await client.send(path: Endpoints.roomCreate.path, body: jsonData(#"{"room":"x"}"#), idempotencyKey: "req-abc")
    let requests = await transport.recordedRequests()
    let body = try #require(requests.first?.body)
    let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(object["request_id"] as? String == "req-abc")
    #expect(object["room"] as? String == "x")
}

// major 3：并发两次 drain，重入保护 → sender 每条只收到一次。
@Test func concurrentDrainsDoNotDuplicateSends() async throws {
    let clock = MutableClock(epoch)
    let gate = Gate()
    let sender = GatedOutboxSender(gate: gate)
    let outbox = Outbox(storage: InMemoryOutboxStorage(), sender: sender, clock: { clock.now }, jitter: { 0.5 })
    await outbox.enqueue(path: "/moment", idempotencyKey: "idem-once")
    let first = Task { await outbox.drain() }
    try await waitUntil { await sender.recordedKeys().count == 1 }
    let second = await outbox.drain()
    #expect(second.busy)
    await gate.open()
    _ = await first.value
    #expect(await sender.recordedKeys().count == 1)
}

// 真实 uncertain（docs/12 §6）：ok:false + HTTP 409 必须原样重试同一 request_id（不再是「待核对」终态）。
@Test func uncertainConflictIsRetriedVerbatim() async throws {
    let clock = MutableClock(epoch)
    let failure = GatewayFailure(message: "pending", code: "uncertain_write", uncertain: true)
    let sender = ScriptedOutboxSender([.failure(.uncertain(failure))])
    let outbox = Outbox(storage: InMemoryOutboxStorage(), sender: sender, clock: { clock.now }, jitter: { 0.5 })
    await outbox.enqueue(path: "/moment", idempotencyKey: "idem-uncertain")
    let report = await outbox.drain()
    #expect(report.retried == 1)
    let items = await outbox.items()
    #expect(items.count == 1)
    #expect(items[0].state == .pending)
    #expect(items[0].idempotencyKey == "idem-uncertain")
    #expect(items[0].nextAttemptAt > clock.now)
}

// major 4：V1 端点配置错误（旧前缀也 404）→ failed（可弹错），不得标 unsupported 丢弃。
@Test func configurationMismatchIsFailedNotSilentDrop() async throws {
    let clock = MutableClock(epoch)
    let sender = ScriptedOutboxSender([.failure(.configurationMismatch(path: "/status"))])
    let outbox = Outbox(storage: InMemoryOutboxStorage(), sender: sender, clock: { clock.now }, jitter: { 0.5 })
    await outbox.enqueue(path: "/status", idempotencyKey: "idem-config")
    let report = await outbox.drain()
    #expect(report.failed == 1)
    #expect(report.unsupported == 0)
    let items = await outbox.items()
    #expect(items.count == 1)
    #expect(items[0].state == .failed)
}

// T5a 续：429 也走退避（与 503 同分支），第二次成功。
@Test func rateLimitedAlsoBacksOff() async throws {
    let clock = MutableClock(epoch)
    let sender = ScriptedOutboxSender([.failure(.httpStatus(code: 429, message: nil)), .success])
    let outbox = Outbox(
        storage: InMemoryOutboxStorage(),
        sender: sender,
        clock: { clock.now },
        jitter: { 0.5 }
    )
    await outbox.enqueue(path: "/moment", idempotencyKey: "idem-429")
    #expect(await outbox.drain().retried == 1)
    clock.advance(30)
    #expect(await outbox.drain().sent == 1)
}

// T5b：404 → 标记 .unsupported 并停止重试（静默降级，不无限重试）。
@Test func notFoundMarksUnsupportedAndStopsRetrying() async throws {
    let clock = MutableClock(epoch)
    let sender = ScriptedOutboxSender([.failure(.endpointUnavailable(httpStatus: 404))])
    let outbox = Outbox(
        storage: InMemoryOutboxStorage(),
        sender: sender,
        clock: { clock.now },
        jitter: { 0.5 }
    )
    await outbox.enqueue(path: "/moment", idempotencyKey: "idem-404")

    let report = await outbox.drain()
    #expect(report.unsupported == 1)
    let items = await outbox.items()
    #expect(items.count == 1)
    #expect(items[0].state == .unsupported)

    clock.advance(3600)
    let second = await outbox.drain()
    #expect(second.sent == 0)
    #expect(second.retried == 0)
    #expect(second.unsupported == 0)
    #expect((await sender.recordedCalls()).count == 1)
}

// T5c：401 → 触发协调器刷新后重试一次（同一条目、同一幂等键），成功出队。
@Test func unauthorizedTriggersRefreshThenRetriesSameItem() async throws {
    let clock = MutableClock(epoch)
    let sender = ScriptedOutboxSender([.failure(.httpStatus(code: 401, message: nil)), .success])
    let refreshCount = Counter()
    let outbox = Outbox(
        storage: InMemoryOutboxStorage(),
        sender: sender,
        clock: { clock.now },
        jitter: { 0.5 },
        refreshAuth: { _ = await refreshCount.increment() }
    )
    await outbox.enqueue(path: "/moment", idempotencyKey: "idem-401")

    let report = await outbox.drain()
    #expect(report.sent == 1)
    #expect(await refreshCount.value == 1)
    #expect((await sender.recordedCalls()).count == 2)
    #expect(await outbox.items().isEmpty)
}

// M16b：入队前失败分类 —— 永久性 4xx（401/408/429 除外）/404/405/配置错**不得入队**。
// 上游：Android TravelCompanionCoordinator.kt:487-521、OfflineOutboxSyncWorker.kt:205-208, :232。
@Test func enqueuePolicyDropsPermanentFailures() {
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 400, message: nil)) == .drop(reason: "httpStatus(400)"))
    // 404/405 在 GatewayError 里同时满足 isEndpointUnavailable（docs/04 §3.2），分类落到端点不可用。
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 404, message: nil)) == .drop(reason: "endpointUnavailable"))
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 409, message: nil)) == .drop(reason: "httpStatus(409)"))
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 422, message: nil)) == .drop(reason: "httpStatus(422)"))
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.endpointUnavailable(httpStatus: 404)) == .drop(reason: "endpointUnavailable"))
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.configurationMismatch(path: "/location")) == .drop(reason: "configurationMismatch"))
}

// M16b：离线/可重试失败（含 401/408/429 与断网）必须入队，交给 Outbox 用同一幂等键退避重放。
@Test func enqueuePolicyEnqueuesRetryableFailures() {
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.transport(.offline)) == .enqueue)
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.transport(.timeout)) == .enqueue)
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 401, message: nil)) == .enqueue)
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 408, message: nil)) == .enqueue)
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 429, message: nil)) == .enqueue)
    #expect(OutboxEnqueuePolicy.decide(for: GatewayError.httpStatus(code: 503, message: nil)) == .enqueue)
    #expect(OutboxEnqueuePolicy.decide(for: URLError(.notConnectedToInternet)) == .enqueue)
}

// M16b：策略门控真实队列 —— 永久失败不入队；离线失败入队后按序重放、幂等键不变、恰好一次。
@Test func enqueuePolicyGatesRealQueueReplay() async throws {
    let sender = ScriptedOutboxSender([.success, .success])
    let outbox = Outbox(storage: InMemoryOutboxStorage(), sender: sender, clock: { epoch }, jitter: { 0.5 })

    // 1) 写路径「先试一次」拿到永久失败 → 策略判 drop → 不进队列。
    let permanent = GatewayError.httpStatus(code: 400, message: "bad request")
    #expect(OutboxEnqueuePolicy.decide(for: permanent) == .drop(reason: "httpStatus(400)"))

    // 2) 离线 → 两条按序入队（body 内幂等键由调用方给出且重试不变）。
    for index in 1...2 {
        let error: Error = GatewayError.transport(.offline)
        #expect(OutboxEnqueuePolicy.decide(for: error) == .enqueue)
        await outbox.enqueue(path: "/location", body: jsonData(#"{"n":\#(index)}"#), idempotencyKey: "m16b-\(index)")
    }
    #expect(await outbox.items().count == 2)

    // 3) 恢复（下次首页刷新）→ 按入队顺序恰好发送一次，全部出队。
    let report = await outbox.replayPending()
    #expect(report.sent == 2)
    #expect(await outbox.items().isEmpty)
    let calls = await sender.recordedCalls()
    #expect(calls.map(\.path) == ["/location", "/location"])
    #expect(calls.map(\.idempotencyKey) == ["m16b-1", "m16b-2"])
}
