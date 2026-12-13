import AVFoundation
import Foundation
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CompanionKit

/// 「与你」启动意图（支持首页直达、Siri/快捷指令开麦直聊、或直达一起看输入态）。
enum WithYouLaunchMode: Equatable, Sendable {
    case standard
    case voiceCall
    case watchTogether
}

/// 统一顶部可折叠实时舞台的内容形态（电脑实时画面、一起看 与「我会牵起你的手」全尺寸互动共用同一原生可隐藏控件）。
enum LiveStageMode: Equatable {
    case none
    case cuaScreen
    case watchTogether
    case touchCompanion
}

/// 相册视频 Transferable（将选中视频临时拷入缓存以便抽取代表帧与时长）。
struct PickedMovieTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("withyou-video-\(UUID().uuidString).\(ext)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

/// 「与你」旗舰原生陪伴状态机（独立 iOS 设计 · 100% 原生 SwiftUI）：
///
/// 将语音通话、文字聊天、相册图片/视频分享、一起看（B站/抖音/直链）、以及「我来帮你实现AGI」
/// 实时电脑画面回传统一收敛在同一个极具呼吸感与 Apple HIG 美学的沉浸空间中：
/// - 进房即启用纯下行播放会话（未开麦也能第一时间听见她的语音），一键开麦切全双工；
/// - 只有当她开始调用 CUA 且你正在「与你」中时，才弹出实时电脑画面控件；收起即停推（零浪费、零额外 Token）；
/// - 一起看与电脑画面共用同一可隐藏/可复开的顶部玻璃舞台控件，不另开独立页面。
@MainActor
@Observable
final class WorkRoomModel {
    enum Phase: Equatable {
        case creatingRoom
        case connecting
        case connected
        case failed(String)
    }

    struct BubbleMessage: Identifiable {
        let id = UUID()
        let isUser: Bool
        let text: String
        let thumbnail: UIImage?
        let mediaBadge: String?
        let createdAt = Date()
    }

    struct PendingAttachment {
        let isVideo: Bool
        let jpegData: Data
        let thumbnail: UIImage
        let label: String
    }

    // MARK: - 连接与房间态

    private(set) var phase: Phase = .creatingRoom
    private(set) var companionName: String = "陪伴伙伴"
    private(set) var statusText: String = "正在回到你身边…"
    private(set) var liveStateText: String?
    private(set) var errorText: String?
    private(set) var roomMode: String = TogetherMode.work.rawValue

    /// 电脑端轻量文字摘要（来自服务端 work_context）。
    private(set) var desktopAppName: String?
    private(set) var desktopScene: String?
    private(set) var desktopSummary: String?

    /// iMessage 风格实时对话流（语音转写 + 文字 + 图片/视频缩略图 + 伙伴回复）。
    private(set) var messages: [BubbleMessage] = []
    var draftText: String = ""
    var pendingAttachment: PendingAttachment?
    private(set) var isLoadingAttachment: Bool = false

    /// 语音与相机控制态
    private(set) var isVoiceActive: Bool = false
    private(set) var isSpeakerOn: Bool = true
    private(set) var elapsedSeconds: Int = 0
    private(set) var isCameraEnabled: Bool = false
    private(set) var useFrontCamera: Bool = CallVideoPolicy.defaultUseFrontCamera
    private(set) var cameraNotice: String?
    var cameraPreviewSession: AVCaptureSession { camera.previewSession }

    // MARK: - 统一顶部可折叠实时舞台（CUA 电脑实时画面 + 一起看共用）

    private(set) var stageMode: LiveStageMode = .none
    private(set) var isStageExpanded: Bool = false

    // MARK: - CUA 实时电脑画面（严格门控：仅她调用 CUA 且你在「与你」展开控件时推流）

    private(set) var isCUAActive: Bool = false
    private(set) var cuaActionLabel: String = ""
    private(set) var cuaAppName: String = ""
    private(set) var cuaFrameImage: UIImage?
    private(set) var cuaPrivacyMasked: Bool = false
    private(set) var cuaPrivacyReason: String?
    private(set) var cuaSessionBytes: Int = 0
    private(set) var cuaFrameSeq: Int = 0
    private var cuaDismissedByUser: Bool = false
    private var isFetchingCUAFrame: Bool = false
    private var cuaLeaseTask: Task<Void, Never>?
    private var extEventObserver: NSObjectProtocol?

    // MARK: - 一起看（内置在「与你」+ 菜单与统一舞台中）

    /// 输入框是否处于「一起看」链接粘贴形态。
    var isWatchLinkInputActive: Bool = false
    var watchLinkDraft: String = ""
    let watchPlayer = AVPlayer()
    private var watchAudioPlayer: AVPlayer?
    private var watchVideoOutput: AVPlayerItemVideoOutput?
    private(set) var watchTitle: String = ""
    private(set) var watchQualityLabel: String = ""
    private(set) var watchStatusText: String?
    private(set) var watchIsResolving: Bool = false
    private(set) var watchIsPlaying: Bool = false
    private(set) var watchCurrentTime: Double = 0
    private(set) var watchDuration: Double = 0
    private(set) var watchHasMedia: Bool = false
    private var watchSourceURLString: String = ""
    private var watchTimeObserver: Any?
    private var watchFrameTask: Task<Void, Never>?
    private var lastWatchAudioSyncAt: TimeInterval = 0
    private var lastWatchReportAt: TimeInterval = 0
    private var lastWatchFrameSentAt: TimeInterval = 0
    private var companionIsSpeaking: Bool = false
    /// 严格分离「在想回复」与「正在讲话」：发消息/说完话后为 true，真正开始播音或回复结束后清零。
    private(set) var isThinking: Bool = false
    /// 真实音频播放状态（由 150ms 轻量采样同步，确保头像下方文案与语音播放 100% 同步）。
    private(set) var isAudioActivelyPlaying: Bool = false

    struct SingingSongItem: Identifiable, Equatable {
        let id: String
        let title: String
        let status: String
    }

    var isSingingPluginAvailable: Bool { CEPEcosystemStore.shared.availability.singingCompanionAvailable }
    private(set) var singingSongs: [SingingSongItem] = []
    private(set) var isLoadingSingingSongs: Bool = false
    private(set) var playingSongTitle: String?
    private var singingPlayer: AVAudioPlayer?

    var watchAutoCommentEnabled: Bool = true
    var watchTTSEnabled: Bool = true {
        didSet {
            guard phase == .connected, roomMode == TogetherMode.watch.rawValue else { return }
            Task { try? await socket.send(.setWatchTTS(enabled: watchTTSEnabled)) }
        }
    }
    var watchDuckAudio: Bool = true {
        didSet { updateWatchVolume() }
    }

    // MARK: - 「我会牵起你的手」与其他 CEP 生态插件动态门控（未安装即隐藏、零额外探测）

    private(set) var isTouchPluginAvailable: Bool = CEPEcosystemStore.shared.availability.touchCompanionAvailable
    var isPCCompanionAvailable: Bool { CEPEcosystemStore.shared.availability.pcCompanionAvailable }
    var isWatchTogetherAvailable: Bool { CEPEcosystemStore.shared.availability.canShowWatchTogether }
    var isVideoWatchResolverAvailable: Bool { CEPEcosystemStore.shared.availability.videoWatchResolverAvailable }
    private(set) var touchPortraitImage: UIImage?
    private(set) var touchPortraitID: String = ""
    private(set) var touchHasPortrait: Bool = false
    private(set) var touchIsBusy: Bool = false
    private(set) var touchBusyReason: String = ""
    private(set) var touchLastBodyPart: String = ""
    private(set) var touchLastMood: String = ""
    private(set) var touchLastReply: String = ""
    private(set) var touchErrorText: String?
    var touchSelectedGesture: TouchGestureKind = .tap
    var touchSelectedCustomGestureID: String? = nil
    private(set) var touchCustomGestures: [CustomTouchGesture] = []
    /// 对话时是否自动根据聊天内容同步更新陪伴形象。
    var touchAutoDialogueSync: Bool = UserDefaults.standard.object(forKey: "companion.touch.autoDialogueSync") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(touchAutoDialogueSync, forKey: "companion.touch.autoDialogueSync")
            if !touchAutoDialogueSync {
                touchDialogueSyncTask?.cancel()
                touchDialogueSyncTask = nil
            }
        }
    }
    /// 触摸交互时是否自动根据触碰部位与提示词同步更新陪伴形象（关闭后仍保留人格回复、振感与语音）。
    var touchInteractionImageSync: Bool = UserDefaults.standard.object(forKey: "companion.touch.interactionImageSync") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(touchInteractionImageSync, forKey: "companion.touch.interactionImageSync")
        }
    }
    private var touchVoicePlayer: AVAudioPlayer?
    private var lastTouchUserText: String = ""
    private var lastDialogueSyncAt: Date = .distantPast
    private var touchDialogueSyncTask: Task<Void, Never>?

    var avatarBaseURLString: String? {
        config.hasConfiguredBaseURL ? config.baseURL.absoluteString : nil
    }

    /// 实时语音播放能量（0.0...1.0）：驱动头像周围流体点阵随真实声音波形律动。
    func currentPlaybackAudioLevel() -> Double {
        let callLevel = audio.currentPlaybackLevel()
        if callLevel > 0.01 { return callLevel }
        if let p = touchVoicePlayer, p.isPlaying {
            p.updateMeters()
            let db = Double(p.averagePower(forChannel: 0))
            return max(0.0, min(1.0, (db + 52.0) / 48.0))
        }
        if let sp = singingPlayer, sp.isPlaying {
            sp.updateMeters()
            let db = Double(sp.averagePower(forChannel: 0))
            return max(0.0, min(1.0, (db + 52.0) / 48.0))
        }
        return 0.0
    }

    /// 实时同步真实音频播放态（由视图轻量 150ms 节拍驱动）。
    func syncAudioPlaybackState() {
        let playing = audio.isPlayingAudio
            || (touchVoicePlayer?.isPlaying == true)
            || (singingPlayer?.isPlaying == true)
        if isAudioActivelyPlaying != playing {
            isAudioActivelyPlaying = playing
            if playing {
                isThinking = false
            }
        }
    }

    /// 实时音频律动电平：讲话时取伴侣播放音量，开麦倾听时取用户麦克风音量。
    func currentLiveAudioLevel() -> Double {
        if isAudioActivelyPlaying || audio.isPlayingAudio || (touchVoicePlayer?.isPlaying == true) || (singingPlayer?.isPlaying == true) {
            return currentPlaybackAudioLevel()
        }
        if isVoiceActive && !audio.isMuted {
            return audio.currentCaptureLevel()
        }
        return 0.0
    }

    /// 头像与粒子云统一四态：静静等待 / 在好好听（仅用户开麦）/ 在想回复 / 正在讲话（仅真实播放语音）。
    var avatarState: CompanionAvatarState {
        let actuallySpeaking = isAudioActivelyPlaying
            || audio.isPlayingAudio
            || (touchVoicePlayer?.isPlaying == true)
            || (singingPlayer?.isPlaying == true)
        if actuallySpeaking { return .speaking }
        if isThinking || touchIsBusy { return .thinking }
        if isVoiceActive && !audio.isMuted { return .listening }
        return .idle
    }

    /// 头像下方统一四态文案，与粒子云状态 100% 同步。
    var avatarStatusText: String {
        switch avatarState {
        case .speaking: return "正在讲话"
        case .thinking: return "在想回复"
        case .listening: return "在好好听"
        default: return "静静等待"
        }
    }

    var formattedCUATraffic: String {
        if cuaSessionBytes < 1024 { return "\(cuaSessionBytes) B" }
        let kb = Double(cuaSessionBytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.2f MB", kb / 1024.0)
    }

    /// 当舞台被收起但后台仍有 CUA 操作、一起看媒体或牵手互动形象时，顶部显示可复开的微光胶囊。
    var hasMinimizedStagePill: Bool {
        !isStageExpanded && (isCUAActive || cuaFrameImage != nil || watchHasMedia || watchIsResolving || (isTouchPluginAvailable && stageMode == .touchCompanion))
    }

    var minimizedPillTitle: String {
        if stageMode == .touchCompanion {
            return "牵手互动"
        }
        if stageMode == .watchTogether || (watchHasMedia && !isCUAActive) {
            return watchTitle.isEmpty ? "一起看" : "正在看"
        }
        return isCUAActive ? "电脑画面 · 实时" : "电脑画面"
    }

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let launchMode: WithYouLaunchMode
    private let client: GatewayClient
    private let socket = CallSocket()
    private let audio = CallAudioEngine()
    private let camera = CallCameraFrameSource()
    private var cameraMachine = CallCameraStateMachine()
    private let speech = CallSpeechFallback()
    private var utteranceAssembler = CallUtteranceAssembler()
    private var roomURL: String?
    private var resumeToken: String?
    private var timerTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var connectedAt: Date = Date()
    private var started = false
    private var serverTTSEnabled = true
    private var effectiveTTSLanguage: String?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        launchMode: WithYouLaunchMode = .standard
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.launchMode = launchMode
        let store = tokenStore
        self.client = GatewayClient(
            baseURL: config.baseURL,
            tokenProvider: { await store.read().accessToken }
        )
        camera.onFrame = { [weak self] jpeg in
            Task { @MainActor [weak self] in
                guard let self, self.isCameraEnabled, self.phase == .connected else { return }
                try? await self.socket.send(.videoFrame(jpeg: jpeg))
            }
        }
        camera.onFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasOn = self.isCameraEnabled
                _ = self.cameraMachine.captureFailed(reason: message)
                self.isCameraEnabled = false
                self.cameraNotice = message
                if wasOn, self.phase == .connected {
                    try? await self.socket.send(.callFrameActive(false))
                }
            }
        }
        speech.onSpeakingChanged = { [weak self] speaking in
            self?.audio.duckForLocalSpeech(speaking)
            self?.companionIsSpeaking = speaking
            self?.updateWatchVolume()
        }
        loadPersistedMessages()
    }

    private struct StoredBubble: Codable {
        let isUser: Bool
        let text: String
    }

    private var historyStorageKey: String {
        let host = config.baseURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "companion.withyou.history.v1." + host
    }

    private func loadPersistedMessages() {
        guard let data = UserDefaults.standard.data(forKey: historyStorageKey),
              let saved = try? JSONDecoder().decode([StoredBubble].self, from: data),
              !saved.isEmpty else { return }
        messages = saved.suffix(60).map {
            BubbleMessage(isUser: $0.isUser, text: $0.text, thumbnail: nil, mediaBadge: nil)
        }
    }

    private func persistMessages() {
        let items = messages
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(60)
            .map { StoredBubble(isUser: $0.isUser, text: $0.text) }
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: historyStorageKey)
        }
    }

    // MARK: - 生命周期

    func start() async {
        guard !started else { return }
        started = true
        errorText = nil
        phase = .creatingRoom
        statusText = "正在回到你身边…"
        installExtensionEventObserver()
        do {
            let request = RoomCreateRequest(
                mode: TogetherMode.work.rawValue,
                client: "ios_native",
                requestId: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            )
            let response = try await client.roomCreate(request)
            guard let url = response.url, !url.isEmpty else {
                throw CallModelError.missingRoomURL
            }
            roomURL = url
            phase = .connecting
            statusText = "正在建立实时连接…"
            await socket.setEventHandler { [weak self] event in
                Task { @MainActor [weak self] in self?.handle(event) }
            }
            let token = await tokenStore.read().accessToken
            let ready = try await socket.connect(roomURL: url, sessionToken: token)
            apply(ready: ready)
            await CEPEcosystemStore.shared.refresh(config: config, tokenStore: tokenStore)
            if isPCCompanionAvailable {
                startCUALeaseHeartbeat()
                await syncCUALease(inRoom: true, viewerOpen: false)
            }
            Task { await probeTouchCompanionPlugin() }

            switch launchMode {
            case .standard:
                break
            case .voiceCall:
                await toggleVoice()
            case .watchTogether:
                if isWatchTogetherAvailable {
                    activateWatchLinkInput()
                }
            }
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            phase = .failed(Self.friendlyError(error))
            statusText = "连接未成功"
            started = false
        }
    }

    func retry() async {
        await leave(notifyServer: false)
        await start()
    }

    func leave(notifyServer: Bool = true) async {
        timerTask?.cancel()
        timerTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        cuaLeaseTask?.cancel()
        cuaLeaseTask = nil
        touchDialogueSyncTask?.cancel()
        touchDialogueSyncTask = nil
        touchVoicePlayer?.stop()
        touchVoicePlayer = nil
        removeExtensionEventObserver()
        teardownWatchPlayer()

        LiveActivityCoordinator.shared.updateWithYou(nil)
        // 离开「与你」时仅对已安装插件释放租约，未装插件零多余请求
        if isPCCompanionAvailable {
            await syncCUALease(inRoom: false, viewerOpen: false)
        }
        if isTouchPluginAvailable {
            await syncTouchLease(active: false)
        }

        if notifyServer, phase == .connected {
            if isCameraEnabled {
                try? await socket.send(.callFrameActive(false))
            }
            if isVoiceActive {
                try? await socket.send(.callState(active: false))
                try? await socket.send(.callIdle)
            }
        }
        stopVoiceAndCamera()
        await socket.close()
        started = false
    }

    // MARK: - 统一可折叠舞台（收起即停推 CUA / 复开即恢复）

    func hideStage() {
        withAnimation(PowerMotionController.shared.interactiveSpring) {
            isStageExpanded = false
        }
        if stageMode == .cuaScreen {
            cuaDismissedByUser = true
            Task { await syncCUALease(inRoom: true, viewerOpen: false) }
        } else if stageMode == .touchCompanion {
            Task { await syncTouchLease(active: false) }
        }
        refreshLiveActivity()
    }

    func reopenStage(preferred: LiveStageMode? = nil) {
        let target: LiveStageMode
        if let preferred, preferred != .none {
            target = preferred
        } else if stageMode != .none {
            target = stageMode
        } else if watchHasMedia || watchIsResolving {
            target = .watchTogether
        } else {
            target = .cuaScreen
        }
        withAnimation(PowerMotionController.shared.interactiveSpring) {
            stageMode = target
            isStageExpanded = true
        }
        if target == .cuaScreen {
            cuaDismissedByUser = false
            Task {
                await syncCUALease(inRoom: true, viewerOpen: true)
                await pullLatestCUAFrame(force: true)
            }
        } else if target == .touchCompanion {
            Task {
                await syncCUALease(inRoom: true, viewerOpen: false)
                await syncTouchLease(active: true)
                if touchPortraitImage == nil {
                    await fetchTouchPortrait(imageID: nil)
                }
            }
        } else {
            // 切去「一起看」时顺带停掉 CUA 推流，省流省电
            Task { await syncCUALease(inRoom: true, viewerOpen: false) }
        }
        refreshLiveActivity()
    }

    // MARK: - CUA 实时电脑画面（CEP 旁路，零额外 Token）

    private func installExtensionEventObserver() {
        removeExtensionEventObserver()
        extEventObserver = NotificationCenter.default.addObserver(
            forName: EventsStreamController.extensionEventNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let ns = (note.userInfo?["namespace"] as? String)?.lowercased() ?? ""
            let ev = (note.userInfo?["event"] as? String)?.lowercased() ?? ""
            let payload = note.userInfo?["payload"] as? JSONValue
            if ns == "pc_companion" {
                Task { @MainActor [weak self] in
                    self?.handlePCCompanionEvent(event: ev, payload: payload)
                }
            } else if ns == TouchCompanionDiscovery.namespace {
                Task { @MainActor [weak self] in
                    self?.handleTouchCompanionEvent(event: ev, payload: payload)
                }
            }
        }
    }

    private func removeExtensionEventObserver() {
        if let obs = extEventObserver {
            NotificationCenter.default.removeObserver(obs)
            extEventObserver = nil
        }
    }

    private func handlePCCompanionEvent(event: String, payload: JSONValue?) {
        guard phase == .connected, case .object(let dict)? = payload else { return }
        if event == "cua_state" {
            let active = dict["active"]?.boolValue ?? false
            let action = dict["action"]?.stringValue ?? ""
            let app = dict["app"]?.stringValue ?? ""
            if !app.isEmpty { cuaAppName = app }
            if active {
                let becameActive = !isCUAActive
                isCUAActive = true
                cuaActionLabel = action.isEmpty ? "正在操作电脑" : action
                if becameActive {
                    cuaDismissedByUser = false
                }
                // 关键门控：仅当她开始调用 CUA 且用户未主动收起（且未全神贯注在看视频）时自动弹出控件
                if !cuaDismissedByUser && stageMode != .watchTogether {
                    HapticEngine.shared.playSignature(.gentlePresence)
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
                        stageMode = .cuaScreen
                        isStageExpanded = true
                    }
                    Task {
                        await syncCUALease(inRoom: true, viewerOpen: true)
                        await pullLatestCUAFrame(force: true)
                    }
                }
                refreshLiveActivity()
            } else {
                isCUAActive = false
                cuaDismissedByUser = false
                cuaActionLabel = "操作已完成"
                Task { await syncCUALease(inRoom: true, viewerOpen: false) }
                refreshLiveActivity()
            }
        } else if event == "frame_ready" {
            let seq = dict["seq"]?.intValue ?? 0
            let action = dict["action"]?.stringValue ?? ""
            let app = dict["app"]?.stringValue ?? ""
            let masked = dict["privacy_masked"]?.boolValue ?? false
            if !action.isEmpty { cuaActionLabel = action }
            if !app.isEmpty { cuaAppName = app }
            if masked {
                cuaPrivacyMasked = true
                cuaPrivacyReason = dict["reason"]?.stringValue ?? "当前窗口已受隐私保护"
                cuaFrameImage = nil
                return
            }
            guard stageMode == .cuaScreen, isStageExpanded else { return }
            if seq > cuaFrameSeq || cuaFrameImage == nil {
                Task { await pullLatestCUAFrame(force: false) }
            }
        }
    }

    private func startCUALeaseHeartbeat() {
        cuaLeaseTask?.cancel()
        cuaLeaseTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self, self.phase == .connected else { continue }
                let viewerOpen = (self.stageMode == .cuaScreen && self.isStageExpanded)
                await self.syncCUALease(inRoom: true, viewerOpen: viewerOpen)
            }
        }
    }

    private func syncCUALease(inRoom: Bool, viewerOpen: Bool) async {
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: "pc_companion",
                action: "viewer_lease",
                payload: [
                    "in_room": .bool(inRoom),
                    "viewer_open": .bool(viewerOpen),
                    "max_width": .int(720),
                    "quality": .int(48),
                ]
            )
            guard inRoom, case .object(let result)? = resp.result else { return }
            let active = result["cua_active"]?.boolValue ?? false
            let hasFrame = result["has_frame"]?.boolValue ?? false
            if let act = result["action"]?.stringValue, !act.isEmpty { cuaActionLabel = act }
            if let app = result["app"]?.stringValue, !app.isEmpty { cuaAppName = app }
            if active && !isCUAActive {
                isCUAActive = true
                if !cuaDismissedByUser && stageMode != .watchTogether {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
                        stageMode = .cuaScreen
                        isStageExpanded = true
                    }
                    if !viewerOpen {
                        await syncCUALease(inRoom: true, viewerOpen: true)
                    }
                    if hasFrame {
                        await pullLatestCUAFrame(force: true)
                    }
                }
            }
        } catch {
            // CEP 旁路完全 fail-open，不影响「与你」任何正常对话
        }
    }

    func pullLatestCUAFrame(force: Bool = false) async {
        guard stageMode == .cuaScreen, isStageExpanded, !isFetchingCUAFrame else { return }
        isFetchingCUAFrame = true
        defer { isFetchingCUAFrame = false }
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: "pc_companion",
                action: "latest_frame",
                payload: [
                    "since_seq": .int(force ? 0 : cuaFrameSeq),
                    "force": .bool(force),
                ]
            )
            guard case .object(let result)? = resp.result else { return }
            if result["unchanged"]?.boolValue == true { return }
            if let seq = result["seq"]?.intValue { cuaFrameSeq = seq }
            if let act = result["action"]?.stringValue, !act.isEmpty { cuaActionLabel = act }
            if let app = result["app"]?.stringValue, !app.isEmpty { cuaAppName = app }
            if result["privacy_masked"]?.boolValue == true {
                cuaPrivacyMasked = true
                cuaPrivacyReason = result["reason"]?.stringValue ?? "当前窗口已受隐私保护"
                cuaFrameImage = nil
                return
            }
            if let b64 = result["image_base64"]?.stringValue, !b64.isEmpty,
               let data = Data(base64Encoded: b64),
               let img = UIImage(data: data) {
                cuaPrivacyMasked = false
                cuaPrivacyReason = nil
                cuaFrameImage = img
                cuaSessionBytes += (result["bytes"]?.intValue ?? data.count)
            }
        } catch {
            // 弱网下自动跳过本帧，下一帧到来直接覆盖，绝不堆积
        }
    }

    // MARK: - 「+」菜单：相册图片与视频

    func handlePickedPhotoItem(_ item: PhotosPickerItem) async {
        isLoadingAttachment = true
        defer { isLoadingAttachment = false }
        errorText = nil

        // 1. 优先判断是否为视频
        let isMovie = item.supportedContentTypes.contains { $0.conforms(to: .movie) || $0.conforms(to: .video) }
        if isMovie, let movie = try? await item.loadTransferable(type: PickedMovieTransferable.self) {
            defer { try? FileManager.default.removeItem(at: movie.url) }
            let asset = AVURLAsset(url: movie.url)
            let durationSec = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1024, height: 1024)
            let targetTime = CMTime(seconds: min(0.5, max(0, durationSec * 0.15)), preferredTimescale: 600)
            if let cgImage = try? await generator.image(at: targetTime).image {
                let uiImg = UIImage(cgImage: cgImage)
                if let jpeg = Self.downscaledJPEG(uiImg, maxEdge: 1024, quality: 0.72) {
                    let durText = durationSec > 0 ? Self.formatClock(durationSec) : "视频"
                    pendingAttachment = PendingAttachment(
                        isVideo: true,
                        jpegData: jpeg,
                        thumbnail: uiImg,
                        label: "视频 · \(durText)"
                    )
                    return
                }
            }
        }

        // 2. 图片加载与压缩
        if let rawData = try? await item.loadTransferable(type: Data.self),
           let uiImg = UIImage(data: rawData),
           let jpeg = Self.downscaledJPEG(uiImg, maxEdge: 1024, quality: 0.75) {
            pendingAttachment = PendingAttachment(
                isVideo: false,
                jpegData: jpeg,
                thumbnail: uiImg,
                label: "照片"
            )
            return
        }
        errorText = "暂时无法读取所选媒体，请换一张试试"
    }

    func clearPendingAttachment() {
        pendingAttachment = nil
    }

    // MARK: - 「+」菜单：一起看（复用统一舞台，输入框切形态提醒）

    func activateWatchLinkInput() {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.85)) {
            isWatchLinkInputActive = true
        }
    }

    func cancelWatchLinkInput() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isWatchLinkInputActive = false
            watchLinkDraft = ""
        }
    }

    func pasteClipboardToWatchLink() {
        if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            watchLinkDraft = text
        }
    }

    func submitWatchLink() async {
        let raw = watchLinkDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, phase == .connected else { return }
        switch WatchMediaSourceInput.classify(raw) {
        case .invalid(let reason):
            errorText = reason
        case .bilibili(let canonicalURL):
            errorText = nil
            withAnimation(.spring(response: 0.4, dampingFraction: 0.84)) {
                isWatchLinkInputActive = false
                watchLinkDraft = ""
                stageMode = .watchTogether
                isStageExpanded = true
            }
            watchIsResolving = true
            watchStatusText = "正在解析视频链接…"
            watchTitle = "加载中…"
            // 切换到 watch 时停掉 CUA 推流
            await syncCUALease(inRoom: true, viewerOpen: false)
            if roomMode != TogetherMode.watch.rawValue {
                try? await socket.send(.setMode(TogetherMode.watch.rawValue))
                roomMode = TogetherMode.watch.rawValue
            }
            try? await socket.send(.setWatchTTS(enabled: watchTTSEnabled))
            try? await socket.send(.resolveMedia(url: canonicalURL))
        case .directStream(let directURL):
            errorText = nil
            withAnimation(.spring(response: 0.4, dampingFraction: 0.84)) {
                isWatchLinkInputActive = false
                watchLinkDraft = ""
                stageMode = .watchTogether
                isStageExpanded = true
            }
            await syncCUALease(inRoom: true, viewerOpen: false)
            if roomMode != TogetherMode.watch.rawValue {
                try? await socket.send(.setMode(TogetherMode.watch.rawValue))
                roomMode = TogetherMode.watch.rawValue
            }
            try? await socket.send(.setWatchTTS(enabled: watchTTSEnabled))
            loadDirectWatchMedia(url: directURL, title: directURL.lastPathComponent.isEmpty ? "在线影片" : directURL.lastPathComponent)
        }
    }

    func toggleWatchPlayPause() {
        guard watchHasMedia else { return }
        if watchIsPlaying {
            watchPlayer.pause()
            watchAudioPlayer?.pause()
            watchIsPlaying = false
            reportWatchPlayerState(event: "pause")
        } else {
            if let ap = watchAudioPlayer {
                let t = watchPlayer.currentTime()
                ap.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
                ap.play()
            }
            watchPlayer.play()
            watchIsPlaying = true
            reportWatchPlayerState(event: "play")
        }
    }

    func skipWatch(by delta: Double) {
        guard watchHasMedia else { return }
        let target = max(0, min(watchDuration > 0 ? watchDuration : .greatestFiniteMagnitude, watchCurrentTime + delta))
        seekWatch(to: target)
    }

    func seekWatch(to seconds: Double) {
        guard watchHasMedia else { return }
        let clamped = max(0, seconds)
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        watchPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        watchAudioPlayer?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        watchCurrentTime = clamped
        reportWatchPlayerState(event: "seeked")
    }

    func shareCurrentWatchMoment() {
        guard watchHasMedia, phase == .connected else { return }
        captureAndSendWatchFrame(trigger: "manual")
        liveStateText = "已把这一幕分享给她…"
    }

    func exitWatchTogether() async {
        teardownWatchPlayer()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            if isCUAActive {
                stageMode = .cuaScreen
                isStageExpanded = true
            } else {
                stageMode = .none
                isStageExpanded = false
            }
        }
        if phase == .connected, roomMode != TogetherMode.work.rawValue {
            roomMode = TogetherMode.work.rawValue
            try? await socket.send(.setMode(TogetherMode.work.rawValue))
        }
        if stageMode == .cuaScreen && isStageExpanded {
            await syncCUALease(inRoom: true, viewerOpen: true)
            await pullLatestCUAFrame(force: true)
        }
    }

    private func loadWatchMediaReady(_ ready: WatchMediaReady) {
        watchIsResolving = false
        guard let videoURL = WatchMediaSourceInput.resolveRoomMediaURL(ready.url, roomURL: roomURL) else {
            watchStatusText = "视频地址无效"
            return
        }
        let audioURL = ready.audioURL.isEmpty
            ? nil
            : WatchMediaSourceInput.resolveRoomMediaURL(ready.audioURL, roomURL: roomURL)
        watchTitle = ready.title.isEmpty ? "正在播放" : ready.title
        watchQualityLabel = ready.qualityLabel
        watchDuration = max(0, ready.durationSeconds)
        watchSourceURLString = ready.url
        watchStatusText = nil
        setupWatchPlayer(videoURL: videoURL, audioURL: audioURL)
        refreshLiveActivity()
    }

    private func loadDirectWatchMedia(url: URL, title: String) {
        watchIsResolving = false
        watchTitle = title
        watchQualityLabel = ""
        watchDuration = 0
        watchSourceURLString = url.absoluteString
        watchStatusText = nil
        setupWatchPlayer(videoURL: url, audioURL: nil)
    }

    private func setupWatchPlayer(videoURL: URL, audioURL: URL?) {
        teardownWatchPlayer()
        let item = AVPlayerItem(url: videoURL)
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(output)
        watchVideoOutput = output
        watchPlayer.replaceCurrentItem(with: item)

        if let audioURL {
            let ap = AVPlayer(url: audioURL)
            ap.automaticallyWaitsToMinimizeStalling = true
            watchAudioPlayer = ap
        }

        watchHasMedia = true
        updateWatchVolume()

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        watchTimeObserver = watchPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.onWatchTimeTick(time)
            }
        }

        watchPlayer.play()
        watchAudioPlayer?.play()
        watchIsPlaying = true
        reportWatchPlayerState(event: "loaded")
        startWatchFrameLoop()
    }

    private func onWatchTimeTick(_ time: CMTime) {
        let sec = CMTimeGetSeconds(time)
        if sec.isFinite && sec >= 0 {
            watchCurrentTime = sec
        }
        if let itemDur = watchPlayer.currentItem?.duration {
            let d = CMTimeGetSeconds(itemDur)
            if d.isFinite && d > 0 { watchDuration = d }
        }
        // DASH 独立音轨平滑校时（0.65s 阈值 + 3s 冷却 + 轻微变速，绝不卡顿）
        if let ap = watchAudioPlayer, watchIsPlaying {
            let aSec = CMTimeGetSeconds(ap.currentTime())
            if aSec.isFinite {
                let drift = sec - aSec
                let now = Date().timeIntervalSinceReferenceDate
                if abs(drift) > 0.65 && (now - lastWatchAudioSyncAt) > 3.0 {
                    lastWatchAudioSyncAt = now
                    ap.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                    ap.rate = 1.0
                } else if abs(drift) > 0.14 {
                    ap.rate = drift > 0 ? 1.04 : 0.96
                } else if ap.rate != 1.0 {
                    ap.rate = 1.0
                }
            }
        }
        let now = Date().timeIntervalSinceReferenceDate
        if watchIsPlaying && (now - lastWatchReportAt) >= 15.0 {
            reportWatchPlayerState(event: "play")
        }
    }

    private func startWatchFrameLoop() {
        watchFrameTask?.cancel()
        watchFrameTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if self.watchAutoCommentEnabled && self.watchIsPlaying && self.watchHasMedia && self.phase == .connected {
                    let now = Date().timeIntervalSinceReferenceDate
                    if (now - self.lastWatchFrameSentAt) >= 24.0 {
                        self.captureAndSendWatchFrame(trigger: "heartbeat")
                    }
                }
                try? await Task.sleep(nanoseconds: 25_000_000_000)
            }
        }
    }

    private func captureAndSendWatchFrame(trigger: String) {
        guard let output = watchVideoOutput else { return }
        let itemTime = watchPlayer.currentTime()
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
            return
        }
        let state = currentWatchState()
        lastWatchFrameSentAt = Date().timeIntervalSinceReferenceDate
        let ci = CIImage(cvPixelBuffer: buffer)
        Task.detached(priority: .utility) {
            let ctx = CIContext(options: nil)
            guard let cg = ctx.createCGImage(ci, from: ci.extent) else { return }
            let img = UIImage(cgImage: cg)
            guard let jpeg = Self.downscaledJPEG(img, maxEdge: 640, quality: 0.62) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.phase == .connected else { return }
                Task { try? await self.socket.send(.watchFrame(jpeg: jpeg, trigger: trigger, state: state)) }
            }
        }
    }

    private func currentWatchState() -> WatchMediaState {
        WatchMediaState(
            paused: !watchIsPlaying,
            currentTimeSeconds: watchCurrentTime,
            durationSeconds: watchDuration,
            title: watchTitle,
            source: watchSourceURLString,
            playbackRate: 1.0
        )
    }

    private func reportWatchPlayerState(event: String) {
        guard phase == .connected, watchHasMedia else { return }
        lastWatchReportAt = Date().timeIntervalSinceReferenceDate
        let state = currentWatchState()
        Task { try? await socket.send(.playerState(state, event: event)) }
    }

    private func updateWatchVolume() {
        let target: Float = (watchDuckAudio && companionIsSpeaking) ? 0.28 : 1.0
        if let ap = watchAudioPlayer {
            watchPlayer.volume = 0
            ap.volume = target
        } else {
            watchPlayer.volume = target
        }
    }

    private func teardownWatchPlayer() {
        watchFrameTask?.cancel()
        watchFrameTask = nil
        if let obs = watchTimeObserver {
            watchPlayer.removeTimeObserver(obs)
            watchTimeObserver = nil
        }
        watchPlayer.pause()
        watchPlayer.replaceCurrentItem(with: nil)
        watchAudioPlayer?.pause()
        watchAudioPlayer = nil
        watchVideoOutput = nil
        watchHasMedia = false
        watchIsPlaying = false
        watchIsResolving = false
        watchCurrentTime = 0
        watchDuration = 0
        watchTitle = ""
        watchQualityLabel = ""
        watchStatusText = nil
        refreshLiveActivity()
    }

    // MARK: - 交互动作（语音 / 文字 / 刷新桌面上下文 / 相机）

    func toggleVoice() async {
        guard phase == .connected else { return }
        if isVoiceActive {
            isVoiceActive = false
            utteranceAssembler.reset()
            audio.setMuted(true)
            liveStateText = "麦克风已静音 · 可随时打字"
            try? await socket.send(.callState(active: false))
            refreshLiveActivity()
            return
        }
        let granted = await CallAudioEngine.ensureMicrophonePermission()
        guard granted else {
            errorText = "请在系统设置中允许麦克风权限以开启语音交流"
            return
        }
        do {
            if !audio.isRunning {
                audio.setSpeakerEnabled(isSpeakerOn)
                try audio.start()
                wireAudioCapture()
            }
            audio.setMuted(false)
            isVoiceActive = true
            errorText = nil
            liveStateText = "正在聆听…"
            HapticEngine.shared.playSignature(.gentlePresence)
            try? await socket.send(.callActivity)
            try? await socket.send(.callState(active: true))
            refreshLiveActivity()
        } catch {
            errorText = "音频启动失败：\(error.localizedDescription)"
        }
    }

    private func isPCControlIntent(_ text: String) -> Bool {
        let lower = text.lowercased()
        let hasPC = lower.contains("电脑") || lower.contains("桌面") || lower.contains("mac") || lower.contains("pc")
        let hasAction = lower.contains("打开") || lower.contains("启动") || lower.contains("切到") || lower.contains("看看屏幕") || lower.contains("截屏") || lower.contains("帮我开") || lower.contains("进入微信") || lower.contains("点那个") || lower.contains("点击") || lower.contains("点一下")
        if hasPC && hasAction { return true }
        // CUA 舞台展开或刚操作过电脑时，用户补充点击/进入等跟进指令也继续路由到 CUA
        if (stageMode == .cuaScreen || isCUAActive) && hasAction { return true }
        return false
    }

    /// 通过纯 CEP 透传 `POST /ext/pc_companion/dispatch_task` 在电脑端执行操作并自动展开实时画面。
    func dispatchPCCompanionTask(_ task: String) async {
        isThinking = true
        errorText = nil
        stageMode = .cuaScreen
        isStageExpanded = true
        isCUAActive = true
        cuaActionLabel = "正在执行电脑指令…"
        do {
            let res = try await client.invokeExtensionAction(
                namespace: "pc_companion",
                action: "dispatch_task",
                payload: ["task": .string(task)]
            )
            isThinking = false
            if case .object(let data)? = res.result {
                let summary = data["summary"]?.stringValue ?? "已在电脑上执行完毕"
                appendOrUpdateBotMessage(summary, isDelta: false)
                await pullLatestCUAFrame(force: true)
            } else {
                appendOrUpdateBotMessage("已下发到电脑执行", isDelta: false)
            }
        } catch {
            isThinking = false
            errorText = "电脑操作未完成：\(String(describing: error))"
        }
    }

    func toggleSpeaker() {
        isSpeakerOn.toggle()
        audio.setSpeakerEnabled(isSpeakerOn)
    }

    func sendDraftMessage() async {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachment = pendingAttachment
        guard (!trimmed.isEmpty || attachment != nil), phase == .connected else { return }

        let sendText: String
        if !trimmed.isEmpty {
            sendText = trimmed
        } else if let attachment {
            sendText = attachment.isVideo ? "（分享了一段视频给你看，这是画面截图）" : "（发了一张照片给你看）"
        } else {
            return
        }

        draftText = ""
        pendingAttachment = nil
        appendMessage(
            isUser: true,
            text: trimmed.isEmpty ? (attachment?.label ?? sendText) : trimmed,
            thumbnail: attachment?.thumbnail,
            mediaBadge: attachment?.isVideo == true ? attachment?.label : nil
        )
        if attachment == nil && isPCCompanionAvailable && isPCControlIntent(sendText) {
            await dispatchPCCompanionTask(sendText)
            return
        }
        lastTouchUserText = sendText
        isThinking = true
        liveStateText = "正在思考…"
        do {
            try await socket.send(.userText(text: sendText, frameJPEG: attachment?.jpegData))
        } catch {
            errorText = "消息发送失败，请稍后重试"
        }
    }

    func refreshDesktopContext() async {
        guard phase == .connected else { return }
        liveStateText = "正在同步桌面状态…"
        try? await socket.send(.refreshWorkContext)
    }

    func toggleCamera() async {
        guard phase == .connected else { return }
        if isCameraEnabled {
            _ = cameraMachine.disable()
            camera.stop()
            isCameraEnabled = false
            cameraNotice = nil
            try? await socket.send(.callFrameActive(false))
            return
        }
        let hasUsage = CallCameraFrameSource.hasUsageDescription
        switch CallCameraFrameSource.authorizationStatus {
        case .authorized:
            await applyCameraTransition(cameraMachine.requestEnable(hasUsageDescription: hasUsage, permissionGranted: true))
        case .notDetermined:
            let transition = cameraMachine.requestEnable(hasUsageDescription: hasUsage, permissionGranted: false)
            guard case .requestPermission = transition else {
                isCameraEnabled = false
                return
            }
            let granted = await CallCameraFrameSource.requestAccess()
            await applyCameraTransition(cameraMachine.permissionResolved(granted: granted))
        default:
            cameraNotice = "请在系统设置中允许相机权限"
        }
    }

    func flipCamera() {
        guard isCameraEnabled else { return }
        guard case .restartCapture(let front) = cameraMachine.flip() else { return }
        camera.start(useFrontCamera: front)
        useFrontCamera = front
    }

    // MARK: - 内部处理

    private func apply(ready: CallReadyFrame) {
        serverTTSEnabled = ready.callTTSEnabled
        effectiveTTSLanguage = ready.effectiveTTSLanguage
        if let name = ready.companionName, !name.isEmpty { companionName = name }
        if let token = ready.resumeToken, !token.isEmpty { resumeToken = token }
        if let mode = ready.mode, !mode.isEmpty { roomMode = mode }
        // 进房立即激活纯下行播放会话（不占麦、不受静音拨片影响），确保她每次开口都能听见
        audio.startPlaybackOnly()
        connectedAt = Date()
        phase = .connected
        statusText = "正在与你相伴"
        liveStateText = nil
        HapticEngine.shared.playSignature(.roomConnected)
        startTimer()
        refreshLiveActivity()
        Task {
            try? await socket.send(.refreshWorkContext)
        }
    }

    private func refreshLiveActivity() {
        guard phase == .connected else { return }
        let isTouchOpen = (stageMode == .touchCompanion && isStageExpanded && isTouchPluginAvailable)
        let snapshot = CompanionLiveActivitySnapshot.forWithYou(
            companionName: companionName,
            isVoiceActive: isVoiceActive,
            watchTitle: watchHasMedia ? watchTitle : nil,
            isCUAActive: isCUAActive,
            cuaAppName: cuaAppName.isEmpty ? nil : cuaAppName,
            cuaAction: cuaActionLabel.isEmpty ? nil : cuaActionLabel,
            isTouchInteractive: isTouchOpen,
            touchMoodHint: touchLastMood.isEmpty ? nil : touchLastMood,
            startedAt: connectedAt
        )
        LiveActivityCoordinator.shared.updateWithYou(snapshot)
    }

    // MARK: - 「我会牵起你的手」CEP v2 零侵入联动

    /// 通过标准 CEP v2 `GET /extensions` 动态探测「我会牵起你的手」是否已安装；未安装时保持静默隐藏。
    func probeTouchCompanionPlugin() async {
        do {
            let catalog = try await client.fetchExtensions()
            let available = TouchCompanionDiscovery.isInstalled(catalog: catalog)
            isTouchPluginAvailable = available
            guard available else { return }
            let stateResp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "state",
                payload: [:]
            )
            if case .object(let data)? = stateResp.result {
                applyTouchStatePayload(data)
            }
        } catch {
            // 插件未安装或网关不支持 /extensions：静默降级，不弹任何报错
            isTouchPluginAvailable = false
        }
    }

    /// 右上角牵手互动按钮：在共享动态舞台中展开/收起全尺寸陪伴形象互动。
    func toggleTouchCompanionStage() {
        guard isTouchPluginAvailable else { return }
        if stageMode == .touchCompanion && isStageExpanded {
            hideStage()
            return
        }
        HapticEngine.shared.playSignature(.warmHeartbeat)
        touchErrorText = nil
        reopenStage(preferred: .touchCompanion)
    }

    func generateTouchBasePortrait(scene: String = "", outfit: String = "", mood: String = "") async {
        guard isTouchPluginAvailable, !touchIsBusy else { return }
        touchIsBusy = true
        touchBusyReason = "正在通过陪伴插件生成真实陪伴形象…"
        touchErrorText = nil
        defer {
            touchIsBusy = false
            touchBusyReason = ""
        }
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "generate_base",
                payload: [
                    "scene": .string(scene),
                    "outfit": .string(outfit),
                    "mood": .string(mood),
                ]
            )
            if case .object(let data)? = resp.result {
                if data["ok"]?.boolValue == true {
                    HapticEngine.shared.playSignature(.gentlePresence)
                    if case .object(let p)? = data["portrait"], let iid = p["image_id"]?.stringValue {
                        touchPortraitID = iid
                    }
                    touchHasPortrait = true
                    await fetchTouchPortrait(imageID: touchPortraitID.isEmpty ? nil : touchPortraitID)
                } else {
                    touchErrorText = data["message"]?.stringValue ?? "生成形象未完成，请确认陪伴插件生图后端已启用。"
                }
            }
        } catch {
            touchErrorText = "形象生成请求超时或失败，请稍后重试。"
        }
    }

    func resetTouchToBasePortrait() async {
        guard isTouchPluginAvailable, !touchIsBusy else { return }
        HapticEngine.shared.performMapStyle("light")
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "select_portrait",
                payload: ["image_id": .string("base")]
            )
            if case .object(let data)? = resp.result,
               data["ok"]?.boolValue == true,
               case .object(let p)? = data["portrait"],
               let iid = p["image_id"]?.stringValue {
                touchPortraitID = iid
                await fetchTouchPortrait(imageID: iid)
            }
        } catch {}
    }

    func fetchTouchPortrait(imageID: String?) async {
        guard isTouchPluginAvailable else { return }
        let payload = TouchCompanionDiscovery.makePortraitFetchPayload(
            imageID: imageID,
            isPowerSaving: PowerMotionController.shared.state.isPowerSavingActive
        )
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "portrait",
                payload: payload
            )
            if case .object(let data)? = resp.result,
               data["ok"]?.boolValue == true,
               let b64 = data["image_base64"]?.stringValue {
                let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                    guard let raw = Data(base64Encoded: b64) else { return nil }
                    return UIImage(data: raw)
                }.value
                if let img = decoded {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        touchPortraitImage = img
                    }
                    touchHasPortrait = true
                    if let iid = data["image_id"]?.stringValue { touchPortraitID = iid }
                    if let mood = data["mood"]?.stringValue, !mood.isEmpty { touchLastMood = mood }
                }
            }
        } catch {}
    }

    /// 触摸全尺寸形象：识别身体部位 → 注入临时块 → 人格回复 + Core Haptics 振感 + 语音 + 图生图形象反馈。
    func performTouchInteraction(x: Double, y: Double, gesture: TouchGestureKind? = nil) async {
        guard isTouchPluginAvailable, touchHasPortrait, !touchIsBusy else { return }
        let activeGesture = gesture ?? touchSelectedGesture
        HapticEngine.shared.playTouchPattern(activeGesture.defaultHaptic)
        touchIsBusy = true
        touchBusyReason = "正在感知你的触碰…"
        touchErrorText = nil
        defer {
            touchIsBusy = false
            touchBusyReason = ""
            refreshLiveActivity()
        }
        let activeCustom = (gesture == nil)
            ? touchCustomGestures.first(where: { $0.id == touchSelectedCustomGestureID })
            : nil
        let body = TouchCompanionDiscovery.makeTouchPayload(
            x: x,
            y: y,
            gesture: activeGesture,
            customGestureID: activeCustom?.id,
            customPrompt: activeCustom?.promptHint,
            wantImage: touchInteractionImageSync,
            wantVoice: true
        )
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "touch",
                payload: body
            )
            guard case .object(let data)? = resp.result else { return }
            guard data["ok"]?.boolValue == true else {
                touchErrorText = data["message"]?.stringValue ?? "互动暂时未能完成"
                return
            }
            if case .object(let recog)? = data["recognition"],
               let part = recog["body_part"]?.stringValue, !part.isEmpty {
                touchLastBodyPart = part
            }
            if let mood = data["mood"]?.stringValue, !mood.isEmpty {
                touchLastMood = mood
            }
            let pattern = TouchHapticPattern.from(raw: data["haptic_pattern"]?.stringValue)
            HapticEngine.shared.playTouchPattern(pattern)

            if let reply = data["reply_text"]?.stringValue, !reply.isEmpty {
                touchLastReply = reply
                appendOrUpdateBotMessage(reply, isDelta: false)
            }
            // 仅播放伴侣聊天同源 TTS 合成语音，绝不退回生硬系统机械朗读
            if case .object(let voice)? = data["voice"],
               let audioB64 = voice["audio_base64"]?.stringValue,
               let audioData = Data(base64Encoded: audioB64), !audioData.isEmpty {
                playTouchVoiceAudio(audioData)
            }

            if data["portrait_changed"]?.boolValue == true,
               case .object(let portrait)? = data["portrait"],
               let newID = portrait["image_id"]?.stringValue, !newID.isEmpty {
                touchPortraitID = newID
                await fetchTouchPortrait(imageID: newID)
            }
        } catch {
            touchErrorText = "互动响应超时，请稍后再试"
        }
    }

    private func scheduleTouchDialogueSyncIfActive(reply: String) {
        guard isTouchPluginAvailable,
              stageMode == .touchCompanion,
              isStageExpanded,
              touchHasPortrait,
              touchAutoDialogueSync,
              !touchIsBusy else { return }
        let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 4 else { return }
        guard Date().timeIntervalSince(lastDialogueSyncAt) >= 18 else { return }
        lastDialogueSyncAt = Date()
        let userText = lastTouchUserText
        touchDialogueSyncTask?.cancel()
        touchDialogueSyncTask = Task { [weak self] in
            // 稍作合并防抖，等伴侣完整说完再生成神态反馈
            try? await Task.sleep(for: .seconds(1.2))
            guard let self, !Task.isCancelled else { return }
            do {
                let resp = try await self.client.invokeExtensionAction(
                    namespace: TouchCompanionDiscovery.namespace,
                    action: "dialogue_react",
                    payload: [
                        "user_text": .string(String(userText.prefix(160))),
                        "companion_reply": .string(String(clean.prefix(240))),
                        "mood": .string(self.touchLastMood),
                    ]
                )
                if case .object(let data)? = resp.result,
                   data["ok"]?.boolValue == true,
                   case .object(let portrait)? = data["portrait"],
                   let iid = portrait["image_id"]?.stringValue, !iid.isEmpty {
                    self.touchPortraitID = iid
                    HapticEngine.shared.playSignature(.gentlePresence)
                    await self.fetchTouchPortrait(imageID: iid)
                }
            } catch {}
        }
    }

    private func syncTouchLease(active: Bool) async {
        do {
            _ = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "lease",
                payload: [
                    "active": .bool(active),
                    "source": .string("ios"),
                    "ttl_seconds": .int(120),
                ]
            )
        } catch {}
    }

    /// 从 iPhone 相册选择图片上传为陪伴形象，经 CEP `upload_portrait` 同步到电脑端插件。
    func uploadTouchPortrait(from item: PhotosPickerItem) async {
        guard isTouchPluginAvailable, !touchIsBusy else { return }
        touchIsBusy = true
        touchBusyReason = "正在上传相册形象并同步到电脑端…"
        touchErrorText = nil
        defer {
            touchIsBusy = false
            touchBusyReason = ""
        }
        do {
            guard let rawData = try await item.loadTransferable(type: Data.self) else {
                touchErrorText = "未能读取选中的相册图片"
                return
            }
            let prepared: (UIImage, Data)? = await Task.detached(priority: .userInitiated) {
                guard let img = UIImage(data: rawData),
                      let jpeg = Self.downscaledJPEG(img, maxEdge: 1280, quality: 0.84) else {
                    return nil
                }
                return (img, jpeg)
            }.value
            guard let (img, jpeg) = prepared else {
                touchErrorText = "图片格式不受支持"
                return
            }
            let fullB64 = jpeg.base64EncodedString()
            // 陪伴网关单次 /ext 请求体上限为 256KB，这里按 120KB 安全分片上传，保证高清相册图 100% 成功
            let chunkLimit = 120_000
            var chunks: [String] = []
            var idx = fullB64.startIndex
            while idx < fullB64.endIndex {
                let end = fullB64.index(idx, offsetBy: chunkLimit, limitedBy: fullB64.endIndex) ?? fullB64.endIndex
                chunks.append(String(fullB64[idx..<end]))
                idx = end
            }
            let uploadID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            var finalData: [String: JSONValue]? = nil
            for (chunkIdx, chunkStr) in chunks.enumerated() {
                let resp = try await client.invokeExtensionAction(
                    namespace: TouchCompanionDiscovery.namespace,
                    action: "upload_portrait",
                    payload: [
                        "upload_id": .string(uploadID),
                        "chunk_index": .int(chunkIdx),
                        "total_chunks": .int(chunks.count),
                        "image_base64": .string(chunkStr),
                        "mime_type": .string("image/jpeg"),
                        "caption": .string("手机相册上传形象"),
                        "set_as_base": .bool(true),
                    ]
                )
                if case .object(let d)? = resp.result {
                    finalData = d
                    if d["ok"]?.boolValue != true {
                        break
                    }
                }
            }
            if let data = finalData, data["ok"]?.boolValue == true {
                withAnimation(.easeInOut(duration: 0.28)) {
                    touchPortraitImage = img
                }
                touchHasPortrait = true
                if case .object(let p)? = data["portrait"], let iid = p["image_id"]?.stringValue {
                    touchPortraitID = iid
                }
                HapticEngine.shared.playSignature(.gentlePresence)
            } else {
                touchErrorText = finalData?["message"]?.stringValue ?? "上传形象失败，请稍后重试"
            }
        } catch {
            touchErrorText = "上传形象超时或失败，请稍后重试"
        }
    }

    // MARK: - 「我生来一副好嗓音」CEP 曲库联动

    func loadSingingSongs() async {
        guard isSingingPluginAvailable, !isLoadingSingingSongs else { return }
        isLoadingSingingSongs = true
        defer { isLoadingSingingSongs = false }
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: "singing_companion",
                action: "list_songs",
                payload: ["limit": .int(25)]
            )
            if case .object(let data)? = resp.result,
               case .array(let arr)? = data["songs"] {
                singingSongs = arr.compactMap { item -> SingingSongItem? in
                    guard case .object(let d) = item,
                          let id = d["id"]?.stringValue, !id.isEmpty,
                          let title = d["title"]?.stringValue, !title.isEmpty else { return nil }
                    return SingingSongItem(id: id, title: title, status: d["status"]?.stringValue ?? "approved")
                }
            }
        } catch {}
    }

    func playSingingSong(_ song: SingingSongItem) async {
        guard isSingingPluginAvailable else { return }
        HapticEngine.shared.performMapStyle("light")
        liveStateText = "正在加载《\(song.title)》…"
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: "singing_companion",
                action: "song_audio",
                payload: ["id": .string(song.id)]
            )
            if case .object(let data)? = resp.result,
               data["ok"]?.boolValue == true,
               let b64 = data["audio_base64"]?.stringValue {
                let raw: Data? = await Task.detached(priority: .userInitiated) {
                    Data(base64Encoded: b64)
                }.value
                if let raw, !raw.isEmpty {
                    audio.startPlaybackOnly()
                    let player = try AVAudioPlayer(data: raw)
                    player.isMeteringEnabled = true
                    player.prepareToPlay()
                    player.play()
                    singingPlayer = player
                    playingSongTitle = song.title
                    liveStateText = "正在为你唱《\(song.title)》"
                }
            }
        } catch {
            liveStateText = nil
        }
    }

    func stopSingingSong() {
        singingPlayer?.stop()
        singingPlayer = nil
        playingSongTitle = nil
        liveStateText = nil
    }

    func saveTouchCustomGesture(title: String, promptHint: String) async {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = promptHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTouchPluginAvailable, !cleanTitle.isEmpty, !cleanPrompt.isEmpty else { return }
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "save_gesture",
                payload: [
                    "title": .string(cleanTitle),
                    "prompt_hint": .string(cleanPrompt),
                ]
            )
            if case .object(let data)? = resp.result, data["ok"]?.boolValue == true {
                parseCustomGestures(from: data["custom_gestures"])
                if case .object(let g)? = data["gesture"], let gid = g["id"]?.stringValue {
                    touchSelectedCustomGestureID = gid
                }
                HapticEngine.shared.playSignature(.gentlePresence)
            }
        } catch {}
    }

    private func parseCustomGestures(from value: JSONValue?) {
        guard case .array(let arr)? = value else { return }
        touchCustomGestures = arr.compactMap { item -> CustomTouchGesture? in
            guard case .object(let d) = item,
                  let id = d["id"]?.stringValue, !id.isEmpty,
                  let title = d["title"]?.stringValue, !title.isEmpty,
                  let prompt = d["prompt_hint"]?.stringValue, !prompt.isEmpty else { return nil }
            let haptic = TouchHapticPattern.from(raw: d["haptic_pattern"]?.stringValue)
            return CustomTouchGesture(id: id, title: title, promptHint: prompt, hapticPattern: haptic)
        }
    }

    private func applyTouchStatePayload(_ data: [String: JSONValue]) {
        touchHasPortrait = data["has_portrait"]?.boolValue ?? touchHasPortrait
        if let cid = data["current_image_id"]?.stringValue, !cid.isEmpty {
            touchPortraitID = cid
        }
        if let mood = data["last_mood"]?.stringValue, !mood.isEmpty {
            touchLastMood = mood
        }
        if let reply = data["last_reply"]?.stringValue, !reply.isEmpty {
            touchLastReply = reply
        }
        if let part = data["last_body_part"]?.stringValue, !part.isEmpty {
            touchLastBodyPart = part
        }
        parseCustomGestures(from: data["custom_gestures"])
    }

    private func handleTouchCompanionEvent(event: String, payload: JSONValue?) {
        guard phase == .connected, case .object(let dict)? = payload else { return }
        if event == "state_changed" {
            if let busy = dict["busy"]?.boolValue {
                touchIsBusy = busy
                touchBusyReason = dict["busy_reason"]?.stringValue ?? ""
            }
        } else if event == "interaction_reply" {
            if let part = dict["body_part"]?.stringValue, !part.isEmpty { touchLastBodyPart = part }
            if let mood = dict["mood"]?.stringValue, !mood.isEmpty { touchLastMood = mood }
            if let reply = dict["reply_text"]?.stringValue, !reply.isEmpty {
                touchLastReply = reply
            }
            let pattern = TouchHapticPattern.from(raw: dict["haptic_pattern"]?.stringValue)
            HapticEngine.shared.playTouchPattern(pattern)
            refreshLiveActivity()
        } else if event == "portrait_updated" {
            let kind = dict["kind"]?.stringValue ?? ""
            if kind == "dialogue" && !touchAutoDialogueSync {
                return
            }
            touchHasPortrait = true
            if let mood = dict["mood"]?.stringValue, !mood.isEmpty { touchLastMood = mood }
            let newID = dict["image_id"]?.stringValue
            if let newID, newID != touchPortraitID {
                touchPortraitID = newID
                if stageMode == .touchCompanion && isStageExpanded {
                    Task { await fetchTouchPortrait(imageID: newID) }
                }
            }
            refreshLiveActivity()
        }
    }

    private func playTouchVoiceAudio(_ data: Data) {
        do {
            audio.startPlaybackOnly()
            let player = try AVAudioPlayer(data: data)
            player.isMeteringEnabled = true
            player.prepareToPlay()
            player.play()
            touchVoicePlayer = player
        } catch {}
    }

    private func wireAudioCapture() {
        audio.onPCMFrame = { [weak self] pcm in
            Task { @MainActor [weak self] in
                guard let self, self.isVoiceActive, self.phase == .connected else { return }
                switch self.utteranceAssembler.ingestContinuous(pcm) {
                case .none:
                    break
                case .speechStarted:
                    if self.audio.isPlayingAudio {
                        self.audio.stopPlayback()
                        try? await self.socket.send(.interrupt)
                    }
                    self.liveStateText = "正在听你说…"
                case .utterance(let utterancePCM):
                    let frame = self.isCameraEnabled ? self.camera.latestCachedFrame : nil
                    self.isThinking = true
                    self.liveStateText = "正在思考…"
                    try? await self.socket.send(.audio(AudioUtterance(pcm16: utterancePCM, frameJPEG: frame)))
                }
            }
        }
    }

    private func applyCameraTransition(_ transition: CallCameraTransition) async {
        switch transition {
        case .startCapture(let front):
            camera.start(useFrontCamera: front)
            isCameraEnabled = true
            useFrontCamera = front
            cameraNotice = nil
            try? await socket.send(.callFrameActive(true))
        default:
            isCameraEnabled = false
        }
    }

    private func handle(_ event: CallSocket.Event) {
        switch event {
        case .closed:
            handleDisconnect()
        case .server(let serverEvent):
            switch serverEvent {
            case .ready(let ready):
                apply(ready: ready)
            case .workContext(let summary, let appName, let scene):
                desktopAppName = appName
                desktopScene = scene
                desktopSummary = summary
                if liveStateText == "正在同步桌面状态…" {
                    liveStateText = appName.map { "看到你正在用 \($0)" } ?? "已同步桌面状态"
                }
            case .modeChanged(let mode):
                roomMode = mode
            case .mediaResolving(let msg):
                watchIsResolving = true
                watchStatusText = msg
            case .mediaReady(let ready):
                loadWatchMediaReady(ready)
            case .playbackSync(let remote):
                guard watchHasMedia else { return }
                if abs(remote.currentTimeSeconds - watchCurrentTime) >= 2.0 {
                    seekWatch(to: remote.currentTimeSeconds)
                }
                if remote.paused && watchIsPlaying {
                    watchPlayer.pause()
                    watchAudioPlayer?.pause()
                    watchIsPlaying = false
                } else if !remote.paused && !watchIsPlaying {
                    watchPlayer.play()
                    watchAudioPlayer?.play()
                    watchIsPlaying = true
                }
            case .watchTTSEnabled(let enabled):
                if watchTTSEnabled != enabled { watchTTSEnabled = enabled }
            case .audio(let frame):
                if isVoiceActive {
                    audio.setSpeakerEnabled(isSpeakerOn)
                }
                isThinking = false
                companionIsSpeaking = true
                updateWatchVolume()
                audio.play(frame)
                isAudioActivelyPlaying = true
                errorText = nil
                liveStateText = nil
                if let text = frame.displayText, !text.isEmpty {
                    appendOrUpdateBotMessage(text, isDelta: false)
                }
            case .ttsFallback(let text, let displayText, _, let language):
                let shown = displayText ?? text
                if !shown.isEmpty { appendOrUpdateBotMessage(shown, isDelta: false) }
                if serverTTSEnabled, !text.isEmpty {
                    speech.speak(text, language: language ?? effectiveTTSLanguage ?? "zh-CN")
                }
            case .stopAudio:
                audio.stopPlayback()
                speech.stop()
                companionIsSpeaking = false
                updateWatchVolume()
            case .status(let state, _):
                let lower = state.lowercased()
                if lower == "speaking" {
                    companionIsSpeaking = true
                    if !audio.isPlayingAudio { isThinking = true }
                    updateWatchVolume()
                } else if lower == "thinking" {
                    isThinking = true
                } else if lower == "listening" || lower == "idle" {
                    companionIsSpeaking = false
                    if !audio.isPlayingAudio { isThinking = false }
                    updateWatchVolume()
                }
            case .speaking(let speaking):
                companionIsSpeaking = speaking
                if speaking && !audio.isPlayingAudio {
                    // 服务端预通知即将说话，但语音尚未到达播放前保持「在想回复」
                    isThinking = true
                } else if !speaking {
                    isThinking = false
                }
                updateWatchVolume()
            case .transcript(let text, let fromCompanion):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                if fromCompanion {
                    appendOrUpdateBotMessage(trimmed, isDelta: false)
                } else {
                    appendMessage(isUser: true, text: trimmed)
                    liveStateText = "正在回应…"
                }
            case .botText(let text, let isDelta):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                isThinking = false
                if !audio.isPlayingAudio { liveStateText = nil }
                appendOrUpdateBotMessage(isDelta ? text : trimmed, isDelta: isDelta)
                errorText = nil
            case .serverError(let message, _):
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if watchIsResolving {
                        watchIsResolving = false
                        watchStatusText = trimmed
                    } else {
                        errorText = trimmed
                    }
                }
            case .hangup:
                stopVoiceAndCamera()
                phase = .failed("伙伴已离开本次相伴")
            case .callTTSEnabled(let enabled):
                serverTTSEnabled = enabled
                if !enabled { speech.stop() }
            case .unknown:
                break
            }
        }
    }

    private func appendMessage(
        isUser: Bool,
        text: String,
        thumbnail: UIImage? = nil,
        mediaBadge: String? = nil
    ) {
        if thumbnail == nil, let last = messages.last, last.isUser == isUser, last.text == text { return }
        messages.append(BubbleMessage(isUser: isUser, text: text, thumbnail: thumbnail, mediaBadge: mediaBadge))
        if messages.count > 60 { messages.removeFirst(messages.count - 60) }
        persistMessages()
    }

    private func appendOrUpdateBotMessage(_ text: String, isDelta: Bool) {
        if isDelta, let last = messages.last, !last.isUser {
            messages[messages.count - 1] = BubbleMessage(
                isUser: false,
                text: last.text + text,
                thumbnail: nil,
                mediaBadge: nil
            )
            persistMessages()
            return
        }
        if let last = messages.last, !last.isUser, last.text == text { return }
        messages.append(BubbleMessage(isUser: false, text: text, thumbnail: nil, mediaBadge: nil))
        if messages.count > 60 { messages.removeFirst(messages.count - 60) }
        persistMessages()
        if !isDelta {
            scheduleTouchDialogueSyncIfActive(reply: text)
        }
    }

    private func handleDisconnect() {
        guard phase == .connected else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let backoff = ReconnectBackoff()
            for attempt in 1...4 {
                self.liveStateText = "连接中断，正在重连（第 \(attempt) 次）…"
                let delay = backoff.delay(attempt: attempt, jitterFraction: 0)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { return }
                do {
                    let token = await self.tokenStore.read().accessToken
                    let ready = try await self.socket.connect(
                        roomURL: self.roomURL ?? "",
                        sessionToken: token,
                        resumeToken: self.resumeToken
                    )
                    self.apply(ready: ready)
                    return
                } catch {
                    continue
                }
            }
            if !Task.isCancelled {
                self.phase = .failed("连接已断开，请重试")
            }
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.elapsedSeconds += 1
            }
        }
    }

    private func stopVoiceAndCamera() {
        isVoiceActive = false
        utteranceAssembler.reset()
        audio.stop()
        speech.stop()
        camera.stop()
        isCameraEnabled = false
    }

    var formattedDuration: String {
        let m = elapsedSeconds / 60
        let s = elapsedSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    nonisolated static func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private nonisolated static func downscaledJPEG(_ image: UIImage, maxEdge: CGFloat, quality: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let scale = longest > maxEdge ? (maxEdge / longest) : 1.0
        let target = CGSize(width: round(size.width * scale), height: round(size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: quality)
    }

    private static func friendlyError(_ error: Error) -> String {
        let p = GatewayErrorText.presentation(for: error, context: .status)
        return p.detail.map { "\(p.title)：\($0)" } ?? p.title
    }
}

private extension JSONValue {
    var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }
    var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }
    var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int(v)
        default: return nil
        }
    }
}
