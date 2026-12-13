import SwiftUI
import CompanionKit
import AVFoundation

/// 一起看页（独立 iOS 设计语言 · Apple TV / HIG 美学）：
/// - 顶部紧凑状态栏 + 16:9 沉浸播放面；
/// - 纯净传输控制条（进度条 + -15s / 播放暂停 / +15s），绝不混塞无关按钮；
/// - 独立「一起聊」互动卡片（iMessage 风格气泡 + 清晰的「分享当前画面」动作按钮 + 底部输入框）；
/// - iOS 原生分组开关列表承载「自动随看随聊 / 伙伴语音播报 / 说话时轻降片声」，清晰、克制、零困惑。
struct WatchTogetherView: View {
    @State private var model: WatchTogetherModel
    @State private var sourceText = ""
    @State private var scrubTarget: Double = 0
    @State private var isScrubbing = false
    @State private var pip = WatchPictureInPictureController()
    @State private var isFullscreen = false
    @State private var showingSettingsSheet = false
    @State private var showingSourceSheet = false
    @State private var snapshotFeedback: String?
    @Environment(\.dismiss) private var dismiss

    init(config: GatewayConfig, tokenStore: any TokenStore) {
        _model = State(initialValue: WatchTogetherModel(config: config, tokenStore: tokenStore))
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    playerCard
                    if model.isMediaLoaded {
                        transportCard
                    }
                    commentsCard
                    sourceCard
                    if let error = model.errorText, !error.isEmpty {
                        errorCard(error)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(model.mediaTitle.isEmpty ? "一起看" : model.mediaTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("离开") {
                        Task {
                            await model.leave()
                            dismiss()
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if WatchFullscreenPolicy.isEntryAvailable(mediaLoaded: model.isMediaLoaded) {
                        Button {
                            isFullscreen = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                        .accessibilityLabel(WatchFullscreenPolicy.enterAccessibilityLabel)
                        .accessibilityIdentifier("watch-fullscreen-button")
                    }
                    Button {
                        pip.toggle()
                    } label: {
                        Image(systemName: "pip.enter")
                    }
                    .accessibilityLabel(WatchPictureInPicturePolicy.accessibilityLabel)
                    .accessibilityIdentifier("watch-pip-button")
                    .disabled(!pip.eligibility.isEligible)

                    Button {
                        HapticEngine.shared.performMapStyle("light")
                        showingSettingsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("观影陪伴偏好")
                    .accessibilityIdentifier("watch-preferences-button")
                }
            }
        }
        .sheet(isPresented: $showingSettingsSheet) {
            preferencesSheet
        }
        .fullScreenCover(isPresented: $isFullscreen) {
            fullscreenPlayer
        }
        .task { await model.start() }
        .onDisappear {
            pip.stopIfNeeded()
            Task { await model.leave() }
        }
        .onChange(of: model.positionSeconds) { _, newValue in
            if !isScrubbing { scrubTarget = newValue }
        }
    }

    // MARK: - 全屏播放

    private var fullscreenPlayer: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: model.player, pip: pip, bindsPictureInPicture: false)
                .ignoresSafeArea()
            Button {
                isFullscreen = false
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.subheadline.weight(.semibold))
                    Text(WatchFullscreenPolicy.exitTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(16)
            .accessibilityLabel(WatchFullscreenPolicy.exitAccessibilityLabel)
            .accessibilityIdentifier("watch-exit-fullscreen-button")
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    // MARK: - 播放面与状态行

    private var playerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isMediaLoaded {
                ZStack(alignment: .topTrailing) {
                    PlayerSurface(player: model.player, pip: pip)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
                        .accessibilityLabel("一起看播放画面")

                    if !model.qualityLabel.isEmpty {
                        Text(model.qualityLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(10)
                            .accessibilityIdentifier("watch-quality-label")
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                    Text("选一部片，和\(model.companionName)一起看")
                        .font(.headline)
                    Text("支持直接粘贴 B 站、抖音分享文案或视频链接，播放进度与评论实时同步。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 210)
                .companionGlassCard(cornerRadius: 24, padding: 16)
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(model.statusNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("watch-sync-status")
                Spacer()
                if case .failed = model.phase {
                    Button("重连") {
                        Task { await model.retry() }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var statusDotColor: Color {
        switch model.phase {
        case .ready: return .green
        case .failed: return .orange
        default: return .secondary
        }
    }

    // MARK: - Apple TV 风格纯净播放控制器

    private var transportCard: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Slider(
                    value: $scrubTarget,
                    in: 0...max(model.durationSeconds, 1),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing { model.seek(to: scrubTarget) }
                    }
                )
                .tint(.accentColor)

                HStack {
                    Text(WatchTogetherModel.format(model.positionSeconds))
                    Spacer()
                    Text(model.durationSeconds > 0 ? WatchTogetherModel.format(model.durationSeconds) : "--:--")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 36) {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.skip(by: -15)
                } label: {
                    Image(systemName: "gobackward.15")
                        .font(.title2.weight(.medium))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(CompanionSpringPressStyle())
                .foregroundStyle(.primary)
                .accessibilityLabel("快退 15 秒")

                Button {
                    HapticEngine.shared.performMapStyle("medium")
                    model.togglePlayback()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                        .background(Color.accentColor, in: Circle())
                        .shadow(color: Color.accentColor.opacity(0.32), radius: 10, x: 0, y: 4)
                }
                .buttonStyle(CompanionSpringPressStyle())
                .accessibilityLabel(model.isPlaying ? "暂停" : "播放")

                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.skip(by: 15)
                } label: {
                    Image(systemName: "goforward.15")
                        .font(.title2.weight(.medium))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(CompanionSpringPressStyle())
                .foregroundStyle(.primary)
                .accessibilityLabel("快进 15 秒")
            }
            .frame(maxWidth: .infinity)
        }
        .companionGlassCard(cornerRadius: 24, padding: 18)
    }

    // MARK: - 观影陪伴互动卡（iMessage 气泡 + 清晰的「分享当前画面」动作）

    private var commentsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Label("一起聊", systemImage: "bubble.left.and.bubble.right.fill")
                    .font(.headline)
                Spacer()
                if model.isMediaLoaded {
                    Button {
                        HapticEngine.shared.performMapStyle("light")
                        model.captureAndSendWatchFrame(trigger: "manual")
                        snapshotFeedback = "已截此刻画面发给\(model.companionName)"
                        Task {
                            try? await Task.sleep(for: .seconds(2.5))
                            snapshotFeedback = nil
                        }
                    } label: {
                        Label("分享此刻画面", systemImage: "camera.viewfinder")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .clipShape(Capsule())
                    .accessibilityHint("截取当前视频这一帧发给伙伴，让她针对眼前画面开口点评")
                }
            }

            if let snapshotFeedback {
                Text(snapshotFeedback)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .transition(.opacity)
            }

            if model.comments.isEmpty {
                Text(model.isMediaLoaded
                     ? "播放中\(model.companionName)会适时聊几句；看到有意思的画面也可以点右上角「分享此刻画面」让她马上看。"
                     : "载入视频后，你和\(model.companionName)的随看随聊会出现在这里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 10) {
                    ForEach(model.comments.suffix(12)) { comment in
                        HStack {
                            if comment.mine { Spacer(minLength: 36) }
                            VStack(alignment: comment.mine ? .trailing : .leading, spacing: 3) {
                                if !comment.mine {
                                    Text(model.companionName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                Text(verbatim: comment.text)
                                    .font(.subheadline)
                                    .foregroundStyle(comment.mine ? Color.white : Color.primary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 9)
                                    .background(
                                        comment.mine ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 17, style: .continuous)
                                    )
                            }
                            if !comment.mine { Spacer(minLength: 36) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("和\(model.companionName)聊聊这段…", text: $model.draftComment, axis: .vertical)
                    .lineLimit(1...3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    Task { await model.submitComment() }
                } label: {
                    Image(systemName: model.sendingComment ? "ellipsis" : "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(
                            model.canSendComment ? Color.accentColor : Color.secondary.opacity(0.35),
                            in: Circle()
                        )
                }
                .disabled(!model.canSendComment)
                .accessibilityLabel("发送观影点评")
            }

            if let error = model.commentError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .companionGlassCard(cornerRadius: 24, padding: 18)
    }

    // MARK: - 观影陪伴偏好 Sheet（纯正 iOS Form 开关列表）

    private var preferencesSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $model.autoCommentEnabled) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("自动随看随聊")
                                Text("播放时定时向\(model.companionName)同步画面并自然开口")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.purple)
                        }
                    }

                    Toggle(isOn: $model.watchTTSEnabled) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("伙伴语音播报")
                                Text("点评时同时用她的声音念给你听")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "waveform")
                                .foregroundStyle(.blue)
                        }
                    }

                    Toggle(isOn: $model.duckAudio) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("说话时轻降影片音量")
                                Text("仅压低本机影片声，不改系统总音量")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "speaker.wave.1")
                                .foregroundStyle(.teal)
                        }
                    }
                } header: {
                    Text("观影陪伴")
                }
            }
            .navigationTitle("观影偏好")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showingSettingsSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 媒体源输入

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("切换片源", systemImage: "link")
                .font(.headline)
            HStack(spacing: 8) {
                TextField("粘贴 B 站 / 抖音分享文案、BV 号或直链", text: $sourceText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.loadMedia(urlString: sourceText)
                } label: {
                    if model.isResolvingMedia {
                        ProgressView()
                            .tint(.white)
                            .frame(width: 44, height: 38)
                    } else {
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 38)
                    }
                }
                .background(
                    (model.isResolvingMedia || sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    ? Color.secondary.opacity(0.35) : Color.accentColor,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .disabled(model.isResolvingMedia || sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("解析并载入视频")
            }

            if !model.recentMedia.isEmpty {
                Divider()
                HStack {
                    Text("最近看过")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空") { model.clearRecentMedia() }
                        .font(.caption)
                }
                ForEach(model.recentMedia, id: \.url) { entry in
                    Button {
                        sourceText = entry.url
                        model.loadRecentMedia(entry)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(entry.title)
                                .font(.footnote)
                                .lineLimit(1)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .companionGlassCard(cornerRadius: 24, padding: 18)
    }

    private func errorCard(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
            .companionGlassCard(cornerRadius: 18, padding: 14)
    }
}

/// AVPlayerLayer 宿主：自定义控制条依赖本视图，避免系统控件绕过同步事件。
private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let pip: WatchPictureInPictureController
    var bindsPictureInPicture: Bool = true

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.attach(player: player)
        if bindsPictureInPicture {
            pip.bind(playerLayer: view.playerLayer)
        }
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {}
}

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    func attach(player: AVPlayer) {
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        backgroundColor = .black
    }
}

/// 共读等页面复用的玻璃卡片外观。
struct TogetherCard: ViewModifier {
    func body(content: Content) -> some View {
        content.companionGlassCard(cornerRadius: 22, padding: 18)
    }
}
