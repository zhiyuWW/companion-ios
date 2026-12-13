import AVKit
import Foundation
import Observation
import CompanionKit

/// 一起看画中画胶水（M25，App 层）：把 AVPlayerLayer 交给 AVPictureInPictureController。
///
/// R4：AVKit / AVPlayerLayer 只允许出现在 CompanionApp 层；资格判定与状态机在
/// CompanionKit/Together/WatchTogetherPresentation.swift（纯逻辑 + 单测）。
///
/// 上游等价能力（D8）：
/// - 按钮位置/文案：WatchTogetherScreen.kt:421-426，contentDescription = "画中画"；按钮无条件显示。
/// - 起 PiP 前的守卫：MainActivity.kt:272-277 enterCompanionPipMode：
///   hasSystemFeature(FEATURE_PICTURE_IN_PICTURE) 不满足即静默 return；以 16:9 进 PiP。
///
/// iOS 差异（如实记录，不伪造）：iOS 是 video PiP，窗口比例由视频自身决定，不能像 Android
/// 那样指定 16:9，因此该参数不下沉。Info.plist 已有 UIBackgroundModes: audio（本批禁改，
/// 已具备 PiP 必需的音频后台模式）。
@MainActor
@Observable
final class WatchPictureInPictureController: NSObject {
    private(set) var machine = WatchPictureInPictureMachine()
    /// 媒体是否已交给播放器（PlayerSurface 出现即置 true）。
    private(set) var mediaLoaded = false

    private var controller: AVPictureInPictureController?
    private var boundLayer: AVPlayerLayer?

    var phase: WatchPictureInPicturePhase { machine.phase }

    /// 当前资格（每次读取都重新问系统；播放中 0.5s 的 tick 会让视图重新求值）。
    var eligibility: WatchPictureInPictureEligibility {
        WatchPictureInPicturePolicy.eligibility(
            platformSupported: AVPictureInPictureController.isPictureInPictureSupported(),
            mediaLoaded: mediaLoaded,
            pictureInPicturePossible: controller?.isPictureInPicturePossible ?? false
        )
    }

    /// 绑定播放器图层（PlayerSurface.makeUIView 后调用；同图层重复绑定忽略）。
    func bind(playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        mediaLoaded = true
        guard boundLayer !== playerLayer else { return }
        boundLayer = playerLayer
        let controller = AVPictureInPictureController(playerLayer: playerLayer)
        controller?.delegate = self
        self.controller = controller
    }

    /// 按钮动作：符合资格才起/停；不满足时静默 no-op（对齐上游 guard + runCatching 口径）。
    func toggle() {
        guard let controller, eligibility.isEligible else { return }
        switch machine.phase {
        case .idle:
            guard machine.handle(.startRequested) else { return }
            controller.startPictureInPicture()
        case .active:
            guard machine.handle(.stopRequested) else { return }
            controller.stopPictureInPicture()
        case .starting, .stopping:
            break
        }
    }

    /// 离开页面时兜底停止（系统 PiP 窗口可能仍在播放）。
    func stopIfNeeded() {
        guard machine.isActive, let controller else { return }
        machine.handle(.stopRequested)
        controller.stopPictureInPicture()
    }

    /// 状态机推进（delegate 回调统一回主线程）。
    fileprivate func apply(_ event: WatchPictureInPictureEvent) {
        machine.handle(event)
    }
}

extension WatchPictureInPictureController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in self?.apply(.started) }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self] in self?.apply(.startFailed) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in self?.apply(.stopped) }
    }
}
