import AVFoundation
import Foundation
import Observation
import CompanionKit

/// iOS 通话状态机（@Observable @MainActor）：建房 → 房间 WS → 音频上下行 → 挂断。
///
/// 与 Android `CallScreen` + `TogetherRepositoryImpl.createTogetherRoom("call")` 同序列：
/// 1. `POST /room/create {mode:"call", client:"ios_native", request_id}` 拿 roomUrl（vendor M:1526-1597）；
/// 2. 房间 WS：`roomUrl → ws(s)://host/ws?ticket=|?resume=`，头 `Origin` + `X-Together-Native-Client: ios-v1`；
/// 3. 等 `ready`（10s）→ 接通；25s 业务 ping；断线按 2s→30s 退避 + resume 续接；
/// 4. 挂断：`call_state{active:false}` + `call_idle` + 关闭 WS。
///
/// 视图不直接碰网络：所有 IO 都在本 Model；音频在 `CallAudioEngine`（AVAudioEngine + .voiceChat）。
@MainActor
@Observable
public final class CallModel {
    /// 当前阶段（UI 直接读）。
    public private(set) var phase: CallPhase = .idle
    /// 已接通秒数（每秒刷新）。
    public private(set) var elapsedSeconds: Int = 0
    /// 对方昵称（ready 的 `room.bot_name`）。
    public private(set) var companionName: String = "陪伴伙伴"
    /// 最近一段口播字幕（`tts_fallback.display_text`、`audio.display_text` 或 `bot_text`）。
    public private(set) var caption: String = ""
    /// 服务端实时状态（如「正在听清」「正在回应」「正在说话」）。
    public private(set) var serverStatusText: String?
    /// 失败文案（phase == .failed 时展示）。
    public private(set) var errorText: String?
    public private(set) var isMuted = false
    public private(set) var isSpeakerOn = false
    /// 相机画面是否开启（默认关，与 Android `CallViewModel.kt:41` 一致）。
    public private(set) var isCameraEnabled = CallVideoPolicy.defaultCameraEnabled
    /// 是否使用前置相机（默认前置，与 `CallViewModel.kt:42` 一致）。
    public private(set) var useFrontCamera = CallVideoPolicy.defaultUseFrontCamera
    /// 视频降级/权限提示（如「未获得相机权限，视频已降级为仅音频」）；音频通话不受影响。
    public private(set) var cameraNotice: String?
    /// 本地 TTS 兜底开关（用户可关；仅 tts_fallback 时使用）。
    public private(set) var isLocalTTSEnabled: Bool

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let client: GatewayClient
    private let socket = CallSocket()
    private let audio = CallAudioEngine()
    private var machine = CallStateMachine()
    private var timerTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var roomURL: String?
    private var resumeToken: String?
    private var started = false
    private let camera = CallCameraFrameSource()
    private let speech = CallSpeechFallback()
    private var cameraMachine = CallCameraStateMachine()
    /// 本地语音分句装配器：连续模式 VAD 静音尾停整句发、对讲模式松手整句发，避免 40ms 狂发取消服务端任务。
    private var utteranceAssembler = CallUtteranceAssembler()
    /// 供 CallView 渲染实时相机画面预览。
    public var cameraPreviewSession: AVCaptureSession { camera.previewSession }
    /// 服务端通话 TTS 是否启用（ready.call.tts_enabled；false 时服务端不会下发 tts_fallback 语义）。
    private var serverTTSEnabled = true
    /// 服务端生效 TTS 语言（`ready.call.effective_tts_language`）；本地兜底的语言回落值。
    private var effectiveTTSLanguage: String?
    private var lastSpokenText: String?
    private var lastSpokenAt: TimeInterval?
    private static let localTTSDefaultsKey = "call.localTTSFallback.enabled"
    /// 说话模式 / 播报语种（本机偏好；键 companion.call.prefs.v1，只影响本地上行与本地 TTS）。
    public private(set) var callPreferences: CallPreferences
    private let preferencesStore: CallPreferencesStore
    /// 对讲模式下「按住说话」的按下态（连续模式忽略）。
    public private(set) var isPushToTalkPressed = false

    public init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        preferencesStore: CallPreferencesStore = CallPreferencesStore()
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.preferencesStore = preferencesStore
        self.callPreferences = preferencesStore.load()
        let store = tokenStore
        self.client = GatewayClient(
            baseURL: config.baseURL,
            tokenProvider: { await store.read().accessToken }
        )
        if let stored = UserDefaults.standard.object(forKey: Self.localTTSDefaultsKey) as? Bool {
            self.isLocalTTSEnabled = stored
        } else {
            self.isLocalTTSEnabled = true
        }
        camera.onFrame = { [weak self] jpeg in
            Task { @MainActor [weak self] in
                guard let self, self.isCameraEnabled, self.machine.canSendAudio else { return }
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
                // M15a 复审 M5：采集中途失败也要通知对端停画面，否则对端停在 active:true。
                if wasOn, self.machine.canSendAudio {
                    try? await self.socket.send(.callFrameActive(false))
                }
            }
        }
        speech.onSpeakingChanged = { [weak self] speaking in
            self?.audio.duckForLocalSpeech(speaking)
        }
    }

    // MARK: - 生命周期

    /// 建房 + 建连。可重复调用（已开始则忽略，避免重复建房）。
    public func start() async {
        guard !started else { return }
        started = true
        errorText = nil
        machine.startDialing()
        sync()

        do {
            let request = RoomCreateRequest(
                mode: "call",
                client: "ios_native",
                requestId: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            )
            let response = try await client.roomCreate(request)
            guard let url = response.url, !url.isEmpty else {
                throw CallModelError.missingRoomURL
            }
            roomURL = url
            machine.roomCreated()
            sync()

            await socket.setEventHandler { [weak self] event in
                Task { @MainActor [weak self] in self?.handle(event) }
            }
            let token = await tokenStore.read().accessToken
            let ready = try await socket.connect(roomURL: url, sessionToken: token)
            apply(ready: ready)
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            fail(message: Self.message(for: error))
        }
    }

    /// 挂断：通知服务端 + 停音频 + 关 WS；UI 可在 ended 后 dismiss。
    public func hangUp() async {
        if machine.isActive {
            try? await socket.send(.callState(active: false))
            try? await socket.send(.callIdle)
        }
        stopAudio()
        await socket.close()
        machine.hangUp()
        sync()
        // M16a 真实事件：本端挂断 → 撤销通话胶囊。上游 Android `CallViewModel.kt:293`：
        // hangUp() 内 cancelLiveUpdate(LIVE_UPDATE_CALL_ID)。
        CompanionNotificationHub.post(.callEnded)
    }

    public func toggleMute() {
        machine.toggleMute()
        if machine.isMuted { utteranceAssembler.reset() }
        audio.setMuted(machine.isMuted)
        sync()
    }

    public func toggleSpeaker() {
        machine.setSpeaker(!machine.isSpeakerOn)
        audio.setSpeakerEnabled(machine.isSpeakerOn)
        sync()
    }

    /// 开关通话相机：权限/能力缺失时降级为仅音频，不中断通话。
    ///
    /// 顺序（M15a 复审 S1）：先用**当前**权限调 `requestEnable`；只有它返回 `.requestPermission`
    /// （= 权限 `.notDetermined` 且已配置用途说明）才真正弹系统授权，弹窗结束后用
    /// `permissionResolved(granted:)` 落状态。`.denied/.restricted` 直接 `captureFailed` 给降级文案，
    /// 不再出现「正在请求相机权限…」（此时系统弹窗早已结束）。
    public func toggleCamera() async {
        if isCameraEnabled {
            _ = cameraMachine.disable()
            camera.stop()
            isCameraEnabled = false
            useFrontCamera = cameraMachine.useFrontCamera
            cameraNotice = nil
            if machine.canSendAudio {
                try? await socket.send(.callFrameActive(false))
            }
            return
        }
        let hasUsageDescription = CallCameraFrameSource.hasUsageDescription
        switch CallCameraFrameSource.authorizationStatus {
        case .authorized:
            await applyCameraTransition(
                cameraMachine.requestEnable(hasUsageDescription: hasUsageDescription, permissionGranted: true)
            )
        case .notDetermined:
            let transition = cameraMachine.requestEnable(
                hasUsageDescription: hasUsageDescription,
                permissionGranted: false
            )
            guard case .requestPermission = transition else {
                isCameraEnabled = false
                cameraNotice = Self.cameraNotice(for: cameraMachine.state)
                return
            }
            let granted = await CallCameraFrameSource.requestAccess()
            await applyCameraTransition(cameraMachine.permissionResolved(granted: granted))
        case .denied, .restricted:
            await applyCameraTransition(
                cameraMachine.captureFailed(reason: "未获得相机权限，视频不可用（仍可语音通话）")
            )
        @unknown default:
            await applyCameraTransition(
                cameraMachine.captureFailed(reason: "相机权限状态未知，视频不可用（仍可语音通话）")
            )
        }
    }

    /// 前后置切换（仅相机开启时有效）：重建采集配置，不重建房间连接。
    public func flipCamera() {
        guard isCameraEnabled else { return }
        guard case .restartCapture(let front) = cameraMachine.flip() else { return }
        camera.start(useFrontCamera: front)
        useFrontCamera = front
    }

    /// 按状态机指令落 UI/平台动作（只有 `startCapture` 才上行 `call_frame active:true`）。
    private func applyCameraTransition(_ transition: CallCameraTransition) async {
        switch transition {
        case .startCapture(let front):
            camera.start(useFrontCamera: front)
            isCameraEnabled = true
            useFrontCamera = front
            cameraNotice = nil
            if machine.canSendAudio {
                try? await socket.send(.callFrameActive(true))
            }
        case .none, .requestPermission, .restartCapture, .stopCapture:
            isCameraEnabled = false
            cameraNotice = Self.cameraNotice(for: cameraMachine.state)
        }
    }

    /// 开关本地 TTS 兜底（服务端 TTS 缺失/失败时才朗读），值持久化到 UserDefaults。
    public func toggleLocalTTS() {
        isLocalTTSEnabled.toggle()
        UserDefaults.standard.set(isLocalTTSEnabled, forKey: Self.localTTSDefaultsKey)
        if !isLocalTTSEnabled {
            speech.stop()
            audio.duckForLocalSpeech(false)
        }
    }

    // MARK: - 本机偏好（说话模式 / 播报语种；只影响本机，不发请求）

    /// 切换说话模式：对讲（按住说）/ 连续（常开）。仅本机生效，不通知服务端。
    public func setTalkMode(_ mode: CallTalkMode) {
        isPushToTalkPressed = false
        utteranceAssembler.reset()
        updatePreferences { $0.talkMode = mode }
    }

    /// 切换本地兜底播报语种（只影响本机 TTS 朗读语言，不改变服务端 TTS）。
    public func setSpeechLanguage(_ language: CallSpeechLanguage) {
        updatePreferences { $0.speechLanguage = language }
    }

    /// 对讲模式按下：开始缓冲麦克风音频（连续模式下为空操作）。
    public func beginPushToTalk() {
        guard callPreferences.talkMode == .pushToTalk else { return }
        utteranceAssembler.reset()
        isPushToTalkPressed = true
        if audio.isPlayingAudio {
            audio.stopPlayback()
            Task { try? await socket.send(.interrupt) }
        }
    }

    /// 对讲模式松开：把按住期间录下的完整一句封装为一条 WAV `audio_utterance` 发送。
    public func endPushToTalk() {
        guard isPushToTalkPressed else { return }
        isPushToTalkPressed = false
        guard machine.canSendAudio, let utterancePCM = utteranceAssembler.finishPushToTalk() else { return }
        let frame = camera.latestCachedFrame
        Task { try? await socket.send(.audio(AudioUtterance(pcm16: utterancePCM, frameJPEG: frame))) }
    }

    private func updatePreferences(_ transform: (inout CallPreferences) -> Void) {
        var updated = callPreferences
        transform(&updated)
        updated = updated.sanitized()
        guard updated != callPreferences else { return }
        callPreferences = updated
        preferencesStore.save(updated)
    }

    private static func cameraNotice(for state: CallCameraState) -> String? {
        if case .unavailable(let reason) = state { return reason }
        return nil
    }

    public func dismiss() {
        stopAudio()
        reconnectTask?.cancel()
        timerTask?.cancel()
        machine.dismiss()
        started = false
        sync()
    }

    // MARK: - 下行事件

    private func handle(_ event: CallSocket.Event) {
        switch event {
        case .closed:
            handleConnectionLost()
        case .server(let serverEvent):
            switch serverEvent {
            case .audio(let frame):
                audio.play(frame)
                errorText = nil
                serverStatusText = "正在说话"
                if let text = frame.displayText, !text.isEmpty { caption = text }
            case .ttsFallback(let text, let displayText, _, let language):
                caption = displayText ?? text
                speakLocallyIfNeeded(text: text, displayText: displayText, language: language)
            case .stopAudio:
                audio.stopPlayback()
            case .hangup:
                audio.stopPlayback()
                awaitClose()
                machine.remoteHangUp()
                sync()
                // M16a 真实事件：对端挂断 = 通话结束，撤销通话胶囊（同 Android `:293/:306` 的 cancel 语义）。
                CompanionNotificationHub.post(.callEnded)
            case .ready(let ready):
                apply(ready: ready)
            case .callTTSEnabled(let enabled):
                // 服务端关闭 TTS 后本地兜底也必须停（对齐 Android FullDuplexAudioEngine.kt:769-770）。
                serverTTSEnabled = enabled
                if !enabled {
                    speech.stop()
                    audio.duckForLocalSpeech(false)
                }
            case .status(_, let text):
                let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                serverStatusText = (trimmed?.isEmpty == false) ? trimmed : nil
            case .speaking(let speaking):
                if speaking { serverStatusText = "正在说话" }
            case .transcript(let text, let fromCompanion):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                if fromCompanion {
                    caption = trimmed
                } else {
                    caption = "你：" + trimmed
                    serverStatusText = "正在回应"
                }
            case .botText(let text, let isDelta):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                if isDelta {
                    if caption.hasPrefix("你：") { caption = "" }
                    caption += text
                } else {
                    caption = trimmed
                }
                errorText = nil
            case .serverError(let message, _):
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    errorText = trimmed
                    serverStatusText = nil
                }
            case .workContext, .mediaReady, .mediaResolving, .playbackSync, .modeChanged, .watchTTSEnabled, .unknown:
                break
            }
        }
    }

    private func awaitClose() {
        Task { await socket.close() }
    }

    private func handleConnectionLost() {
        guard machine.isActive, machine.phase == .connected else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let backoff = ReconnectBackoff()
            var attempt = 1
            while !Task.isCancelled, attempt <= 5 {
                let delay = backoff.delay(attempt: attempt, jitterFraction: 0)
                _ = self.machine.connectionLost(attempt: attempt, delay: delay)
                self.sync()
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
                    attempt += 1
                }
            }
            if !Task.isCancelled {
                self.fail(message: "连接中断，自动恢复失败")
            }
        }
    }

    private func apply(ready: CallReadyFrame) {
        serverTTSEnabled = ready.callTTSEnabled
        effectiveTTSLanguage = ready.effectiveTTSLanguage
        if let name = ready.companionName, !name.isEmpty { companionName = name }
        if let token = ready.resumeToken, !token.isEmpty { resumeToken = token }
        machine.handshakeReady()
        sync()
        // M16a 真实事件：房间 WS ready = 通话接通。上游 Android `CallViewModel.kt:146-154`：
        // connect 成功后若 `liveUpdatesEnabled` 则 showActiveLiveUpdate(id=LIVE_UPDATE_CALL_ID,
        // title="正在与${roleName}通话", subtitle="全双工语音连线中 · 支持返回画中画", categoryTag="call")。
        CompanionNotificationHub.post(.callConnected(companionName: companionName))
        startTimer()
        Task {
            try? await socket.send(.callActivity)
            try? await socket.send(.callState(active: true))
        }
        if !audio.isRunning {
            Task { @MainActor [weak self] in
                guard let self, self.machine.isActive, !self.audio.isRunning else { return }
                let granted = await CallAudioEngine.ensureMicrophonePermission()
                guard self.machine.isActive else { return }
                guard granted else {
                    self.errorText = "麦克风未授权：请在系统设置中允许「陪伴」访问麦克风（当前仍可收听）"
                    return
                }
                do {
                    self.audio.setSpeakerEnabled(self.machine.isSpeakerOn)
                    try self.audio.start()
                    self.audio.onPCMFrame = { [weak self] pcm in
                        guard let self else { return }
                        Task { @MainActor [weak self] in
                            guard let self, self.machine.canSendAudio else { return }
                            if self.callPreferences.talkMode == .pushToTalk {
                                if self.isPushToTalkPressed {
                                    self.utteranceAssembler.appendPushToTalk(pcm)
                                }
                                return
                            }
                            switch self.utteranceAssembler.ingestContinuous(pcm) {
                            case .none:
                                break
                            case .speechStarted:
                                // 连续模式检测到用户开口：若对端正在播报，本地打断并通知服务端。
                                if self.audio.isPlayingAudio {
                                    self.audio.stopPlayback()
                                    try? await self.socket.send(.interrupt)
                                }
                            case .utterance(let fullPCM):
                                self.serverStatusText = "正在听清…"
                                // 整句语音 + 2s 缓存帧一并发送，避免每 40ms 打断服务端 STT。
                                try? await self.socket.send(
                                    .audio(AudioUtterance(pcm16: fullPCM, frameJPEG: self.camera.latestCachedFrame))
                                )
                            }
                        }
                    }
                    self.audio.setMuted(self.machine.isMuted)
                } catch {
                    // 麦克风权限被拒/格式不可用：通话保持连接，但上行关闭并提示。
                    self.errorText = "麦克风不可用：请在系统设置中允许「陪伴」访问麦克风"
                }
            }
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.elapsedSeconds = Int(self.machine.elapsedSeconds())
            }
        }
    }

    private func stopAudio() {
        _ = cameraMachine.callEnded()
        camera.stop()
        isCameraEnabled = false
        isPushToTalkPressed = false
        utteranceAssembler.reset()
        speech.stop()
        audio.duckForLocalSpeech(false)
        audio.onPCMFrame = nil
        audio.stop()
    }

    /// 服务端 TTS 缺失/失败（`tts_fallback`）时用系统中文 TTS 兜底；用户可关。
    private func speakLocallyIfNeeded(text: String, displayText: String?, language: String?) {
        let now = Date().timeIntervalSince1970
        guard CallLocalTTSPolicy.shouldSpeak(
            text: text,
            displayText: displayText,
            userEnabled: isLocalTTSEnabled,
            serverTTSEnabled: serverTTSEnabled,
            lastSpokenText: lastSpokenText,
            lastSpokenAt: lastSpokenAt,
            now: now
        ), let spoken = CallLocalTTSPolicy.spokenText(text: text, displayText: displayText) else { return }
        lastSpokenText = spoken
        lastSpokenAt = now
        // 语言优先级：本机偏好（跟随伙伴时回落 帧 language → ready.call.effective_tts_language → zh-CN）。
        speech.speak(
            spoken,
            language: callPreferences.speechLanguage.resolvedLanguage(
                serverLanguage: language ?? effectiveTTSLanguage
            )
        )
    }

    private func fail(message: String) {
        stopAudio()
        awaitClose()
        timerTask?.cancel()
        machine.fail(message)
        sync()
        // M16a：断开且自动恢复失败 = 通话结束；撤销可能已投递的通话胶囊，避免遗留假“通话中”。
        // 对齐 Android `onCleared()` 的 cancelLiveUpdate(LIVE_UPDATE_CALL_ID)（`CallViewModel.kt:305-306`）。
        CompanionNotificationHub.post(.callEnded)
    }

    private func sync() {
        phase = machine.phase
        isMuted = machine.isMuted
        isSpeakerOn = machine.isSpeakerOn
        if case .failed(let message) = machine.phase { errorText = message }
    }

    // MARK: - 文案

    private static func message(for error: Error) -> String {
        if let error = error as? CallSocket.SocketError {
            switch error {
            case .handshakeTimeout: return "房间连接超时，未收到服务端握手"
            case .handshakeRejected(let detail): return detail.isEmpty ? "房间握手被拒绝" : "房间握手被拒绝：\(detail)"
            case .invalidRoomURL, .invalidOrigin: return "房间地址无效"
            case .notConnected: return "房间连接已断开"
            case .sendFailed(let detail): return "发送失败：\(detail)"
            case .closed: return "房间连接已关闭"
            }
        }
        if let error = error as? GatewayError {
            switch error {
            case .endpointUnavailable:
                return "当前服务端未启用通话（/room/create 404）"
            case .transport:
                return "网关地址不可达，请检查网络"
            case .configurationMismatch:
                return "网关路径前缀配置错误"
            case .envelope(let failure), .httpFailure(_, let failure), .uncertain(let failure):
                if let msg = failure.message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
                    return msg
                }
            case .httpStatus(let code, let message):
                if let msg = message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
                    return msg
                }
                return "发起通话失败（HTTP \(code)）"
            default:
                break
            }
        }
        if let error = error as? CallModelError {
            switch error {
            case .missingRoomURL: return "服务端未返回房间地址"
            }
        }
        if error is CallAudioEngineError {
            return "音频设备初始化失败"
        }
        return "发起通话失败，请稍后重试"
    }
}

/// 通话本地错误（不来自网关）。
enum CallModelError: Error, Equatable {
    case missingRoomURL
}
