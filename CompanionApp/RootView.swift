import Combine
import SwiftUI
import UserNotifications
import CompanionKit

/// 根视图：按「已配对 / 未配对」分流。
///
/// - 已配对：Keychain 里读得到 access token → 首页/设置双 Tab（首页沿用原有 /status 路径）。
/// - 未配对：PairingView（/health 预检 + /pair）。
/// 主题模式与强调色在本层应用（被设置页修改后立即全局生效）；设置页退出配对复用 RootModel.unpair。
///
/// M14c：主线程零启动 IO —— 配置/设置读取、JSON 解码、目录查询、URLSession 构造与 Keychain
/// 全部移到首帧之后的 async 引导；首帧只渲染既有的「正在读取配对状态…」占位，
/// 用户可见状态、顺序与内容不变（唯一差别是该占位可能多停留几毫秒）。
struct RootView: View {
    @State private var model = RootModel()
    /// M43：顶层统一路由（深链 + 通知点击）；Tab 选择也由它持有。
    @State private var router = AppRouter()
    /// M24：全局 tint 的唯一来源（ThemePreference -> CompanionThemeEngine.resolve）。
    /// M9 的 4 色彩板枚举（M28 已删除）不再参与全局着色。
    @State private var themeSettings = ThemeSettingsModel()
    @State private var routeSelector = RouteAutoSelector()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
        .task {
            await model.bootstrap()
            if let cfg = model.config {
                routeSelector.start(config: cfg)
            }
            installNotificationRouting()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await routeSelector.selectBestRouteNow() }
                if model.session == .paired, let cfg = model.config {
                    CEPEcosystemStore.shared.activateServer(config: cfg)
                    EventsStreamController.shared.start(config: cfg, tokenStore: model.tokenStore)
                    Task { await CEPEcosystemStore.shared.refresh(config: cfg, tokenStore: model.tokenStore) }
                    Task { await LifeSignalsController.shared.syncIfNeeded(config: cfg, tokenStore: model.tokenStore) }
                }
            } else if phase == .background {
                EventsStreamController.shared.stop()
                _ = BackgroundRefreshCoordinator.shared.scheduleNextRefresh()
            }
        }
        .onOpenURL { url in
            // M43：顶层统一接深链，冷启动与热启动都走这里（settings / games / game/room）。
            _ = router.handle(url)
        }
        .onChange(of: model.session) { _, session in
            switch session {
            case .paired:
                router.markPaired()
                if let cfg = model.config {
                    CEPEcosystemStore.shared.activateServer(config: cfg)
                    EventsStreamController.shared.start(config: cfg, tokenStore: model.tokenStore)
                    Task { await CEPEcosystemStore.shared.refresh(config: cfg, tokenStore: model.tokenStore, force: true) }
                    Task { await LifeSignalsController.shared.syncIfNeeded(config: cfg, tokenStore: model.tokenStore) }
                }
            case .unpaired:
                EventsStreamController.shared.stop()
                LiveActivityCoordinator.shared.endAll()
                CEPEcosystemStore.shared.reset()
                router.markUnpaired()
            case .checking:
                break
            }
        }
        .onAppear {
            // M14c 冷启动阶段 2：根视图首帧已提交（onAppear 于首次布局后触发）。
            PerformanceTrace.shared.mark(.firstFrame)
            print("[LaunchTrace] firstFrame " + (PerformanceTrace.shared.formattedSummary() ?? ""))
        }
        .preferredColorScheme(model.settingsModel?.colorScheme)
        .tint(PowerMotionController.shared.appleAccent(isDark: colorScheme == .dark))
        // 设置页持有另一个 ThemeSettingsModel 实例：写完偏好后发通知，本实例重读，tint 立即全局生效。
        .onReceive(NotificationCenter.default.publisher(for: ThemeSettingsModel.preferenceDidChange)) { _ in
            themeSettings.reload()
        }
        .overlay(alignment: .bottom) { routerNotice }
        // 鉴权过期终态：全 App 顶部横幅（首页/设置/配对页都可见），文案与判定以 Kit 为准。
        .overlay(alignment: .top) { authExpiryBanner }
    }

    /// AUTH_EXPIRED 终态的全局展示（Kit `AuthExpiryPresentation`）：
    /// - 文案 = `AuthExpiryReason.userMessage`，App 不自编；
    /// - 恢复入口 = 清 Keychain 失效令牌并回配对页（R7：令牌只经 Keychain 清除）；
    /// - 已回到配对页时保留说明、隐藏按钮，配对成功后由 `AppRouter.markPaired()` 清空。
    @ViewBuilder
    private var authExpiryBanner: some View {
        if let expiry = router.authExpiry {
            VStack(alignment: .leading, spacing: 8) {
                Label(expiry.message, systemImage: "person.crop.circle.badge.exclamationmark")
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.session == .paired {
                    Button(expiry.actionTitle) {
                        Task { await model.unpair() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    /// M43：通知 delegate 是 App 层唯一与 UNUserNotificationCenter 的耦合点
    /// （实现见 System/NotificationCenterAdapter.swift）；点击后回主线程交给 AppRouter。
    private func installNotificationRouting() {
        UNUserNotificationCenter.current().delegate = CompanionNotificationDelegate.shared
        CompanionNotificationDelegate.shared.onTap = { outcome in
            router.handleNotificationTap(outcome)
        }
    }

    /// 深链/通知路由的全局中文提示；3 秒后自动消失。
    @ViewBuilder
    private var routerNotice: some View {
        if let notice = router.notice {
            Text(notice)
                .font(.footnote)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .task(id: notice) {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    router.clearNotice()
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.session {
        case .checking:
            checkingView
        case .unpaired:
            if let config = model.config {
                NavigationStack {
                    PairingView(
                        config: config,
                        tokenStore: model.tokenStore,
                        router: router,
                        onPaired: { model.markPaired() }
                    )
                }
            } else {
                checkingView
            }
        case .paired:
            if let config = model.config, let settingsModel = model.settingsModel {
                let ecosystem = CEPEcosystemStore.shared.availability
                TabView(selection: $router.selectedTab) {
                    NavigationStack {
                        HomeView(
                            config: config,
                            tokenStore: model.tokenStore,
                            onRepair: { Task { await model.unpair() } },
                            onUnpair: { Task { await model.unpair() } },
                            onOpenSettings: { router.selectedTab = AppTab.settings.rawValue },
                            onSelectTab: { tab in router.selectedTab = tab.rawValue },
                            router: router,
                            savedPlacesRepository: model.savedPlacesRepository,
                            anniversaryRepository: model.anniversaryRepository,
                            diaryRepository: model.diaryRepository,
                            onAuthExpired: { presentation in router.markAuthExpired(presentation) }
                        )
                    }
                    .tabItem { Label("陪伴", systemImage: "sparkles") }
                    .tag(AppTab.home.rawValue)

                    // 未在电脑端安装陪伴游戏 CEP 插件时，自动隐藏「游戏」分栏（用户侧无感）
                    if ecosystem.gamesAvailable {
                        GameLobbyTabRoot(
                            config: config,
                            tokenStore: model.tokenStore,
                            router: router
                        )
                        .tabItem { Label("游戏", systemImage: "gamecontroller.fill") }
                        .tag(AppTab.games.rawValue)
                    }

                    // 未在电脑端安装陪伴地图 CEP 插件时，自动隐藏「地图」分栏（用户侧无感）
                    if ecosystem.mapAvailable {
                        MapStageView(
                            config: config,
                            tokenStore: model.tokenStore,
                            savedPlacesRepository: model.savedPlacesRepository,
                            embeddedInTab: true,
                            onExitToHome: { router.selectedTab = AppTab.home.rawValue }
                        )
                        .tabItem { Label("地图", systemImage: "globe.asia.australia.fill") }
                        .tag(AppTab.map.rawValue)
                    }

                    NavigationStack {
                        NotebookView(
                            config: config,
                            tokenStore: model.tokenStore,
                            repository: model.diaryRepository
                        )
                    }
                    .tabItem { Label("手记", systemImage: "book.pages.fill") }
                    .tag(AppTab.notebook.rawValue)

                    NavigationStack {
                        SettingsView(
                            model: settingsModel,
                            onSignedOut: { Task { await model.unpair() } },
                            router: router
                        )
                    }
                    .tabItem { Label("设置", systemImage: "gearshape.fill") }
                    .tag(AppTab.settings.rawValue)
                }
                .onChange(of: ecosystem) { _, next in
                    if router.selectedTab == AppTab.games.rawValue && !next.gamesAvailable {
                        router.selectedTab = AppTab.home.rawValue
                    } else if router.selectedTab == AppTab.map.rawValue && !next.mapAvailable {
                        router.selectedTab = AppTab.home.rawValue
                    }
                }
            } else {
                checkingView
            }
        }
    }

    private var checkingView: some View {
        ProgressView("正在读取配对状态…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 底部「游戏」分栏容器：持有独立 NavigationStack，并承接深链直入原生棋盘。
private struct GameLobbyTabRoot: View {
    let config: GatewayConfig
    let tokenStore: any TokenStore
    let router: AppRouter
    @State private var deepLinkBoardLink: GameRoomLink?
    @State private var showingDeepLinkBoard = false

    var body: some View {
        NavigationStack {
            GameLobbyView(
                config: config,
                tokenStore: tokenStore,
                initialRoomLink: router.pendingGameRoomLink,
                onDeepLinkBoard: { link in
                    deepLinkBoardLink = link
                    showingDeepLinkBoard = true
                    router.pendingGameRoomLink = nil
                }
            )
            .navigationDestination(isPresented: $showingDeepLinkBoard) {
                if let link = deepLinkBoardLink {
                    NativeGameBoardView(link: link, config: config, tokenStore: tokenStore)
                }
            }
        }
    }
}

/// 根状态机：只做「Keychain 有没有令牌 → 分流」与退出清库，不碰任何网络逻辑
/// （网络在 PairingModel / HomeModel / SettingsModel，符合「View 不直接发请求」的架构口径）。
///
/// M14c：`init` 不再做任何 IO（原实现在主线程读 UserDefaults + JSON 解码 + 构造 URLSession）；
/// 全部工作由 `bootstrap()` 在首帧之后执行，且读盘/解码在后台任务里。
@MainActor
@Observable
final class RootModel {
    /// 会话分流状态。
    enum Session: Equatable {
        case checking
        case unpaired
        case paired
    }

    private(set) var session: Session = .checking
    private(set) var config: GatewayConfig?
    private(set) var settingsModel: SettingsModel?
    /// P1：本机 SQLite 数据库（在 bootstrap 的后台预读里打开，主线程不做阻塞 IO）。
    private(set) var appDatabase: AppDatabase?
    /// P1：常用地点仓储；库打不开时为 nil（面板走中文降级说明）。
    private(set) var savedPlacesRepository: (any SavedPlaceRepository)?
    /// P1：纪念日仓储；库打不开时为 nil（面板与小组件字段走中文降级/保留旧值）。
    private(set) var anniversaryRepository: (any AnniversaryRepository)?
    private(set) var diaryRepository: (any DiaryEntryRepository)?
    /// 设置页状态机（根层持有：主题/色板需在 RootView 全局应用，退出配对也走同一 Keychain）。
    let tokenStore = KeychainTokenStore()

    init() {}

    /// 启动引导：Keychain 配对态与后台预读并行，全部完成后才切到配对页/首页。
    func bootstrap() async {
        async let tokens = tokenStore.read()
        let prefetched = await Task.detached(priority: .userInitiated) { Self.prefetchLaunchState() }.value
        // 主线程只做装配（值已在后台读好，URLSession 也在后台创建）。
        let config = GatewayConfig(prefetched: prefetched.config, defaults: .standard)
        let settingsModel = SettingsModel(
            config: config,
            tokenStore: tokenStore,
            preloadedSettings: prefetched.settings,
            cachesDirectory: prefetched.cachesDirectory,
            tempDirectory: prefetched.tempDirectory,
            transport: prefetched.transport
        )
        let loadedTokens = await tokens
        self.config = config
        self.settingsModel = settingsModel
        self.appDatabase = prefetched.appDatabase
        self.savedPlacesRepository = prefetched.appDatabase.database.map {
            SQLiteSavedPlaceRepository(database: $0)
        }
        self.anniversaryRepository = prefetched.appDatabase.database.map {
            SQLiteAnniversaryRepository(database: $0)
        }
        // 游戏手记草稿（v4 diary_entries）复用同一个本机主库；库打不开时 store 走目录内自建库降级。
        GameDiarySupport.database = prefetched.appDatabase.database
        self.diaryRepository = prefetched.appDatabase.database.map { SQLiteDiaryEntryRepository(database: $0) }
        GameStatsSupport.repository = prefetched.appDatabase.database.map { SQLiteGameStatsRepository(database: $0) }
        PersistenceTrioSupport.configure(database: prefetched.appDatabase.database)
        session = loadedTokens.isEmpty ? .unpaired : .paired
        // M14c 冷启动阶段 3：配对态就绪（首屏内容可渲染）。
        PerformanceTrace.shared.mark(.pairingReady)
        print("[LaunchTrace] pairingReady " + (PerformanceTrace.shared.formattedSummary() ?? ""))
    }

    func markPaired() {
        session = .paired
    }

    /// 退出配对 / 重新配对共用：清 Keychain 后回配对页（地址保留在 GatewayConfig）。
    func unpair() async {
        // M17：退出配对 = 会话结束，必须停掉位置共享（上游 LocationShareService.kt:304-326）。
        LocationShareController.shared.stop(reason: .sessionEnded)
        await tokenStore.clear()
        session = .unpaired
    }

    /// 后台预读的启动数据（全部 Sendable；不含令牌）。
    private struct LaunchPrefetch: Sendable {
        let config: GatewayConfig.Prefetched
        let settings: AppSettings
        let cachesDirectory: URL
        let tempDirectory: URL
        let transport: URLSessionTransport
        let appDatabase: AppDatabase
    }

    /// 在后台线程完成：UserDefaults 读取、设置 JSON 解码、目录查询、URLSession 构造。
    private nonisolated static func prefetchLaunchState() -> LaunchPrefetch {
        let fm = FileManager.default
        return LaunchPrefetch(
            config: GatewayConfig.prefetch(),
            settings: SettingsStore().load(),
            cachesDirectory: fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory,
            tempDirectory: fm.temporaryDirectory,
            transport: URLSessionTransport(),
            appDatabase: Self.openDatabase()
        )
    }

    /// 后台线程打开本机库并迁移到最新版；失败返回降级态（不 crash、不静默退化成内存库）。
    private nonisolated static func openDatabase() -> AppDatabase {
        do {
            let url = try AppDatabase.defaultPath()
            return AppDatabase(path: url.path)
        } catch {
            return AppDatabase(unavailable: .openFailed(reason: "无法准备本地数据库目录：\(error.localizedDescription)"))
        }
    }
}
