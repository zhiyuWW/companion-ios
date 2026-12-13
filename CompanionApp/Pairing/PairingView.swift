import SwiftUI
import CompanionKit

/// 配对页：网关地址 + 配对码 → GatewayClient.pair；成功写 Keychain 并由根视图切首页。
///
/// 视觉口径见 docs/03-design-system.md：卡片圆角 22、内边距 18、最小字号 12pt；
/// DesignSystem token 层尚未落地（P2），本页用系统语义色占位，不出现 hex 字面量。
struct PairingView: View {
    @State private var model: PairingModel
    @State private var showingTroubleshooting = false
    @State private var discovery = LanDiscoveryModel()
    /// UGC 治理（Guideline 1.2）：条款同意前置 —— 未同意不进入配对主流程。
    @State private var moderation = ModerationStore.shared
    @State private var showingGuidelines = false
    @State private var showingQRScanner = false
    private let router: AppRouter?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        router: AppRouter? = nil,
        onPaired: @escaping @MainActor () -> Void
    ) {
        _model = State(initialValue: PairingModel(config: config, tokenStore: tokenStore, onPaired: onPaired))
        self.router = router
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("输入网关地址与配对码。配对成功后，令牌只写入本机 Keychain，不上传、不写日志。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                guidelinesCard

                quickSetupCard

                field(title: "网关地址") {
                    TextField("http://127.0.0.1:6322", text: $model.addressText)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(model.isWorking)
                        .accessibilityLabel("网关地址")
                }

                field(title: "配对码") {
                    SecureField("服务端提供的主配对令牌", text: $model.codeText)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(model.isWorking)
                        .submitLabel(.go)
                        .onSubmit { Task { await model.submit() } }
                        .accessibilityLabel("配对码")
                }

                // M31 局域网自动发现（上游 PairingScreen.kt:572-684 的同一张卡）
                lanDiscoveryCard

                if let infoMessage = model.infoMessage {
                    Text(infoMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("pairing-lan-filled")
                }

                Button {
                    Task { await model.submit() }
                } label: {
                    HStack(spacing: 8) {
                        if model.isWorking {
                            ProgressView().controlSize(.small)
                        }
                        Text(model.isWorking ? "正在配对…" : "配对")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canSubmit || !moderation.hasAcceptedGuidelines)

                if case .working(let text) = model.phase {
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if case .failure(let presentation) = model.phase {
                    failureCard(presentation)
                }

                Button {
                    showingTroubleshooting = true
                } label: {
                    Label(PairingTroubleshooting.entryTitle, systemImage: "questionmark.circle")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("pairing-troubleshooting")

                Text("地址默认指向本机网关；服务端未注册 /pair 时会提示「该端点未在服务端启用」，不会被说成网络错误。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(20)
        }
        .navigationTitle("配对网关")
        .task {
            discovery.start()
            if let pending = router?.pendingSetupLink {
                router?.pendingSetupLink = nil
                model.applyPayload(pending)
            }
            // UGC 治理（Guideline 1.2）：首次进入先要求同意社区准则；未同意不进入配对主流程。
            if !moderation.hasAcceptedGuidelines { showingGuidelines = true }
        }
        .onChange(of: router?.pendingSetupLink) { _, payload in
            guard let payload else { return }
            router?.pendingSetupLink = nil
            model.applyPayload(payload)
        }
        .onDisappear { discovery.stop() }
        .sheet(isPresented: $showingTroubleshooting) {
            PairingTroubleshootingSheet()
        }
        .sheet(isPresented: $showingGuidelines) {
            CommunityGuidelinesSheet()
        }
        .sheet(isPresented: $showingQRScanner) {
            PairingQRScannerView { scanned in
                model.applySetupLink(scanned)
            }
        }
    }

    /// 首次配对快捷入口：扫电脑端二维码或粘贴 companion://setup 链接，一次填好局域网 + 远程 HTTPS + 配对码。
    private var quickSetupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("快速配置（推荐）", systemImage: "qrcode.viewfinder")
                .font(.subheadline.weight(.semibold))
            Text("支持直接扫描「陪伴小屋」生成的配对二维码（companion://pair），或粘贴统一反代的一键配置链接（companion://setup），自动填入局域网与远程 HTTPS 线路。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    showingQRScanner = true
                } label: {
                    Label("扫二维码", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isWorking)

                Button {
                    if let paste = UIPasteboard.general.string {
                        model.applySetupLink(paste)
                    } else {
                        model.applySetupLink("")
                    }
                } label: {
                    Label("粘贴配置链接", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.isWorking)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 同一 Wi-Fi 自动发现卡片：标题/刷新/搜索中/未发现/结果列表/填入。
    /// 文案全部来自 Kit `LanDiscoveryCopy`（逐字对齐上游 PairingScreen.kt:591-677）。
    private var lanDiscoveryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(LanDiscoveryCopy.cardTitle, systemImage: "wifi")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Button(LanDiscoveryCopy.refresh) { discovery.refresh() }
                    .font(.footnote)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("pairing-lan-refresh")
            }

            if discovery.state.gateways.isEmpty {
                HStack(spacing: 10) {
                    if discovery.state.showsSearching {
                        ProgressView().controlSize(.small)
                    }
                    Text(discovery.state.showsSearching ? LanDiscoveryCopy.searching : LanDiscoveryCopy.notFound)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(discovery.state.gateways, id: \.self) { gateway in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(gateway.serviceName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(gateway.baseURLString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button(LanDiscoveryCopy.fill) {
                            model.fillFromDiscoveredGateway(gateway)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("pairing-lan-fill")
                    }
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    /// UGC 治理（Guideline 1.2）：条款同意前置卡片 —— 未同意时配对按钮禁用。
    private var guidelinesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(CommunityGuidelines.title, systemImage: "doc.text.magnifyingglass")
                .font(.subheadline.weight(.semibold))
            if moderation.hasAcceptedGuidelines {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("\(CommunityGuidelines.acceptedNote)（版本 \(moderation.acceptedGuidelinesVersion ?? CommunityGuidelines.version)）")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(CommunityGuidelines.acknowledgement)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text(CommunityGuidelines.acceptanceRequiredNote)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Text(CommunityGuidelines.items.first ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    showingGuidelines = true
                } label: {
                    Label(CommunityGuidelines.acceptanceTitle, systemImage: "checkmark.shield")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("pairing-guidelines-accept")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private func field<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func failureCard(_ presentation: GatewayErrorPresentation) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(presentation.title)
                    .font(.callout.weight(.semibold))
                if let detail = presentation.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}

/// A16 配对排障清单（M28）：静态 6 条，逐字取自 PairingTroubleshootingSheet.kt:48-61。
/// 上游没有按错误类型过滤、也没有复制/跳转动作，这里照实不发明。
struct PairingTroubleshootingSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(PairingTroubleshooting.headerTitle)
                        .font(.headline)
                    ForEach(PairingTroubleshooting.steps) { step in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(step.index)")
                                .font(.caption.weight(.bold))
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor.opacity(0.16), in: Circle())
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(step.title).font(.subheadline.weight(.semibold))
                                Text(step.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(18)
            }
            .navigationTitle("配对排查")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(PairingTroubleshooting.closeTitle) { dismiss() }
                }
            }
        }
    }
}

/// 社区准则与内容规范 sheet（UGC 条款同意前置，Guideline 1.2）：逐条列准则，
/// 同意后只在本机记录版本并关闭；不虚构「已提交给平台」，边界统一写「本机处理，未接入服务端审核」。
struct CommunityGuidelinesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var moderation = ModerationStore.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(CommunityGuidelines.title)
                        .font(.title3.weight(.semibold))
                    ForEach(Array(CommunityGuidelines.items.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption.weight(.bold))
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor.opacity(0.16), in: Circle())
                                .foregroundStyle(Color.accentColor)
                            Text(item)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text(CommunityGuidelines.acknowledgement)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        moderation.acceptGuidelines()
                        dismiss()
                    } label: {
                        Text(CommunityGuidelines.acceptanceTitle)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("guidelines-agree")
                }
                .padding(20)
            }
            .navigationTitle(CommunityGuidelines.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后") { dismiss() }
                }
            }
        }
    }
}

