import Foundation

/// 一起看的播放器展示层纯逻辑（M25）：清晰度标签状态、画中画资格/状态机、无障碍文案。
///
/// 全部为纯值/纯函数，无 SwiftUI/AVKit 依赖（R4 硬约束）；平台胶水（AVPlayerLayer /
/// AVPictureInPictureController）只放 `CompanionApp/Together/`。

/// 清晰度标签（服务端 `media_ready.quality_label` 原样展示，不做本地二次映射）。
public enum WatchQualityLabel {
    /// 对齐 Android `WatchTogetherViewModel.kt:159-160`：
    /// `qualityLabel = event.qualityLabel?.takeIf { it.isNotBlank() } ?: if (hasNewMedia) "" else cur.qualityLabel`
    ///
    /// 语义（逐条）：
    /// 1. 新值非空白 → 采用新值。标签本身即服务端下的展示文案（vendor `together/media.py:138`
    ///    `quality_label = BILIBILI_QUALITY_LABELS.get(...)`），**客户端不得自行把码值映射成中文**；
    /// 2. 新值为空白且本帧带来新媒体 → 清空（旧标签不得挂在新片源上）；
    /// 3. 新值为空白且无新媒体 → 保留旧标签（`playback_sync` 等帧不带该字段）。
    ///
    /// - Parameters:
    ///   - incoming: 本帧的 `quality_label`（缺字段传 nil）。
    ///   - hasNewMedia: 本帧是否携带新媒体地址（Android `!event.mediaUrl.isNullOrBlank()`）。
    ///   - current: 当前标签。
    public static func resolve(incoming: String?, hasNewMedia: Bool, current: String) -> String {
        let trimmed = (incoming ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return hasNewMedia ? "" : current
    }
}

/// 画中画资格判定结果（可判真假，便于 UI 决定按钮可用态与测试断言）。
public enum WatchPictureInPictureEligibility: String, Equatable, Sendable {
    case eligible
    /// 系统/设备不支持画中画：对齐 Android `MainActivity.kt:272-273`
    /// `if (!packageManager.hasSystemFeature(FEATURE_PICTURE_IN_PICTURE)) return`。
    case platformUnsupported
    /// 没有已载入的媒体内容（iOS 平台前提：AVPlayerLayer 无视频可投）。
    case noMedia
    /// 控制器自报 `isPictureInPicturePossible == false`（视频未就绪 / 无可投内容）。
    case notPossible

    public var isEligible: Bool { self == .eligible }
}

/// 画中画展示策略：资格判定 + 上游逐字文案。
public enum WatchPictureInPicturePolicy {
    /// 上游按钮的无障碍/图标文案（逐字）：`WatchTogetherScreen.kt:425 contentDescription = "画中画"`。
    public static let accessibilityLabel = "画中画"
    /// 同一顶栏全屏按钮的文案（逐字）：`WatchTogetherScreen.kt:417 contentDescription = "全屏横屏播放"`；
    /// M32 补线后由 `WatchFullscreenPolicy` 复用。
    public static let fullscreenAccessibilityLabel = "全屏横屏播放"

    /// 判定顺序：平台支持 → 有媒体 → 控制器可起 PiP。
    ///
    /// 上游只有第一道守卫（`MainActivity.kt:272-273`）；后两道是 iOS 平台前提
    /// （AVKit 的 video PiP 必须由有视频内容的 AVPlayerLayer 承载），不是新增业务机制。
    public static func eligibility(
        platformSupported: Bool,
        mediaLoaded: Bool,
        pictureInPicturePossible: Bool
    ) -> WatchPictureInPictureEligibility {
        guard platformSupported else { return .platformUnsupported }
        guard mediaLoaded else { return .noMedia }
        return pictureInPicturePossible ? .eligible : .notPossible
    }
}

/// 全屏入口展示口径（M32 补 M25 遗留：`WatchTogetherScreen.kt:412-419`）。
///
/// 上游事实（逐条）：
/// - 按钮只在 `state.mediaUrl.isNotBlank()` 时出现（`WatchTogetherScreen.kt:413`），与画中画按钮
///   同一顶栏、全屏在前 PiP 在后（:413-426）。
/// - 进入全屏后整个页面换成沉浸式视频容器，顶栏只剩右上角「退出全屏」胶囊按钮
///   （:292-340，图标 FullscreenExit + 文案「退出全屏」）。
/// - 预测式返回先退全屏、再退页面（:126-138）。
///
/// iOS 平台差异（如实降级，不伪造）：App 的 `UISupportedInterfaceOrientations` 只有 Portrait
/// （Info.plist，属禁改文件），无法像 Android 那样强制横屏；因此 iOS 全屏是**竖屏全屏**
/// （隐藏状态栏/系统覆盖层、视频满 bleed），不宣称「横屏播放」。
public enum WatchFullscreenPolicy {
    /// 顶栏进入按钮的无障碍文案（`WatchTogetherScreen.kt:417` 逐字）。
    public static let enterAccessibilityLabel = WatchPictureInPicturePolicy.fullscreenAccessibilityLabel
    /// 全屏容器内退出按钮的可见文案（`WatchTogetherScreen.kt:335` 逐字）。
    public static let exitTitle = "退出全屏"
    /// 退出按钮的无障碍文案（`WatchTogetherScreen.kt:330` 逐字）。
    public static let exitAccessibilityLabel = "退出全屏"

    /// 入口显隐：上游 `if (state.mediaUrl.isNotBlank())` 才显示全屏按钮（:413）。
    public static func isEntryAvailable(mediaLoaded: Bool) -> Bool {
        mediaLoaded
    }

    /// 沉浸式容器只在全屏态出现（上游 `if (isFullscreen)` 分支 :292）。
    public static func showsImmersiveContainer(isFullscreen: Bool) -> Bool {
        isFullscreen
    }
}

/// 画中画生命周期阶段。
public enum WatchPictureInPicturePhase: String, Equatable, Sendable {
    case idle, starting, active, stopping
}

/// 画中画状态机事件。
public enum WatchPictureInPictureEvent: Equatable, Sendable {
    /// 用户点「画中画」按钮。
    case startRequested
    /// 系统回调 didStart。
    case started
    /// 系统回调 failedToStart。
    case startFailed
    /// 用户点按钮结束 PiP（或离开页面主动停）。
    case stopRequested
    /// 系统回调 didStop。
    case stopped
}

/// 画中画状态机：一次 start/stop 闭环，非法迁移不改状态并返回 false。
///
/// Android 侧等价状态是系统布尔 `isInPictureInPictureMode`（`MainActivity.kt:250`，退出前用它
/// 决定暂停后台任务）+ 单次 `enterPictureInPictureMode`（`:276`）；iOS 需要显式状态，因为
/// `AVPictureInPictureController` 的 start/stop 是异步且可能失败（失败时上游 `runCatching`
/// 静默吞掉，本状态机保持同一口径：`.startFailed` 回 `.idle`，不弹文案）。
public struct WatchPictureInPictureMachine: Equatable, Sendable {
    public private(set) var phase: WatchPictureInPicturePhase

    public init(phase: WatchPictureInPicturePhase = .idle) {
        self.phase = phase
    }

    public var isActive: Bool { phase == .active }
    public var isBusy: Bool { phase == .starting || phase == .stopping }

    /// 应用一个事件；非法迁移返回 false 且不改变状态。
    @discardableResult
    public mutating func handle(_ event: WatchPictureInPictureEvent) -> Bool {
        switch (phase, event) {
        case (.idle, .startRequested):
            phase = .starting
        case (.starting, .started):
            phase = .active
        case (.starting, .startFailed):
            phase = .idle
        case (.active, .stopRequested):
            phase = .stopping
        case (.active, .stopped):
            phase = .idle
        case (.stopping, .stopped), (.stopping, .startFailed):
            phase = .idle
        default:
            return false
        }
        return true
    }
}
