import Foundation

/// 多端点换网竞速（M39 U8a）：局域网直连先跑 150ms，失败/超时才让公网并发。
///
/// 上游取证：`AuthRepositoryImpl.kt:105,450-461,530`（`failoverMutex` 合并并发换网 +
/// `LAN_HEAD_START_DELAY_MS = 150` + `PrivateNetworkPolicy.isLanDirectUrl` :145）。
/// 规则：
/// - 有局域网候选时，公网候选延迟 `lanHeadStartDelay` 再探活；首个 200 OK 立即取消其余探测；
/// - 无局域网候选时不延迟（纯公网退避，不误伤）；
/// - actor 串行化 + 共享 in-flight Task：并发换网观察者只跑一次竞速；
/// - 1.5s 内同一主线路已赢过则直接复用（上游 `FAILOVER_COALESCE_WINDOW_MS`）。
public struct EndpointFailoverPolicy: Equatable, Sendable {
    /// 局域网直连的先行窗口（上游 `LAN_HEAD_START_DELAY_MS = 150`）。
    public var lanHeadStartDelay: TimeInterval
    /// 换网成功后的合并窗口（上游 1500ms）。
    public var coalesceWindow: TimeInterval

    public init(lanHeadStartDelay: TimeInterval = EndpointFailoverPolicy.defaultLanHeadStartDelay,
                coalesceWindow: TimeInterval = 1.5) {
        self.lanHeadStartDelay = lanHeadStartDelay
        self.coalesceWindow = coalesceWindow
    }

    public static let defaultLanHeadStartDelay: TimeInterval = 0.150
    public static let defaultCoalesceWindow: TimeInterval = 1.5
    public static let standard = EndpointFailoverPolicy()
}

public actor EndpointFailoverCoordinator {
    public typealias Probe = @Sendable (URL) async -> Bool

    private let policy: EndpointFailoverPolicy
    private let isLan: @Sendable (URL) -> Bool
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var inFlight: Task<URL?, Never>?
    private var lastWinner: URL?
    private var lastSuccessAt: Date?

    public init(
        policy: EndpointFailoverPolicy = .standard,
        isLan: @escaping @Sendable (URL) -> Bool = EndpointFailoverCoordinator.defaultIsLan,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { delay in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
        }
    ) {
        self.policy = policy
        self.isLan = isLan
        self.now = now
        self.sleep = sleep
    }

    /// 上游默认判定：私网/回环/单标签主机（`PrivateNetworkPolicy.isLanDirectUrl` 的可移植子集）。
    public static let defaultIsLan: @Sendable (URL) -> Bool = { url in
        guard let host = url.host, !host.isEmpty else { return false }
        return LanDiscoveryHostFilter.isPrivateHost(host)
    }

    /// 竞速选线；全失败返回 nil。并发调用共享同一个 in-flight 竞速。
    public func failover(candidates: [URL], probe: @escaping Probe) async -> URL? {
        let unique = dedupe(candidates)
        guard !unique.isEmpty else { return nil }
        if let task = inFlight { return await task.value }
        if let winner = lastWinner,
           let successAt = lastSuccessAt,
           unique.first == winner,
           now().timeIntervalSince(successAt) >= 0,
           now().timeIntervalSince(successAt) < policy.coalesceWindow {
            return winner
        }
        let task = Task<URL?, Never> { [policy, isLan, sleep, probe] in
            await Self.race(candidates: unique, policy: policy, isLan: isLan, sleep: sleep, probe: probe)
        }
        inFlight = task
        let winner = await task.value
        inFlight = nil
        if let winner {
            lastWinner = winner
            lastSuccessAt = now()
        }
        return winner
    }

    /// 竞速本体（纯函数，便于注入假时钟/假探针做确定性测试）。
    public static func race(
        candidates: [URL],
        policy: EndpointFailoverPolicy,
        isLan: @Sendable (URL) -> Bool,
        sleep: @escaping @Sendable (TimeInterval) async -> Void,
        probe: @escaping Probe
    ) async -> URL? {
        let lanCandidates = candidates.filter(isLan)
        let wanCandidates = candidates.filter { !isLan($0) }
        let hasLanTier = !lanCandidates.isEmpty
        return await withTaskGroup(of: URL?.self) { group in
            for url in lanCandidates {
                group.addTask { await probe(url) ? url : nil }
            }
            for url in wanCandidates {
                group.addTask {
                    if hasLanTier && policy.lanHeadStartDelay > 0 {
                        await sleep(policy.lanHeadStartDelay)
                        if Task.isCancelled { return nil }
                    }
                    return await probe(url) ? url : nil
                }
            }
            var winner: URL?
            for await result in group {
                if let url = result {
                    winner = url
                    group.cancelAll()
                    break
                }
            }
            return winner
        }
    }

    private func dedupe(_ candidates: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for url in candidates {
            let key = url.absoluteString
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(url)
        }
        return result
    }
}
