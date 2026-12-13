import SwiftUI
import CompanionKit

/// 首页：/status 驱动的陪伴状态面板（连接 / 协议代际 / 网关游戏 / 已配对设备 / 能力位）。
///
/// 404/405 降级显示「该端点未在服务端启用」（非红色报错）。视觉同配对页：
/// 圆角 22 卡片、系统语义色占位，DesignSystem token 落地后替换。
struct HomeView: View {
    @State private var model: HomeModel
    @State private var showingUnpairConfirmation = false
    @State private var showingStandBy = false
    @State private var presentingTogether: TogetherPresentation?
    @State private var showingMap = false
    @State private var showingGameLobby = false
    @State private var showingNotebook = false
    /// M43：房间深链进入棋盘页（deep-link 入口，lobby 为 nil → 走 M42 GameDeepLinkRematch）。
    @State private var showingDeepLinkBoard = false
    @State private var deepLinkBoardLink: GameRoomLink?
    @State private var systemSheet: HomeSystemSheet?
    @State private var pendingSearchDestination: SearchDestination?
    @State private var notificationModel: NotificationModel
    /// 健康速览 sheet 的状态机（M27/A9，复用 M23a 只读链路）。
    @State private var healthModel: HealthModel
    /// 快捷入口 sheet（M27/A6）：点击入口行或临场脉冲药丸时设置。
    @State private var quickSheet: HomeQuickSignal?
    /// 今日节奏卡条目（M27/A7）：进入/下拉刷新时按 iOS 可读信号重建。
    @State private var rhythmItems: [TodayRhythmItem] = []
    /// 本地已关闭的节奏条目（只影响本机展示，不写库）。
    @State private var dismissedRhythmKeys: Set<String> = []
    /// iOS 独有「此刻状态」胶囊（CEP v2 POST /device/life-signals + 灵动岛）。
    @State private var lifeSignals = LifeSignalsController.shared
    private let onRepair: @MainActor () -> Void
    private let onOpenSettings: @MainActor () -> Void
    private let onSelectTab: (@MainActor (AppTab) -> Void)?
    private let onUnpair: @MainActor () -> Void
    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    /// M43：顶层路由（深链/通知）；为 nil 时本页行为与 M42 完全一致。
    private let router: AppRouter?
    /// P1：本机常用地点仓储（App 层注入；nil = 本地库打不开的降级态）。
    private let savedPlacesRepository: (any SavedPlaceRepository)?
    /// P1：本机纪念日仓储（App 层注入；nil = 本地库打不开的降级态）。
    private let anniversaryRepository: (any AnniversaryRepository)?
    private let diaryRepository: (any DiaryEntryRepository)?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        onRepair: @escaping @MainActor () -> Void,
        onUnpair: @escaping @MainActor () -> Void,
        onOpenSettings: @escaping @MainActor () -> Void = {},
        onSelectTab: (@MainActor (AppTab) -> Void)? = nil,
        router: AppRouter? = nil,
        savedPlacesRepository: (any SavedPlaceRepository)? = nil,
        anniversaryRepository: (any AnniversaryRepository)? = nil,
        diaryRepository: (any DiaryEntryRepository)? = nil,
        onAuthExpired: @escaping @MainActor (AuthExpiryPresentation) -> Void = { _ in }
    ) {
        _model = State(initialValue: HomeModel(
            config: config,
            tokenStore: tokenStore,
            savedPlacesRepository: savedPlacesRepository,
            anniversaryRepository: anniversaryRepository,
            onAuthExpired: { presentation in onAuthExpired(presentation) }
        ))
        _notificationModel = State(initialValue: NotificationModel())
        _healthModel = State(initialValue: HealthModel())
        self.onRepair = onRepair
        self.onUnpair = onUnpair
        self.onOpenSettings = onOpenSettings
        self.onSelectTab = onSelectTab
        self.config = config
        self.tokenStore = tokenStore
        self.router = router
        self.savedPlacesRepository = savedPlacesRepository
        self.anniversaryRepository = anniversaryRepository
        self.diaryRepository = diaryRepository
    }

    var body: some View {
        ZStack {
            HomeWallpaperBackground()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    companionHeroHeader
                    withYouFlagshipCard
                    momentPresenceStripCard
                    AtmosphereBanner(config: config, tokenStore: tokenStore)
                    HomeQuickEntryRow(entries: HomeQuickRegistry.entries()) { entry in
                        HapticEngine.shared.performMapStyle("light")
                        quickSheet = entry.signal
                    }
                    if !rhythmItems.isEmpty {
                        TodayRhythmCardView(
                            items: rhythmItems,
                            signalsConfigured: TodayRhythmPlanner.signalsEnabledByDefault,
                            onDismiss: { key in
                                dismissedRhythmKeys.insert(key)
                                refreshRhythm()
                            },
                            onOpenSettings: onOpenSettings
                        )
                    }
                    readAndSpacesRow
                    if CEPEcosystemStore.shared.availability.gamesAvailable {
                        compactGamesPreviewCard
                    }
                    connectionFailureBannerIfNeeded
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("陪伴空间")
        .navigationBarTitleDisplayMode(.large)
        .task {
            lifeSignals.pruneExpiredPresenceIfNeeded()
            await model.refresh()
            refreshRhythm()
        }
        .refreshable {
            lifeSignals.pruneExpiredPresenceIfNeeded()
            await model.refresh()
            refreshRhythm()
        }
        .sheet(item: $quickSheet) { signal in
            quickSheetContent(signal)
        }
        // 纪念日本机编辑面板关闭后只回读本机库（零网络），氛围条当场跟着变。
        .onChange(of: quickSheet) { oldValue, newValue in
            guard oldValue == .anniversaries, newValue == nil else { return }
            Task { await model.refreshLocalSignals() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    showingStandBy = true
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(.primary.opacity(0.86), lineWidth: 1.5)
                            .frame(width: 19, height: 19)
                        Path { path in
                            path.move(to: CGPoint(x: 9.5, y: 9.5))
                            path.addLine(to: CGPoint(x: 9.5, y: 5.2))
                            path.move(to: CGPoint(x: 9.5, y: 9.5))
                            path.addLine(to: CGPoint(x: 13.0, y: 11.2))
                        }
                        .stroke(.primary.opacity(0.92), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
                        .frame(width: 19, height: 19)
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 4.5, height: 4.5)
                            .offset(x: 7.5, y: -7.5)
                    }
                    .frame(width: 24, height: 24)
                }
                .accessibilityLabel("桌面与床头陪伴时钟")
                .accessibilityIdentifier("home-standby")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    systemSheet = .search
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索")
                .accessibilityIdentifier("home-search")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    systemSheet = .about
                } label: {
                    Image(systemName: "info.circle")
                }
                .accessibilityLabel("关于与系统")
                .accessibilityIdentifier("home-about")
            }
        }
        .sheet(item: $systemSheet) { sheet in
            switch sheet {
            case .search:
                NavigationStack {
                    GlobalSearchView(onSelect: { destination in
                        pendingSearchDestination = destination
                    })
                }
            case .about:
                NavigationStack {
                    AboutView(notificationModel: notificationModel)
                }
            }
        }
        .navigationDestination(isPresented: $showingNotebook) {
            NotebookView(config: config, tokenStore: tokenStore, repository: diaryRepository)
        }
        .navigationDestination(isPresented: $showingGameLobby) {
            GameLobbyView(
                config: config,
                tokenStore: tokenStore,
                initialRoomLink: router?.pendingGameRoomLink,
                onDeepLinkBoard: { link in
                    deepLinkBoardLink = link
                    showingDeepLinkBoard = true
                    router?.pendingGameRoomLink = nil
                }
            )
        }
        .navigationDestination(isPresented: $showingDeepLinkBoard) {
            if let link = deepLinkBoardLink {
                // 深链入口传 lobby: nil（Board 内部用 M42 自建 lobby 按持久化 room_id 判 rematch）。
                NativeGameBoardView(link: link, config: config, tokenStore: tokenStore)
            }
        }
        .onAppear { consumeRouterPending() }
        .onChange(of: router?.pendingGameRoomLink?.url.absoluteString) { _, _ in
            consumeRouterPending()
        }
        .onChange(of: router?.pendingHomeOpen) { _, _ in
            consumeRouterPending()
        }
        // M50：通知点按 call/watch 的待发起房间（值来自 Kit 动作判定）。
        .onChange(of: router?.pendingNotificationRoom) { _, _ in
            consumeRouterPending()
        }
        .onChange(of: router?.openGameLobby) { _, open in
            guard open == true else { return }
            showingGameLobby = true
            router?.openGameLobby = false
        }
        .onChange(of: systemSheet) { _, sheet in
            guard sheet == nil, let destination = pendingSearchDestination else { return }
            pendingSearchDestination = nil
            openSearchDestination(destination)
        }
        .onChange(of: model.phase) { _, phase in
            // 网关连接态仅作页面内柔和呈现，不弹系统打扰通知
            Task { await notificationModel.observeHomePhase(phase) }
        }
        .fullScreenCover(isPresented: $showingStandBy) {
            StandByCompanionView(
                config: config,
                tokenStore: tokenStore,
                nearestAnniversary: model.nearestAnniversary,
                onOpenWithYou: { presentingTogether = .withYou(.standard) }
            )
        }
        .fullScreenCover(isPresented: $showingMap) {
            MapStageView(config: config, tokenStore: tokenStore, savedPlacesRepository: savedPlacesRepository)
        }
        .fullScreenCover(item: $presentingTogether) { presentation in
            switch presentation {
            case .withYou(let mode):
                WorkRoomView(config: config, tokenStore: tokenStore, launchMode: mode)
            case .read:
                ReadTogetherView(config: config, tokenStore: tokenStore)
            }
        }
        .confirmationDialog("退出配对？", isPresented: $showingUnpairConfirmation, titleVisibility: .visible) {
            Button("退出并清除令牌", role: .destructive) { onUnpair() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除本机 Keychain 中的网关令牌；下次使用需重新输入配对码。")
        }
    }

    /// 搜索结果的点击去向：只跳已存在的页面；设置项跳到设置 Tab（项级定位未接入）。
    private func openSearchDestination(_ destination: SearchDestination) {
        switch destination {
        case .call:
            presentingTogether = .withYou(.voiceCall)
        case .watch:
            presentingTogether = CEPEcosystemStore.shared.availability.canShowWatchTogether
                ? .withYou(.watchTogether)
                : .withYou(.standard)
        case .read:
            if CEPEcosystemStore.shared.availability.readTogetherAvailable {
                presentingTogether = .read
            }
        case .work:
            presentingTogether = .withYou(.standard)
        case .map:
            if CEPEcosystemStore.shared.availability.mapAvailable {
                showingMap = true
            }
        case .gameLobby:
            if CEPEcosystemStore.shared.availability.gamesAvailable {
                showingGameLobby = true
            }
        case .about:
            systemSheet = .about
        case .anniversaries:
            // M46：设置内搜索结果「纪念日与倒数日管理」跳本机纪念日面板（只读写本机 SQLite）。
            quickSheet = .anniversaries
        case .savedPlaces:
            // M46：设置内搜索结果「常用地点与省电围栏」跳本机常用地点面板。
            quickSheet = .savedPlaces
        case .privacyPanel:
            // 2026-12-10：设置内搜索结果「位置隐私透明预览面板」跳本机隐私预览面板
            // （数据源 = M17 位置共享运行态，不联网、不新建状态源）。
            quickSheet = .privacyPanel
        case .travelPlan:
            // 2026-12-10：设置内搜索结果「旅途与出行计划」跳本机旅途面板（仅 UserDefaults 保存）。
            quickSheet = .travelPlan
        case .settings:
            onOpenSettings()
        case .notWired:
            break
        }
    }

    /// M43：消费顶层路由里待处理的游戏相关跳转（冷启动首页首次出现时也要消费）。
    private func consumeRouterPending() {
        guard let router else { return }
        if router.pendingGameRoomLink != nil {
            showingGameLobby = true
        }
        if router.openGameLobby {
            showingGameLobby = true
            router.openGameLobby = false
        }
        // M46：设置内搜索的跨页条目（通话/一起看/一起读/一起工作/地图/纪念日/常用地点）。
        if let destination = router.pendingHomeOpen {
            router.pendingHomeOpen = nil
            openSearchDestination(destination)
        }
        // M50：通知点按 call/watch → 回首页并复用本页既有房间入口发起房间。
        // 目标落到同一 `showingCall` / `presentingTogether` → 同一 `CallView` / `WatchTogetherView`
        // 及其 `.task` 里的建房主链（`POST /room/create`），不复制第二套建房代码。
        // 已在该房间页内（App 从后台回前台，房间仍活着）则不重开，避免重复建房。
        if let target = router.pendingNotificationRoom {
            router.pendingNotificationRoom = nil
            switch target {
            case .call:
                if presentingTogether == nil { presentingTogether = .withYou(.voiceCall) }
            case .watch:
                if presentingTogether == nil { presentingTogether = .withYou(.watchTogether) }
            case .home, .games, .travel:
                break
            }
        }
    }

    // MARK: - M27 首页信息层（A6/A7/A8）

    private var isPaired: Bool {
        if case .loaded(let snapshot) = model.phase { return snapshot.paired ?? false }
        return false
    }

    private var isOnline: Bool {
        if case .loaded = model.phase { return true }
        return false
    }

    /// 临场脉冲文案（A8：纯逻辑合成；纪念日取本机库最近一条，无数据按上游降级顺序回落）。
    private var pulseLabel: String {
        AnniversaryCountdownMath.formatPresencePillLabel(
            isPaired: isPaired,
            isOnline: isOnline,
            roleName: "伙伴",
            nearestAnniversary: model.nearestAnniversary
        )
    }

    /// 重建节奏卡条目（A7）：只使用 iOS 可读的电量与音频路由，其余信号由纯逻辑如实留空。
    private func refreshRhythm() {
        rhythmItems = TodayRhythmPlanner.buildItems(
            roleName: "伙伴",
            systemContext: HomeSystemSignals.snapshot(),
            dismissedKeys: dismissedRhythmKeys
        )
    }

    /// 快捷入口 sheet（A6）：五个入口均走真实 sheet（健康速览 / 位置隐私 / 常用地点 / 纪念日 / 本机版旅途计划）。
    @ViewBuilder
    private func quickSheetContent(_ signal: HomeQuickSignal) -> some View {
        switch signal.target {
        case .privacyPanelSheet:
            // M49：位置隐私透明预览面板接本机 M17 位置共享运行态（不联网、不新建状态源）。
            PrivacyPreviewPanelView(isPaired: isPaired) {
                quickSheet = nil
            }
        case .healthQuickSheet:
            HealthQuickSheetView(
                model: healthModel,
                onDismiss: { quickSheet = nil }
            )
        case .savedPlacesSheet:
            // A10 遗留补线（M32）：上游 HomeScreen.kt:182 SAVED_PLACES -> showPlacesSheet = true。
            // P1：面板读本机 SQLite saved_places；空库显示「还没有常用地点」，库打不开显示中文降级说明。
            NavigationStack {
                SavedPlacesPanelView(repository: savedPlacesRepository)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { quickSheet = nil }
                        }
                    }
            }
        case .anniversariesSheet:
            // P1 缺口收尾：纪念日入口接本机 anniversaries 表（只读写本机 SQLite，不联网、不宣称已同步）。
            AnniversaryPanelView(repository: anniversaryRepository) {
                quickSheet = nil
            }
        case .travelPlanSheet:
            // 切片 D：本机版旅途面板（手动记录航班/高铁/通勤，只存 UserDefaults、不联网、
            // 不新建 SQLite 表；面板顶部常驻「仅本机保存，未与服务器同步」）。
            TravelPlanPanelView(config: config, tokenStore: tokenStore) {
                quickSheet = nil
            }
        default:
            HomeNotWiredSheet(entry: HomeQuickRegistry.entry(for: signal)) {
                quickSheet = nil
            }
        }
    }

    // MARK: - 顶部 Hero 与场景卡片（iOS Editorial + Liquid Glass 美学）

    private var greetingLine: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "早安，今天也一起开始"
        case 11..<14: return "午安，记得好好休息"
        case 14..<18: return "下午好，此刻正陪着你"
        case 18..<23: return "晚上好，辛苦了一天"
        default: return "夜深了，我在这里"
        }
    }

    private var companionHeroHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                HomeCompanionAvatarView(
                    baseURLString: config.hasConfiguredBaseURL ? config.baseURL.absoluteString : nil
                )
                .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 4)

                VStack(alignment: .leading, spacing: 4) {
                    Text(greetingLine)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isOnline ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(isOnline ? "已连接 · 随时响应" : (model.isLoading ? "正在连接…" : "连接中"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if case .loaded(let snap) = model.phase {
                            Text("· \(snap.latencyMilliseconds) ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        if let powerBadge = PowerMotionController.shared.state.statusBadgeText {
                            Text(powerBadge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            PresencePulsePillView(
                label: pulseLabel,
                isOnline: isOnline,
                isToday: model.nearestAnniversary?.isToday ?? false
            ) {
                HapticEngine.shared.performMapStyle("light")
                quickSheet = .anniversaries
            }
        }
        .companionGlassCard(cornerRadius: 26, padding: 18)
    }

    /// 旗舰主卡：「与你」—— 收敛实时语音、文字、相册发图、一起看与电脑实时画面陪伴，
    /// 彻底消除旧版「语音通话 / 一起看 / 工作房间」多套重叠入口，形成 Apple Today 级视觉焦点。
    private var withYouFlagshipCard: some View {
        Button {
            HapticEngine.shared.performMapStyle("medium")
            presentingTogether = .withYou(.standard)
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.accentColor, Color.accentColor.opacity(0.72)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 48, height: 48)
                        Image(systemName: "waveform.and.person.filled")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("与你")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.primary)
                            if isOnline {
                                Text("在线")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        }
                        Text("聊天、工作和分享点滴感动")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                }

                let eco = CEPEcosystemStore.shared.availability
                HStack(spacing: 10) {
                    featureIconBadge(icon: "mic.fill", label: "实时语音", tint: .green)
                    featureIconBadge(icon: "photo.on.rectangle", label: "照片视频", tint: .blue)
                    if eco.canShowWatchTogether {
                        featureIconBadge(icon: "play.tv.fill", label: "一起看", tint: .indigo)
                    }
                    if eco.pcCompanionAvailable {
                        featureIconBadge(icon: "macbook", label: "电脑同屏", tint: .teal)
                    }
                    if eco.touchCompanionAvailable {
                        featureIconBadge(icon: "hand.raised.fingers.spread.fill", label: "牵手互动", tint: .pink)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color.accentColor.opacity(0.14),
                        Color(.secondarySystemGroupedBackground).opacity(0.92),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.9)
            )
            .shadow(color: Color.accentColor.opacity(0.10), radius: 16, y: 8)
        }
        .buttonStyle(CompanionSpringPressStyle())
        .accessibilityIdentifier("together-work")
    }

    private func featureIconBadge(icon: String, label: String, tint: Color) -> some View {
        Image(systemName: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tint.opacity(0.18), lineWidth: 0.6)
            )
            .accessibilityLabel(label)
    }

    /// iOS 独有「此刻状态」胶囊条：一键告诉她我现在在专注/在路上/吃饭/小憩/听歌/运动，
    /// 经 CEP v2 POST /device/life-signals（含 removed_card_keys 原子切换/撤销）实时送达，并点亮灵动岛倒计时。
    private var momentPresenceStripCard: some View {
        let active = lifeSignals.activePresence
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("此刻状态", systemImage: "sparkle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if let active, !active.isExpired() {
                    Button {
                        Task {
                            await lifeSignals.clearPresence(config: config, tokenStore: tokenStore)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(active.preset.title) · 剩 \(active.remainingMinutes())m")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("结束当前状态")
                } else if let hint = lifeSignals.presenceFeedback, !hint.isEmpty {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("点一下告诉她")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(UserPresencePreset.allCases) { preset in
                        let isSelected = (active?.preset == preset && active?.isExpired() == false)
                        Button {
                            Task {
                                await lifeSignals.activatePresence(
                                    preset,
                                    config: config,
                                    tokenStore: tokenStore
                                )
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: preset.symbolName)
                                    .font(.caption.weight(.semibold))
                                Text(preset.title)
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(Color(.secondarySystemGroupedBackground).opacity(0.92)),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isSelected ? Color.accentColor : Color(.separator).opacity(0.28),
                                    lineWidth: 0.7
                                )
                            )
                        }
                        .buttonStyle(CompanionSpringPressStyle())
                        .disabled(lifeSignals.isUpdatingPresence)
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .companionGlassCard(cornerRadius: 22, padding: 15)
    }

    /// 第二排宽裕双列：一起读 + 陪伴地图 / 手记轻入口（不再与底部分栏重复堆砌大卡）
    private var readAndSpacesRow: some View {
        HStack(spacing: 12) {
            if CEPEcosystemStore.shared.availability.readTogetherAvailable {
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    presentingTogether = .read
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "book.fill")
                            .font(.title2)
                            .foregroundStyle(.indigo)
                            .frame(width: 42, height: 42)
                            .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("一起读")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("共读书架随读随聊")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .companionGlassCard(cornerRadius: 22, padding: 16)
                }
                .buttonStyle(CompanionSpringPressStyle())
                .accessibilityIdentifier("together-read")
            }

            Button {
                HapticEngine.shared.performMapStyle("light")
                if let onSelectTab {
                    onSelectTab(.notebook)
                } else {
                    showingNotebook = true
                }
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "book.pages.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                        .frame(width: 42, height: 42)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("手记与瞬间")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("记录此刻与心情")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .companionGlassCard(cornerRadius: 22, padding: 16)
            }
            .buttonStyle(CompanionSpringPressStyle())
            .accessibilityIdentifier("home-open-notebook")
        }
    }

    /// 紧凑型陪伴游戏预览卡：首页绝不展开 62 款长列表，仅展示 4 款精选横向微卡 + 进入游戏大厅。
    private var compactGamesPreviewCard: some View {
        let games: [HomeModel.GameRow] = {
            if case .loaded(let snap) = model.phase { return snap.games.filter(\.enabled) }
            return []
        }()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("陪伴游戏", systemImage: "gamecontroller.fill")
                    .font(.headline)
                Spacer()
                if !games.isEmpty {
                    Text("\(games.count) 款可玩")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Button {
                    HapticEngine.shared.performMapStyle("light")
                    if let onSelectTab {
                        onSelectTab(.games)
                    } else {
                        showingGameLobby = true
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("全部")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                }
                .accessibilityIdentifier("home-open-game-lobby")
            }

            if !games.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(games.prefix(6)) { game in
                            Button {
                                HapticEngine.shared.performMapStyle("light")
                                if let onSelectTab {
                                    onSelectTab(.games)
                                } else {
                                    showingGameLobby = true
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    GameEmblemBadge(gameKind: game.id, displayName: game.title, size: 32)
                                    Text(game.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                            }
                            .buttonStyle(CompanionSpringPressStyle())
                        }
                    }
                }
            } else {
                Button {
                    if let onSelectTab {
                        onSelectTab(.games)
                    } else {
                        showingGameLobby = true
                    }
                } label: {
                    HStack {
                        Text("进入游戏大厅，与伙伴来一局")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .companionGlassCard(cornerRadius: 24, padding: 18)
    }

    @ViewBuilder
    private var connectionFailureBannerIfNeeded: some View {
        switch model.phase {
        case .degraded(let message):
            VStack(alignment: .leading, spacing: 10) {
                Label("连接受限", systemImage: "info.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                UnconnectedGuidanceView(onRepair: onRepair)
            }
            .companionGlassCard(cornerRadius: 22, padding: 16)
        case .failure(let presentation):
            VStack(alignment: .leading, spacing: 10) {
                Label(presentation.title, systemImage: "wifi.exclamationmark")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                if let detail = presentation.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button("重试连接") {
                        Task { await model.refresh() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("重新配对") {
                        onRepair()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .companionGlassCard(cornerRadius: 22, padding: 16)
        case .idle, .loading, .loaded:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusCard: some View {
        switch model.phase {
        case .idle, .loading:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在读取网关状态…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .loaded(let snapshot):
            VStack(alignment: .leading, spacing: 10) {
                Label("已连接网关", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                infoRow("网关地址", model.baseURLText)
                infoRow("协议代际", snapshot.generationLabel)
                if let path = snapshot.executionPath {
                    infoRow("执行路径", path)
                }
                infoRow("接口版本", snapshot.apiVersion)
                if let version = snapshot.gatewayVersion {
                    infoRow("网关版本", version)
                }
                infoRow("本机设备名", snapshot.localDeviceName)
                if let reported = snapshot.reportedDeviceName {
                    infoRow("网关上报设备", reported)
                }
                infoRow("往返延迟", String(snapshot.latencyMilliseconds) + " ms")
                if let paired = snapshot.paired {
                    infoRow("服务端配对态", paired ? "已配对" : "未配对")
                }
                if let sessions = snapshot.activeSessions {
                    infoRow("在线会话", String(sessions))
                }
                if let reality = snapshot.realitySummary {
                    infoRow("reality", reality)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))

        case .degraded(let message):
            VStack(alignment: .leading, spacing: 10) {
                Label("该端点未在服务端启用", systemImage: "info.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // A2：不改「打不开/空白」，补分步引导；重新配对复用本页既有 onRepair。
                UnconnectedGuidanceView(onRepair: onRepair)
            }
            .modifier(HomeCard())

        case .failure(let presentation):
            VStack(alignment: .leading, spacing: 10) {
                Label(presentation.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                if let detail = presentation.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // A2：未连接空态改为「先在电脑端启动插件」分步引导（三页共用同一份文案）。
                UnconnectedGuidanceView(onRepair: onRepair)
            }
            .modifier(HomeCard())
        }
    }

    private func gamesCard(_ snapshot: HomeModel.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("陪伴游戏", systemImage: "gamecontroller.fill")
                    .font(.headline)
                Spacer(minLength: 8)
                Text(gamesBadge(snapshot))
                    .font(.caption)
                    .foregroundStyle(snapshot.games.isEmpty ? Color.secondary : Color.green)
            }
            if snapshot.games.isEmpty {
                Text("网关未上报游戏清单（games.games 为空）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.games) { game in
                    gameRow(game)
                }
            }
            if let reason = snapshot.gamesReason {
                Text("阻塞：" + reason)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            NavigationLink {
                GameLobbyView(config: config, tokenStore: tokenStore)
            } label: {
                Label("进入游戏大厅", systemImage: "gamecontroller")
            }
            .font(.callout)
            .padding(.top, 2)
        }
        .modifier(HomeCard())
    }

    private func gamesBadge(_ snapshot: HomeModel.Snapshot) -> String {
        let total = snapshot.games.count
        let enabled = snapshot.games.filter(\.enabled).count
        if total == 0 { return "无" }
        return String(enabled) + "/" + String(total) + " 可用"
    }

    private func gameRow(_ game: HomeModel.GameRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: game.enabled ? "gamecontroller.fill" : "gamecontroller")
                .foregroundStyle(game.enabled ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(game.title)
                    .font(.callout)
                if let detail = game.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let mode = game.mode, !mode.isEmpty {
                Text(mode)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(game.enabled ? "可用" : "未启用")
                .font(.caption2)
                .foregroundStyle(game.enabled ? Color.green : Color.secondary)
        }
    }

    private func devicesCard(_ snapshot: HomeModel.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("已配对设备", systemImage: "iphone.gen2")
                .font(.headline)
            if snapshot.devices.isEmpty {
                Text("服务端未上报设备清单。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.devices) { device in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(device.online == true ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(device.name)
                            .font(.callout)
                        Spacer(minLength: 0)
                        Text(device.online == true ? "在线" : "离线")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .modifier(HomeCard())
    }

    private func capabilitiesCard(_ snapshot: HomeModel.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("服务端能力位", systemImage: "switch.2")
                .font(.headline)
            if snapshot.capabilities.isEmpty {
                Text("网关未上报 capabilities。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(snapshot.capabilities) { row in
                        capabilityChip(row)
                    }
                }
            }
            // M36：V2-only 能力明确不支持时给出诚实文案（「仅存本机 · 未同步」等），
            // 不出成功态、不回显服务端 id（docs/15 §5 降级矩阵）。
            if !snapshot.degradationRows.isEmpty {
                Divider()
                ForEach(snapshot.degradationRows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.title)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(row.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(row.title + "：" + row.note)
                }
            }
        }
        .modifier(HomeCard())
    }

    private func capabilityChip(_ row: HomeModel.CapabilityRow) -> some View {
        let enabled = row.enabled == true
        return Text(row.title)
            .font(.footnote)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .foregroundStyle(enabled ? Color.green : Color.secondary)
            .background(
                (enabled ? Color.green : Color.gray).opacity(0.14),
                in: Capsule()
            )
            .accessibilityLabel(row.title + (enabled ? "可用" : "不可用"))
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
        }
    }
}

/// 首页系统面板（搜索 / 关于与系统）。
private enum HomeSystemSheet: String, Identifiable {
    case search
    case about

    var id: String { rawValue }
}

/// 实时陪伴空间入口（「与你」统一承载语音/聊天/一起看/电脑画面；「一起读」保持独立共读体验）。
private enum TogetherPresentation: Identifiable, Equatable {
    case withYou(WithYouLaunchMode)
    case read

    var id: String {
        switch self {
        case .withYou(let mode): return "withYou-\(mode)"
        case .read: return "read"
        }
    }
}

/// 首页卡片统一外观（圆角 22 + 二级背景 + 左对齐拉满宽度）。
private struct HomeCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}


/// 天气码 → 视觉主题（M41）。映射表**刻意放在 App 层**：
/// CompanionKit 只负责 WMO 码解析与文本兜底（`WMOWeatherCode`），不掺 UI 主题。
struct AtmosphereTheme: Equatable {
    let kind: WeatherConditionKind
    let title: String
    let icon: String
    let top: Color
    let bottom: Color
    let accent: Color

    /// 漂移时长与上游氛围画布一致（BotanicalAtmosphereCanvas.kt:266，12000ms Linear）。
    static let driftSeconds: Double = 12

    /// 优先 WMO 码；码缺失/未知回落既有文本天气；两者都没有返回 nil（不渲染，行为与现状一致）。
    static func resolve(weather: CompanionWeather?) -> AtmosphereTheme? {
        guard let weather else { return nil }
        if let byCode = theme(forCode: weather.weatherCode) { return byCode }
        let textKind = WMOWeatherCode.kind(fromText: weather.condition ?? weather.label)
        guard textKind != .unknown else { return nil }
        return theme(for: textKind)
    }

    /// 码 → 主题（WMO 分段：晴 / 多云 / 阴 / 雾 / 毛毛雨 / 雨 / 雪 / 阵雨 / 雷暴）。
    static func theme(forCode code: Int?) -> AtmosphereTheme? {
        guard let code else { return nil }
        switch code {
        case 0: return theme(for: .clear)
        case 1, 2: return theme(for: .partlyCloudy)
        case 3: return theme(for: .cloudy)
        case 45, 48: return theme(for: .fog)
        case 51...57: return theme(for: .drizzle)
        case 61...67: return theme(for: .rain)
        case 71...77, 85, 86: return theme(for: .snow)
        case 80...82: return theme(for: .showers)
        case 95...99: return theme(for: .thunderstorm)
        default: return nil
        }
    }

    static func theme(for kind: WeatherConditionKind) -> AtmosphereTheme? {
        switch kind {
        case .clear:
            return AtmosphereTheme(kind: .clear, title: "晴", icon: "sun.max.fill",
                                   top: Color(red: 0.99, green: 0.90, blue: 0.70),
                                   bottom: Color(red: 0.98, green: 0.78, blue: 0.52),
                                   accent: Color(red: 1.00, green: 0.72, blue: 0.30))
        case .partlyCloudy:
            return AtmosphereTheme(kind: .partlyCloudy, title: "多云", icon: "cloud.sun.fill",
                                   top: Color(red: 0.86, green: 0.91, blue: 0.96),
                                   bottom: Color(red: 0.70, green: 0.80, blue: 0.90),
                                   accent: Color(red: 0.55, green: 0.68, blue: 0.82))
        case .cloudy:
            return AtmosphereTheme(kind: .cloudy, title: "阴", icon: "cloud.fill",
                                   top: Color(red: 0.78, green: 0.80, blue: 0.83),
                                   bottom: Color(red: 0.60, green: 0.63, blue: 0.68),
                                   accent: Color(red: 0.48, green: 0.52, blue: 0.58))
        case .fog:
            return AtmosphereTheme(kind: .fog, title: "雾", icon: "cloud.fog.fill",
                                   top: Color(red: 0.88, green: 0.88, blue: 0.86),
                                   bottom: Color(red: 0.72, green: 0.74, blue: 0.74),
                                   accent: Color(red: 0.62, green: 0.66, blue: 0.66))
        case .drizzle:
            return AtmosphereTheme(kind: .drizzle, title: "毛毛雨", icon: "cloud.drizzle.fill",
                                   top: Color(red: 0.76, green: 0.84, blue: 0.89),
                                   bottom: Color(red: 0.56, green: 0.68, blue: 0.78),
                                   accent: Color(red: 0.40, green: 0.58, blue: 0.72))
        case .rain:
            return AtmosphereTheme(kind: .rain, title: "雨", icon: "cloud.rain.fill",
                                   top: Color(red: 0.66, green: 0.75, blue: 0.83),
                                   bottom: Color(red: 0.42, green: 0.55, blue: 0.68),
                                   accent: Color(red: 0.30, green: 0.45, blue: 0.60))
        case .snow:
            return AtmosphereTheme(kind: .snow, title: "雪", icon: "snowflake",
                                   top: Color(red: 0.92, green: 0.95, blue: 0.99),
                                   bottom: Color(red: 0.78, green: 0.86, blue: 0.95),
                                   accent: Color(red: 0.66, green: 0.78, blue: 0.92))
        case .showers:
            return AtmosphereTheme(kind: .showers, title: "阵雨", icon: "cloud.heavyrain.fill",
                                   top: Color(red: 0.72, green: 0.79, blue: 0.85),
                                   bottom: Color(red: 0.48, green: 0.60, blue: 0.71),
                                   accent: Color(red: 0.36, green: 0.50, blue: 0.64))
        case .thunderstorm:
            return AtmosphereTheme(kind: .thunderstorm, title: "雷暴", icon: "cloud.bolt.rain.fill",
                                   top: Color(red: 0.55, green: 0.58, blue: 0.68),
                                   bottom: Color(red: 0.33, green: 0.36, blue: 0.48),
                                   accent: Color(red: 0.85, green: 0.78, blue: 0.40))
        case .unknown:
            return nil
        }
    }
}

/// 氛围画布（M41）：装饰性渐变 + 天气图标/文案。无主题（无天气）时不占位。
/// 动效遵循 Reduce Motion（与 docs/03 §无障碍一致）。
struct AtmosphereCanvasView: View {
    let theme: AtmosphereTheme?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drifting = false

    var body: some View {
        if let theme {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [theme.top, theme.bottom],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle()
                    .fill(theme.accent.opacity(0.35))
                    .frame(width: 140, height: 140)
                    .offset(x: drifting ? 210 : 120, y: drifting ? -12 : 8)
                    .blur(radius: 12)
                HStack(spacing: 6) {
                    Image(systemName: theme.icon)
                    Text(theme.title)
                        .font(.footnote.weight(.medium))
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.18), in: Capsule())
                .padding(12)
            }
            .frame(height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("氛围天气：" + theme.title)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: AtmosphereTheme.driftSeconds).repeatForever(autoreverses: true)) {
                    drifting = true
                }
            }
        }
    }
}

/// 首页氛围条（M41）：自取 `/companion/presence` 的天气；端点未启用时
/// `fetchCompanionPresence` 返回 fallback（无 weather），本视图不渲染 —— 行为与现状一致。
///
/// M42：页面可见期间按 `AtmospherePollingPolicy`（默认 60s）轮询；`.task` 随视图消失取消即停，
/// 失败保留上一次天气并静默（不弹错、不缩短间隔制造重试风暴）；间隔可注入以便测试/预览。
struct AtmosphereBanner: View {
    let config: GatewayConfig
    let tokenStore: any TokenStore
    /// 轮询策略（默认 60s；测试/预览可注入更短间隔）。
    var polling: AtmospherePollingPolicy = .standard

    @State private var state = AtmospherePollState()

    var body: some View {
        AtmosphereCanvasView(theme: AtmosphereTheme.resolve(weather: state.weather))
            .task { await pollLoop() }
    }

    /// 取一次 → 等下一次（失败退让、成功按基础间隔）；任务取消即返回，不留悬挂 Task。
    @MainActor
    private func pollLoop() async {
        guard config.hasConfiguredBaseURL else { return }   // 未配对：不启动循环，避免空转
        guard state.begin() else { return }                 // 已有一条轮询：不叠第二条
        defer { state.end() }
        let client = GatewayClient(
            baseURL: config.baseURL,
            tokenProvider: { [tokenStore] in await tokenStore.read().accessToken }
        )
        while !Task.isCancelled {
            do {
                let presence = try await client.fetchCompanionPresence()
                state.apply(weather: presence.weather)
                if !presence.isFallback {
                    let tempText = presence.weather?.temperatureC.map { String(format: "%.0f°C", $0) }
                    let condText = presence.weather?.resolvedConditionLabel
                    let weatherSummary = [condText, tempText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                    WidgetSharedStore.publishCompanionPresence(
                        companionName: presence.roleName,
                        companionCity: presence.localCity,
                        companionWeather: weatherSummary.isEmpty ? nil : weatherSummary,
                        companionStatus: presence.activity ?? presence.moodLabel,
                        userCity: presence.userCity,
                        distanceKM: presence.distanceKM
                    )
                }       // 无 weather 的 fallback 保留旧值
            } catch {
                state.fail()                                 // 静默：保留上一次值，不弹错
            }
            do {
                let baseDelay = state.nextDelay(policy: polling)
                let powerFloor = PowerMotionController.shared.state.atmospherePollSeconds
                try await Task.sleep(for: .seconds(max(baseDelay, powerFloor)))
            } catch {
                return                                       // 页面消失（任务取消）即停
            }
        }
    }
}

// MARK: - A2 未连接分步引导（首页 / 地图 / 游戏大厅共用）

/// A2：未连接空态的统一步骤引导。三页同一原因共用这一份文案，避免各写一套。
/// 步骤正文直接复用 Kit PairingTroubleshooting 既有第 1、2 条（电脑端插件、两端网络），
/// 不发明新说法；只在页面确有既有「重新配对」入口时才渲染按钮（无入口时不出按钮，避免虚假按钮）。
/// 本批约束禁止新建 App 文件，故该小 helper 落在首页文件末尾（不新增 pbxproj 条目）。
struct UnconnectedGuidanceView: View {
    /// 页面既有的「重新配对」入口；nil = 本页没有该入口，只显示步骤。
    var onRepair: (() -> Void)? = nil

    private static let steps: [PairingTroubleshootingStep] = Array(PairingTroubleshooting.steps.prefix(2))

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("先在电脑端启动插件", systemImage: "desktopcomputer")
                .font(.callout.weight(.semibold))
            Text("手机这边已就绪，但还没连上电脑端的陪伴插件。按下面两步检查：")
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(Self.steps) { step in
                HStack(alignment: .top, spacing: 10) {
                    Text(String(step.index))
                        .font(.caption.weight(.bold))
                        .frame(width: 22, height: 22)
                        .background(Color.accentColor.opacity(0.16), in: Circle())
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.title)
                            .font(.subheadline.weight(.semibold))
                        Text(step.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if let onRepair {
                Button("重新配对") { onRepair() }
                    .buttonStyle(.bordered)
                    .accessibilityHint("回到配对页重新填写地址或扫码")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

