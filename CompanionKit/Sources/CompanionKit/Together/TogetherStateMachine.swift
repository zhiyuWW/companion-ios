import Foundation

/// 一起房间连接相位（建房 → 建连 → connected → 断线重连/终态）。
public enum TogetherPhase: Equatable, Sendable {
    case idle, creatingRoom, connecting, connected, reconnecting(attempt: Int), failed(String), dismissed

    /// 终态：不再自动重连。
    public var isTerminal: Bool {
        switch self {
        case .failed, .dismissed: return true
        default: return false
        }
    }

    /// 已建连（可收发业务帧）。
    public var isConnected: Bool { self == .connected }
}

/// 一起看同步状态机：远端指令裁决阈值 2s（docs/05 M11 验收：双端进度误差 <2s）。
/// 纯逻辑，不碰 AVPlayer；App 层把 WatchSyncDirective 落到播放器。
public struct WatchSyncMachine: Equatable, Sendable {
    /// 漂移阈值（秒）：小于它且播放态一致时不 seek，避免来回抖动。
    public static let driftThreshold: TimeInterval = 2.0

    public private(set) var remote: WatchMediaState?
    public private(set) var localPosition: Double = 0
    public private(set) var isLocalPlaying = false

    public init() {}

    /// 本端播放器回调（time observer / play-pause）刷新本地位置。
    public mutating func noteLocal(position: Double, playing: Bool) {
        localPosition = max(0, position)
        isLocalPlaying = playing
    }

    /// 应用远端状态，返回需要对 AVPlayer 执行的指令。
    public mutating func applyRemote(_ state: WatchMediaState) -> WatchSyncDirective {
        remote = state
        let drift = abs(state.currentTimeSeconds - localPosition)
        if state.paused {
            if !isLocalPlaying && drift < Self.driftThreshold { return .none }
            return drift >= Self.driftThreshold ? .seek(to: state.currentTimeSeconds, playing: false)
                : .pause(at: state.currentTimeSeconds)
        }
        if drift >= Self.driftThreshold { return .seek(to: state.currentTimeSeconds, playing: true) }
        if !isLocalPlaying { return .play(at: state.currentTimeSeconds) }
        return .none
    }

    /// 本端操作 → 上行帧状态（title/source 取最近远端或默认）。
    public mutating func localState(event: WatchPlaybackEvent, duration: Double = 0) -> WatchMediaState {
        let paused: Bool
        switch event {
        case .play, .seeked, .loaded: paused = false
        case .pause, .ended: paused = true
        }
        isLocalPlaying = !paused
        return WatchMediaState(
            paused: paused,
            currentTimeSeconds: localPosition,
            durationSeconds: duration,
            title: remote?.title ?? "",
            source: remote?.source ?? "url",
            playbackRate: remote?.playbackRate ?? 1.0)
    }
}

/// 一起看同步指令。
public enum WatchSyncDirective: Equatable, Sendable {
    case none
    case play(at: Double)
    case pause(at: Double)
    case seek(to: Double, playing: Bool)
}

/// 一起读同步状态机：章节/段落进度；远端翻章返回 true 由上层请求新章。
public struct ReadSyncMachine: Equatable, Sendable {
    public private(set) var bookID = ""
    public private(set) var chapterIndex = 0
    public private(set) var paragraphIndex = 0

    public init() {}

    /// 应用远端进度（novel_state）；chapter 变化 → true（需 novel_chapter_request）。
    public mutating func applyRemote(_ progress: TogetherNovelProgress) -> Bool {
        let previous = chapterIndex
        if !progress.bookID.isEmpty { bookID = progress.bookID }
        chapterIndex = progress.chapterIndex
        paragraphIndex = progress.paragraphIndex
        return previous != chapterIndex
    }

    /// 本端滚动进度（去抖由 App 层做；此处只更新状态）。
    public mutating func noteLocal(chapter: Int, paragraph: Int) {
        chapterIndex = max(0, chapter)
        paragraphIndex = max(0, paragraph)
    }

    /// 当前进度 → 上行帧载荷。
    public func progress() -> TogetherNovelProgress {
        TogetherNovelProgress(bookID: bookID, chapterIndex: chapterIndex, paragraphIndex: paragraphIndex)
    }
}
