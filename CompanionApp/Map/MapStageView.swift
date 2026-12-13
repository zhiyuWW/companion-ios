import SwiftUI
import WebKit
import CompanionKit

/// 地图主舞台页（M12a）：WKWebView 宿主 + 加载/失败/离线态 + 重试 + 桥事件提示。
struct MapStageView: View {
    @State private var model: MapStageModel
    @State private var showingMapLinkageSheet = false
    @State private var mapURLDraft = ""
    @State private var mapTokenDraft = ""
    @State private var mapLinkageError: String?
    @Environment(\.dismiss) private var dismiss

    /// P1：常用地点仓储（nil = 本机库不可用，面板走降级说明）。
    private let savedPlacesRepository: (any SavedPlaceRepository)?
    /// true = 直接作为底部「地图」分栏常驻；false = 全屏弹窗展示（显示左上角「离开」）。
    private let embeddedInTab: Bool
    private let onExitToHome: (@MainActor () -> Void)?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        savedPlacesRepository: (any SavedPlaceRepository)? = nil,
        embeddedInTab: Bool = false,
        onExitToHome: (@MainActor () -> Void)? = nil
    ) {
        _model = State(initialValue: MapStageModel(config: config, tokenStore: tokenStore))
        self.savedPlacesRepository = savedPlacesRepository
        self.embeddedInTab = embeddedInTab
        self.onExitToHome = onExitToHome
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ZStack(alignment: .top) {
                if model.selectedView == .indoor {
                    // M12c：室内 2D 走原生画布，数据来自 bootstrap/state 的 indoor_spaces。
                    IndoorFloorplanView(
                        spaces: model.indoorSpaces,
                        isLoading: model.indoorDataState == .loading
                    )
                } else if let webView = model.webView {
                    MapWebViewHost(webView: webView)
                        .ignoresSafeArea(edges: .bottom)
                }

                switch model.phase {
                case .idle, .priming, .loading:
                    loadingOverlay
                case .failed(let message, let offline):
                    failureView(message, offline: offline)
                case .loaded:
                    EmptyView()
                }

                if let note = model.lastBridgeNote {
                    bridgeNoteBanner(note)
                }
            }
            .navigationTitle("地图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embeddedInTab {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("离开") {
                            model.leave()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .principal) {
                    viewModePicker
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            openMapLinkageSheet()
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .accessibilityLabel("配置陪伴地图联动")
                        Button {
                            Task {
                                HapticEngine.shared.performMapStyle("light")
                                let msg = await LocationShareController.shared.requestImmediateLocationSync()
                                await model.loadStageSync()
                                model.showTransientToast(msg)
                            }
                        } label: {
                            Image(systemName: "location.fill")
                        }
                        .accessibilityLabel("立即更新我的位置")
                    }
                }
            }
        }
        .task { await model.start() }
        .onChange(of: model.shouldDismiss) { _, shouldDismiss in
            guard shouldDismiss else { return }
            if embeddedInTab {
                onExitToHome?()
            } else {
                dismiss()
            }
        }
        .sheet(item: $model.activeSheet) { sheet in
            sheetContent(sheet)
        }
        .sheet(isPresented: $showingMapLinkageSheet) {
            mapLinkageSheet
        }
    }

    /// 顶部三段「地图 | 场景 | 室内」（Android UnifiedLocationHeaderBar 的 iOS 对应物；
    /// 点击走 native→web __MC_SWITCH_VIEW__，证据 MapStageScreen.kt:329-343）。
    private var viewModePicker: some View {
        Picker("视图模式", selection: Binding(
            get: { model.selectedView },
            set: { model.selectView($0) }
        )) {
            ForEach(MapViewName.allCases, id: \.self) { view in
                Text(Self.segmentLabel(for: view)).tag(view)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 200)
        .accessibilityLabel("地图视图切换")
    }

    /// Android MapTopSegment 标签（MapStageViewModel.kt:64-70）。
    private static func segmentLabel(for view: MapViewName) -> String {
        switch view {
        case .map: return "地图"
        case .scene: return "场景"
        case .indoor: return "室内"
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: MapSheet) -> some View {
        switch sheet {
        case .subPanel(let target):
            MapSubPanelView(target: target, model: model, savedPlacesRepository: savedPlacesRepository)
        case .quickChat(let context):
            MapQuickChatView(context: context, model: model)
        case .postcard(let share):
            MapPostcardShareView(share: share)
        }
    }

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(model.statusNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("首次进入需预置地图会话 Cookie，随后由网页渲染三维地图。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func failureView(_ message: String, offline: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            Text(offline ? "网络不可用" : "地图打不开")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button {
                    Task { await model.retry() }
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    openMapLinkageSheet()
                } label: {
                    Label("配置陪伴地图联动", systemImage: "map")
                }
                .buttonStyle(.bordered)
            }
            // A2：与首页/游戏大厅同一份「先在电脑端启动插件」分步引导（本页无重新配对入口，故不出按钮）。
            UnconnectedGuidanceView()
                .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func openMapLinkageSheet() {
        mapURLDraft = model.currentMapStandaloneURLString
        mapLinkageError = nil
        showingMapLinkageSheet = true
        Task {
            mapTokenDraft = await model.readMapStandaloneToken() ?? ""
        }
    }

    private var mapLinkageSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如 http://192.168.x.x:18768 或 https://map.example.com", text: $mapURLDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("陪伴地图令牌（可选，仅存 Keychain）", text: $mapTokenDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("陪伴地图独立联动")
                } footer: {
                    Text("留空地址则回退主网关 /map 挂载模式。若使用本机统一 frp 反代（Scripts/companion-frp-proxy.py），主网关 HTTPS 地址已自动挂载 /map，此处留空即可。")
                }

                if let mapLinkageError {
                    Section {
                        Text(mapLinkageError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("陪伴地图联动")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showingMapLinkageSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存并加载") {
                        Task {
                            do {
                                try await model.saveMapLinkage(baseURLString: mapURLDraft, token: mapTokenDraft)
                                showingMapLinkageSheet = false
                            } catch let err as GatewayConfig.InvalidBaseURLError {
                                mapLinkageError = err.reason
                            } catch {
                                mapLinkageError = error.localizedDescription
                            }
                        }
                    }
                }
            }
        }
    }

    private func bridgeNoteBanner(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                Text(note)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            Text("页面请求了原生能力；已实现的走原生，未实现的如实登记在提示文案里。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// WKWebView 宿主（生命周期与加载状态由 MapStageModel 维护）。
private struct MapWebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
