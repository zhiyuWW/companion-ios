import Foundation
import Observation
import UserNotifications
import CompanionKit

/// 顶层统一路由（M43，App 层）。
///
/// 深链入口：RootView 的 `.onOpenURL`（冷启动与热启动都覆盖）；
/// 通知入口：`CompanionNotificationDelegate` 的 `didReceive`（见 System/NotificationCenterAdapter.swift）。
/// 本类型只持有"去哪儿"与"一句中文提示"，不碰网络、不伪造页面：
/// 没有独立可重入页面的目标（通话/一起看/旅途）如实回首页并说明。
/// 底部 5 分栏（Apple HIG 标准顶层信息架构）。
enum AppTab: Int, CaseIterable, Sendable {
    case home = 0
    case games = 1
    case map = 2
    case notebook = 3
    case settings = 4
}

@MainActor
@Observable
final class AppRouter {
    /// 当前 Tab（0 陪伴 / 1 游戏 / 2 地图 / 3 手记 / 4 设置）；RootView 的 TabView 直接绑定它。
    var selectedTab: Int = AppTab.home.rawValue
    /// 全局中文提示（未识别深链/通知、未配对等），RootView 底部展示 3 秒。
    private(set) var notice: String?
    /// 待处理房间深链：HomeView 据此打开大厅并 prefill + 自动加入。
    var pendingGameRoomLink: GameRoomLink?
    /// 待处理扫码配对 / 一键配置链接（系统相机扫 `companion://pair?...` 或 `companion://setup?...`）。
    var pendingSetupLink: SetupLinkPayload?
    /// 待打开游戏大厅（companion://games 或 games 通知）。
    var openGameLobby: Bool = false
    /// M46：其它 Tab（设置内搜索）请求首页打开某个功能页 / 快捷面板。
    /// 首页 onAppear 与 onChange 都会消费并清空；冷启动/切 Tab 时序不确定，所以两处都兜住。
    var pendingHomeOpen: SearchDestination?
    /// M50：通知点按 call/watch 请求首页复用既有房间入口发起房间（值来自
    /// `CompanionNotificationTap.action(for:isPaired:)` 的 `.startRoom`）。
    /// 首页消费后调用本页既有的 `showingCall` / `presentingTogether` 入口——同一 `CallView`/
    /// `WatchTogetherView` 与其 `.task` 建房主链，不复制第二套建房逻辑。
    var pendingNotificationRoom: CompanionNotificationTarget?
    /// 是否已配对（RootView 按 RootModel.session 同步）。
    var isPaired: Bool = false
    /// 鉴权过期终态（Kit `AuthExpiryPresentation.resolve` 判定）：RootView 顶部横幅展示
    /// Kit 的中文文案 + 「重新配对」入口。nil = 正常态。
    ///
    /// 只在配对成功时清空（`markPaired`，恢复后回正常态）；
    /// 用户点「重新配对」后进入未配对态时**保留**说明，让配对页用户知道为什么被踢回来。
    private(set) var authExpiry: AuthExpiryPresentation?
    /// 冷启动时深链可能先于配对态就绪到达：先暂存，配对后补放。
    private var deferredRoute: DeepLinkRouter.Route?

    /// App 层唯一深链入口；返回解析结果便于调用方断言/日志。
    @discardableResult
    func handle(_ url: URL) -> DeepLinkRouter.Route {
        let route = DeepLinkRouter.route(for: url)
        apply(route)
        return route
    }

    /// 应用一条路由。未配对时暂存（冷启动顺序不固定），配对后由 markPaired 补放。
    func apply(_ route: DeepLinkRouter.Route) {
        if case .setupLink(let payload) = route {
            pendingSetupLink = payload
            if isPaired {
                notice = "已收到新的配对链接；如需重新配对请先在设置中退出当前会话。"
            }
            return
        }
        // 首页目标不依赖配对态：根页永远可达，小组件点按必须始终生效，不参与冷启动暂存。
        guard isPaired || route == .home else {
            deferredRoute = route
            return
        }
        deferredRoute = nil
        switch route {
        case .home:
            selectedTab = AppTab.home.rawValue
            openGameLobby = false
        case .settings:
            selectedTab = AppTab.settings.rawValue
        case .gameLobby:
            if CEPEcosystemStore.shared.availability.gamesAvailable {
                selectedTab = AppTab.games.rawValue
                openGameLobby = false
            } else {
                selectedTab = AppTab.home.rawValue
            }
        case .gameRoom(let link):
            if CEPEcosystemStore.shared.availability.gamesAvailable {
                selectedTab = AppTab.games.rawValue
                pendingGameRoomLink = link
            } else {
                selectedTab = AppTab.home.rawValue
            }
        case .setupLink:
            break
        case .unknown(let reason):
            notice = reason
        }
    }

    /// M46：设置内搜索的条目级跨页跳转入口（用既有路由，不新增导航框架）。
    /// 先写目标再切 Tab：首页若被重建，onAppear 消费；若常驻，onChange 消费。
    func openHomePage(_ destination: SearchDestination) {
        let eco = CEPEcosystemStore.shared.availability
        switch destination {
        case .gameLobby:
            selectedTab = eco.gamesAvailable ? AppTab.games.rawValue : AppTab.home.rawValue
        case .map:
            selectedTab = eco.mapAvailable ? AppTab.map.rawValue : AppTab.home.rawValue
        case .settings:
            selectedTab = AppTab.settings.rawValue
        default:
            pendingHomeOpen = destination
            selectedTab = AppTab.home.rawValue
        }
    }

    /// 业务层上报鉴权过期终态：只记录，不做网络/导航副作用。
    func markAuthExpired(_ presentation: AuthExpiryPresentation) {
        authExpiry = presentation
    }

    /// 当前活跃的路由器实例（由 `RootView` / `CompanionApp` 持有，供深层网络 Model 上报鉴权过期终态）。
    static weak var current: AppRouter?

    init() {
        Self.current = self
    }

    /// 统一鉴权过期终态上报入口：供所有网络调用点在 catch 块调用；
    /// 仅当 `AuthExpiryPresentation.resolve(for: error)` 命中终态时记录。
    func reportIfAuthExpired(_ error: Error) {
        if let expiry = AuthExpiryPresentation.resolve(for: error) {
            markAuthExpired(expiry)
        }
    }

    /// RootModel 切到已配对：补放冷启动期间暂存的深链。
    func markPaired() {
        isPaired = true
        // 配对成功 = 新令牌已落 Keychain，鉴权过期终态解除。
        authExpiry = nil
        guard let route = deferredRoute else { return }
        deferredRoute = nil
        apply(route)
    }

    /// RootModel 切到未配对：如实提示并清掉待处理路由，避免配对后意外跳页。
    func markUnpaired() {
        isPaired = false
        pendingGameRoomLink = nil
        openGameLobby = false
        pendingNotificationRoom = nil
        if let route = deferredRoute {
            deferredRoute = nil
            switch route {
            case .unknown(let reason):
                notice = reason
            case .home:
                selectedTab = 0
            case .setupLink(let payload):
                pendingSetupLink = payload
            case .settings, .gameLobby, .gameRoom:
                notice = "收到深链，但本机尚未配对；完成配对后才可进入对应页面。"
            }
        }
    }

    /// 通知点击：动作判定全部下沉 Kit（`CompanionNotificationTap.action(for:isPaired:)`），
    /// 本层只做路由副作用。未知目标保持既有降级：留在首页 + 中文提示，不崩溃、不切 Tab。
    func handleNotificationTap(_ outcome: CompanionNotificationTap.Outcome) {
        guard outcome.target != nil else {
            notice = outcome.notice
            return
        }
        switch CompanionNotificationTap.action(for: outcome, isPaired: isPaired) {
        case .openHome:
            selectedTab = AppTab.home.rawValue
        case .openGameLobby:
            selectedTab = CEPEcosystemStore.shared.availability.gamesAvailable
                ? AppTab.games.rawValue
                : AppTab.home.rawValue
        case .startRoom(let target):
            selectedTab = AppTab.home.rawValue
            pendingNotificationRoom = target
        case .showNotice(let text):
            selectedTab = AppTab.home.rawValue
            notice = text
        }

    }

    func clearNotice() {
        notice = nil
    }
}
