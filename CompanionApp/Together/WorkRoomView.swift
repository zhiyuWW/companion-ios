import AVFoundation
import AVKit
import PhotosUI
import SwiftUI
import CompanionKit

/// 「与你」旗舰原生陪伴页面（独立 iOS 设计 · FaceTime × iMessage × Liquid Glass）：
/// - 统一整合：实时语音通话 + 文字聊天 + iMessage 风格「+」菜单（相册照片/视频、一起看）+
///   「我来帮你实现AGI」实时电脑操作画面回传（严格门控：仅她调用 CUA 且你在「与你」展开控件时推流，收起即停推）；
/// - 顶部可折叠玻璃舞台在「电脑画面」与「一起看」间共用同一优雅控件，收起后缩入顶栏微光胶囊，随时一键复开。
struct WorkRoomView: View {
    @State private var model: WorkRoomModel
    @State private var pulse = false
    @State private var showingPhotoPicker = false
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var showingTouchPortraitPicker = false
    @State private var pickedTouchPortraitItem: PhotosPickerItem?
    @State private var showingFullWatchPlayer = false
    @State private var showingFullCUAPreview = false
    @State private var showingTouchGenSheet = false
    @State private var touchGenScene = ""
    @State private var touchGenOutfit = ""
    @State private var touchGenMood = ""
    @State private var showingCustomGestureSheet = false
    @State private var customGestureTitle = ""
    @State private var customGesturePrompt = ""
    @State private var showingSingingSheet = false
    @State private var touchRipplePoint: CGPoint?
    @State private var touchRippleActive = false
    @State private var screenTouchPulse = 0
    @State private var lastScreenTouchAt: TimeInterval = 0
    @FocusState private var isInputFocused: Bool
    @FocusState private var isWatchInputFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        launchMode: WithYouLaunchMode = .standard
    ) {
        _model = State(initialValue: WorkRoomModel(
            config: config,
            tokenStore: tokenStore,
            launchMode: launchMode
        ))
    }

    var body: some View {
        ZStack {
            ambientBackdrop

            VStack(spacing: 0) {
                topBar

                if model.phase == .connected && model.isStageExpanded && model.stageMode != .none {
                    liveStageCard
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .top)),
                                removal: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.92, anchor: .top))
                            )
                        )
                } else if model.phase == .connected,
                          let desktopText = desktopCompactHint,
                          !model.hasMinimizedStagePill {
                    desktopHintPill(desktopText)
                        .padding(.top, 6)
                }

                switch model.phase {
                case .creatingRoom, .connecting:
                    connectingStage
                case .failed(let message):
                    failureStage(message)
                case .connected:
                    connectedStage
                }
            }

            if model.isCameraEnabled {
                cameraPiPOverlay
            }
        }
        .preferredColorScheme(.dark)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    let now = Date().timeIntervalSinceReferenceDate
                    if now - lastScreenTouchAt > 0.25 {
                        lastScreenTouchAt = now
                        screenTouchPulse &+= 1
                    }
                }
        )
        .task { await model.start() }
        .task {
            while !Task.isCancelled {
                model.syncAudioPlaybackState()
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        .onDisappear {
            Task { await model.leave() }
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $pickedPhotoItem,
            matching: .any(of: [.images, .videos]),
            photoLibrary: .shared()
        )
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            pickedPhotoItem = nil
            Task { await model.handlePickedPhotoItem(newItem) }
        }
        .photosPicker(
            isPresented: $showingTouchPortraitPicker,
            selection: $pickedTouchPortraitItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: pickedTouchPortraitItem) { _, newItem in
            guard let newItem else { return }
            pickedTouchPortraitItem = nil
            Task { await model.uploadTouchPortrait(from: newItem) }
        }
        .onChange(of: model.isWatchLinkInputActive) { _, active in
            if active {
                isInputFocused = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    isWatchInputFocused = true
                }
            } else {
                isWatchInputFocused = false
            }
        }
        .fullScreenCover(isPresented: $showingFullWatchPlayer) {
            ZStack(alignment: .topTrailing) {
                WithYouFullScreenPlayerView(player: model.watchPlayer)
                    .ignoresSafeArea()
                Button {
                    showingFullWatchPlayer = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .padding(.top, 54)
                .padding(.trailing, 18)
                .accessibilityLabel("退出全屏播放")
            }
        }
        .fullScreenCover(isPresented: $showingFullCUAPreview) {
            cuaFullScreenSheet
        }
        .sheet(isPresented: $showingTouchGenSheet) {
            touchPortraitGeneratorSheet
        }
        .sheet(isPresented: $showingCustomGestureSheet) {
            customTouchGestureSheet
        }
        .sheet(isPresented: $showingSingingSheet) {
            singingLibrarySheet
        }
    }

    private var desktopCompactHint: String? {
        if let app = model.desktopAppName, !app.isEmpty { return "电脑端：\(app)" }
        if let summary = model.desktopSummary, !summary.isEmpty { return summary }
        return nil
    }

    // MARK: - 沉浸氛围背景

    private var ambientBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.09, blue: 0.15),
                    Color(red: 0.11, green: 0.13, blue: 0.21),
                    Color(red: 0.05, green: 0.06, blue: 0.10),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            let motion = PowerMotionController.shared
            let orbColor: Color = {
                if model.stageMode == .touchCompanion && model.isStageExpanded { return .pink }
                if model.stageMode == .watchTogether && model.isStageExpanded { return .indigo }
                if model.isCUAActive { return .teal }
                return Color(red: 0.04, green: 0.52, blue: 1.0)
            }()
            Circle()
                .fill(orbColor.opacity(model.isVoiceActive ? 0.24 : 0.14))
                .frame(width: 320, height: 320)
                .blur(radius: 82)
                .scaleEffect(motion.state.shouldAnimateAmbient && pulse ? 1.12 : 0.96)
                .offset(y: -130)
                .animation(
                    motion.state.shouldAnimateAmbient
                        ? .easeInOut(duration: 3.4).repeatForever(autoreverses: true)
                        : .default,
                    value: pulse
                )
                .onAppear {
                    if motion.state.shouldAnimateAmbient { pulse = true }
                }
        }
    }

    // MARK: - 顶栏（含可复开微光胶囊）

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticEngine.shared.performMapStyle("light")
                Task {
                    await model.leave()
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            }
            .accessibilityLabel("退出与你")

            Spacer(minLength: 6)

            VStack(spacing: 2) {
                Text(model.companionName)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.phase == .connected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(model.phase == .connected ? "与你 · \(model.formattedDuration)" : model.statusText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 8) {
                if model.phase == .connected && model.hasMinimizedStagePill {
                    Button {
                        HapticEngine.shared.performMapStyle("light")
                        model.reopenStage()
                    } label: {
                        let pillTint: Color = model.stageMode == .touchCompanion
                            ? .pink
                            : (model.stageMode == .watchTogether ? .indigo : .teal)
                        let pillIcon: String = model.stageMode == .touchCompanion
                            ? "hand.raised.fingers.spread.fill"
                            : (model.stageMode == .watchTogether ? "play.tv.fill" : "macbook")
                        HStack(spacing: 5) {
                            Image(systemName: pillIcon)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(pillTint)
                            Text(model.minimizedPillTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(pillTint.opacity(0.55), lineWidth: 0.9))
                    }
                    .buttonStyle(CompanionSpringPressStyle())
                    .accessibilityLabel("展开实时舞台")
                }

                // 「我会牵起你的手」右上角互动入口：仅在检测到该 CEP 插件已安装时出现；未安装则完全隐藏
                if model.phase == .connected && model.isTouchPluginAvailable {
                    let touchActive = (model.stageMode == .touchCompanion && model.isStageExpanded)
                    Button {
                        model.toggleTouchCompanionStage()
                    } label: {
                        Image(systemName: touchActive ? "hand.raised.fingers.spread.fill" : "hand.raised.fingers.spread")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(touchActive ? .white : Color.pink.opacity(0.92))
                            .frame(width: 38, height: 38)
                            .background {
                                if touchActive {
                                    Circle().fill(
                                        LinearGradient(
                                            colors: [Color.pink, Color.purple.opacity(0.85)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                } else {
                                    Circle().fill(.ultraThinMaterial)
                                }
                            }
                            .overlay(
                                Circle().strokeBorder(
                                    touchActive ? Color.white.opacity(0.45) : Color.pink.opacity(0.45),
                                    lineWidth: 0.8
                                )
                            )
                            .shadow(color: touchActive ? Color.pink.opacity(0.42) : .clear, radius: 10, y: 3)
                    }
                    .buttonStyle(CompanionSpringPressStyle())
                    .accessibilityLabel(touchActive ? "收起牵手互动" : "开启牵手互动")
                    .accessibilityIdentifier("withyou-touch-companion-btn")
                } else if !(model.phase == .connected && model.hasMinimizedStagePill) {
                    Button {
                        HapticEngine.shared.performMapStyle("light")
                        Task { await model.refreshDesktopContext() }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 38, height: 38)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
                    }
                    .disabled(model.phase != .connected)
                    .accessibilityLabel("同步当前状态")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func desktopHintPill(_ text: String) -> some View {
        Button {
            HapticEngine.shared.performMapStyle("light")
            Task { await model.refreshDesktopContext() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "macbook")
                    .font(.caption2)
                    .foregroundStyle(Color.teal)
                Text(text)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    // MARK: - 统一可隐藏实时舞台（电脑操作画面 & 一起看共用）

    private var liveStageCard: some View {
        VStack(spacing: 0) {
            liveStageHeader
            if model.stageMode == .touchCompanion {
                touchStageContent
            } else if model.stageMode == .watchTogether {
                watchStageContent
            } else {
                cuaStageContent
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    model.stageMode == .touchCompanion ? Color.pink.opacity(0.35) : Color.white.opacity(0.2),
                    lineWidth: 0.85
                )
        )
        .shadow(color: Color.black.opacity(0.34), radius: 20, y: 10)
    }

    private var liveStageHeader: some View {
        HStack(spacing: 8) {
            if model.stageMode == .touchCompanion {
                Image(systemName: "hand.raised.fingers.spread.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.pink)
                Text("我会牵起你的手")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !model.touchLastMood.isEmpty {
                    Text(model.touchLastMood)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.pink)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.pink.opacity(0.18), in: Capsule())
                        .lineLimit(1)
                }
            } else if model.stageMode == .watchTogether {
                Image(systemName: "play.tv.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.indigo)
                Text(model.watchTitle.isEmpty ? "一起看" : model.watchTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !model.watchQualityLabel.isEmpty {
                    Text(model.watchQualityLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
            } else {
                Circle()
                    .fill(model.isCUAActive ? Color.teal : Color.white.opacity(0.4))
                    .frame(width: 7, height: 7)
                    .scaleEffect(model.isCUAActive && pulse ? 1.25 : 0.85)
                Text(model.cuaAppName.isEmpty ? "电脑实时画面" : "电脑 · \(model.cuaAppName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // 当「一起看」与「电脑操作」同时存在时，提供丝滑切换胶囊
            if (model.watchHasMedia || model.watchIsResolving) && (model.isCUAActive || model.cuaFrameImage != nil) {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    let next: LiveStageMode = (model.stageMode == .watchTogether) ? .cuaScreen : .watchTogether
                    model.reopenStage(preferred: next)
                } label: {
                    Text(model.stageMode == .watchTogether ? "切电脑" : "切影片")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                HapticEngine.shared.performMapStyle("light")
                model.hideStage()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                    Text("收起")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起实时画面")

            if model.stageMode == .watchTogether {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    Task { await model.exitWatchTogether() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出一起看")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - 舞台分支 0：「我会牵起你的手」全尺寸互动形象

    private var touchStageContent: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.45)

                    if let portrait = model.touchPortraitImage {
                        let imgAspect = max(0.1, portrait.size.width / max(1.0, portrait.size.height))
                        let boxAspect = max(0.1, geo.size.width / max(1.0, geo.size.height))
                        let fittedSize: CGSize = imgAspect > boxAspect
                            ? CGSize(width: geo.size.width, height: geo.size.width / imgAspect)
                            : CGSize(width: geo.size.height * imgAspect, height: geo.size.height)
                        let originX = (geo.size.width - fittedSize.width) * 0.5
                        let originY = (geo.size.height - fittedSize.height) * 0.5

                        // 完整显示形象原比例（零裁剪、零变形），手势严格绑定在真实画面尺寸上保证触点精准
                        Image(uiImage: portrait)
                            .resizable()
                            .scaledToFit()
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .contentShape(Rectangle())
                            .gesture(
                                SpatialTapGesture()
                                    .onEnded { value in
                                        triggerTouch(at: value.location, in: fittedSize, overrideGesture: nil)
                                    }
                            )
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 24)
                                    .onEnded { value in
                                        let mid = CGPoint(
                                            x: (value.startLocation.x + value.location.x) / 2.0,
                                            y: (value.startLocation.y + value.location.y) / 2.0
                                        )
                                        triggerTouch(at: mid, in: fittedSize, overrideGesture: .stroke)
                                    }
                            )
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.45)
                                    .onEnded { _ in
                                        let center = CGPoint(x: fittedSize.width * 0.5, y: fittedSize.height * 0.58)
                                        triggerTouch(at: center, in: fittedSize, overrideGesture: .longPress)
                                    }
                            )

                        // 触点涟漪反馈动效（按画面原点偏移对齐）
                        if let pt = touchRipplePoint {
                            ZStack {
                                Circle()
                                    .stroke(Color.pink.opacity(touchRippleActive ? 0.0 : 0.92), lineWidth: 2.5)
                                    .frame(width: touchRippleActive ? 74 : 22, height: touchRippleActive ? 74 : 22)
                                Circle()
                                    .fill(Color.pink.opacity(touchRippleActive ? 0.0 : 0.36))
                                    .frame(width: touchRippleActive ? 46 : 12, height: touchRippleActive ? 46 : 12)
                            }
                            .position(x: originX + pt.x, y: originY + pt.y)
                            .allowsHitTesting(false)
                        }

                        // 仅右上角菜单按钮响应点击，其余浮层全部透传触碰事件
                        VStack {
                            HStack {
                                if model.touchIsBusy {
                                    HStack(spacing: 6) {
                                        ProgressView().tint(.white).controlSize(.mini)
                                        Text(model.touchBusyReason.isEmpty ? "正在回应…" : model.touchBusyReason)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.55), in: Capsule())
                                    .allowsHitTesting(false)
                                }
                                Spacer(minLength: 0)
                                Menu {
                                    Button {
                                        showingTouchPortraitPicker = true
                                    } label: {
                                        Label("从相册上传形象", systemImage: "photo.badge.plus")
                                    }
                                    Button {
                                        showingTouchGenSheet = true
                                    } label: {
                                        Label("重新生成基础形象", systemImage: "wand.and.stars")
                                    }
                                    Button {
                                        Task { await model.resetTouchToBasePortrait() }
                                    } label: {
                                        Label("回到基础形象", systemImage: "arrow.counterclockwise")
                                    }
                                    Divider()
                                    Toggle(isOn: $model.touchInteractionImageSync) {
                                        Label("交互同步神态反馈", systemImage: "hand.tap.fill")
                                    }
                                    Toggle(isOn: $model.touchAutoDialogueSync) {
                                        Label("对话同步神态反馈", systemImage: "sparkles")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                        .background(.black.opacity(0.45), in: Circle())
                                }
                                .accessibilityLabel("互动形象选项")
                            }
                            .padding(10)
                            Spacer(minLength: 0)
                        }

                        // 底部玻璃态回应气泡：完全透传触碰判定（allowsHitTesting(false)），不遮挡任何互动区域
                        if !model.touchLastBodyPart.isEmpty || !model.touchLastReply.isEmpty || model.touchErrorText != nil {
                            VStack {
                                Spacer(minLength: 0)
                                VStack(alignment: .leading, spacing: 4) {
                                    if let err = model.touchErrorText {
                                        Text(err)
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    } else {
                                        if !model.touchLastBodyPart.isEmpty {
                                            Text("触碰 · \(model.touchLastBodyPart)")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.pink.opacity(0.95))
                                        }
                                        if !model.touchLastReply.isEmpty {
                                            Text(model.touchLastReply)
                                                .font(.caption)
                                                .foregroundStyle(.white)
                                                .lineLimit(3)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.black.opacity(0.54), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .padding(.horizontal, 10)
                                .padding(.bottom, 10)
                            }
                            .allowsHitTesting(false)
                        }
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "hand.raised.fingers.spread.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.pink)
                            Text("生成专属真实陪伴形象")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("借陪伴插件生图生成与她一致的真实形象，即可轻触、牵手并感受振感与语音反馈。")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                            if let err = model.touchErrorText {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 20)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    Task { await model.generateTouchBasePortrait() }
                                } label: {
                                    if model.touchIsBusy {
                                        ProgressView().tint(.white).controlSize(.small)
                                    } else {
                                        Label("一键生成形象", systemImage: "sparkles")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.pink)
                                .disabled(model.touchIsBusy)

                                Button("相册上传") {
                                    showingTouchPortraitPicker = true
                                }
                                .buttonStyle(.bordered)
                                .tint(.white)
                                .disabled(model.touchIsBusy)

                                Button("自定义场景") {
                                    showingTouchGenSheet = true
                                }
                                .buttonStyle(.bordered)
                                .tint(.white)
                                .disabled(model.touchIsBusy)
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: model.touchHasPortrait ? 390 : 250)
            .clipped()

            // 底部多手势快捷条（内置手势 + 用户自定义交互方式 + 新增入口）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TouchGestureKind.allCases) { gesture in
                        let selected = (model.touchSelectedCustomGestureID == nil && model.touchSelectedGesture == gesture)
                        Button {
                            HapticEngine.shared.performMapStyle("light")
                            model.touchSelectedCustomGestureID = nil
                            model.touchSelectedGesture = gesture
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: gesture.symbolName)
                                    .font(.caption2.weight(.semibold))
                                Text(gesture.title)
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(selected ? .white : .white.opacity(0.78))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.pink : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(CompanionSpringPressStyle())
                    }

                    ForEach(model.touchCustomGestures) { custom in
                        let selected = (model.touchSelectedCustomGestureID == custom.id)
                        Button {
                            HapticEngine.shared.performMapStyle("light")
                            model.touchSelectedCustomGestureID = custom.id
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.caption2.weight(.semibold))
                                Text(custom.title)
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(selected ? .white : .white.opacity(0.85))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.purple : Color.white.opacity(0.12),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(CompanionSpringPressStyle())
                    }

                    Button {
                        HapticEngine.shared.performMapStyle("light")
                        customGestureTitle = ""
                        customGesturePrompt = ""
                        showingCustomGestureSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.bold))
                            Text("自定义")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
                    }
                    .buttonStyle(CompanionSpringPressStyle())
                    .accessibilityLabel("新增自定义交互方式")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func triggerTouch(at location: CGPoint, in size: CGSize, overrideGesture: TouchGestureKind?) {
        guard size.width > 1, size.height > 1 else { return }
        let nx = Double(min(max(location.x / size.width, 0), 1))
        let ny = Double(min(max(location.y / size.height, 0), 1))
        touchRipplePoint = location
        touchRippleActive = false
        withAnimation(.easeOut(duration: 0.65)) {
            touchRippleActive = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(680))
            touchRipplePoint = nil
        }
        Task {
            await model.performTouchInteraction(x: nx, y: ny, gesture: overrideGesture)
        }
    }

    private var touchPortraitGeneratorSheet: some View {
        NavigationStack {
            Form {
                Section("自定义陪伴形象场景") {
                    TextField("场景与光线（如：午后窗边咖啡桌）", text: $touchGenScene)
                    TextField("穿搭与氛围（如：米白针织开衫）", text: $touchGenOutfit)
                    TextField("神态与情绪（如：温柔含笑看着你）", text: $touchGenMood)
                }
                Section {
                    Button {
                        let s = touchGenScene
                        let o = touchGenOutfit
                        let m = touchGenMood
                        showingTouchGenSheet = false
                        Task { await model.generateTouchBasePortrait(scene: s, outfit: o, mood: m) }
                    } label: {
                        Label("调用陪伴插件生成真实形象", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                } footer: {
                    Text("将通过 CEP v2 协议复用陪伴插件自有的生图后端与角色身份参考图，不侵入陪伴插件。")
                }
            }
            .navigationTitle("生成陪伴形象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingTouchGenSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var customTouchGestureSheet: some View {
        NavigationStack {
            Form {
                Section("自定义交互方式") {
                    TextField("交互名称（如：递花、靠肩、递热可可）", text: $customGestureTitle)
                    TextField("对应生图/改图反应提示词（中英文均可）", text: $customGesturePrompt, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    Button {
                        let t = customGestureTitle
                        let p = customGesturePrompt
                        showingCustomGestureSheet = false
                        Task { await model.saveTouchCustomGesture(title: t, promptHint: p) }
                    } label: {
                        Label("保存并使用该交互方式", systemImage: "sparkles")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .disabled(customGestureTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || customGesturePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text("保存后会同步到电脑端插件，点击画面中任意部位时将结合部位识别结果与该提示词生成形象变化。")
                }
            }
            .navigationTitle("新增自定义交互")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingCustomGestureSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var singingLibrarySheet: some View {
        NavigationStack {
            List {
                if let playing = model.playingSongTitle {
                    Section("正在播放") {
                        HStack {
                            Label(playing, systemImage: "waveform")
                                .foregroundStyle(.pink)
                            Spacer()
                            Button("停止") {
                                model.stopSingingSong()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                Section("她的翻唱曲库") {
                    if model.isLoadingSingingSongs {
                        ProgressView("正在同步曲库…")
                    } else if model.singingSongs.isEmpty {
                        Text("还没有已录好的翻唱作品，可以在聊天里直接对她说「帮我唱一首……」")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.singingSongs) { song in
                            Button {
                                showingSingingSheet = false
                                Task { await model.playSingingSong(song) }
                            } label: {
                                HStack {
                                    Image(systemName: "music.note")
                                        .foregroundStyle(.pink)
                                    Text(song.title)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "play.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("我生来一副好嗓音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingSingingSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 舞台分支 A：CUA 实时电脑操作画面

    private var cuaStageContent: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.55)
                if model.cuaPrivacyMasked {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .font(.title2)
                            .foregroundStyle(.teal)
                        Text(model.cuaPrivacyReason ?? "当前窗口已受隐私保护")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.86))
                    }
                    .padding(16)
                } else if let frame = model.cuaFrameImage {
                    Image(uiImage: frame)
                        .resizable()
                        .scaledToFit()
                        .transition(.opacity.animation(.easeInOut(duration: 0.18)))
                        .onTapGesture { showingFullCUAPreview = true }
                        .overlay(alignment: .topTrailing) {
                            Button {
                                showingFullCUAPreview = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                    .background(.black.opacity(0.45), in: Circle())
                            }
                            .padding(8)
                            .accessibilityLabel("全屏查看电脑画面")
                        }
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(.teal)
                        Text(model.cuaActionLabel.isEmpty ? "等待她传回电脑画面…" : model.cuaActionLabel)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 196)
            .clipped()

            HStack(spacing: 8) {
                Text(model.cuaActionLabel.isEmpty ? (model.isCUAActive ? "正在操作电脑…" : "操作已结束") : model.cuaActionLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Spacer()
                if model.cuaSessionBytes > 0 {
                    Text(model.formattedCUATraffic)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.5))
                }
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    Task { await model.pullLatestCUAFrame(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新电脑画面")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private var cuaFullScreenSheet: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let frame = model.cuaFrameImage {
                Image(uiImage: frame)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(alignment: .trailing, spacing: 8) {
                Button {
                    showingFullCUAPreview = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                if !model.cuaActionLabel.isEmpty {
                    Text(model.cuaActionLabel)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(.top, 54)
            .padding(.trailing, 18)
        }
    }

    // MARK: - 舞台分支 B：一起看（Apple TV 极简内嵌播控）

    private var watchStageContent: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if model.watchHasMedia {
                    WithYouInlinePlayerLayerView(player: model.watchPlayer)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                showingFullWatchPlayer = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                    .background(.black.opacity(0.5), in: Circle())
                            }
                            .padding(8)
                            .accessibilityLabel("全屏观看")
                        }
                } else if model.watchIsResolving {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(.indigo)
                        Text(model.watchStatusText ?? "正在解析视频…")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "play.tv")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.5))
                        Text(model.watchStatusText ?? "粘贴片源链接即可一起看")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 196)
            .clipped()

            if model.watchHasMedia {
                VStack(spacing: 6) {
                    if model.watchDuration > 0 {
                        HStack(spacing: 8) {
                            Text(WorkRoomModel.formatClock(model.watchCurrentTime))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.7))
                            Slider(
                                value: Binding(
                                    get: { min(model.watchCurrentTime, model.watchDuration) },
                                    set: { model.seekWatch(to: $0) }
                                ),
                                in: 0...max(1, model.watchDuration)
                            )
                            .tint(.indigo)
                            Text(WorkRoomModel.formatClock(model.watchDuration))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }

                    HStack(spacing: 14) {
                        Button { model.skipWatch(by: -15) } label: {
                            Image(systemName: "gobackward.15")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("后退 15 秒")

                        Button {
                            HapticEngine.shared.performMapStyle("light")
                            model.toggleWatchPlayPause()
                        } label: {
                            Image(systemName: model.watchIsPlaying ? "pause.fill" : "play.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.indigo.opacity(0.9), in: Circle())
                        }
                        .accessibilityLabel(model.watchIsPlaying ? "暂停" : "播放")

                        Button { model.skipWatch(by: 15) } label: {
                            Image(systemName: "goforward.15")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("前进 15 秒")

                        Spacer()

                        Button {
                            HapticEngine.shared.performMapStyle("light")
                            model.shareCurrentWatchMoment()
                        } label: {
                            Label("分享此刻", systemImage: "sparkles")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Toggle("自动随看随聊", isOn: $model.watchAutoCommentEnabled)
                            Toggle("伙伴语音播报", isOn: $model.watchTTSEnabled)
                            Toggle("她说话时轻降音量", isOn: $model.watchDuckAudio)
                            Divider()
                            Button("换一个视频", systemImage: "link") {
                                model.activateWatchLinkInput()
                            }
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.12), in: Circle())
                        }
                        .accessibilityLabel("观影偏好")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    // MARK: - 连接 / 失败 / 对话主舞台

    private var connectingStage: some View {
        VStack(spacing: 16) {
            Spacer()
            avatarHalo
            ProgressView()
                .tint(.white)
            Text(model.statusText)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
            Spacer()
        }
        .padding(24)
    }

    private func failureStage(_ message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 38))
                .foregroundStyle(.orange)
            Text("暂时连不上")
                .font(.headline)
                .foregroundStyle(.white)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("重新连接") {
                Task { await model.retry() }
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Capsule())
            Spacer()
        }
        .padding(24)
    }

    private var connectedStage: some View {
        VStack(spacing: 0) {
            // 固定在屏幕上方的头像与有机流体点阵区：绝不随聊天记录增多而被挤出屏幕
            if !model.isStageExpanded {
                WithYouTechAvatarView(
                    avatarBaseURLString: model.avatarBaseURLString,
                    state: model.avatarState,
                    compact: !model.messages.isEmpty,
                    audioLevelProvider: { model.currentLiveAudioLevel() },
                    screenTouchPulse: screenTouchPulse
                )
                .padding(.top, model.messages.isEmpty ? 28 : 4)
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }

            Text(model.avatarStatusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 4)
                .contentTransition(.numericText())
                .animation(PowerMotionController.shared.interactiveSpring, value: model.avatarStatusText)

            if model.messages.isEmpty {
                Spacer(minLength: 14)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 11) {
                            ForEach(model.messages) { msg in
                                messageBubble(msg)
                                    .id(msg.id)
                                    .transition(.asymmetric(
                                        insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
                                        removal: .opacity
                                    ))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .onAppear {
                        if let last = model.messages.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                    .onChange(of: model.messages.count) { _, _ in
                        if let last = model.messages.last {
                            withAnimation(PowerMotionController.shared.interactiveSpring) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            if let err = model.errorText ?? model.cameraNotice, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
            }

            bottomDock
        }
    }

    private func messageBubble(_ msg: WorkRoomModel.BubbleMessage) -> some View {
        HStack {
            if msg.isUser { Spacer(minLength: 48) }
            VStack(alignment: msg.isUser ? .trailing : .leading, spacing: 6) {
                if let thumb = msg.thumbnail {
                    ZStack(alignment: .bottomLeading) {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: 200, maxHeight: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        if let badge = msg.mediaBadge {
                            Label(badge, systemImage: "play.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.6), in: Capsule())
                                .padding(6)
                        }
                    }
                }
                if !msg.text.isEmpty {
                    Text(msg.text)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            msg.isUser
                                ? AnyShapeStyle(Color.accentColor.opacity(0.92))
                                : AnyShapeStyle(.ultraThinMaterial),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                }
            }
            if !msg.isUser { Spacer(minLength: 48) }
        }
    }

    private var avatarHalo: some View {
        WithYouTechAvatarView(
            avatarBaseURLString: model.avatarBaseURLString,
            state: model.avatarState,
            compact: false
        )
    }

    // MARK: - 底部 iMessage 风格输入坞（含「+」菜单 & 一起看形态切换）

    private var bottomDock: some View {
        VStack(spacing: 12) {
            if let attachment = model.pendingAttachment {
                pendingAttachmentStrip(attachment)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if model.isLoadingAttachment {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("正在准备照片/视频…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.78))
                    Spacer()
                }
                .padding(.horizontal, 6)
            }

            if model.isWatchLinkInputActive {
                watchLinkComposerBar
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.96).combined(with: .opacity),
                        removal: .opacity
                    ))
            } else {
                chatComposerBar
                    .transition(.opacity)
            }

            // 紧凑 FaceTime 声画控键栏
            HStack(spacing: 22) {
                dockButton(
                    icon: model.isVoiceActive ? "mic.fill" : "mic.slash.fill",
                    label: model.isVoiceActive ? "语音开" : "开麦",
                    active: model.isVoiceActive,
                    activeTint: .green
                ) {
                    Task { await model.toggleVoice() }
                }

                dockButton(
                    icon: model.isSpeakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    label: model.isSpeakerOn ? "扬声器" : "听筒",
                    active: model.isSpeakerOn,
                    activeTint: .white
                ) {
                    model.toggleSpeaker()
                }

                dockButton(
                    icon: model.isCameraEnabled ? "video.fill" : "video.slash.fill",
                    label: model.isCameraEnabled ? "相机开" : "相机",
                    active: model.isCameraEnabled,
                    activeTint: .accentColor
                ) {
                    Task { await model.toggleCamera() }
                }

                dockButton(
                    icon: "phone.down.fill",
                    label: "离开",
                    active: true,
                    activeTint: .red
                ) {
                    Task {
                        await model.leave()
                        dismiss()
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.42)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
        .animation(PowerMotionController.shared.interactiveSpring, value: model.isWatchLinkInputActive)
        .animation(PowerMotionController.shared.snappySpring, value: model.pendingAttachment != nil)
        .animation(PowerMotionController.shared.interactiveSpring, value: model.messages.count)
    }

    private var chatComposerBar: some View {
        HStack(spacing: 9) {
            plusActionMenu

            TextField("和\(model.companionName)说点什么…", text: $model.draftText, axis: .vertical)
                .lineLimit(1...3)
                .focused($isInputFocused)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
                )

            let canSend = !model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.pendingAttachment != nil
            Button {
                HapticEngine.shared.performMapStyle("light")
                isInputFocused = false
                Task { await model.sendDraftMessage() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(canSend ? Color.accentColor : Color.white.opacity(0.18), in: Circle())
            }
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    /// 一起看专属形态输入栏（Apple TV 影院静谧蓝紫玻璃形态，零红/粉警告色，避免误解为报错）。
    private var watchLinkComposerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "play.tv.fill")
                        .font(.caption2.weight(.semibold))
                    Text("一起看")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.indigo.opacity(0.85), in: Capsule())

                Text(model.isVideoWatchResolverAvailable ? "支持 B站短链、整条分享文案、抖音或直链" : "粘贴可播放的视频直链")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.cancelWatchLinkInput()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出一起看输入")
            }
            .padding(.horizontal, 4)

            HStack(spacing: 8) {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.pasteClipboardToWatchLink()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.14), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                }
                .accessibilityLabel("粘贴剪贴板链接")

                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.indigo.opacity(0.95))
                    TextField("粘贴视频链接或分享文案…", text: $model.watchLinkDraft)
                        .focused($isWatchInputFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit {
                            Task { await model.submitWatchLink() }
                        }
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
                )

                let canGo = !model.watchLinkDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    HapticEngine.shared.performMapStyle("medium")
                    Task { await model.submitWatchLink() }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(canGo ? Color.indigo : Color.white.opacity(0.18), in: Circle())
                }
                .disabled(!canGo)
                .accessibilityLabel("开始一起看")
            }
        }
        .padding(10)
        .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.indigo.opacity(0.32), lineWidth: 0.8)
        )
    }

    /// iMessage 风格左侧「+」菜单按钮：相册（照片/视频）、一起看、电脑画面。
    private var plusActionMenu: some View {
        Menu {
            Button {
                HapticEngine.shared.performMapStyle("light")
                showingPhotoPicker = true
            } label: {
                Label("相册（照片 / 视频）", systemImage: "photo.on.rectangle.angled")
            }

            if model.isWatchTogetherAvailable {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.activateWatchLinkInput()
                } label: {
                    Label(
                        model.isVideoWatchResolverAvailable ? "一起看（B站 / 抖音 / 直链）" : "一起看（视频直链）",
                        systemImage: "play.tv.fill"
                    )
                }
            }

            if model.isSingingPluginAvailable {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    showingSingingSheet = true
                    Task { await model.loadSingingSongs() }
                } label: {
                    Label("听她唱歌（翻唱曲库）", systemImage: "music.mic")
                }
            }

            if model.isPCCompanionAvailable && (model.isCUAActive || model.cuaFrameImage != nil) {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    model.reopenStage(preferred: .cuaScreen)
                } label: {
                    Label("查看电脑实时画面", systemImage: "macbook.and.iphone")
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.title3.weight(.medium))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.7))
        }
        .accessibilityLabel("更多互动：相册与一起看")
    }

    private func pendingAttachmentStrip(_ item: WorkRoomModel.PendingAttachment) -> some View {
        HStack(spacing: 10) {
            Image(uiImage: item.thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Text("直接发送，或附一句话给她")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer()
            Button {
                model.clearPendingAttachment()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除附件")
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func dockButton(
        icon: String,
        label: String,
        active: Bool,
        activeTint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            HapticEngine.shared.performMapStyle("light")
            action()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(active && activeTint == .white ? Color.black : Color.white)
                    .frame(width: 48, height: 48)
                    .background(
                        active ? AnyShapeStyle(activeTint) : AnyShapeStyle(.ultraThinMaterial),
                        in: Circle()
                    )
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .buttonStyle(CompanionSpringPressStyle())
    }

    // MARK: - 摄像头画中画

    private var cameraPiPOverlay: some View {
        VStack {
            HStack {
                Spacer()
                ZStack(alignment: .bottomTrailing) {
                    WithYouCameraPreview(session: model.cameraPreviewSession)
                        .frame(width: 96, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)

                    Button {
                        HapticEngine.shared.performMapStyle("light")
                        model.flipCamera()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .padding(6)
                    .accessibilityLabel("切换前后摄像头")
                }
                .padding(.top, 64)
                .padding(.trailing, 16)
            }
            Spacer()
        }
    }
}

/// 纯净无冗余控件的内嵌 AVPlayerLayer 渲染层（用于「与你」统一可隐藏舞台里的一起看）。
private struct WithYouInlinePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// 全屏播放页包装（支持横屏/画中画/手势）。
private struct WithYouFullScreenPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}

/// 原生相机实时预览包装。
private struct WithYouCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
