import Foundation

/// 长驻地图 WebView 401 自愈的滑动窗口熔断（M39 U12）。
///
/// 上游 beta.3：`RetainedMapWebViewHost.kt:117-209`（`Auth401RecoveryTracker`，默认 60s 窗口 /
/// 2 次上限 / 15s 冷却 / 单飞）与 JS 桥 `onAuthExpired()`（:578,1614）。两条不变量：
/// 1. **不会永久锁死**：页面就绪、显式强制重载、静默续签成功都要 `reset()`；超过窗口的尝试自动淘汰。
/// 2. **不会爆发重试**：单窗口最多 2 次，两次之间至少 15s，且同一时刻只允许一个 in-flight。
public struct MapAuthRecoveryPolicy: Equatable, Sendable {
    public var windowMilliseconds: Int
    public var maxAttemptsPerWindow: Int
    public var cooldownMilliseconds: Int

    public init(windowMilliseconds: Int = MapAuthRecoveryPolicy.defaultWindowMilliseconds,
                maxAttemptsPerWindow: Int = MapAuthRecoveryPolicy.defaultMaxAttemptsPerWindow,
                cooldownMilliseconds: Int = MapAuthRecoveryPolicy.defaultCooldownMilliseconds) {
        self.windowMilliseconds = windowMilliseconds
        self.maxAttemptsPerWindow = maxAttemptsPerWindow
        self.cooldownMilliseconds = cooldownMilliseconds
    }

    public static let defaultWindowMilliseconds = 60_000
    public static let defaultMaxAttemptsPerWindow = 2
    public static let defaultCooldownMilliseconds = 15_000
    public static let standard = MapAuthRecoveryPolicy()
}

/// 线程安全（NSLock）的 401 恢复许可器；时钟可注入，测试不 sleep。
public final class MapAuthRecoveryTracker: @unchecked Sendable {
    private let policy: MapAuthRecoveryPolicy
    private let clockMilliseconds: @Sendable () -> Int
    private let lock = NSLock()
    private var attemptTimestamps: [Int] = []
    private var lastAttemptAtMilliseconds = 0
    /// 是否已尝试过：时间戳可为 0（测试注入虚拟时钟），不能拿 0 当「未尝试」。
    private var hasAttempted = false
    private var inFlight = false

    public init(
        policy: MapAuthRecoveryPolicy = .standard,
        clockMilliseconds: @escaping @Sendable () -> Int = {
            Int(Date().timeIntervalSince1970 * 1000)
        }
    ) {
        self.policy = policy
        self.clockMilliseconds = clockMilliseconds
    }

    /// 申请一次恢复许可：in-flight / 窗口内次数上限 / 冷却期任一命中即拒绝。
    @discardableResult
    public func tryAcquire(nowMilliseconds: Int? = nil) -> Bool {
        let now = nowMilliseconds ?? clockMilliseconds()
        lock.lock()
        defer { lock.unlock() }
        if inFlight { return false }
        pruneExpiredLocked(now: now)
        if attemptTimestamps.count >= policy.maxAttemptsPerWindow { return false }
        if hasAttempted, now - lastAttemptAtMilliseconds < policy.cooldownMilliseconds { return false }
        inFlight = true
        hasAttempted = true
        lastAttemptAtMilliseconds = now
        attemptTimestamps.append(now)
        return true
    }

    /// 恢复完成：成功（页面就绪/静默续签成功）时归零；失败保留计数等待冷却/窗口淘汰。
    public func onCompleted(resetCounterOnSuccess: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        inFlight = false
        if resetCounterOnSuccess {
            attemptTimestamps.removeAll()
            lastAttemptAtMilliseconds = 0
            hasAttempted = false
        }
    }

    /// 页面就绪 / 显式强制重载：清空历史，保证多天长驻页面不会累计锁死。
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        attemptTimestamps.removeAll()
        lastAttemptAtMilliseconds = 0
        hasAttempted = false
    }

    public func recentAttemptCount(nowMilliseconds: Int? = nil) -> Int {
        let now = nowMilliseconds ?? clockMilliseconds()
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: now)
        return attemptTimestamps.count
    }

    public var isInFlight: Bool {
        lock.lock()
        defer { lock.unlock() }
        return inFlight
    }

    private func pruneExpiredLocked(now: Int) {
        while let first = attemptTimestamps.first, now - first >= policy.windowMilliseconds {
            attemptTimestamps.removeFirst()
        }
    }
}
