import SwiftUI
import PhotosUI
import CompanionKit

/// M9 设置页：复刻 Android `tab_settings`（4 张可折叠分区卡，视觉口径见 docs/03-design-system.md）。
///
/// 真做：CONNECTION（配对状态/诊断/退出配对/地图偏好）、APPEARANCE（主题模式/强调色板/触觉/
/// 头像壁纸/桌面图标/位置共享入口）、LIFE_HEALTH（健康只读摘要 + 投递开关 + 逐项真实状态）、
/// PRIVACY_ABOUT（隐私说明/诊断/清缓存/版本）。
/// LIFE_HEALTH 每项按本机真实状态标注：能用的写「只读/可设置」，缺端点的写清缺哪个端点，
/// 平台做不到的写「平台不支持」——不用「暂未接入」四个字糊过去（ADR-0004 §4 第 6 条）。
struct SettingsView: View {
    let model: SettingsModel
    var onSignedOut: @MainActor () -> Void
    /// M46：设置内搜索的条目级跳转复用 M43 顶层路由（切首页 Tab 打开功能页/快捷面板），不新增导航框架。
    let router: AppRouter

    @Environment(\.colorScheme) private var colorScheme
    /// M13b 主题偏好（设置页内的入口 + 全页强调色注入）。
    @State private var themeSettings = ThemeSettingsModel()

    @State private var expanded: Set<String> = [SettingsCategory.connection.rawValue]
    @State private var showingDiagnostics = false
    @State private var showingPrivacy = false
    @State private var showingRemoteSheet = false
    @State private var remoteURLDraft = ""
    @State private var preferRemoteDraft = false
    @State private var remoteErrorText: String?
    @State private var showingMapLinkageSheet = false
    @State private var mapURLDraft = ""
    @State private var mapTokenDraft = ""
    @State private var mapErrorText: String?
    @State private var showingSignOutConfirmation = false
    @State private var showingResetConfirmation = false
    @State private var showingCacheManager = false
    /// M15b：搜索结果定位后的高亮行（1.2s 后自动清除，对齐 Android 1260ms 呼吸高亮）。
    @State private var highlightedItemID: String?
    @State private var focusTask: Task<Void, Never>?
    /// M46：搜索结果要 push 的设置内二级页（健康数据等）；沿用 RootView 的 NavigationStack。
    @State private var pushedSubpage: SettingsSubpage?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    searchField
                    if model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ForEach(SettingsCategory.allCases, id: \.rawValue) { category in
                            categoryCard(category)
                        }
                        footer
                    } else {
                        searchResultsSection
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .onChange(of: model.pendingFocus) { _, focus in
                guard let focus else { return }
                locate(focus, proxy: proxy)
            }
        }
        .background(Color(.systemGroupedBackground))
        .tint(PowerMotionController.shared.appleAccent(isDark: colorScheme == .dark))
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .task { if model.diagnostics == nil { await model.refresh() } }
        .sheet(isPresented: $showingDiagnostics) { diagnosticsSheet }
        .sheet(isPresented: $showingPrivacy) { privacySheet }
        .sheet(isPresented: $showingRemoteSheet) { remoteRouteSheet }
        .sheet(isPresented: $showingMapLinkageSheet) { mapLinkageSheet }
        .sheet(isPresented: $showingCacheManager) { cacheManagerSheet }
        .navigationDestination(item: $pushedSubpage) { subpageView($0) }
        .sensoryFeedback(.selection, trigger: model.toastCount)
        .alert("退出配对？", isPresented: $showingSignOutConfirmation) {
            Button("取消", role: .cancel) {}
            Button("退出配对", role: .destructive) {
                Task { await model.signOut(onSignedOut: onSignedOut) }
            }
        } message: {
            Text("将断开与小屋的连接并清除本机会话令牌。电脑端的小屋数据不受影响，再次连接需要重新输入配对码。")
        }
        .alert("清理临时缓存并恢复默认外观？", isPresented: $showingResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                model.clearCacheAndResetAppearance()
            }
        } message: {
            Text("将恢复默认主题色板与外观设置，并清理图片缓存/临时目录。\n\n小屋连接和加密登录信息会被完整保留，无需重新配对。")
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
        .onOpenURL { model.handleDeepLink($0) }
    }

    // MARK: - 头部 / 尾部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("小屋设置")
                .font(.title2.weight(.semibold))
            Text("配对、外观与隐私都在这里；改动立即生效。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 2)
    }

    private var remoteRouteSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://companion.example.com", text: $remoteURLDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Toggle("优先使用远程 HTTPS 线路", isOn: $preferRemoteDraft)
                        .disabled(remoteURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("远程公网地址（frp / 反向代理）")
                } footer: {
                    Text("遵守 iOS ATS 规范：公网远程入口必须使用 https://，令牌仅走 Keychain 与安全请求头。建议配合电脑端 Scripts/companion-frp-proxy.py + SakuraFrp 统一暴露 6322 主网关与 18768 陪伴地图。")
                }
                if let remoteErrorText {
                    Section {
                        Text(remoteErrorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("远程安全连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showingRemoteSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        do {
                            try model.saveRemoteRoute(urlString: remoteURLDraft, preferRemote: preferRemoteDraft)
                            showingRemoteSheet = false
                            Task { await model.refresh() }
                        } catch let err as GatewayConfig.InvalidBaseURLError {
                            remoteErrorText = err.reason
                        } catch {
                            remoteErrorText = error.localizedDescription
                        }
                    }
                }
            }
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
                    Text("陪伴地图独立服务联动")
                } footer: {
                    Text("留空地址则回退主网关 /map 挂载模式。若已通过 Scripts/companion-frp-proxy.py 统一反代，留空即可由主网关自动挂载 /map。")
                }
                if let mapErrorText {
                    Section {
                        Text(mapErrorText)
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
                    Button("保存") {
                        Task {
                            do {
                                try await model.saveMapLinkage(urlString: mapURLDraft, token: mapTokenDraft)
                                showingMapLinkageSheet = false
                            } catch let err as GatewayConfig.InvalidBaseURLError {
                                mapErrorText = err.reason
                            } catch {
                                mapErrorText = error.localizedDescription
                            }
                        }
                    }
                }
            }
        }
    }

    private static func friendlyEngineLabel(_ raw: String?) -> String {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "v2_native":
            return "陪伴核心 v2（原生）"
        case nil, "":
            return "—"
        default:
            return raw ?? "—"
        }
    }

    private var footer: some View {
        Text("陪伴空间 · 为 iOS 原生打造")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 6)
    }

    // MARK: - 分区卡（GentleSettingsCategoryCard 形态：图标 + 标题 + 摘要 + 徽标 + 展开内容）

    private func categoryCard(_ category: SettingsCategory) -> some View {
        let isExpanded = expanded.contains(category.rawValue)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isExpanded { expanded.remove(category.rawValue) } else { expanded.insert(category.rawValue) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: category.systemImage)
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 38, height: 38)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.title).font(.headline)
                        Text(category.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 6)
                    Text("\(SettingsCatalog.items(in: category).count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().padding(.horizontal, 14)
                VStack(alignment: .leading, spacing: 12) {
                    switch category {
                    case .connection: connectionContent
                    case .appearance: appearanceContent
                    case .lifeHealth: catalogContent(.lifeHealth)
                    case .privacyAbout: privacyContent
                    }
                }
                .padding(14)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
        )
    }

    // MARK: - CONNECTION

    private var connectionContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            infoRow("配对状态", value: model.isPaired ? "已配对" : "未配对",
                    tint: model.isPaired ? .green : .orange, id: "pairing.status")
            infoRow("网关版本", value: model.diagnostics?.gatewayVersion ?? "—")
            infoRow("运行引擎", value: Self.friendlyEngineLabel(model.diagnostics?.executionPath))
            infoRow("当前网关", value: model.gatewayAddress)
            infoRow("当前线路", value: model.routeModeLabel, tint: model.preferRemoteRoute ? .blue : .green)
            actionRow(
                "远程安全连接（HTTPS / frp）",
                subtitle: model.remoteBaseURLString.isEmpty
                    ? "未配置 · 支持搭配本机 frp + 统一反代远程连接"
                    : model.remoteBaseURLString,
                systemImage: "lock.shield",
                action: {
                    manifestHaptic()
                    remoteURLDraft = model.remoteBaseURLString
                    preferRemoteDraft = model.preferRemoteRoute
                    remoteErrorText = nil
                    showingRemoteSheet = true
                },
                id: "connection.remote"
            )
            let eco = CEPEcosystemStore.shared.availability
            if eco.mapAvailable || !model.mapStandaloneURLString.isEmpty {
                actionRow(
                    "陪伴地图联动",
                    subtitle: model.mapStandaloneURLString.isEmpty
                        ? "跟随主网关 /map（也可配置独立地图地址）"
                        : model.mapStandaloneURLString,
                    systemImage: "map",
                    action: {
                        manifestHaptic()
                        mapURLDraft = model.mapStandaloneURLString
                        mapErrorText = nil
                        showingMapLinkageSheet = true
                        Task { mapTokenDraft = await model.readMapStandaloneToken() ?? "" }
                    },
                    id: "connection.mapLinkage"
                )
            }
            if eco.shouldShowExtensionsHub {
                NavigationLink {
                    CEPExtensionsHubView(config: model.config, tokenStore: model.tokenStore)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("CEP 生态扩展中心")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("已挂载 \(eco.activeExtensionCount) 个生态插件 · 实时动作与事件")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            if let error = model.lastErrorText {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label(model.isRefreshing ? "刷新中…" : "刷新", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .disabled(model.isRefreshing)

                Button {
                    manifestHaptic()
                    Task { await model.runConnectionPreflight() }
                } label: {
                    Label(model.isRunningPreflight ? "体检中…" : "一键体检", systemImage: "checkmark.shield")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .disabled(model.isRunningPreflight)

                Button {
                    manifestHaptic()
                    showingDiagnostics = true
                } label: {
                    Label("连接诊断", systemImage: "stethoscope")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
            }

            if !model.preflightItems.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.preflightItems) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.severity == .pass ? "checkmark.circle.fill" : (item.severity == .warn ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                                .foregroundStyle(item.severity == .pass ? .green : (item.severity == .warn ? .orange : .red))
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.title)：\(item.summary)")
                                    .font(.caption.weight(.semibold))
                                if let suggestion = item.suggestion {
                                    Text(suggestion)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Divider()

            Text("地图显示").font(.subheadline.weight(.semibold)).modifier(anchor("map.display"))
            HStack(spacing: 8) {
                ForEach(MapDisplayPreference.allCases, id: \.rawValue) { preference in
                    choiceChip(preference.title, selected: model.settings.mapDisplay == preference) {
                        model.setMapDisplay(preference)
                    }
                }
            }
            Text(model.settings.mapDisplay.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)

            Divider()

            Button(role: .destructive) {
                manifestHaptic()
                showingSignOutConfirmation = true
            } label: {
                HStack {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                    Text(model.isSigningOut ? "正在退出…" : "退出配对")
                    Spacer()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.red)
            }
            .disabled(model.isSigningOut)
            .modifier(anchor("pairing.signOut"))
        }
        .overlay(alignment: .top) {
            if showingDiagnostics { EmptyView() }
        }
    }

    private struct RoomMediaPreferencesView: View {
        @State private var preferences = CallPreferencesStore().load()
        @AppStorage(WatchTogetherModel.duckKey) private var duckAudio = false

        var body: some View {
            Form {
                Section {
                    Picker("说话模式", selection: $preferences.talkMode) {
                        ForEach(CallTalkMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("本机播报语种", selection: $preferences.speechLanguage) {
                        ForEach(CallSpeechLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("语音通话")
                } footer: {
                    Text("对讲模式下，只有按住说话时才发送麦克风声音。播报语种仅影响本机系统朗读。")
                }
                Section("一起看") {
                    Toggle("伙伴说话时降低影片音量", isOn: $duckAudio)
                        .accessibilityHint("仅调节影片音量，不改变设备音量。")
                }
            }
            .navigationTitle("通话与影音")
            .onChange(of: preferences) { _, value in CallPreferencesStore().save(value) }
        }
    }

    // MARK: - APPEARANCE

    private var appearanceContent: some View {
        let motion = PowerMotionController.shared
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("外观主题").font(.subheadline.weight(.semibold)).modifier(anchor("appearance.theme"))
                Text("纯正 iOS 浅色 / 深色光学玻璃风格，支持跟随系统自动切换")
                    .font(.caption2).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(ThemeMode.allCases, id: \.rawValue) { mode in
                        choiceChip(mode.title, selected: model.settings.themeMode == mode) {
                            HapticEngine.shared.performMapStyle("light")
                            model.setTheme(mode)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("动效与省电模式联动").font(.subheadline.weight(.semibold))
                    if let badge = motion.state.statusBadgeText {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
                Text(motion.profile.subtitle)
                    .font(.caption2).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(AppPowerProfile.allCases) { profile in
                        choiceChip(profile.title, selected: motion.profile == profile) {
                            HapticEngine.shared.performMapStyle("light")
                            motion.profile = profile
                        }
                    }
                }
            }

            Divider()

            Toggle(isOn: Binding(
                get: { model.settings.hapticsEnabled },
                set: { model.setHaptics($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("触觉反馈（Core Haptics）").font(.subheadline.weight(.semibold))
                    Text("互动、按压与连接时的精密线性马达触感")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .modifier(anchor("appearance.haptics"))

            Divider()
            NavigationLink { AppIconSettingsView() } label: { systemRow("桌面图标", "9 套全新扁平化 Apple 几何图标") }
                .modifier(anchor("appearance.appIcon"))
                .modifier(anchor("appearance.themePresets"))
                .modifier(anchor("appearance.accent"))
            NavigationLink { LocationSettingsView() } label: { systemRow("位置共享", "前台共享 + 有限后台；上报已接入") }
                .modifier(anchor("appearance.location"))
            Text("外观、应用图标与位置共享偏好立即生效。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            NavigationLink { StandaloneReaderPreferences() } label: { systemRow("阅读排版与护眼", "字号、行距、纸纹与自动滚屏") }
            NavigationLink { RoomMediaPreferencesView() } label: { systemRow("通话与影音", "说话模式、播报语种与观影降音") }
            LocalMediaSection(model: model, themeSettings: themeSettings)
                .modifier(anchor("appearance.avatarWallpaper"))
        }
    }

    // MARK: - LIFE_HEALTH（健康投递开关是真开关；其余为只读清单）

    private func catalogContent(_ category: SettingsCategory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if category == .lifeHealth {
                Toggle(isOn: Binding(
                    get: { model.settings.healthUploadEnabled },
                    set: { model.setHealthUploadEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "heart.text.square")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("健康数据投递到网关").font(.subheadline.weight(.semibold))
                        }
                        Text(model.isV2Gateway && model.liveCapabilities.healthSnapshotSupported
                             ? "默认开：按 30 分钟节流把 HealthKit 日聚合经 POST /health/snapshot 幂等投递到已配对网关；关闭后只在本机读取展示，不再投递，已排队的健康快照会丢弃。"
                             : "默认开：按 30 分钟节流把日聚合投递到已配对陪伴网关；若当前网关尚未开通 /health/snapshot，快照将只留在本机待发队列，关闭后会清空队列。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .modifier(anchor("lifeHealth.healthUpload"))
                Divider()
                NavigationLink { HealthSummaryView(uploadEnabled: model.settings.healthUploadEnabled) } label: { systemRow("健康数据（HealthKit）", "查看最近 30 天可读取的数据及投递状态") }
                Divider()
            }
            ForEach(model.resolvedItems(in: category)) { item in
                if item.id == "life.location" {
                    // 位置与共享已接入 M17：徽标之外还要能真的走到那一页，不能只标「可设置」。
                    NavigationLink {
                        LocationSettingsView()
                    } label: {
                        catalogRow(item)
                    }
                    .buttonStyle(.plain)
                    .modifier(anchor(item.id))
                } else {
                    catalogRow(item)
                        .modifier(anchor(item.id))
                }
            }
            Text(model.isV2Gateway
                 ? "以上各项按当前已连接网关的实时能力位动态标注；「音乐与情景锚点」受 iOS 系统限制不支持。"
                 : "以上各项按当前网关能力位动态标注；刷新连接后若服务端已升级支持 V2 端点将自动更新为可用。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - PRIVACY_ABOUT

    private var privacyContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            actionRow("隐私透明说明", subtitle: "本地处理、令牌只进钥匙串", systemImage: "hand.raised", action: {
                manifestHaptic()
                showingPrivacy = true
            }, id: "privacy.disclosure")
            actionRow("高级调试 / 连接诊断", subtitle: "网关可达性、协议版本、游戏数、最近错误", systemImage: "stethoscope", action: {
                manifestHaptic()
                showingDiagnostics = true
            }, id: "privacy.diagnostics")
            actionRow("缓存分类管理与清理", subtitle: "按类别查看占用并清理，不会断开配对", systemImage: "internaldrive", action: {
                manifestHaptic()
                showingCacheManager = true
            }, id: "privacy.reset")

            NavigationLink {
                BackgroundRefreshGuideView()
            } label: {
                systemRow("后台刷新引导", "检查 iOS「后台 App 刷新」、低电量模式与后台同步状态")
            }
            .modifier(anchor("privacy.background"))
            ForEach(model.resolvedItems(in: .privacyAbout).filter { $0.id == "privacy.devices" }) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(item.title).font(.subheadline.weight(.medium))
                        Spacer()
                        badge(item.availability)
                    }
                    Text(item.detail ?? "").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .modifier(anchor(item.id))
            }

            Divider()
            infoRow("版本与构建号", value: model.appVersionText, id: "privacy.about")
            infoRow("运行引擎", value: Self.friendlyEngineLabel(model.diagnostics?.executionPath))
        }
    }

    /// M40 连接诊断能力雷达（6 项）：数据源是与首页相同的 `ServerCapabilities` 缓存；
    /// 未探测项显示「未接入（未探测）」，没有能力位的项如实标「未接入」，不伪造可用。
    private struct CapabilityRadarSection: View {
        let gatewayAddress: String
        @State private var items: [CapabilityRadarItem] = []
        @State private var extSummary: String?

        var body: some View {
            Section("能力雷达（6 项）") {
                if items.isEmpty {
                    Text("读取能力位…").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        HStack {
                            Text(item.label)
                            Spacer()
                            Text(item.statusText)
                                .foregroundStyle(item.status == .available ? Color.green : Color.secondary)
                        }
                    }
                }
                if let extSummary, !extSummary.isEmpty {
                    HStack(alignment: .top) {
                        Text("CEP 生态扩展")
                        Spacer()
                        Text(extSummary)
                            .font(.caption)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("来源：/status 能力位 + /extensions 生态目录 + 端点探测；未探测项不宣称可用。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .task {
                let capabilities = await AppCapabilities.cache.capabilities(for: gatewayAddress)
                items = ServerCapabilityRadar.build(capabilities: capabilities)
                extSummary = ServerCapabilityRadar.extensionSummary(capabilities: capabilities)
            }
        }
    }

    // MARK: - 诊断 Sheet（对应 Android DiagnosticsSheet.kt）

    private var diagnosticsSheet: some View {
        NavigationStack {
            List {
                CapabilityRadarSection(gatewayAddress: model.gatewayAddress)
                // M47：导出诊断包（Kit DiagnosticSnapshot → JSON → 系统分享）+ 崩溃记录查看/清除。
                DiagnosticsExportSection(model: model)
                Section("网关") {
                    diagnosticsRow("可达性", model.diagnostics?.reachable == true ? "可达" : "不可达")
                    diagnosticsRow("网关地址", model.gatewayAddress)
                    diagnosticsRow("gateway_version", model.diagnostics?.gatewayVersion ?? "—")
                    diagnosticsRow("api_version", model.diagnostics?.apiVersion ?? "—")
                    diagnosticsRow("execution_path", model.diagnostics?.executionPath ?? "—")
                    diagnosticsRow("配对状态", (model.diagnostics?.paired == true) ? "已配对" : "未配对")
                }
                Section("能力") {
                    diagnosticsRow("可用游戏数", String(model.diagnostics?.gamesCount ?? 0))
                    diagnosticsRow("游戏就绪", model.diagnostics?.gamesReady.map { $0 ? "是" : "否" } ?? "—")
                    diagnosticsRow("用户标识", model.diagnostics?.userIdentifier ?? "—")
                }
                // M36：V2-only 能力位不支持的诚实文案（与首页同一份缓存；docs/15 §5 降级矩阵）。
                if !model.capabilityNotes.isEmpty {
                    Section("V2 能力（未同步，仅本机）") {
                        ForEach(model.capabilityNotes) { note in
                            diagnosticsRow(note.title, note.note)
                        }
                        Text("当前连接的网关未启用上述端点；写入只落本机，未上报服务端。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Section("启动耗时（本次冷启动，主线程外计时）") {
                    diagnosticsRow("打点", PerformanceTrace.shared.formattedSummary() ?? "暂无打点")
                    Text("阶段口径：进程启动（App.init）→ 首帧（RootView.onAppear）→ 配对就绪（引导完成）。纯内存，不落盘、不联网。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("最近一次错误（内存态，不落盘）") {
                    Text(model.diagnostics?.lastError ?? "无")
                        .font(.caption)
                        .foregroundStyle(model.diagnostics?.lastError == nil ? Color.secondary : Color.red)
                }
                Section {
                    Button("刷新诊断") { Task { await model.refresh() } }
                    Text("诊断只展示网关公开字段；不含配对令牌、房间令牌与真实网络地址。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("连接诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { showingDiagnostics = false } } }
        }
    }

    // MARK: - 隐私说明 Sheet（对应 Android PrivacyDisclosureSheet.kt，脱敏）

    private var privacySheet: some View {
        NavigationStack {
            List {
                Section("我们不收集什么") {
                    privacyPoint("配对令牌只存本机钥匙串（AfterFirstUnlockThisDeviceOnly），不上传、不写日志、不进 iCloud 备份。")
                    privacyPoint("诊断页只读网关公开状态（gateway_version / execution_path / 游戏数量），不展示真实内网地址与令牌。")
                    privacyPoint("健康与定位已接入（见各自条目），会申请对应权限；通知与音乐监听未接入，不会申请。")
                }
                Section("数据流向") {
                    privacyPoint("与小屋之间只走你填写的网关地址（HTTP/WS），不经过第三方服务器。")
                    privacyPoint("设置偏好（主题/色板/触觉/地图显示）仅保存在本机 UserDefaults。")
                }
                Section("退出与清理") {
                    privacyPoint("退出配对会调用 /session/close 并清除本机会话令牌；服务端侧会话随之关闭。")
                    privacyPoint("清理临时缓存只删除图片缓存与临时目录，并重置本地外观，不影响配对。")
                }
                Section("iOS 与 Android 的差异") {
                    privacyPoint("iOS 已提供桌面小组件（只读快照，随 App 刷新）；系统播放状态监听平台不支持，因此「音乐与情景锚点」如实标「平台不支持」，不会伪装成可用。")
                }
            }
            .navigationTitle("隐私透明说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { showingPrivacy = false } } }
        }
    }

    // MARK: - M15b 设置内搜索（复刻 Android SettingsSearchOverlay.kt）

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(
                "搜索设置 / 跨页入口 / 小游戏（如 主题、ip、隐身、五子棋）",
                text: Binding(
                    get: { model.searchQuery },
                    set: { model.updateSearchQuery($0) }
                )
            )
            .font(.subheadline)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            if !model.searchQuery.isEmpty {
                Button {
                    model.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var searchResultsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // M22：四个桶的筛选条（全部 / 设置 / 功能与游戏 / 我的记录），只做过滤，不改设置页结构。
            searchBucketBar
            Text(model.searchResults.isEmpty ? "暂时没找到相关的设置入口" : "找到 \(model.searchResults.count) 项")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let error = model.searchErrorText {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            if model.searchResults.isEmpty {
                Text("试试换个大白话或多词搜索（如「壁纸」「连接 状态」「ip」「五子棋」）；Android 有、iOS 未实现或入口不在设置页的项会如实标注且不可点。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.searchResultGroups) { group in
                    if model.searchResultGroups.count > 1 {
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(group.hits, id: \.entry.id) { hit in
                        searchResultRow(hit)
                        Divider()
                    }
                }
            }
        }
    }

    /// M22：结果桶筛选条（对齐 Android SearchResultBucket 四桶；计数来自 Kit 的条目表）。
    private var searchBucketBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SettingsSearchResultBucket.allCases, id: \.self) { bucket in
                    let selected = model.searchBucket == bucket
                    Button {
                        model.selectSearchBucket(bucket)
                    } label: {
                        Text("\(bucket.label) \(model.searchBucketCounts[bucket] ?? 0)")
                            .font(.caption2.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("按\(bucket.label)筛选搜索结果")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func searchResultRow(_ hit: SettingsSearchHit) -> some View {
        Button {
            perform(model.activate(hit))
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.entry.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(hit.entry.isTappable ? Color.primary : Color.secondary)
                    Text(hit.entry.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let reason = hit.reason {
                        Text(reason).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 6)
                if hit.entry.isTappable {
                    // M46：后三区段条目的 category 只是占位（.privacyAbout），徽标显示上游分组名。
                    Text(hit.entry.section == nil ? hit.entry.category.title : hit.entry.displayGroupLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    // M22：.notMigrated 标「未移植」；.notLinked（跨页/全局/小游戏）标上游 groupLabel（如 位置与隐私 / 小游戏），
                    // 两者都不可点，但语义不同，不合并成一个标签。
                    Text(hit.entry.destination.notMigratedReason == nil ? hit.entry.displayGroupLabel : "未移植")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hit.entry.isTappable)
        .accessibilityHint(hit.entry.isTappable ? tapHint(hit.entry.destination) : hit.entry.subtitle)
    }

    /// 执行非定位类目标（子页 push / 首页功能页 / 快捷面板 / 诊断 / 隐私 / 刷新 / 退出配对 / 清缓存）。
    /// 定位类目标已由 SettingsModel 转成 pendingFocus（两段式滚动 + 高亮）。
    private func perform(_ destination: SettingsSearchDestination) {
        switch destination {
        case .item:
            break
        case .subpage(let page):
            pushedSubpage = page
        case .appPage(let page):
            openAppPage(page)
        case .homeQuick(let signal):
            openHomeQuick(signal)
        case .diagnosticsSheet:
            showingDiagnostics = true
        case .privacySheet:
            showingPrivacy = true
        case .refresh:
            Task { await model.refresh() }
        case .signOut:
            showingSignOutConfirmation = true
        case .clearCache:
            showingCacheManager = true
        case .notMigrated, .notLinked:
            break
        }
    }

    /// M46：跨页打开首页功能页。先投递路由再切 Tab（AppRouter.openHomePage 同一动作内完成），
    /// 首页 onAppear / onChange 都会消费，冷启动与常驻两种时序都覆盖。
    private func openAppPage(_ page: SettingsAppPage) {
        switch page {
        case .gameLobby:
            router.apply(.gameLobby)   // 既有 M43 深链路由：切首页 Tab + 打开游戏大厅
        case .call:
            router.openHomePage(.call)
        case .watch:
            router.openHomePage(.watch)
        case .read:
            router.openHomePage(.read)
        case .work:
            router.openHomePage(.work)
        case .map:
            router.openHomePage(.map)
        }
    }

    /// M46：首页快捷面板。健康速览在设置内有对应二级页（健康数据），其余走首页快捷 sheet。
    private func openHomeQuick(_ signal: HomeQuickSignal) {
        switch signal {
        case .anniversaries:
            router.openHomePage(.anniversaries)
        case .savedPlaces:
            router.openHomePage(.savedPlaces)
        case .healthQuick:
            pushedSubpage = .healthSummary
        case .privacyPanel:
            // M49：隐私预览面板已交付（HomeQuickRegistry 为 .wired(.privacyPanelSheet)），本层补跨页跳转。
            router.openHomePage(.privacyPanel)
        case .travelPlan:
            // 本机版旅途面板已交付（.wired(.travelPlanSheet)），本层补跨页跳转。
            router.openHomePage(.travelPlan)
        }
    }

    /// M46：设置内二级页（与分区里现有 NavigationLink 指向同一批页面，不新造页面）。
    @ViewBuilder
    private func subpageView(_ page: SettingsSubpage) -> some View {
        switch page {
        case .readerPreferences:
            StandaloneReaderPreferences()
        case .roomMedia:
            RoomMediaPreferencesView()
        case .healthSummary:
            HealthSummaryView(uploadEnabled: model.settings.healthUploadEnabled)
        case .locationShare:
            LocationSettingsView()
        case .appIcon:
            AppIconSettingsView()
        case .themePresets:
            ThemeSettingsView(model: themeSettings)
        }
    }

    /// 可点条目的动作提示：定位类说「定位并高亮」，可打开类说「打开」。
    private func tapHint(_ destination: SettingsSearchDestination) -> String {
        if case .item = destination { return "点击定位并高亮该行" }
        return "点击打开该入口"
    }

    /// 两段式定位：先展开分区卡，等展开动画落位，再滚动到目标行，最后 1.2s 强调色高亮。
    /// 对齐 Android SettingsFocusCoordinator.kt:96-140（120dp 余量、最多 18 帧重试、1260ms 呼吸高亮）。
    private func locate(_ focus: SettingsModel.SettingsFocusTarget, proxy: ScrollViewProxy) {
        _ = withAnimation(.snappy(duration: 0.2)) { expanded.insert(focus.category.rawValue) }
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.25)) {
                proxy.scrollTo(focus.itemID ?? focus.category.rawValue, anchor: .center)
            }
            highlightedItemID = focus.itemID
            model.haptic()
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { highlightedItemID = nil }
            model.consumePendingFocus()
        }
    }

    // MARK: - 通用小部件

    private func infoRow(_ title: String, value: String, tint: Color = .secondary, id: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
        }
        .modifier(anchor(id ?? "info." + title))
    }

    private func diagnosticsRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption.monospaced()).lineLimit(2)
        }
    }

    private func actionRow(_ title: String, subtitle: String, systemImage: String, action: @escaping () -> Void, id: String? = nil) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage).foregroundStyle(Color.accentColor).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.medium))
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(anchor(id ?? "action." + title))
    }

    /// M13b 入口行：与 deferredRow 视觉一致，但可点进真实页面（不是占位）。
    private func systemRow(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func deferredRow(_ title: String, source: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline.weight(.medium))
            Spacer()
            badge(.deferred)
        }
        .opacity(0.65)
        .accessibilityHint("押后（见 docs/06 §3）")
    }

    private func choiceChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 一条设置清单行（标题 + 状态徽标 + 说明）。life.location 外面再包一层 NavigationLink。
    private func catalogRow(_ item: SettingsItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(item.title).font(.subheadline.weight(.medium))
                Spacer()
                badge(item.availability)
            }
            if let detail = item.detail {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func badge(_ availability: SettingsItemAvailability) -> some View {
        Text(availability.badge)
            .font(.caption2)
            .foregroundStyle(availability == .actionable ? Color.accentColor : .secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }

    private func privacyPoint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func manifestHaptic() {}
}

private extension SettingsView {
    /// 触觉统一入口：仅当用户开启触觉反馈时生效（App 层 UIImpactFeedbackGenerator）。
    func triggerHaptic() {
        model.haptic()
    }
}

// MARK: - M15b 搜索结果定位锚点

/// 锚点：id 供 ScrollViewReader 滚动；命中项在定位后的 1.2s 内以强调色淡底高亮。
private struct SettingsFocusAnchor: ViewModifier {
    let id: String
    let activeID: String?
    let accent: Color

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 4)
            .background(
                activeID == id ? accent.opacity(0.18) : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .id(id)
    }
}

private extension SettingsView {
    func anchor(_ id: String) -> SettingsFocusAnchor {
        SettingsFocusAnchor(id: id, activeID: highlightedItemID, accent: Color.accentColor)
    }
}

// MARK: - A13 头像 / 日夜壁纸（M28）

/// 设置页「头像与壁纸」三行 + 恢复默认（上游 SettingsScreen.kt:989-1016 的 iOS 对应）。
/// iOS 差异（如实）：用系统照片选择器（PhotosUI，不申请相册权限）选图，保存时按上游目标尺寸居中裁剪；
/// 上游的缩放/拖拽取景框本轮不做，避免伪造交互。
private struct LocalMediaSection: View {
    let model: SettingsModel
    let themeSettings: ThemeSettingsModel
    @State private var cropTarget: LocalMediaCropTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            mediaRow(.avatar, systemImage: "person.crop.circle")
            if model.isCustomized(.avatar) {
                Button(LocalMediaCopy.restoreAvatarAction) { restore(.avatar) }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
            }
            mediaRow(.dayWallpaper, systemImage: "sun.max")
            mediaRow(.nightWallpaper, systemImage: "moon.stars")
            Text("仅存本机 Application Support/custom_media（上游 filesDir/custom_media）：头像 512×512、壁纸 1080×1920。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .sheet(item: $cropTarget) { target in
            LocalMediaCropSheet(
                target: target,
                currentImage: model.mediaURL(for: target).flatMap { UIImage(contentsOfFile: $0.path) },
                onSave: { image in
                    let saved = model.saveCustomMedia(image, target: target)
                    if saved, target == .avatar, themeSettings.theme == .avatarDynamic,
                       let hex = model.localAvatarSeedHex() {
                        themeSettings.setSeed(hex)
                    }
                    cropTarget = nil
                },
                onClear: {
                    model.clearCustomMedia(target)
                    if target == .avatar, themeSettings.theme == .avatarDynamic {
                        if let hex = model.localAvatarSeedHex() { themeSettings.setSeed(hex) } else { themeSettings.select(.botanicalJade) }
                    }
                    cropTarget = nil
                },
                onCancel: { cropTarget = nil }
            )
        }
    }

    private func mediaRow(_ target: LocalMediaCropTarget, systemImage: String) -> some View {
        Button { cropTarget = target } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage).frame(width: 22).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalMediaCopy.rowTitle(for: target)).font(.subheadline)
                    Text(LocalMediaCopy.subtitle(for: target, isCustomized: model.isCustomized(target)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings-media-\(target.rawValue)")
    }

    private func restore(_ target: LocalMediaCropTarget) {
        model.clearCustomMedia(target)
        if target == .avatar, themeSettings.theme == .avatarDynamic {
            if let hex = model.localAvatarSeedHex() { themeSettings.setSeed(hex) } else { themeSettings.select(.botanicalJade) }
        }
    }
}

/// 本地媒体选择/裁剪页：选图 → 预览 → 保存（按目标尺寸居中 aspect-fill 裁剪）。
private struct LocalMediaCropSheet: View {
    let target: LocalMediaCropTarget
    let currentImage: UIImage?
    let onSave: (UIImage) -> Void
    let onClear: () -> Void
    let onCancel: () -> Void

    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var loadFailed = false

    private var previewImage: UIImage? { pickedImage ?? currentImage }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Text(target.title).font(.headline)
                Text(target.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                preview
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    Label(previewImage == nil ? "选择照片" : "重新选择照片", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("media-pick-(target.rawValue)")
                Text("保存时按 \(target.pixelSizeText) 居中裁剪（系统照片选择器，不申请相册权限）。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                if loadFailed {
                    Text("这张照片无法解码，请换一张").font(.caption).foregroundStyle(.red)
                }
                HStack(spacing: 12) {
                    Button("取消", role: .cancel) { onCancel() }
                        .buttonStyle(.bordered)
                    if currentImage != nil {
                        Button("恢复默认") { onClear() }
                            .buttonStyle(.bordered)
                    }
                    Button("保存") { if let image = previewImage { onSave(image) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(previewImage == nil)
                        .accessibilityIdentifier("media-save-\(target.rawValue)")
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .navigationTitle(target.isCircular ? "裁剪头像" : "设置壁纸")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            loadFailed = false
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    pickedImage = image
                } else {
                    loadFailed = true
                }
            }
        }
    }

    private var preview: some View {
        ZStack {
            if let image = previewImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(.secondarySystemBackground)
                VStack(spacing: 6) {
                    Image(systemName: target.isCircular ? "person.crop.circle" : "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text("还没有选择照片").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 240)
        .clipShape(target.isCircular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 18)))
        .clipped()
    }
}

private extension SettingsView {
    var cacheManagerSheet: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "internaldrive.fill")
                            .font(.title2)
                            .foregroundStyle(.blue)
                            .frame(width: 40, height: 40)
                            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("可清理缓存总计")
                                .font(.subheadline.weight(.semibold))
                            Text("配对凭证、加密令牌与纪念日等核心数据均安全保留")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.isScanningCache {
                            ProgressView()
                        } else {
                            Text(SettingsModel.formatBytes(model.totalCacheBytes))
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("分类管理") {
                    ForEach(SettingsModel.CacheCategory.allCases) { category in
                        HStack(spacing: 12) {
                            Image(systemName: category.systemImage)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.blue)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.title)
                                    .font(.subheadline.weight(.medium))
                                Text(category.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if category != .appearanceDefaults {
                                Text(SettingsModel.formatBytes(model.cacheSizes[category] ?? 0))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Button(category == .appearanceDefaults ? "重置" : "清理") {
                                Task { await model.clearCacheCategory(category) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(category == .withYouHistory ? .orange : .blue)
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        Task { await model.clearAllCaches(includeHistory: false) }
                    } label: {
                        HStack {
                            Spacer()
                            Label("一键清理全部缓存（保留聊天记录）", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                    }
                } footer: {
                    Text("「一键清理」会清理网络/图片、临时音频和网页地图缓存，不会删除「与你」本地聊天记录或断开配对。")
                }
            }
            .navigationTitle("缓存与存储管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("刷新") {
                        Task { await model.refreshCacheSizes() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showingCacheManager = false }
                }
            }
            .task { await model.refreshCacheSizes() }
        }
    }
}


