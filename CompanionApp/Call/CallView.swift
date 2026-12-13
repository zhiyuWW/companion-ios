import AVFoundation
import SwiftUI
import CompanionKit

/// 通话页（全屏）：拨号 / 接通 / 挂断 / 静音 / 扬声器 / 计时 / 字幕。
///
/// 视觉沿用现有页面口径（系统语义色 + 圆角 22 卡片），不新增设计 token。
/// 进入方式：首页「语音通话」→ fullScreenCover；结束/失败后点「返回」回原页面。
struct CallView: View {
    @State private var model: CallModel
    @Environment(\.dismiss) private var dismiss
    /// UGC 治理（Guideline 1.2）：举报记录 + 本机屏蔽名单的 App 级装配点。
    @State private var moderation = ModerationStore.shared
    @State private var showingReportDialog = false
    @State private var showingBlockDialog = false
    /// 举报/屏蔽的即时回执（只陈述本机结果，不声称服务端处理）。
    @State private var receipt: String?

    init(model: CallModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(.systemBackground), Color(.secondarySystemBackground)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 28) {
                Spacer(minLength: 40)
                avatar
                VStack(spacing: 8) {
                    Text(model.companionName)
                        .font(.title2.weight(.semibold))
                    Text(statusText)
                        .font(.callout)
                        .foregroundStyle(statusColor)
                        .accessibilityIdentifier("call-status")
                    if let liveStatus = model.serverStatusText, !liveStatus.isEmpty, case .connected = model.phase {
                        Text(liveStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let err = model.errorText, !err.isEmpty, case .connected = model.phase {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    // 过滤点：本机屏蔽该用户后，不再显示其字幕（不是服务端封禁）。
                    if !model.caption.isEmpty && !moderation.isBlocked(name: model.companionName) {
                        Text(model.caption)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 32)
                    }
                    if moderation.isBlocked(name: model.companionName) {
                        Text("已屏蔽该用户：本机不再显示其字幕与本地通知（不是服务端封禁）。")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    if let receipt {
                        Text(receipt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }
                Spacer()

                if model.phase.isTerminal || model.phase == .idle {
                    Button("返回") {
                        model.dismiss()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    controls
                }
                Spacer(minLength: 40)
            }
            .padding(24)

            if model.isCameraEnabled {
                VStack {
                    HStack {
                        Spacer()
                        ZStack(alignment: .bottomLeading) {
                            CallCameraPreviewSurface(session: model.cameraPreviewSession)
                                .frame(width: 112, height: 152)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                                )
                                .shadow(radius: 6)
                            Text(model.useFrontCamera ? "前置画面" : "后置画面")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.55), in: Capsule())
                                .padding(6)
                        }
                    }
                    Spacer()
                }
                .padding(.top, 18)
                .padding(.trailing, 18)
                .allowsHitTesting(false)
            }
        }
        .task { await model.start() }
        .interactiveDismissDisabled(!(model.phase.isTerminal || model.phase == .idle))
        // 举报入口（系统 confirmationDialog，不自造导航）；只落本机记录。
        .confirmationDialog(
            "举报此内容",
            isPresented: $showingReportDialog,
            titleVisibility: .visible
        ) {
            ForEach(ContentReportReason.allCases, id: \.self) { reason in
                Button(reason.title) { submitReport(reason) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(ContentReport.boundaryNote)
        }
        // 屏蔽入口：本机屏蔽名单，明确不是服务端封禁。
        .confirmationDialog(
            "屏蔽该用户？",
            isPresented: $showingBlockDialog,
            titleVisibility: .visible
        ) {
            Button("屏蔽（本机生效）", role: .destructive) {
                moderation.block(name: model.companionName)
                receipt = "已在本机屏蔽该用户：不再显示其字幕与本地通知（不是服务端封禁）"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(BlockList.boundaryNote)
        }
    }

    /// UGC 治理入口行：举报此内容 / 屏蔽该用户（已屏蔽时给「取消屏蔽」出口）。
    private var safetyRow: some View {
        HStack(spacing: 20) {
            Button("举报此内容") { showingReportDialog = true }
                .accessibilityIdentifier("call-report")
            if moderation.isBlocked(name: model.companionName) {
                Button("取消屏蔽") {
                    moderation.unblock(name: model.companionName)
                    receipt = "已取消屏蔽（本机）"
                }
                .accessibilityIdentifier("call-unblock")
            } else {
                Button("屏蔽该用户") { showingBlockDialog = true }
                    .accessibilityIdentifier("call-block")
            }
        }
        .font(.caption)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    // MARK: - 本机偏好（说话模式 / 播报语种）

    /// 说话模式 + 播报语种：只影响本机交互与本地 TTS，不发请求、不改服务端设置。
    private var speechPreferences: some View {
        VStack(spacing: 8) {
            Picker(
                "说话模式",
                selection: Binding(
                    get: { model.callPreferences.talkMode },
                    set: { model.setTalkMode($0) }
                )
            ) {
                ForEach(CallTalkMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("call-talk-mode")
            HStack(spacing: 8) {
                Text("播报语种")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu(model.callPreferences.speechLanguage.title) {
                    ForEach(CallSpeechLanguage.allCases, id: \.self) { language in
                        Button(language.title) { model.setSpeechLanguage(language) }
                    }
                }
                .font(.caption)
                .accessibilityIdentifier("call-speech-language")
            }
            Text(model.callPreferences.talkMode.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(CallPreferences.boundaryNote)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }

    /// 对讲模式专用：按住才上行麦克风音频（松开即停，仅本机）。
    private var pushToTalkButton: some View {
        Text(model.isPushToTalkPressed ? "正在说话…" : "按住说话")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(model.isPushToTalkPressed ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                model.isPushToTalkPressed ? Color.accentColor : Color(.tertiarySystemFill),
                in: Capsule()
            )
            .contentShape(Capsule())
            .onLongPressGesture(
                minimumDuration: 0,
                maximumDistance: .infinity,
                pressing: { pressing in
                    if pressing {
                        model.beginPushToTalk()
                    } else {
                        model.endPushToTalk()
                    }
                },
                perform: {}
            )
            .accessibilityLabel("按住说话")
            .accessibilityHint("对讲模式：按住时麦克风才上行")
    }

    /// 写入本机举报记录（幂等）；回执只写「本机记录、未接入服务端审核」。
    private func submitReport(_ reason: ContentReportReason) {
        guard let report = ContentReport(
            targetKind: .call,
            targetLabel: model.companionName,
            reason: reason
        ) else {
            receipt = "无法记录举报：对象为空"
            return
        }
        switch moderation.recordReport(report) {
        case .appended:
            receipt = ContentReport.receiptText
        case .duplicate:
            receipt = "这条举报已在本机记录过（未接入服务端审核）"
        }
    }

    private var avatar: some View {
        ZStack {
            Circle()
                .fill(Color.accentColor.opacity(model.phase == .connected ? 0.22 : 0.12))
                .frame(width: 132, height: 132)
            Text(String(model.companionName.prefix(1)))
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        }
        .accessibilityLabel("正在与\(model.companionName)通话")
    }

    private var controls: some View {
        VStack(spacing: 20) {
            HStack(spacing: 28) {
                controlButton(
                    title: model.isMuted ? "已静音" : "麦克风",
                    systemImage: model.isMuted ? "mic.slash.fill" : "mic.fill",
                    active: !model.isMuted
                ) {
                    model.toggleMute()
                }
                controlButton(
                    title: "扬声器",
                    systemImage: model.isSpeakerOn ? "speaker.wave.3.fill" : "speaker.fill",
                    active: model.isSpeakerOn
                ) {
                    model.toggleSpeaker()
                }
                controlButton(
                    title: model.isCameraEnabled ? "画面开" : "摄像头",
                    systemImage: model.isCameraEnabled ? "video.fill" : "video.slash.fill",
                    active: model.isCameraEnabled
                ) {
                    Task { await model.toggleCamera() }
                }
                if model.isCameraEnabled {
                    controlButton(
                        title: model.useFrontCamera ? "前置" : "后置",
                        systemImage: "arrow.triangle.2.circlepath.camera",
                        active: false
                    ) {
                        model.flipCamera()
                    }
                }
            }
            if let notice = model.cameraNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
            speechPreferences
            if model.callPreferences.talkMode == .pushToTalk {
                pushToTalkButton
            }
            Button(model.isLocalTTSEnabled ? "本地语音兜底：开" : "本地语音兜底：关") {
                model.toggleLocalTTS()
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            safetyRow
            Button {
                Task { await model.hangUp() }
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(Color.red, in: Circle())
            }
            .accessibilityLabel("挂断")
        }
    }

    private func controlButton(
        title: String,
        systemImage: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 24))
                    .frame(width: 64, height: 64)
                    .background(
                        active ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                        in: Circle()
                    )
                Text(title)
                    .font(.caption)
            }
        }
        .buttonStyle(.plain)
    }

    private var statusText: String {
        switch model.phase {
        case .idle, .dialing:
            return "正在呼叫…"
        case .connecting:
            return "正在接通房间…"
        case .connected:
            return Self.formatDuration(model.elapsedSeconds)
        case .reconnecting(let attempt, _):
            return "连接中断 · 第 \(attempt) 次重连…"
        case .ended(let reason):
            return reason == .remote ? "对方已挂断" : "通话已结束"
        case .failed(let message):
            return message
        }
    }

    private var statusColor: Color {
        switch model.phase {
        case .ended, .failed: return .secondary
        case .reconnecting: return .orange
        default: return .secondary
        }
    }

    private static func formatDuration(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// 通话实时摄像头预览视图（挂载共享 AVCaptureSession，前后置切换实时生效）。
struct CallCameraPreviewSurface: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewLayerHostView {
        let view = PreviewLayerHostView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewLayerHostView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    final class PreviewLayerHostView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
