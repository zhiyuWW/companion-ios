import Foundation
import Testing
@testable import CompanionKit

// MARK: - U5 地图聚合包（/map/api/mobile-bundle + ETag/304 + 旧后端并发降级）

private let bundleBaseURL = URL(string: "http://demo-gateway:6322")!
private let bundleBundleJSON = """
{"ok":true,"data":{"scene":{"world_name":"云上花园","time_label":"清晨","indoor_spaces":[{"id":"s1","name":"客厅"}]},"revision":"rev-7"}}
"""
private let legacySceneJSON = """
{"ok":true,"data":{"world_name":"旧场景","actions":["挥手"]}}
"""
private let legacyStateJSON = """
{"ok":true,"data":{"time_label":"夜晚","virtual_nodes":["n1"]}}
"""
private let legacyBootstrapJSON = """
{"ok":true,"data":{"indoor_spaces":[{"id":"b1","name":"门厅"}],"world_mode":"virtual"}}
"""

private func makeBundleService(
    _ steps: [ScriptedStep],
    token: String? = "session-1"
) -> (MapBundleService, ScriptedHTTPTransport) {
    let transport = ScriptedHTTPTransport(steps)
    let service = MapBundleService(
        baseURL: bundleBaseURL,
        transport: transport,
        tokenProvider: { token }
    )
    return (service, transport)
}

@Suite("M39 地图聚合包")
struct MapBundleTests {
    @Test("请求计划：lite / include_bootstrap 切换 + If-None-Match 只在有 ETag 时带")
    func requestPlanFlags() {
        let lite = MapBundleRequestPlan.plan(lite: true, cached: nil)
        #expect(lite.path == "/map/api/mobile-bundle?lite=1")
        #expect(lite.headers.isEmpty)

        let first = MapBundleRequestPlan.plan(lite: false, cached: nil)
        #expect(first.path == "/map/api/mobile-bundle?include_bootstrap=1")
        #expect(first.headers.isEmpty)

        var scene = MapSceneSnapshot()
        scene.worldName = "x"
        let cached = MapBundleCacheEntry(etag: "\"rev-7\"", scene: scene, hasBootstrap: true)
        let warm = MapBundleRequestPlan.plan(lite: false, cached: cached)
        #expect(warm.path == "/map/api/mobile-bundle?include_bootstrap=0")
        #expect(warm.headers["If-None-Match"] == "\"rev-7\"")
    }

    @Test("2xx 聚合包解码 scene + revision→ETag 归一")
    func decodesBundleAndETag() async throws {
        let (service, _) = makeBundleService([.json(200, bundleBundleJSON)])
        let scene = try await service.fetch()
        #expect(scene.worldName == "云上花园")
        #expect(scene.timeLabel == "清晨")
        #expect((scene.indoorSpaces ?? []).first?.name == "客厅")
        let stats = await service.stats()
        #expect(stats.requests == 1)
        #expect(stats.decodes == 1)
        #expect(MapBundleCodec.normalizeETag("rev-7") == "\"rev-7\"")
        #expect(MapBundleCodec.normalizeETag("W/\"v1\"") == "W/\"v1\"")
        #expect(MapBundleCodec.normalizeETag("  ") == nil)
    }

    @Test("304 命中：带 If-None-Match 且不重复解析（请求 2 次 / 解码 1 次）")
    func notModifiedSkipsReparse() async throws {
        let (service, transport) = makeBundleService([
            .json(200, bundleBundleJSON),
            .respond(status: 304, body: Data()),
        ])
        let first = try await service.fetch()
        let second = try await service.fetch()
        #expect(first == second)
        let stats = await service.stats()
        #expect(stats.requests == 2)
        #expect(stats.decodes == 1)
        #expect(stats.notModifiedHits == 1)
        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[1].headers["If-None-Match"] == "\"rev-7\"")
        #expect(requests[0].headers["Authorization"] == "Bearer session-1")
    }

    @Test("304 无缓存条目 = 解码错误（不把空响应当成功）")
    func notModifiedWithoutCacheThrows() async {
        let (service, _) = makeBundleService([.respond(status: 304, body: Data())])
        do {
            _ = try await service.fetch()
            Issue.record("304 无缓存应抛错")
        } catch {
            #expect(error is GatewayError)
        }
    }

    @Test("404 → 并发降级三条老端点并合并；之后不再打聚合端点")
    func legacyFallbackOn404() async throws {
        let (service, transport) = makeBundleService([
            .json(404, "{}"),
            .json(200, legacySceneJSON),
            .json(200, legacyStateJSON),
            .json(200, legacyBootstrapJSON),
        ])
        let scene = try await service.fetch()
        #expect(scene.worldName == "旧场景")
        #expect(scene.timeLabel == "夜晚")
        #expect(scene.worldMode == "virtual")
        let firstRequests = await transport.recordedRequests()
        #expect(firstRequests.count == 4)
        #expect(firstRequests.map(\.url).contains { $0.contains("/map/api/mobile-bundle") })
        #expect(firstRequests.map(\.url).contains { $0.contains("/map/api/scene") })
        // 第二次：已标记旧后端 → 只打 3 条老端点（同一 service + 后续脚本）
        let (service2, transport2) = makeBundleService([
            .json(404, "{}"),
            .json(200, legacySceneJSON),
            .json(200, legacyStateJSON),
            .json(200, legacyBootstrapJSON),
            .json(200, legacySceneJSON),
            .json(200, legacyStateJSON),
            .json(200, legacyBootstrapJSON),
        ])
        _ = try await service2.fetch()
        _ = try await service2.fetch()
        let second = await transport2.recordedRequests()
        #expect(second.count == 7)
        let stats = await service2.stats()
        #expect(stats.legacyFallbacks >= 1)
    }

    @Test("2xx 但无聚合哨兵键 → 视为旧后端并降级")
    func legacyFallbackOnSentinelMissing() async throws {
        let (service, transport) = makeBundleService([
            .json(200, "{\"ok\":true,\"data\":{\"unrelated\":1}}"),
            .json(200, legacySceneJSON),
            .json(200, legacyStateJSON),
            .json(200, legacyBootstrapJSON),
        ])
        let scene = try await service.fetch()
        #expect(scene.worldName == "旧场景")
        let requests = await transport.recordedRequests()
        #expect(requests.count == 4)
    }

    @Test("401 交鉴权协商务（不吞成失败、不降级）")
    func bundle401ThrowsUnauthorized() async {
        let (service, transport) = makeBundleService([.json(401, "{}")])
        do {
            _ = try await service.fetch()
            Issue.record("401 应抛错")
        } catch {
            guard case .httpStatus(let code, _) = error as? GatewayError else {
                Issue.record("应为 GatewayError.httpStatus，实际 \(error)")
                return
            }
            #expect(code == 401)
        }
        let requests = await transport.recordedRequests()
        #expect(requests.count == 1)
    }

    @Test("reset 清空不支持主机标记，换服务器后可重新走聚合端点")
    func resetClearsUnsupportedHosts() async throws {
        let (service, transport) = makeBundleService([
            .json(404, "{}"),
            .json(200, legacySceneJSON),
            .json(200, legacyStateJSON),
            .json(200, legacyBootstrapJSON),
            .json(200, bundleBundleJSON),
        ])
        _ = try await service.fetch()
        await service.reset()
        let scene = try await service.fetch()
        #expect(scene.worldName == "云上花园")
        let requests = await transport.recordedRequests()
        #expect(requests.count == 5)
    }

    @Test("lite 模式不请求 bootstrap（2 条老端点）")
    func liteLegacySkipsBootstrap() async throws {
        let (service, transport) = makeBundleService([
            .json(404, "{}"),
            .json(200, legacySceneJSON),
            .json(200, legacyStateJSON),
        ])
        _ = try await service.fetch(lite: true)
        let requests = await transport.recordedRequests()
        #expect(requests.count == 3)
        #expect(!requests.map(\.url).contains { $0.contains("/map/api/bootstrap") })
    }
}

// MARK: - U8a 局域网优先竞速（LAN_HEAD_START_DELAY_MS = 150）

/// 假时钟：sleep 注入时推进，probe 记录「虚拟毫秒数」，断言不依赖墙钟。
private final class FailoverFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var milliseconds: Int = 0
    func advance(_ ms: Int) { lock.lock(); milliseconds += ms; lock.unlock() }
    var now: Int { lock.lock(); defer { lock.unlock() }; return milliseconds }
}

@Suite("M39 局域网优先竞速")
struct EndpointFailoverTests {
    @Test("默认 LAN 先行窗口 = 150ms（对齐上游 LAN_HEAD_START_DELAY_MS）")
    func headStartConstant() {
        #expect(EndpointFailoverPolicy.defaultLanHeadStartDelay == 0.150)
        let policy = EndpointFailoverPolicy()
        #expect(policy.lanHeadStartDelay == 0.150)
        #expect(policy.coalesceWindow == 1.5)
        #expect(EndpointFailoverPolicy.standard == EndpointFailoverPolicy())
    }

    @Test("局域网直连先赢：公网候选不参与探测（被取消）")
    func lanWinsBeforeWanProbe() async throws {
        let lan = URL(string: "http://192.168.1.8:6322")!
        let wan = URL(string: "https://home.example.com")!
        let wanProbes = Counter()
        let winner = await EndpointFailoverCoordinator.race(
            candidates: [lan, wan],
            policy: .standard,
            isLan: EndpointFailoverCoordinator.defaultIsLan,
            sleep: { _ in try? await Task.sleep(for: .milliseconds(200)) },
            probe: { url in
                if url == wan { _ = await wanProbes.increment() }
                return url == lan
            }
        )
        #expect(winner == lan)
        try await Task.sleep(for: .milliseconds(250))
        #expect(await wanProbes.value == 0)
    }

    @Test("有局域网候选时公网探测在 150ms 之后才发出")
    func wanProbeStartsAfterHeadStart() async throws {
        let lan = URL(string: "http://192.168.1.8:6322")!
        let wan = URL(string: "https://home.example.com")!
        let clock = FailoverFakeClock()
        let probeTimes = Counter()
        let winner = await EndpointFailoverCoordinator.race(
            candidates: [lan, wan],
            policy: .standard,
            isLan: EndpointFailoverCoordinator.defaultIsLan,
            sleep: { delay in
                clock.advance(Int(delay * 1000))
                _ = await probeTimes.increment()
            },
            probe: { url in
                if url == wan { return clock.now >= 150 }
                return false // 局域网失败 → 让公网在 head-start 后赢
            }
        )
        #expect(winner == wan)
        #expect(await probeTimes.value == 1)
    }

    @Test("无局域网候选时不延迟（纯公网不误伤）")
    func noLanTierSkipsHeadStart() async throws {
        let wan = URL(string: "https://home.example.com")!
        let sleeps = Counter()
        let winner = await EndpointFailoverCoordinator.race(
            candidates: [wan],
            policy: .standard,
            isLan: { _ in false },
            sleep: { _ in _ = await sleeps.increment() },
            probe: { _ in true }
        )
        #expect(winner == wan)
        #expect(await sleeps.value == 0)
    }

    @Test("局域网全失败 → 公网兜底胜出")
    func lanFailureFallsBackToWan() async throws {
        let lan = URL(string: "http://10.0.0.9:6322")!
        let wan = URL(string: "https://home.example.com")!
        let clock = FailoverFakeClock()
        let winner = await EndpointFailoverCoordinator.race(
            candidates: [lan, wan],
            policy: .standard,
            isLan: EndpointFailoverCoordinator.defaultIsLan,
            sleep: { delay in clock.advance(Int(delay * 1000)) },
            probe: { url in url == wan }
        )
        #expect(winner == wan)
    }

    @Test("默认 LAN 判定覆盖私网/回环/单标签主机")
    func defaultLanPredicate() {
        #expect(EndpointFailoverCoordinator.defaultIsLan(URL(string: "http://192.168.1.8:6322")!))
        #expect(EndpointFailoverCoordinator.defaultIsLan(URL(string: "http://127.0.0.1:6322")!))
        #expect(!EndpointFailoverCoordinator.defaultIsLan(URL(string: "https://home.example.com")!))
    }

    @Test("1.5s 合并窗口内同一主线路直接复用，不重复竞速")
    func coalesceWindowReusesWinner() async throws {
        let lan = URL(string: "http://192.168.1.8:6322")!
        let probes = Counter()
        let coordinator = EndpointFailoverCoordinator(
            policy: .standard,
            isLan: { _ in true },
            now: { Date(timeIntervalSince1970: 100) }
        )
        let first = await coordinator.failover(candidates: [lan]) { _ in
            _ = await probes.increment()
            return true
        }
        let second = await coordinator.failover(candidates: [lan]) { _ in
            _ = await probes.increment()
            return true
        }
        #expect(first == lan)
        #expect(second == lan)
        #expect(await probes.value == 1)
    }

    @Test("候选去重且空候选返回 nil")
    func dedupeAndEmpty() async {
        let lan = URL(string: "http://192.168.1.8:6322")!
        let probes = Counter()
        let coordinator = EndpointFailoverCoordinator()
        let winner = await coordinator.failover(candidates: [lan, lan]) { _ in
            _ = await probes.increment()
            return true
        }
        #expect(winner == lan)
        #expect(await probes.value == 1)
        #expect(await coordinator.failover(candidates: []) { _ in true } == nil)
    }
}

// MARK: - U8b / U12：/auth/refresh 四码终态 + 地图 401 滑动窗口熔断

private func m39Session(access: String, refresh: String?) -> AuthSessionData {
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

@Suite("M39 鉴权终态与地图 401 熔断")
struct AuthTerminalAndMapRecoveryTests {
    private func expiredError(_ status: Int) async -> AuthCoordinatorError? {
        let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
        let coordinator = AuthCoordinator(store: store, refresh: { _ in
            throw GatewayError.httpStatus(code: status, message: "refresh-(status)")
        })
        do {
            _ = try await coordinator.withAutoAuthRetry { () -> Void in
                throw GatewayError.httpStatus(code: 401, message: nil)
            }
            return nil
        } catch let error as AuthCoordinatorError {
            return error
        } catch {
            return nil
        }
    }

    @Test("/auth/refresh 403 → AUTH_EXPIRED 终态（凭证撤销），清空令牌")
    func refresh403TerminalRevoked() async {
        let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
        let coordinator = AuthCoordinator(store: store, refresh: { _ in
            throw GatewayError.httpStatus(code: 403, message: "revoked")
        })
        do {
            _ = try await coordinator.withAutoAuthRetry { () -> Void in
                throw GatewayError.httpStatus(code: 401, message: nil)
            }
            Issue.record("403 应抛终态")
        } catch let error as AuthCoordinatorError {
            #expect(error == .authExpired(reason: .credentialsRevoked, message: AuthExpiryReason.credentialsRevoked.userMessage))
            #expect(error.isTerminal)
        } catch {
            Issue.record("应为 AuthCoordinatorError，实际 \(error)")
        }
        #expect(await store.read().isEmpty)
    }

    @Test("/auth/refresh 404/405 → 终态「端点缺失」，令牌保留（旧网关 04 §2.2）")
    func refresh404And405Terminal() async {
        for status in [404, 405] {
            let store = InMemoryTokenStore(AuthTokens(accessToken: "old", refreshToken: "refresh-1"))
            let coordinator = AuthCoordinator(store: store, refresh: { _ in
                throw GatewayError.endpointUnavailable(httpStatus: status)
            })
            do {
                _ = try await coordinator.withAutoAuthRetry { () -> Void in
                    throw GatewayError.httpStatus(code: 401, message: nil)
                }
                Issue.record("\(status) 应抛终态")
            } catch let error as AuthCoordinatorError {
                #expect(error == .authExpired(reason: .refreshEndpointMissing, message: AuthExpiryReason.refreshEndpointMissing.userMessage))
                #expect(error.isTerminal)
            } catch {
                Issue.record("应为 AuthCoordinatorError，实际 \(error)")
            }
            // 端点缺失不证明凭证无效：令牌保留，等用户重新配对时再清。
            #expect(await store.read().accessToken == "old")
        }
    }

    @Test("/auth/refresh 410 → 终态「端点缺失」且不可重试")
    func refresh410Terminal() async {
        let error = await expiredError(410)
        #expect(error == .authExpired(reason: .refreshEndpointMissing, message: AuthExpiryReason.refreshEndpointMissing.userMessage))
        #expect(error?.isTerminal == true)
    }

    @Test("/auth/refresh 5xx → 非终态 refreshFailed（可重试分类，清令牌）")
    func refresh500NotTerminal() async {
        let error = await expiredError(500)
        guard case .refreshFailed = error else {
            Issue.record("500 应为 refreshFailed，实际 \(String(describing: error))")
            return
        }
        #expect(error?.isTerminal == false)
    }

    @Test("四码映射纯函数：401/403→撤销；404/405/410→端点缺失；其余 nil")
    func expiryReasonMapping() {
        for code in [401, 403] {
            #expect(AuthCoordinator.expiryReason(for: .httpStatus(code: code, message: nil)) == .credentialsRevoked)
        }
        for code in [404, 405, 410] {
            #expect(AuthCoordinator.expiryReason(for: .httpStatus(code: code, message: nil)) == .refreshEndpointMissing)
        }
        #expect(AuthCoordinator.expiryReason(for: .httpStatus(code: 500, message: nil)) == nil)
        #expect(AuthCoordinator.expiryReason(for: .endpointUnavailable(httpStatus: 404)) == .refreshEndpointMissing)
        #expect(AuthCoordinator.expiryReason(for: .transport(.timeout)) == nil)
    }

    @Test("熔断窗口：60s 内最多 2 次，第 3 次拒绝；冷却 15s")
    func trackerWindowAndCooldown() {
        let tracker = MapAuthRecoveryTracker(clockMilliseconds: { 0 })
        #expect(tracker.tryAcquire(nowMilliseconds: 0))
        tracker.onCompleted()
        #expect(!tracker.tryAcquire(nowMilliseconds: 1_000))   // 冷却内
        #expect(tracker.tryAcquire(nowMilliseconds: 15_000))    // 冷却结束
        tracker.onCompleted()
        #expect(!tracker.tryAcquire(nowMilliseconds: 30_000))   // 窗口内已达 2 次
        #expect(tracker.recentAttemptCount(nowMilliseconds: 30_000) == 2)
    }

    @Test("页面就绪 / 显式重载 / 续签成功 = 归零（reset），多天长驻不锁死")
    func trackerResetOnMilestones() {
        let tracker = MapAuthRecoveryTracker()
        #expect(tracker.tryAcquire(nowMilliseconds: 0))
        tracker.onCompleted()
        #expect(tracker.tryAcquire(nowMilliseconds: 15_000))
        tracker.onCompleted(resetCounterOnSuccess: true)
        #expect(tracker.recentAttemptCount(nowMilliseconds: 15_000) == 0)
        #expect(tracker.tryAcquire(nowMilliseconds: 15_001))
        tracker.onCompleted()
        tracker.reset()
        #expect(tracker.recentAttemptCount(nowMilliseconds: 15_002) == 0)
        #expect(tracker.tryAcquire(nowMilliseconds: 15_002))
    }

    @Test("单飞：未完成前重复 401 不再申请；超窗口的旧尝试自动淘汰")
    func trackerSingleFlightAndPrune() {
        let tracker = MapAuthRecoveryTracker()
        #expect(tracker.tryAcquire(nowMilliseconds: 0))
        #expect(!tracker.tryAcquire(nowMilliseconds: 0))       // in-flight
        tracker.onCompleted()
        #expect(tracker.tryAcquire(nowMilliseconds: 100_000))  // 0ms 尝试已被 60s 窗口淘汰
        tracker.onCompleted()
        #expect(tracker.recentAttemptCount(nowMilliseconds: 100_000) == 1)
    }

    @Test("JS 桥 onAuthExpired() 解析（页面脚本可主动上报 401）")
    func parsesOnAuthExpiredBridge() {
        let event = MapInboundParser.parse(json: "{\"method\":\"onAuthExpired\",\"args\":[]}")
        #expect(event == .bridge(.onAuthExpired))
        #expect(MapBridgeMethod(rawValue: "onAuthExpired") == .onAuthExpired)
        #expect(MapBridgeMethod.allCases.contains(.onAuthExpired))
    }

    @Test("App 层终态展示：Kit 判定 + 中文文案 + 重新配对意图（401 收，404 不收）")
    func authExpiryPresentationResolution() {
        // /auth/refresh 四码终态：原因原样透传，文案逐字来自 Kit，恢复方式只有重新配对。
        let revoked = AuthExpiryPresentation(reason: .credentialsRevoked)
        #expect(revoked.message == AuthExpiryReason.credentialsRevoked.userMessage)
        #expect(revoked.recovery == .rePairing)
        #expect(AuthExpiryPresentation.resolve(for: AuthCoordinatorError.authExpired(
            reason: .refreshEndpointMissing,
            message: AuthExpiryReason.refreshEndpointMissing.userMessage
        )) == AuthExpiryPresentation(reason: .refreshEndpointMissing))

        // 业务请求直接 401 / 刷新后重试仍 401：都按凭证撤销处理（会话令牌已失效）。
        #expect(AuthExpiryPresentation.resolve(for: GatewayError.httpStatus(code: 401, message: nil))?.reason == .credentialsRevoked)
        #expect(AuthExpiryPresentation.resolve(for: AuthCoordinatorError.unauthorized)?.reason == .credentialsRevoked)

        // 未配对 / 可重试失败 / 能力层降级**不得**被误报成要重新配对。
        #expect(AuthExpiryPresentation.resolve(for: AuthCoordinatorError.notPaired) == nil)
        #expect(AuthExpiryPresentation.resolve(for: AuthCoordinatorError.refreshFailed(message: "transport(timeout)")) == nil)
        #expect(AuthExpiryPresentation.resolve(for: GatewayError.httpStatus(code: 404, message: nil)) == nil)
        #expect(AuthExpiryPresentation.resolve(for: GatewayError.endpointUnavailable(httpStatus: 404)) == nil)
        #expect(AuthExpiryPresentation.resolve(for: GatewayError.transport(.timeout)) == nil)
        // 未知错误类型同样不误报。
        #expect(AuthExpiryPresentation.resolve(for: URLError(.notConnectedToInternet)) == nil)
    }
}
