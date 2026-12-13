import Foundation
import Observation
import AVFoundation
import UIKit
import CompanionKit

/// 一起看 App 层状态机（@Observable @MainActor）：建房 → 房间 WS → AVPlayer 播放 + 双向同步。
///
/// 上游序列（D8，逐条可查）：
/// 1. 建房：Android `WatchTogetherViewModel.kt:233` `createTogetherRoom("watch")` → `POST /room/create {mode:"watch"}`
///    返回 roomUrl；iOS 复用 `GatewayClient.roomCreate`（`WritePathModels.swift:473`）。
/// 2. 上行：`player_state`（事件 loaded/play/pause/seeked/ended）由 `WatchTogetherScreen.kt:183/223/237/252/264`
///    在播放器回调里触发；播放中每 15s 补报一次（`WatchTogetherScreen.kt:219-235`，event 为空时上游归一化为 play）；
///    帧构造见 `TogetherSocketClient.kt:1018-1045`，iOS 用 `TogetherClientFrame.playerState`。
/// 3. 下行：`playback_sync` / `sync` / `watch_sync`（`TogetherSocketClient.kt:880-889`）；漂移 ≥2s 才 seek
///    （`docs/05` M11 验收「两端进度误差 <2s」；纯逻辑在 `WatchSyncMachine.driftThreshold`）。
/// 3b. Android 播放器侧阈值是 2500ms（`WatchTogetherScreen.kt:211-217`），iOS 按验收口径取 2s；
///    这属于实现参数差异，不是新增机制。
///
/// 视图不碰网络：IO 全在本 Model；播放器只在本类内被操作。
@MainActor
@Observable
final class WatchTogetherModel {
    /// 页面阶段。
    enum Phase: Equatable {
        case idle
        case creatingRoom
        case connecting
        case waitingForSource
        case ready
        case failed(String)
    }

    /// 播放态漂移阈值说明用（与 `WatchSyncMachine.driftThreshold` 同一来源）。
    static let driftThreshold = WatchSyncMachine.driftThreshold
    /// 播放中补报间隔（秒），对齐 Android `WatchTogetherScreen.kt:219-235` 的 15s。
    static let periodicReportInterval: TimeInterval = 15

    let player = AVPlayer()
    /// B 站 DASH 分轨高清流独立音轨播放器（与主视频 player 同步起停/seek/降音/校时）。
    private var audioPlayer: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var lastAudioSeekSyncAt: TimeInterval = 0
    private var frameCaptureTask: Task<Void, Never>?
    private var lastFrameSentAt: TimeInterval = 0
    private var lastResumeSavedAt: TimeInterval = 0
    private var activeResumeKey: String?
    /// 一起看语音回复开关（进房默认开启并同步 set_watch_tts 给服务端）。
    var watchTTSEnabled = true {
        didSet { send(.setWatchTTS(enabled: watchTTSEnabled)) }
    }
    /// 自动定时抽帧让伙伴自然评论（每 25s 后台异步抽一帧，绝不阻塞音视频播放）。
    var autoCommentEnabled = true
    static let duckKey = "companion.watch.duckAudio.v1"
    private var speaking = false
    private let commentary = CommentaryPlayback()
    private var commentaryTask: Task<Void, Never>?
    private var commentaryPlaying = false
    private var pendingCommentary: Data?
    private var narration: CallSpeechFallback?
    private var unduckTask: Task<Void, Never>?
    var duckAudio = UserDefaults.standard.bool(forKey: duckKey) {
        didSet {
            UserDefaults.standard.set(duckAudio, forKey: Self.duckKey)
            updateVolume()
        }
    }

    private func applySpeaking(_ active: Bool) {
        unduckTask?.cancel()
        speaking = active
        updateVolume()
        guard active else { return }
        unduckTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.speaking = false
            self?.updateVolume()
        }
    }

    private func updateVolume() {
        let target: Float = duckAudio && (speaking || commentaryPlaying || narration?.isSpeaking == true) ? 0.3 : 1
        if let audioPlayer {
            player.volume = 0
            audioPlayer.volume = target
        } else {
            player.volume = target
        }
    }

    private func stopNarration() {
        pendingCommentary = nil
        commentaryTask?.cancel()
        commentaryPlaying = false
        narration?.onSpeakingChanged = nil
        narration?.stop()
        narration = nil
        applySpeaking(false)
    }

    // 系统启动阻塞时只保留最新替换片段。
    private func startPendingCommentary() {
        guard commentaryTask == nil, let bytes = pendingCommentary else { return }
        pendingCommentary = nil
        commentaryTask = Task { [weak self, commentary] in
            await commentary.play(bytes) { [weak self] in
                guard !Task.isCancelled else { return }
                self?.commentaryPlaying = true
                self?.updateVolume()
            }
            self?.commentaryTask = nil
            self?.commentaryPlaying = false
            self?.updateVolume()
            self?.startPendingCommentary()
        }
    }

    private func narrate(_ text: String, language: String) {
        stopNarration()
        let speech = CallSpeechFallback()
        narration = speech
        speech.onSpeakingChanged = { [weak self] _ in self?.updateVolume() }
        statusNote = text
        speech.speak(text, language: language.isEmpty ? "zh-CN" : language)
    }

    struct Comment: Identifiable {
        let id = UUID()
        let text: String
        let mine: Bool
    }
    private(set) var comments: [Comment] = []
    private func appendComment(_ text: String, mine: Bool = false) {
        comments.append(Comment(text: text, mine: mine))
        if comments.count > 30 { comments.removeFirst() }
    }

    var draftComment = ""
    private(set) var sendingComment = false
    private(set) var commentError: String?
    private var roomConnected = false
    var canSendComment: Bool {
        roomConnected && !hasLeft && phase == .ready && !sendingComment &&
            !draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func submitComment() async {
        guard canSendComment else { return }
        let draft = draftComment
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = WatchMediaState(paused: player.rate == 0, currentTimeSeconds: positionSeconds,
                                    durationSeconds: durationSeconds, title: mediaTitle,
                                    playbackRate: player.rate == 0 ? 1 : Double(player.rate))
        sendingComment = true
        commentError = nil
        defer { sendingComment = false }
        do {
            try await socket.send(.watchComment(text, state: state))
            guard !hasLeft else { return }
            appendComment(text, mine: true)
            if draftComment == draft { draftComment = "" }
        } catch {
            commentError = "点评未能发送，草稿已保留。连接恢复后可重试。"
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var companionName = "陪伴伙伴"
    private(set) var statusNote = "正在创建一起看房间…"
    private(set) var errorText: String?
    private(set) var isMediaLoaded = false
    private(set) var isResolvingMedia = false
    private(set) var isPlaying = false
    private(set) var positionSeconds: Double = 0
    private(set) var durationSeconds: Double = 0
    private(set) var mediaURLString = ""
    private(set) var mediaSourceKind = "url"
    private var pendingResolveURL: String?
    private var lastSubmittedBilibiliURL: String?
    /// 服务端 `media_ready.quality_label` 原样展示的清晰度标签（空 = 不显示）。
    /// 合并规则在 `WatchQualityLabel.resolve`（上游 `WatchTogetherViewModel.kt:159-160`）。
    private(set) var qualityLabel = ""
    /// 服务端 `media_ready` 下发的片名（通知副标题/状态行用；上游 `WatchTogetherViewModel.kt:47` mediaTitle）。
    private(set) var mediaTitle = ""
    private(set) var lastRemoteCorrection: Date?

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let client: GatewayClient
    private let socket = TogetherSocket()
    private var machine = WatchSyncMachine()
    private var roomURL: String?
    private var resumeToken: String?
    private var started = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var periodicTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var isApplyingRemote = false
    /// 离开房间幂等哨兵：对齐 Android `WatchTogetherViewModel.kt:425` `hasLeftWatch.compareAndSet(false, true)`。
    private var hasLeft = false
    /// 最近用过的媒体直链（本机记录，最多 5 条；不同步服务端）。
    private(set) var recentMedia: [WatchRecentMediaEntry] = []
    private let recentMediaStore: WatchRecentMediaStore

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        recentMediaStore: WatchRecentMediaStore = WatchRecentMediaStore()
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.recentMediaStore = recentMediaStore
        self.recentMedia = recentMediaStore.load()
        let store = tokenStore
        self.client = GatewayClient(baseURL: config.baseURL, tokenProvider: { await store.read().accessToken })
    }

    // MARK: - 生命周期

    /// 建房并建连；已开始则幂等返回。失败时 phase 落 .failed，视图给「重试」。
    func start() async {
        guard !started else { return }
        started = true
        errorText = nil
        phase = .creatingRoom
        statusNote = "正在创建一起看房间…"
        do {
            let request = RoomCreateRequest(
                mode: TogetherMode.watch.rawValue,
                client: "ios_native",
                requestId: Self.makeRequestID()
            )
            let response = try await client.roomCreate(request)
            guard let url = response.url, !url.isEmpty else { throw WatchTogetherError.missingRoomURL }
            roomURL = url
            phase = .connecting
            statusNote = "正在连接房间…"
            await connect()
        } catch {
            fail(Self.message(for: error))
        }
    }

    /// 失败后重试：重新建房（房间可能已过期）。
    func retry() async {
        started = false
        hasLeft = false
        comments.removeAll()
        resumeToken = nil
        roomURL = nil
        clearPlayers()
        isResolvingMedia = false
        pendingResolveURL = nil
        positionSeconds = 0
        durationSeconds = 0
        await start()
    }

    /// 离开房间：撤销一起看通知（上游 `WatchTogetherViewModel.kt:424` `cancelLiveUpdate` 是 `leaveWatch()` 首行）
    /// → 上行一次 pause（让对端立即感知）→ 拆播放器与 WS；视图随后 dismiss。重复调用幂等。
    func leave() async {
        guard !hasLeft else { return }
        hasLeft = true
        stopNarration()
        CompanionNotificationHub.post(.watchEnded)
        if isMediaLoaded, player.rate != 0 {
            let position = player.currentTime().seconds
            if position.isFinite { machine.noteLocal(position: position, playing: false) }
            let state = machine.localState(event: .pause, duration: durationSeconds)
            try? await socket.send(.playerState(state: state, event: .pause))
        }
        removeObservers()
        saveWatchResumeNow()
        frameCaptureTask?.cancel()
        frameCaptureTask = nil
        periodicTask?.cancel()
        periodicTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        clearPlayers()
        isResolvingMedia = false
        pendingResolveURL = nil
        isPlaying = false
        await socket.close()
        phase = .idle
        started = false
    }

    // MARK: - 媒体源

    /// 载入媒体源：支持 B 站链接 / 分享文案 / BV 或 av 号（经服务端 `resolve_media` 解析与代理，
    /// 同步支持 DASH 音视频分轨原生双轨播放）及普通 MP4 / HLS 直链。
    func loadMedia(urlString: String) {
        switch WatchMediaSourceInput.classify(urlString) {
        case .invalid(let reason):
            errorText = reason
            return
        case .bilibili(let canonicalURL):
            errorText = nil
            mediaURLString = canonicalURL
            lastSubmittedBilibiliURL = canonicalURL
            mediaSourceKind = "bilibili"
            isResolvingMedia = true
            if roomConnected, phase == .ready {
                pendingResolveURL = nil
                statusNote = "正在解析视频并同步给伙伴…"
                send(.resolveMedia(url: canonicalURL))
            } else {
                pendingResolveURL = canonicalURL
                statusNote = "等待房间连接后自动解析视频…"
            }
            // 7.6.0+ CEP v1：若服务端已挂接 video_watch/resolve_preview 动作，异步拉取标题/UP主预显，不阻塞主播放流。
            Task { [weak self] in
                await self?.prefetchCEPPreviewIfAvailable(url: canonicalURL)
            }
        case .directStream(let url):
            errorText = nil
            isResolvingMedia = false
            pendingResolveURL = nil
            lastSubmittedBilibiliURL = nil
            mediaSourceKind = "url"
            mediaURLString = url.absoluteString
            mountMediaStream(videoURL: url, audioURL: nil, resumeSeconds: 0, title: "", source: "url")
            statusNote = phase == .ready ? "已载入媒体 · 播放状态会同步给对方" : "已载入媒体 · 等待房间连接"
            recordRecentMedia(url: url.absoluteString)
        }
    }

    private func prefetchCEPPreviewIfAvailable(url: String) async {
        let caps = await AppCapabilities.cache.capabilities(for: config.baseURL.absoluteString)
        guard caps.extensionCatalog?.hasAction(namespace: "video_watch", action: "resolve_preview") == true else {
            return
        }
        guard let response = try? await client.invokeExtensionAction(
            namespace: "video_watch",
            action: "resolve_preview",
            payload: ["url": .string(url)]
        ), case .object(let obj)? = response.result else {
            return
        }
        if case .string(let title)? = obj["title"], !title.isEmpty, mediaTitle.isEmpty {
            mediaTitle = title
            if case .string(let uploader)? = obj["uploader"], !uploader.isEmpty {
                statusNote = "已识别：\(title)（\(uploader)），正在加载播放流…"
            }
        }
    }

    private func mountMediaStream(
        videoURL: URL,
        audioURL: URL?,
        resumeSeconds: Double,
        title: String,
        source: String
    ) {
        clearPlayers()
        if !title.isEmpty { mediaTitle = title }
        mediaSourceKind = source.isEmpty ? "url" : source

        let videoItem = AVPlayerItem(url: videoURL)
        videoItem.preferredForwardBufferDuration = 6.0
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        videoItem.add(output)
        videoOutput = output
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: videoItem)

        if let audioURL {
            let audioItem = AVPlayerItem(url: audioURL)
            audioItem.preferredForwardBufferDuration = 6.0
            let secondary = AVPlayer(playerItem: audioItem)
            secondary.automaticallyWaitsToMinimizeStalling = true
            audioPlayer = secondary
        }
        lastAudioSeekSyncAt = 0
        activeResumeKey = (lastSubmittedBilibiliURL ?? videoURL.absoluteString).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // 若服务端未指定续播位置，尝试从本机 SQLite watch_resume 读取上次断点。
        if resumeSeconds <= 1, let key = activeResumeKey {
            Task { [weak self] in
                guard let self, let saved = await PersistenceTrioSupport.findWatchResume(mediaKey: key) else { return }
                if saved.positionSeconds > 5,
                   (saved.durationSeconds <= 0 || saved.positionSeconds < saved.durationSeconds - 10) {
                    self.seekBoth(to: saved.positionSeconds, exact: false)
                    self.positionSeconds = saved.positionSeconds
                    self.statusNote = "已从上次断点 \(Self.format(saved.positionSeconds)) 续播"
                }
            }
        }
        updateVolume()

        isMediaLoaded = true
        positionSeconds = max(0, resumeSeconds)
        if resumeSeconds > 0 {
            let cm = CMTime(seconds: resumeSeconds, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            audioPlayer?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        machine.noteLocal(position: max(0, resumeSeconds), playing: true)
        startPlayerObservers()
        playBoth()
        let state = WatchMediaState(
            paused: false,
            currentTimeSeconds: max(0, resumeSeconds),
            durationSeconds: durationSeconds,
            title: mediaTitle,
            source: mediaSourceKind,
            playbackRate: 1.0
        )
        send(.playerState(state: state, event: .loaded))
    }

    private func clearPlayers() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        audioPlayer?.pause()
        audioPlayer?.replaceCurrentItem(with: nil)
        videoOutput = nil
        audioPlayer = nil
        frameCaptureTask?.cancel()
        frameCaptureTask = nil
        isMediaLoaded = false
    }

    private func playBoth() {
        player.play()
        audioPlayer?.play()
        isPlaying = true
    }

    private func pauseBoth() {
        player.pause()
        audioPlayer?.pause()
        isPlaying = false
    }

    private func seekBoth(to seconds: Double, exact: Bool = true) {
        let cm = CMTime(seconds: seconds, preferredTimescale: 600)
        if exact {
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            audioPlayer?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            player.seek(to: cm)
            audioPlayer?.seek(to: cm)
        }
    }

    // MARK: - 最近用过的媒体直链（本机）

    /// 相对快退 / 快进（Apple TV 风格的 -15s / +15s 跳转，自动夹取合法范围并同步）。
    func skip(by deltaSeconds: Double) {
        guard isMediaLoaded else { return }
        let upper = durationSeconds > 0 ? durationSeconds : max(positionSeconds + abs(deltaSeconds), 1)
        let target = min(upper, max(0, positionSeconds + deltaSeconds))
        seek(to: target)
    }

    /// 复用最近直链载入（与手动粘贴同一条校验/同步路径）。
    func loadRecentMedia(_ entry: WatchRecentMediaEntry) {
        loadMedia(urlString: entry.url)
    }

    /// 一键清除本机记录（不影响正在播放的媒体，也不通知对方）。
    func clearRecentMedia() {
        recentMedia = []
        recentMediaStore.clear()
    }

    /// 记录一次成功载入（去重、最近优先、上限在 Kit 纯逻辑内）。
    private func recordRecentMedia(url: String) {
        recentMedia = WatchRecentMediaPolicy.record(
            url: url,
            title: mediaTitle,
            now: Date().timeIntervalSince1970,
            in: recentMedia
        )
        recentMediaStore.save(recentMedia)
    }

    // MARK: - 本端控制

    /// 播放/暂停；上行 player_state(play|pause)（`WatchTogetherScreen.kt:236-245`）。
    func togglePlayback() {
        guard isMediaLoaded else { return }
        let position = player.currentTime().seconds
        if position.isFinite { machine.noteLocal(position: position, playing: player.rate != 0) }
        if player.rate != 0 {
            pauseBoth()
            let state = machine.localState(event: .pause, duration: durationSeconds)
            send(.playerState(state: state, event: .pause))
            statusNote = "已暂停 · 已通知对方"
        } else {
            playBoth()
            let state = machine.localState(event: .play, duration: durationSeconds)
            send(.playerState(state: state, event: .play))
            statusNote = "正在播放 · 进度会同步给对方"
        }
    }

    /// 拖动进度条后 seek；上行 player_state(seeked)（`WatchTogetherScreen.kt:262-268`）。
    func seek(to seconds: Double) {
        guard isMediaLoaded else { return }
        let upper = durationSeconds > 0 ? durationSeconds : seconds
        let target = max(0, min(seconds, upper))
        seekBoth(to: target, exact: true)
        machine.noteLocal(position: target, playing: player.rate != 0)
        positionSeconds = target
        var state = machine.localState(event: .seeked, duration: durationSeconds)
        if player.rate == 0 {
            state = WatchMediaState(paused: true, currentTimeSeconds: target,
                                    durationSeconds: durationSeconds,
                                    title: state.title, source: state.source,
                                    playbackRate: state.playbackRate)
        }
        send(.playerState(state: state, event: .seeked))
    }

    // MARK: - 连接

    private func connect() async {
        guard let roomURL else { return }
        await socket.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event) }
        }
        do {
            let token = await tokenStore.read().accessToken
            let ready = try await socket.connect(roomURL: roomURL, sessionToken: token, resumeToken: resumeToken)
            if let name = ready.companionName, !name.isEmpty { companionName = name }
            if let resume = ready.resumeToken, !resume.isEmpty { resumeToken = resume }
            phase = .ready
            roomConnected = true
            send(.setWatchTTS(enabled: watchTTSEnabled))
            if let pending = pendingResolveURL {
                pendingResolveURL = nil
                isResolvingMedia = true
                statusNote = "房间已连接 · 正在解析 B 站视频…"
                send(.resolveMedia(url: pending))
            } else {
                statusNote = isMediaLoaded ? "房间已连接 · 播放状态会同步给对方" : "房间已连接 · 粘贴 B 站链接或直链即可一起看"
            }
            // 上游 WatchTogetherViewModel.kt:257-264：connect 成功且 liveUpdatesEnabled → showActiveLiveUpdate
            // （title="和${roleName}一起看"、subtitle=mediaTitle.ifBlank{"同步观影进行中"}）。
            // 开关/权限/节流闸门在 NotificationModel（iOS 侧等价 liveUpdatesEnabled）。
            CompanionNotificationHub.post(.watchStarted(companionName: companionName, mediaTitle: mediaTitle))
            // 本端已载入媒体时补报一次 loaded，让对端立刻定位。
            if isMediaLoaded {
                let state = machine.localState(event: .loaded, duration: durationSeconds)
                send(.playerState(state: state, event: .loaded))
            }
        } catch {
            fail(Self.message(for: error))
        }
    }

    private func handle(_ event: TogetherSocket.Event) {
        guard !hasLeft else { return }
        switch event {
        case .closed:
            roomConnected = false
            stopNarration()
            handleConnectionLost()
        case .server(let serverEvent):
            switch serverEvent {
            case .ready(let frame):
                if let name = frame.companionName, !name.isEmpty { companionName = name }
                if let resume = frame.resumeToken, !resume.isEmpty { resumeToken = resume }
            case .playbackSync(let state):
                applyRemote(state)
            case .mediaReady(let ready):
                applyMediaReady(ready)
            case .notice(let notice):
                statusNote = notice.message
            case .error(let notice):
                isResolvingMedia = false
                errorText = notice.message
            case .companionSpeaking(let active):
                applySpeaking(active)
            case .watchComment(let text):
                appendComment(text)
            case .commentaryAudio(let bytes, let mime, let caption):
                if let caption { appendComment(caption) }
                if mime.localizedCaseInsensitiveContains("pcm") {
                    applySpeaking(true)
                } else {
                    stopNarration()
                    pendingCommentary = bytes
                    startPendingCommentary()
                }
            case .ttsFallback(let text, let language):
                narrate(text, language: language)
            case .stopAudio:
                stopNarration()
            case .hangup:
                stopNarration()
                phase = .failed("对方已离开房间")
            case .modeChanged, .novelLibrary, .novelChapter, .novelState, .pong, .unknown:
                // 一起看房间不使用这些事件：静默忽略（R6）。
                break
            }
        }
    }

    /// 服务端 `media_ready` 帧：解析房间代理地址（视频流 + 可选 DASH 独立音频流），
    /// 自动挂载原生播放器并同步片名、时长与清晰度标签。
    private func applyMediaReady(_ ready: WatchMediaReady) {
        isResolvingMedia = false
        let hasNewMedia = !ready.url.isEmpty
        if !ready.title.isEmpty { mediaTitle = ready.title }
        if ready.durationSeconds > 0 { durationSeconds = ready.durationSeconds }
        qualityLabel = WatchQualityLabel.resolve(
            incoming: ready.qualityLabel,
            hasNewMedia: hasNewMedia,
            current: qualityLabel
        )
        guard hasNewMedia else { return }
        guard let videoURL = WatchMediaSourceInput.resolveRoomMediaURL(ready.url, roomURL: roomURL) else {
            errorText = "服务端返回的媒体地址无效"
            return
        }
        let audioURL = ready.audioURL.isEmpty
            ? nil
            : WatchMediaSourceInput.resolveRoomMediaURL(ready.audioURL, roomURL: roomURL)
        errorText = nil
        mountMediaStream(
            videoURL: videoURL,
            audioURL: audioURL,
            resumeSeconds: ready.resumeTimeSeconds,
            title: ready.title,
            source: ready.source.isEmpty ? "bilibili" : ready.source
        )
        if let submitted = lastSubmittedBilibiliURL {
            recordRecentMedia(url: submitted)
        }
        let trackNote = audioURL != nil ? "（高清双轨）" : ""
        let titleNote = ready.title.isEmpty ? "B 站视频" : ready.title
        statusNote = "已载入：\(titleNote)\(trackNote) · 播放状态与伙伴同步"
    }

    /// 远端播放态 → `WatchSyncMachine` 裁决 → AVPlayer 指令。
    /// <2s 漂移只改播放态，超过才 seek；避免双端来回抖动。
    private func applyRemote(_ state: WatchMediaState) {
        guard isMediaLoaded else {
            statusNote = "对方已开始播放 · 在本机选择同一媒体源即可同步"
            return
        }
        let directive = machine.applyRemote(state)
        isApplyingRemote = true
        defer { isApplyingRemote = false }
        let now = player.currentTime().seconds
        switch directive {
        case .none:
            statusNote = "已与对方同步"
        case .play(let seconds):
            if now.isFinite, abs(now - seconds) > 0.5 {
                seekBoth(to: seconds, exact: false)
            }
            playBoth()
            statusNote = "已跟随对方播放"
        case .pause(let seconds):
            if now.isFinite, abs(now - seconds) > 0.5 {
                seekBoth(to: seconds, exact: false)
            }
            pauseBoth()
            statusNote = "已跟随对方暂停"
        case .seek(let seconds, let playing):
            seekBoth(to: seconds, exact: true)
            if playing { playBoth() } else { pauseBoth() }
            positionSeconds = seconds
            lastRemoteCorrection = Date()
            statusNote = "已按对方进度校正到 " + Self.format(seconds)
        }
    }

    private func handleConnectionLost() {
        guard phase == .ready else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let backoff = ReconnectBackoff()
            var attempt = 1
            while !Task.isCancelled, attempt <= 5 {
                let delay = backoff.delay(attempt: attempt, jitterFraction: 0)
                self.statusNote = "连接中断 · \(Int(delay.rounded())) 秒后第 \(attempt) 次重连…"
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { return }
                do {
                    let token = await self.tokenStore.read().accessToken
                    let ready = try await self.socket.connect(
                        roomURL: self.roomURL ?? "", sessionToken: token, resumeToken: self.resumeToken)
                    self.resumeToken = ready.resumeToken ?? self.resumeToken
                    self.roomConnected = true
                    self.phase = .ready
                    self.statusNote = "已重新连接房间"
                    CompanionNotificationHub.post(
                        .watchStarted(companionName: self.companionName, mediaTitle: self.mediaTitle))
                    return
                } catch {
                    attempt += 1
                }
            }
            if !Task.isCancelled { self.fail("连接中断，自动恢复失败") }
        }
    }

    // MARK: - 播放器观察

    private func startPlayerObservers() {
        removeObservers()
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self,
                      let item = notification.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                self.handleEnded()
            }
        }
        periodicTask?.cancel()
        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.periodicReportInterval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.reportPeriodicState()
            }
        }
        frameCaptureTask?.cancel()
        frameCaptureTask = Task { [weak self] in
            // 首次播放 6 秒后先发一帧 opening 让伙伴看到画面，随后每 25 秒发一次 heartbeat。
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if Task.isCancelled { return }
            if let model = self, model.autoCommentEnabled { model.captureAndSendWatchFrame(trigger: "opening") }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                if Task.isCancelled { return }
                guard let model = self else { return }
                if model.autoCommentEnabled { model.captureAndSendWatchFrame(trigger: "heartbeat") }
            }
        }
    }

    private func tick(_ time: CMTime) {
        guard isMediaLoaded else { return }
        let position = time.seconds
        guard position.isFinite else { return }
        positionSeconds = position
        isPlaying = player.rate != 0
        machine.noteLocal(position: position, playing: isPlaying)
        if let duration = player.currentItem?.duration, duration.seconds.isFinite, duration.seconds > 0 {
            durationSeconds = duration.seconds
        }
        // DASH 独立音轨平滑同步：严禁高频硬 seek 造成声音一卡一卡。
        // 仅在漂移 > 0.65s 且距离上次校时 ≥ 3s 时才温和对齐；小漂移（0.25–0.65s）用微调倍速平滑追齐。
        let nowWall = Date().timeIntervalSince1970
        if let audioPlayer {
            if isPlaying && audioPlayer.timeControlStatus == .paused {
                audioPlayer.play()
            } else if !isPlaying && audioPlayer.rate != 0 {
                audioPlayer.pause()
            }
            if isPlaying && audioPlayer.timeControlStatus == .playing {
                let audioSeconds = audioPlayer.currentTime().seconds
                if audioSeconds.isFinite {
                    let drift = position - audioSeconds
                    if abs(drift) > 0.65, nowWall - lastAudioSeekSyncAt >= 3.0 {
                        lastAudioSeekSyncAt = nowWall
                        audioPlayer.rate = 1.0
                        audioPlayer.seek(
                            to: CMTime(seconds: position, preferredTimescale: 600),
                            toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
                            toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)
                        )
                    } else if abs(drift) > 0.25 {
                        audioPlayer.rate = drift > 0 ? 1.04 : 0.96
                    } else if abs(audioPlayer.rate - 1.0) > 0.001 {
                        audioPlayer.rate = 1.0
                    }
                }
            }
        }
        // 每 10 秒落盘一次 SQLite watch_resume 断点。
        if isPlaying, position > 5, nowWall - lastResumeSavedAt >= 10 {
            lastResumeSavedAt = nowWall
            saveWatchResumeNow()
        }
    }

    /// 播放中每 15s 补报一次（上游 event 为空时归一化为 play，见类型文档）。
    private func reportPeriodicState() {
        guard phase == .ready, isMediaLoaded, player.rate != 0, !isApplyingRemote else { return }
        let state = machine.localState(event: .play, duration: durationSeconds)
        send(.playerState(state: state, event: .play))
    }

    private func handleEnded() {
        guard isMediaLoaded else { return }
        audioPlayer?.pause()
        let state = machine.localState(event: .ended, duration: durationSeconds)
        isPlaying = false
        statusNote = "播放结束"
        send(.playerState(state: state, event: .ended))
    }

    private func removeObservers() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }


    /// 手动「让伙伴看看当前画面」或定时抽帧（后台线程压缩 JPEG，绝不阻塞音视频播放）。
    func captureAndSendWatchFrame(trigger: String = "manual") {
        guard phase == .ready, roomConnected, isMediaLoaded, !hasLeft else { return }
        if trigger != "manual", !isPlaying { return }
        let now = Date().timeIntervalSince1970
        if trigger != "manual", now - lastFrameSentAt < 18 { return }
        guard let output = videoOutput else { return }
        let itemTime = player.currentTime()
        guard itemTime.isValid, itemTime.seconds.isFinite, output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        guard let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else { return }
        lastFrameSentAt = now
        let capturedPos = itemTime.seconds
        let state = WatchMediaState(
            paused: player.rate == 0,
            currentTimeSeconds: capturedPos,
            durationSeconds: durationSeconds,
            title: mediaTitle,
            source: mediaSourceKind,
            playbackRate: player.rate == 0 ? 1 : Double(player.rate)
        )
        Task.detached(priority: .utility) { [weak self] in
            guard let dataURL = Self.encodePixelBufferToJPEGDataURL(pixelBuffer, maxEdge: 640) else { return }
            await MainActor.run {
                guard let self, self.phase == .ready, !self.hasLeft else { return }
                self.send(.watchFrame(imageDataURL: dataURL, trigger: trigger, capturedAt: capturedPos, state: state))
                if trigger == "manual" {
                    self.statusNote = "已把当前画面发给\(self.companionName)…"
                }
            }
        }
    }

    private nonisolated static func encodePixelBufferToJPEGDataURL(_ buffer: CVPixelBuffer, maxEdge: CGFloat) -> String? {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1.0, maxEdge / max(extent.width, extent.height))
        let scaled = scale < 1.0 ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ciImage
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpeg = uiImage.jpegData(compressionQuality: 0.62) else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    private func saveWatchResumeNow() {
        guard isMediaLoaded, positionSeconds > 3, let key = activeResumeKey else { return }
        let urlStr = lastSubmittedBilibiliURL ?? mediaURLString
        guard !urlStr.isEmpty else { return }
        let rec = WatchResumeRecord(
            mediaKey: key,
            url: urlStr,
            title: mediaTitle,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            updatedAt: Date()
        )
        PersistenceTrioSupport.saveWatchResume(rec)
    }

    private func send(_ frame: TogetherClientFrame) {
        guard phase == .ready else { return }
        Task { [weak self] in try? await self?.socket.send(frame) }
    }

    private func fail(_ message: String) {
        removeObservers()
        periodicTask?.cancel()
        periodicTask = nil
        phase = .failed(message)
        errorText = message
        statusNote = message
    }

    // MARK: - 文案

    static func makeRequestID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func message(for error: Error) -> String {
        if let error = error as? TogetherSocket.SocketError {
            switch error {
            case .handshakeTimeout: return "房间连接超时，未收到服务端握手"
            case .handshakeRejected(let reason): return reason.isEmpty ? "房间握手被拒绝" : "房间握手被拒绝：\(reason)"
            case .invalidRoomURL, .invalidOrigin: return "房间地址无效"
            case .notConnected: return "房间连接已断开"
            case .sendFailed(let detail): return "发送失败：\(detail)"
            }
        }
        if let error = error as? WatchTogetherError {
            switch error {
            case .missingRoomURL: return "服务端未返回房间地址"
            }
        }
        if let gw = error as? GatewayError {
            switch gw {
            case .envelope(let f), .httpFailure(_, let f), .uncertain(let f):
                if let msg = f.message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty { return msg }
            case .httpStatus(_, let msg):
                if let msg = msg?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty { return msg }
            default: break
            }
        }
        let presentation = GatewayErrorText.presentation(for: error, context: .status)
        if let detail = presentation.detail, !detail.isEmpty {
            if detail.hasPrefix(presentation.title) { return detail }
            return presentation.title + "：" + detail
        }
        return presentation.title
    }
}

/// AVAudioPlayer 启动可能同步等待系统音频设备；所有播放器操作均在此 actor 内。
private actor CommentaryPlayback {
    func play(_ data: Data, started: @MainActor @Sendable () -> Void) async {
        guard !Task.isCancelled, let clip = try? AVAudioPlayer(data: data), !Task.isCancelled else { return }
        defer { clip.stop() }
        guard clip.play(), !Task.isCancelled else { return }
        await started()
        while !Task.isCancelled && clip.isPlaying {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
    }
}

/// 一起看本地错误（不来自网关）。
enum WatchTogetherError: Error, Equatable {
    case missingRoomURL
}
