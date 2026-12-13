import Foundation

/// 通话结束原因（用于 UI 文案与埋点，不参与协议）。
public enum CallEndReason: String, Equatable, Sendable {
    /// 本端挂断。
    case local
    /// 对端/模型挂断（服务端 hangup 帧）。
    case remote
    /// 建立失败（建房失败 / 握手失败 / WS 失败）。
    case failed
    /// 用户关闭结束页。
    case dismissed
}

/// 通话页面阶段（对齐 Android CallScreen 的拨号/接通/结束三态）。
public enum CallPhase: Equatable, Sendable {
    case idle
    /// 正在 `POST /room/create`（UI：正在呼叫…）。
    case dialing
    /// 房间已建，正在 WS 握手等 `ready`。
    case connecting
    case connected
    /// 断线重连中（exponential backoff）。
    case reconnecting(attempt: Int, delay: TimeInterval)
    case ended(CallEndReason)
    case failed(message: String)

    public var isTerminal: Bool {
        switch self {
        case .ended, .failed: return true
        case .idle, .dialing, .connecting, .connected, .reconnecting: return false
        }
    }
}

/// 通话状态机（纯值类型，无 IO，可单测）。
///
/// 迁移（每条都有 Android 对应用例）：
/// `idle → dialing → connecting → connected`；
/// `connected → reconnecting(attempt)`（连接丢失，按退避重连）；
/// `connecting/connected → ended(local|remote)`；
/// `dialing/connecting → failed`（建房/握手失败）；
/// 终态 → `dismiss()` 回 idle。静音/扬声器只改本地状态，不迁移 phase。
public struct CallStateMachine: Equatable, Sendable {
    public private(set) var phase: CallPhase = .idle
    /// 麦克风静音（Android `audioState.isMuted`）。
    public private(set) var isMuted = false
    /// 扬声器/听筒路由（Android `audioState.speakerOn`）。
    public private(set) var isSpeakerOn = false
    /// 通话计时起点（接通时刻）；用于 UI 计时，不参与协议。
    public private(set) var connectedAt: Date?

    /// 当前是否允许上行音频（仅在已接通且未静音时）。
    public var canSendAudio: Bool { phase == .connected && !isMuted }

    /// 是否在通话生命周期内（拨号/接线/接通/重连）。
    public var isActive: Bool {
        switch phase {
        case .dialing, .connecting, .connected, .reconnecting: return true
        case .idle, .ended, .failed: return false
        }
    }

    public init() {}

    public mutating func startDialing() {
        phase = .dialing
        isMuted = false
        connectedAt = nil
    }

    public mutating func roomCreated() {
        guard phase == .dialing else { return }
        phase = .connecting
    }

    /// `ready` 握手成功：connecting/reconnecting → connected。
    public mutating func handshakeReady(now: Date = Date()) {
        switch phase {
        case .connecting, .reconnecting:
            phase = .connected
            if connectedAt == nil { connectedAt = now }
        case .connected:
            break
        case .idle, .dialing, .ended, .failed:
            break
        }
    }

    /// 连接丢失：connected → reconnecting(attempt)，返回本次退避时长（nil 表示状态不允许重连）。
    public mutating func connectionLost(attempt: Int, delay: TimeInterval) -> TimeInterval? {
        guard phase == .connected || isReconnecting else { return nil }
        phase = .reconnecting(attempt: attempt, delay: delay)
        return delay
    }

    private var isReconnecting: Bool {
        if case .reconnecting = phase { return true }
        return false
    }

    public mutating func hangUp() {
        guard !phase.isTerminal, phase != .idle else { return }
        phase = .ended(.local)
    }

    public mutating func remoteHangUp() {
        guard !phase.isTerminal, phase != .idle else { return }
        phase = .ended(.remote)
    }

    public mutating func fail(_ message: String) {
        guard !phase.isTerminal else { return }
        phase = .failed(message: message)
    }

    public mutating func dismiss() {
        guard phase.isTerminal else { return }
        phase = .idle
        connectedAt = nil
        isMuted = false
    }

    public mutating func toggleMute() {
        guard phase == .connected || isReconnecting || phase == .connecting else { return }
        isMuted.toggle()
    }

    public mutating func setSpeaker(_ on: Bool) {
        isSpeakerOn = on
    }

    /// 已接通时长（秒）；未接通为 0。
    public func elapsedSeconds(now: Date = Date()) -> TimeInterval {
        guard let connectedAt else { return 0 }
        return max(0, now.timeIntervalSince(connectedAt))
    }
}

/// 重连退避：2s 起 ×2 至 30s，±25% 抖动（01-architecture §3.2、spec/02 C1）。
public struct ReconnectBackoff: Equatable, Sendable {
    public let initial: TimeInterval
    public let maximum: TimeInterval
    public let jitterRatio: Double

    public init(
        initial: TimeInterval = CallTiming.reconnectInitialDelay,
        maximum: TimeInterval = CallTiming.reconnectMaxDelay,
        jitterRatio: Double = CallTiming.reconnectJitterRatio
    ) {
        self.initial = initial
        self.maximum = maximum
        self.jitterRatio = jitterRatio
    }

    /// 第 n 次（1 起）重连的基准延迟（未加抖动）。
    public func baseDelay(attempt: Int) -> TimeInterval {
        let exponent = max(0, attempt - 1)
        let raw = initial * pow(2, Double(exponent))
        return min(maximum, raw)
    }

    /// 带抖动的延迟；`jitterFraction` ∈ [-1, 1] 由调用方注入（测试确定性，生产传随机值）。
    public func delay(attempt: Int, jitterFraction: Double) -> TimeInterval {
        let base = baseDelay(attempt: attempt)
        let clamped = min(1, max(-1, jitterFraction))
        return max(0, base * (1 + clamped * jitterRatio))
    }
}
