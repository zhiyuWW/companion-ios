import Foundation

/// 首页氛围条天气轮询策略（M42，纯逻辑）。
///
/// 进入首页取一次 /companion/presence 的天气；页面可见期间按间隔轮询（默认 60s），
/// 页面消失由 SwiftUI 的 .task 取消即停。失败不缩短间隔（避免空转重试风暴）：
/// 连续失败按 1x/2x/4x/8x 让步，封顶 5 分钟。
public struct AtmospherePollingPolicy: Equatable, Sendable {
    /// 建议间隔：60s（天气变化远慢于此，不必更频繁）。
    public static let defaultInterval: TimeInterval = 60
    /// 连续失败时的间隔上限（5 分钟）。
    public static let maxInterval: TimeInterval = 300
    public static let standard = AtmospherePollingPolicy()

    public let interval: TimeInterval

    public init(interval: TimeInterval = AtmospherePollingPolicy.defaultInterval) {
        self.interval = interval > 0 ? interval : AtmospherePollingPolicy.defaultInterval
    }

    /// 下一次轮询前应等待的秒数；失败次数越多越退让，但绝不小于基础间隔。
    public func delay(consecutiveFailures: Int) -> TimeInterval {
        guard consecutiveFailures > 0 else { return interval }
        let doublings = min(consecutiveFailures, 3)
        let factor = Double(1 << doublings)                 // 2 / 4 / 8
        return min(interval * factor, AtmospherePollingPolicy.maxInterval)
    }
}

/// 首页氛围条轮询状态（M42，纯逻辑，零 UI / 零网络）。
///
/// 语义契约：
/// - 每次成功只覆盖「有天气」的回包；/companion/presence 走 fallback（无 weather）时保留旧值，
///   不把晴天清成空（否则弱网一次降级就闪掉氛围条）；
/// - 任何失败都保留上一次值并静默（调用方不弹错），只累加失败次数；
/// - begin() 幂等：页面已可见时重复进入不会叠出第二条轮询（防重试风暴）。
public struct AtmospherePollState: Equatable, Sendable {
    public private(set) var weather: CompanionWeather?
    public private(set) var consecutiveFailures: Int
    public private(set) var isRunning: Bool

    public init(weather: CompanionWeather? = nil) {
        self.weather = weather
        self.consecutiveFailures = 0
        self.isRunning = false
    }

    /// 启动轮询：已运行返回 false（调用方应直接返回，不启动第二条）。
    @discardableResult
    public mutating func begin() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        return true
    }

    /// 页面消失/循环退出：停止轮询。
    public mutating func end() {
        isRunning = false
    }

    /// 应用一次成功回包：有天气才替换，nil 保留旧值；成功即清零失败计数。
    public mutating func apply(weather newWeather: CompanionWeather?) {
        consecutiveFailures = 0
        guard let newWeather else { return }
        weather = newWeather
    }

    /// 应用一次失败：保留上一次值、静默、失败计数 +1（不重试风暴由上层的间隔让步保证）。
    public mutating func fail() {
        consecutiveFailures += 1
    }

    /// 下一次轮询前的等待时长。
    public func nextDelay(policy: AtmospherePollingPolicy = .standard) -> TimeInterval {
        policy.delay(consecutiveFailures: consecutiveFailures)
    }
}
