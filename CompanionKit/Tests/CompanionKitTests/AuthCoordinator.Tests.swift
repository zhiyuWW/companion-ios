import Foundation
import Testing
@testable import CompanionKit

private func session(access: String, refresh: String?) -> AuthSessionData {
    AuthSessionData(
        sessionToken: access,
        sessionExpiresAt: nil,
        refreshToken: refresh,
        refreshExpiresAt: nil,
        deviceID: nil,
        userID: nil,
        apiVersion: nil,
        roleName: nil
    )
}

// T4a：并发两个 401 只触发一次刷新（in-flight Task 复用）。
@Test func concurrentUnauthorizedRefreshesExactlyOnce() async throws {
    let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
    let counter = Counter()
    let gate = Gate()
    let coordinator = AuthCoordinator(
        store: store,
        refresh: { _ in
            _ = await counter.increment()
            await gate.wait()
            return session(access: "new", refresh: "refresh-2")
        }
    )

    let first = Task {
        try await coordinator.withAutoAuthRetry { () -> Void in
            throw GatewayError.httpStatus(code: 401, message: nil)
        }
    }
    let second = Task {
        try await coordinator.withAutoAuthRetry { () -> Void in
            throw GatewayError.httpStatus(code: 401, message: nil)
        }
    }

    // 等刷新真正开始，确保第二个 401 已进入 refreshIfNeeded（复用同一 Task）后再放行。
    while (await counter.value) < 1 { await Task.yield() }
    await gate.open()

    let results = await (first.result, second.result)
    #expect(await counter.value == 1)
    for result in [results.0, results.1] {
        switch result {
        case .success:
            Issue.record("两次重试都 401，应抛 unauthorized")
        case .failure(let error):
            #expect(error as? AuthCoordinatorError == .unauthorized)
        }
    }
    #expect(await store.read().isEmpty)
}

// T4b：401 → 刷新一次后重试成功，令牌回写 store。
@Test func unauthorizedRefreshesThenRetriesOnce() async throws {
    let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
    let refreshCount = Counter()
    let attempts = Counter()
    let coordinator = AuthCoordinator(
        store: store,
        refresh: { _ in
            _ = await refreshCount.increment()
            return session(access: "new", refresh: "refresh-2")
        }
    )

    let result = try await coordinator.withAutoAuthRetry { () -> String in
        let attempt = await attempts.increment()
        if attempt == 1 { throw GatewayError.httpStatus(code: 401, message: nil) }
        return "ok"
    }
    #expect(result == "ok")
    #expect(await refreshCount.value == 1)
    #expect(await attempts.value == 2)
    #expect(await store.read().accessToken == "new")
    #expect(await store.read().refreshToken == "refresh-2")
}

// T4c：刷新失败 → 清空令牌、抛 refreshFailed（上层回锁屏/配对页）。
@Test func refreshFailureClearsTokensAndThrows() async throws {
    let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
    let coordinator = AuthCoordinator(
        store: store,
        refresh: { _ in throw GatewayError.httpStatus(code: 500, message: "boom") }
    )
    do {
        _ = try await coordinator.withAutoAuthRetry { () -> Void in
            throw GatewayError.httpStatus(code: 401, message: nil)
        }
        Issue.record("刷新失败应抛错")
    } catch let error as AuthCoordinatorError {
        guard case .refreshFailed = error else {
            Issue.record("应为 refreshFailed，实际 \(error)")
            return
        }
    }
    #expect(await store.read().isEmpty)
}

// 无 refresh token → notPaired，且清空残留 token（不能拿旧 access 一直重试）。
@Test func missingRefreshTokenReportsNotPaired() async throws {
    let store = InMemoryTokenStore(AuthTokens(accessToken: "old"))
    let coordinator = AuthCoordinator(
        store: store,
        refresh: { _ in session(access: "unused", refresh: nil) }
    )
    do {
        _ = try await coordinator.withAutoAuthRetry { () -> Void in
            throw GatewayError.httpStatus(code: 401, message: nil)
        }
        Issue.record("无 refresh token 应抛 notPaired")
    } catch let error as AuthCoordinatorError {
        #expect(error == .notPaired)
    }
    #expect(await store.read().isEmpty)
}

// M39 U8b（上游 AuthRepositoryImpl.kt:539-575）：/auth/refresh 404/405 = 服务端无刷新能力
// → AUTH_EXPIRED 终态（不可重试），但令牌保留（旧网关 7.5.7 会话仍可能有效至过期，04 §2.2）。
@Test func refreshEndpoint404KeepsTokensAndReportsTerminalExpiry() async throws {
    let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
    let coordinator = AuthCoordinator(
        store: store,
        refresh: { _ in throw GatewayError.endpointUnavailable(httpStatus: 404) }
    )
    do {
        _ = try await coordinator.withAutoAuthRetry { () -> Void in
            throw GatewayError.httpStatus(code: 401, message: nil)
        }
        Issue.record("无刷新能力应抛 AUTH_EXPIRED 终态")
    } catch let error as AuthCoordinatorError {
        #expect(error == .authExpired(reason: .refreshEndpointMissing, message: AuthExpiryReason.refreshEndpointMissing.userMessage))
        #expect(error.isTerminal)
    }
    #expect(await store.read().accessToken == "old")
    #expect(await store.read().refreshToken == "refresh-1")
}

// blocker 2：并发 401 的等待者在 refresh 返回后读到的 access 已是新值（回写在 Task body 内）。
@Test func concurrentWaitersSeeNewTokenAfterRefresh() async throws {
    let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
    let gate = Gate()
    let refreshCount = Counter()
    let attempts = Counter()
    let coordinator = AuthCoordinator(store: store, refresh: { _ in
        _ = await refreshCount.increment()
        await gate.wait()
        return session(access: "new", refresh: "refresh-2")
    })
    let operation: @Sendable () async throws -> String = {
        _ = await attempts.increment()
        let tokens = await store.read()
        let token = tokens.accessToken ?? ""
        if token == "old" { throw GatewayError.httpStatus(code: 401, message: nil) }
        return token
    }
    let first = Task { try await coordinator.withAutoAuthRetry(operation) }
    try await waitUntil { await refreshCount.value == 1 }
    let second = Task { try await coordinator.withAutoAuthRetry(operation) }
    // 两个调用方都已 401 并走向 refreshIfNeeded 后再放行（第二个复用 in-flight Task）。
    try await waitUntil { await attempts.value >= 2 }
    await gate.open()
    let results = await (first.result, second.result)
    #expect(try results.0.get() == "new")
    #expect(try results.1.get() == "new")
    #expect(await refreshCount.value == 1)
}
