import Foundation

/// 冷启动三阶段（M14c 启动性能审计）。
///
/// 只做「纯逻辑」打点与汇总：不依赖 UI / 系统框架（R4），不接任何第三方 APM。
/// 阶段口径固定为 3 个，顺序即声明顺序：
/// - `processStart`：进程内第一段可执行代码（App.init）；计时起点。
/// - `firstFrame`：根视图首帧出现（RootView.onAppear）。
/// - `pairingReady`：启动引导完成（配置/设置加载完成 + Keychain 配对态判定完成）。
public enum LaunchStage: String, CaseIterable, Codable, Sendable {
    case processStart
    case firstFrame
    case pairingReady

    /// 诊断页展示名。
    public var displayName: String {
        switch self {
        case .processStart: return "进程启动"
        case .firstFrame: return "首帧"
        case .pairingReady: return "配对就绪"
        }
    }

    /// 阶段先后顺序（0 起）。
    public var order: Int {
        switch self {
        case .processStart: return 0
        case .firstFrame: return 1
        case .pairingReady: return 2
        }
    }
}

/// 一次打点结果（相对启动起点的毫秒偏移 + 与上一阶段的差值）。
public struct LaunchMark: Codable, Equatable, Sendable {
    public let stage: LaunchStage
    /// 相对启动起点（processStart）的毫秒偏移，恒 >= 0。
    public let offsetMilliseconds: Double
    /// 与排序后上一阶段的毫秒差；首个阶段为 nil（没有上一阶段可比）。
    public let deltaMilliseconds: Double?

    public init(stage: LaunchStage, offsetMilliseconds: Double, deltaMilliseconds: Double?) {
        self.stage = stage
        self.offsetMilliseconds = offsetMilliseconds
        self.deltaMilliseconds = deltaMilliseconds
    }

    /// 与上一阶段的耗时（首阶段返回 0）。
    public var previousStageDelta: Double { deltaMilliseconds ?? 0 }
}

/// 一次启动的汇总快照：可 Codable 序列化（日志/诊断持久化/单测往返）。
///
/// marks 恒按 offsetMilliseconds 升序、阶段不重复；未打点的阶段不出现（不抛错）。
public struct LaunchTraceSnapshot: Codable, Equatable, Sendable {
    /// 打点时刻（墙钟，仅用于展示「最近一次」；不参与耗时计算）。
    public let capturedAt: Date
    /// 按偏移升序的阶段打点。
    public let marks: [LaunchMark]

    public init(capturedAt: Date, marks: [LaunchMark]) {
        self.capturedAt = capturedAt
        self.marks = marks
    }

    /// 最后阶段相对启动起点的总耗时；无打点时为 nil。
    public var totalMilliseconds: Double? { marks.last?.offsetMilliseconds }

    /// 某阶段的偏移；未打点返回 nil（容错，不 crash）。
    public func offsetMilliseconds(for stage: LaunchStage) -> Double? {
        marks.first { $0.stage == stage }?.offsetMilliseconds
    }

    /// 是否一个阶段都没打点。
    public var isEmpty: Bool { marks.isEmpty }

    /// 诊断页一行可读汇总；无打点返回 nil。
    public var formatted: String? {
        guard let total = totalMilliseconds, !marks.isEmpty else { return nil }
        let details = marks
            .filter { $0.stage != .processStart }
            .map { $0.stage.displayName + " " + Self.format($0.offsetMilliseconds) + " ms" }
        guard !details.isEmpty else { return "启动 " + Self.format(total) + " ms" }
        return "启动 " + Self.format(total) + " ms（" + details.joined(separator: " · ") + "）"
    }

    /// 毫秒展示：整数省掉小数点，非整数保留 1 位。
    static func format(_ milliseconds: Double) -> String {
        let rounded = (milliseconds * 10).rounded() / 10
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        return String(format: "%.1f", rounded)
    }
}

/// 启动计时器：阶段打点 + 汇总 + 可关闭。
///
/// - 线程安全：内部 NSLock，可在任意线程打点（App 侧统一在主线程打点）。
/// - 可关闭：enabled = false 时不记录任何打点（用于正式包/用户关闭诊断的场景）。
/// - 无第三方依赖：计时源默认 ProcessInfo.systemUptime（单调，不受系统时间调整影响）；
///   单测注入假时钟即可完全确定。
public final class PerformanceTrace: @unchecked Sendable {
    /// App 全局共享实例（诊断页读取同一份数据）。
    public static let shared = PerformanceTrace()

    private let lock = NSLock()
    private let nowMilliseconds: @Sendable () -> Double
    private var enabled: Bool
    /// 启动起点（毫秒，单调时钟）。
    private var origin: Double?
    private var recorded: [LaunchStage: Double] = [:]

    /// - Parameters:
    ///   - enabled: 是否记录（默认开；关闭后 begin/mark 均为空操作）。
    ///   - now: 单调时钟注入点（毫秒）；默认取 ProcessInfo.processInfo.systemUptime * 1000。
    public init(enabled: Bool = true, now: (@Sendable () -> Double)? = nil) {
        self.enabled = enabled
        self.nowMilliseconds = now ?? { ProcessInfo.processInfo.systemUptime * 1000 }
    }

    /// 是否记录。
    public var isEnabled: Bool {
        get { withLock { enabled } }
        set { withLock { enabled = newValue } }
    }

    /// 记启动起点 = processStart 阶段（幂等：重复调用不覆盖第一次）。
    public func begin() {
        mark(.processStart)
    }

    /// 打一个阶段点（未 begin 时隐式以本次为起点；重复阶段保留第一次）。
    public func mark(_ stage: LaunchStage) {
        mark(stage, at: nowMilliseconds())
    }

    /// 打一个阶段点（显式时间戳，毫秒；供 App 锚定更早的进程起点与单测注入）。
    ///
    /// 容错：时间戳早于起点时按 0 偏移记录；同一阶段重复打点忽略；阶段顺序不强制。
    public func mark(_ stage: LaunchStage, at timestampMilliseconds: Double) {
        withLock {
            guard enabled else { return }
            let origin = self.origin ?? timestampMilliseconds
            self.origin = origin
            guard recorded[stage] == nil else { return }
            recorded[stage] = max(0, timestampMilliseconds - origin)
        }
    }

    /// 汇总快照（按偏移升序；未打点容错为空）。
    public func snapshot() -> LaunchTraceSnapshot {
        withLock {
            let ordered = recorded
                .map { (stage: $0.key, offset: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.offset != rhs.offset { return lhs.offset < rhs.offset }
                    return lhs.stage.order < rhs.stage.order
                }
            var marks: [LaunchMark] = []
            var previous: Double?
            for item in ordered {
                marks.append(
                    LaunchMark(
                        stage: item.stage,
                        offsetMilliseconds: item.offset,
                        deltaMilliseconds: previous.map { item.offset - $0 }
                    )
                )
                previous = item.offset
            }
            return LaunchTraceSnapshot(capturedAt: Date(), marks: marks)
        }
    }

    /// 诊断页一行汇总；无数据返回 nil。
    public func formattedSummary() -> String? { snapshot().formatted }

    /// 清空本次启动的全部打点（下一次 begin 重新计时）。
    public func reset() {
        withLock {
            origin = nil
            recorded.removeAll()
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
