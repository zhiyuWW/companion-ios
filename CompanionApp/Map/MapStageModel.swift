import Foundation
import Observation
import WebKit
import UIKit
import CoreLocation
import CompanionKit

/// 地图主舞台 App 层状态机（M12a：WKWebView 宿主 + 13 方法桥骨架 + cookie 预置）。
/// 契约登记见 docs/04-protocol.md §4.2，取证见 .dsh-switchman/research/m12-map-contracts.md。
@MainActor
@Observable
final class MapStageModel {
    enum Phase: Equatable {
        case idle
        case priming
        case loading
        case loaded
        case failed(message: String, offline: Bool)
    }

    private(set) var phase: Phase = .idle
    private(set) var statusNote = "正在准备地图…"
    private(set) var lastBridgeNote: String?
    private(set) var pageReportedReady = false
    private(set) var webView: WKWebView?
    /// 顶部三段当前选中视图（Android selectedSegment，MapStageScreen.kt:329-343）。
    private(set) var selectedView: MapViewName = .map
    /// 当前弹出的面板（M12b：子面板 / 快捷聊天参数 / 明信片分享）；SwiftUI sheet 关闭时置回 nil。
    var activeSheet: MapSheet?
    /// 室内平面图真实数据（M12c）：bootstrap/state 的 indoor_spaces 解析结果；
    /// 空数组表示拿不到数据，房间面板显示空态（不伪造房间）。
    private(set) var indoorSpaces: [IndoorSpace] = []
    private(set) var indoorDataState: IndoorDataState = .idle
    private var indoorLoadStarted = false

    /// M18 三块只读面板的真实数据源（与 indoor_spaces 在同一次 bootstrap/state 请求里下发）。
    /// 空数组/nil = 上游没给，面板显示中文空态；**不**用本地假数据填充。
    private(set) var syncNodes: [MapSyncNode] = []
    private(set) var presence: MapPresenceSnapshot?
    private(set) var userLiveContext: MapUserLiveContext?
    private(set) var panelDataState: PanelDataState = .idle

    enum PanelDataState: Equatable {
        case idle
        case loading
        case loaded
    }

    /// 雷达快照：真实 nodes + presence/本机位置中心，喂既有 MapRadarMath 几何与量程。
    func radarSnapshot(range: MapRadarRangeOption) -> MapRadarLiveSnapshot? {
        MapRadarLiveSource.snapshot(
            nodes: syncNodes,
            presence: presence,
            userLiveContext: userLiveContext,
            range: range
        )
    }

    /// 今日足迹：user_live_context.user_trail → 既有归一化（≤120 点抽样），再按当日 0 点过滤。
    var todayTrailPoints: [MapTrailPoint] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Date())
        return MapTrailLiveSource.todayPoints(
            from: userLiveContext,
            dayStartMillis: Int64(dayStart.timeIntervalSince1970 * 1_000)
        )
    }

    /// 隐私面板：只有只读 user_live_context.privacy，无写 API。
    var privacyLiveRows: [MapPrivacyRow] {
        MapPrivacyLiveSource.rows(from: userLiveContext?.privacy)
    }

    /// 打开只读面板时懒加载（一次网络，不新增端点/RTT）。
    func loadPanelDataIfNeeded() {
        guard panelDataState == .idle, !indoorLoadStarted else { return }
        Task { await loadStageSync() }
    }

    /// 室内数据加载状态（仅驱动加载态/空态切换）。
    enum IndoorDataState: Equatable {
        case idle
        case loading
        case loaded
    }

    /// 主网关返回 404 未挂载 /map 时置 true，引导用户配置「陪伴地图」联动或走统一 frp 反代。
    private(set) var needsMapLinkageConfig = false
    /// beta.6 网页桥调用 navigateToCottage / closeMapView 时置 true，触发外层地图页关闭。
    var shouldDismiss = false
    func showTransientToast(_ message: String) {
        note(message)
    }

    /// 当前地图连接模式（已配置独立陪伴地图地址 → standalone，否则跟随主网关 /map）。
    var connectionMode: MapConnectionMode {
        config.mapStandaloneBaseURL != nil ? .standalone : .gatewayMounted
    }

    var currentMapStandaloneURLString: String {
        config.mapStandaloneBaseURL?.absoluteString ?? ""
    }

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private var coordinator: MapWebCoordinator?
    private var pageURL: URL?
    private var started = false
    private var rendererLossCount = 0
    private var bridgeLog: [String] = []
    /// 长驻地图页 401 自愈熔断（M39 U12，上游 RetainedMapWebViewHost.kt:117-209）。
    private let authRecovery = MapAuthRecoveryTracker()
    private var authRecoveryInFlight = false
    /// 静默续签的页面通知（P2-b）。只有 `MapAuthRefreshGate` 判定「拿到有效 cookie」才注入成功信号；
    /// WKWebView 下最稳的注入时机是页面 didFinish（主文档已就绪），故成功后挂起由 `.loaded` 送达。
    private var pendingAuthNotification: MapAuthRefreshNotification?

    /// 渲染进程退出的自动重载退避（1s/2s/5s；用尽后等用户手动重试）。
    static let rendererBackoffSeconds: [Double] = [1, 2, 5]

    init(config: GatewayConfig, tokenStore: any TokenStore) {
        self.config = config
        self.tokenStore = tokenStore
    }

    func start() async {
        guard !started else { return }
        started = true
        await prepareAndLoad()
    }

    func retry() async {
        rendererLossCount = 0
        lastBridgeNote = nil
        pendingAuthNotification = nil
        // 显式强制重载：401 熔断计数归零（上游 reset() 触发点之一）。
        authRecovery.reset()
        // 室内平面图 / 三块只读面板数据也允许随「重试」重新拉一次（此前失败/为空时）。
        indoorLoadStarted = false
        indoorDataState = .idle
        panelDataState = .idle
        await prepareAndLoad()
        if selectedView == .indoor {
            await loadIndoorSpaces()
        }
    }

    func leave() {
        started = false
        pendingAuthNotification = nil
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
    }

    // MARK: native → web（M12b：顶部三段切换接入真实调用点）

    /// 顶部「地图 | 场景 | 室内」三段切换：先更新本地选中态，再请求网页切换视图。
    /// Android 对应 UnifiedLocationHeaderBar → switchWebViewMode(segment.webViewKey)（MapStageScreen.kt:329-343、
    /// RetainedMapWebViewHost.kt:413-421）。
    func selectView(_ view: MapViewName) {
        guard selectedView != view else { return }
        selectedView = view
        switchView(view.rawValue)
        appendLog("切换视图：" + view.rawValue)
        if view == .indoor {
            Task { await loadIndoorSpaces() }
        }
    }

    // MARK: 室内平面图真实数据源（M12c）

    /// 一次 bootstrap/state 请求同时取 indoor_spaces（M12c）与三块只读面板数据（M18）。
    /// 复用既有 GatewayClient + Endpoints.mapBootstrap/mapState，不新增端点/网络层、无写调用；
    /// V2-only 端点 404/405/失败 → 空态，不弹错（docs/15 静默降级）。
    func loadIndoorSpaces() async {
        await loadStageSync()
    }

    /// App 内统一入口（室内选中 / 三块面板懒加载 / 重试都走这里）。
    func loadStageSync() async {
        guard !indoorLoadStarted else { return }
        guard config.hasConfiguredBaseURL || config.mapStandaloneBaseURL != nil else {
            indoorDataState = .loaded
            panelDataState = .loaded
            return
        }
        indoorLoadStarted = true
        indoorDataState = .loading
        panelDataState = .loading
        let bootstrapPayload: MapStageSyncPayload?
        let statePayload: MapStageSyncPayload?
        if let standaloneBase = config.mapStandaloneBaseURL {
            let mapToken = await readMapStandaloneToken()
            bootstrapPayload = await fetchStandaloneSyncPayload(
                baseURL: standaloneBase, path: MapCookiePriming.standaloneBootstrapPath, token: mapToken)
            statePayload = await fetchStandaloneSyncPayload(
                baseURL: standaloneBase, path: MapCookiePriming.standaloneStatePath, token: mapToken)
        } else {
            let tokens = await tokenStore.read()
            let accessToken = tokens.accessToken
            let client = GatewayClient(baseURL: config.baseURL) { accessToken }
            bootstrapPayload = try? await client.request(
                MapStageSyncPayload.self, path: Endpoints.mapBootstrap.path)
            statePayload = try? await client.request(
                MapStageSyncPayload.self, path: Endpoints.mapState.path)
        }
        let merged = MapStageSyncPayload.merged(bootstrap: bootstrapPayload, state: statePayload)
        indoorSpaces = IndoorFloorplanData.spaces(bootstrap: merged.indoor.indoorSpaces, state: [])
        syncNodes = merged.nodes
        presence = merged.presence
        userLiveContext = merged.userLiveContext
        indoorDataState = .loaded
        panelDataState = .loaded
        if indoorSpaces.isEmpty {
            appendLog("室内平面图：bootstrap/state 未返回可渲染的 indoor_spaces，显示空态")
        } else {
            appendLog("室内平面图：已载入 \(indoorSpaces.count) 个室内空间")
        }
        appendLog("面板数据源：nodes \(MapRadarLiveSource.drawableNodes(from: syncNodes).count) 个可绘制 / trail \(MapTrailLiveSource.points(from: userLiveContext).count) 点 / privacy \(userLiveContext?.privacy == nil ? "无" : "有")")
    }

    func switchView(_ view: String) { evaluate(MapWebScript.switchView(view)) }

    func switchRenderMode(_ mode: MapRenderMode) { evaluate(MapWebScript.switchRenderMode(mode)) }

    func dispatchNativePush(type: String, dataJSON: String) {
        guard let script = MapWebScript.dispatchNativePush(type: type, dataJSON: dataJSON) else {
            appendLog("原生推送参数不合格：" + type)
            return
        }
        evaluate(script)
    }

    // MARK: 加载

    private func prepareAndLoad() async {
        needsMapLinkageConfig = false
        if let standaloneBase = config.mapStandaloneBaseURL {
            phase = .priming
            statusNote = "正在连接陪伴地图服务…"
            do {
                let mapToken = await readMapStandaloneToken()
                let url = try MapPageURL.buildStandalone(
                    baseURL: standaloneBase,
                    token: mapToken,
                    theme: currentTheme()
                )
                let cookies = await primeStandaloneCookies(baseURL: standaloneBase, token: mapToken)
                await install(cookies: cookies)
                pageURL = url
                makeWebViewIfNeeded()
                phase = .loading
                statusNote = "正在加载陪伴地图…"
                var request = URLRequest(url: url)
                if let mapToken, !mapToken.isEmpty {
                    request.setValue(mapToken, forHTTPHeaderField: MapCookiePriming.standaloneTokenHeader)
                }
                webView?.load(request)
            } catch {
                let message = Self.message(for: error)
                phase = .failed(message: message, offline: false)
                statusNote = message
            }
            return
        }

        guard config.hasConfiguredBaseURL else {
            phase = .failed(message: "尚未配置网关地址：请回到配对页输入电脑端地址并完成配对，或直接配置陪伴地图联动。", offline: false)
            needsMapLinkageConfig = true
            statusNote = "尚未配置网关地址"
            return
        }
        phase = .priming
        statusNote = "正在预置地图会话 Cookie…"
        do {
            let tokens = await tokenStore.read()
            guard let token = tokens.accessToken, !token.isEmpty else {
                throw MapStageError.missingSessionToken
            }
            let outcome = await primeCookies(baseURL: config.baseURL, token: token)
            await install(cookies: outcome.cookies)
            // beta.6：Cookie 预置成功后优先走零明文 Token URL，避免凭证出现在地址栏与历史记录；
            // 若服务端未返回真实 Cookie，再安全回落带 token 引导 URL。
            let url: URL
            if outcome.serverIssuedCookieHeaders {
                url = try MapPageURL.buildCookieAuthenticated(baseURL: config.baseURL, theme: currentTheme())
            } else {
                url = try MapPageURL.build(baseURL: config.baseURL, token: token, theme: currentTheme())
            }
            pageURL = url
            makeWebViewIfNeeded()
            phase = .loading
            statusNote = "正在加载三维地图…"
            // beta.5：主 HTML 强制条件重验，确保电脑端地图插件热更后秒级生效，静态资源与瓦片仍保留缓存。
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("Bearer " + token, forHTTPHeaderField: MapCookiePriming.authorizationHeader)
            request.setValue(token, forHTTPHeaderField: MapCookiePriming.mobileTokenHeader)
            webView?.load(request)
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let message = Self.message(for: error)
            phase = .failed(message: message, offline: false)
            statusNote = message
        }
    }

    /// 保存陪伴地图独立联动地址与令牌（令牌写 Keychain）并立即重新加载。
    func saveMapLinkage(baseURLString: String, token: String) async throws {
        _ = try config.updateMapStandaloneBaseURL(baseURLString)
        if let keychain = tokenStore as? KeychainTokenStore {
            await keychain.saveMapStandaloneToken(token)
        }
        indoorLoadStarted = false
        needsMapLinkageConfig = false
        rebuildWebView()
        await prepareAndLoad()
        await loadStageSync()
    }

    func readMapStandaloneToken() async -> String? {
        guard let keychain = tokenStore as? KeychainTokenStore else { return nil }
        return await keychain.readMapStandaloneToken()
    }

    private func primeStandaloneCookies(baseURL: URL, token: String?) async -> [MapCookie] {
        var headers: [String] = []
        do {
            let request = try MapCookiePriming.standalonePrimingRequest(baseURL: baseURL, token: token)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 10
            let sessionURL = URLSession(configuration: configuration)
            defer { sessionURL.invalidateAndCancel() }
            let (_, response) = try await sessionURL.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode < 500 {
                headers = Self.setCookieHeaders(from: http)
            }
        } catch {
            appendLog("陪伴地图 Cookie 预置失败：" + error.localizedDescription)
        }
        return MapCookiePriming.parseSetCookieHeaders(headers, baseURL: baseURL)
    }

    private func fetchStandaloneSyncPayload(baseURL: URL, path: String, token: String?) async -> MapStageSyncPayload? {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: MapCookiePriming.standaloneTokenHeader)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(GatewayEnvelope<MapStageSyncPayload>.self, from: data),
           let unwrapped = envelope.data {
            return unwrapped
        }
        return try? decoder.decode(MapStageSyncPayload.self, from: data)
    }

    /// Cookie 预置：返回**证据**而非裸 cookie 列表（P2-b）。`refreshSucceeded` 只表示请求没抛错；
    /// 是否真的拿到可用会话由 `MapAuthRefreshGate` 判定（服务端没下发 Set-Cookie 时不算）。
    private func primeCookies(baseURL: URL, token: String) async -> MapSilentRefreshOutcome {
        var headers: [String] = []
        var refreshSucceeded = true
        do {
            let tokens = await tokenStore.read()
            guard let sessionToken = tokens.accessToken else {
                appendLog("Cookie 预置跳过：缺少会话令牌")
                return MapSilentRefreshOutcome(
                    refreshSucceeded: true,
                    serverIssuedCookieHeaders: false,
                    cookies: MapCookiePriming.resolveCookies(setCookieHeaders: [], baseURL: baseURL, token: token)
                )
            }
            let request = try MapCookiePriming.primingRequest(baseURL: baseURL, token: token, sessionToken: sessionToken)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 10
            let sessionURL = URLSession(configuration: configuration)
            defer { sessionURL.invalidateAndCancel() }
            let (_, response) = try await sessionURL.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 405 {
                    let fallback = try MapCookiePriming.healthRequest(baseURL: baseURL, token: token, sessionToken: sessionToken)
                    let (_, fallbackResponse) = try await sessionURL.data(for: fallback)
                    if let fallbackHTTP = fallbackResponse as? HTTPURLResponse {
                        headers = Self.setCookieHeaders(from: fallbackHTTP)
                    }
                } else if http.statusCode < 500 {
                    headers = Self.setCookieHeaders(from: http)
                }
            }
        } catch {
            refreshSucceeded = false
            appendLog("Cookie 预置失败：" + error.localizedDescription)
        }
        return MapSilentRefreshOutcome(
            refreshSucceeded: refreshSucceeded,
            serverIssuedCookieHeaders: !headers.isEmpty,
            cookies: MapCookiePriming.resolveCookies(setCookieHeaders: headers, baseURL: baseURL, token: token)
        )
    }

    private func install(cookies: [MapCookie]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in cookies {
            guard let httpCookie = cookie.httpCookie else { continue }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.setCookie(httpCookie) { continuation.resume() }
            }
        }
    }

    private func makeWebViewIfNeeded() {
        guard webView == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let controller = WKUserContentController()
        let coordinator = MapWebCoordinator()
        coordinator.onEvent = { [weak self] event in
            self?.handle(coordinatorEvent: event)
        }
        controller.add(coordinator, name: MapWebScript.messageHandlerName)
        controller.addUserScript(WKUserScript(
            source: MapWebScript.documentStartScript(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        configuration.userContentController = controller
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.bounces = false
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        self.coordinator = coordinator
        self.webView = webView
    }

    /// 渲染进程死亡后 WKWebView 不可复用，必须重建实例（等价 Android onRenderProcessGone）。
    private func rebuildWebView() {
        if let old = webView {
            old.stopLoading()
            old.navigationDelegate = nil
            old.configuration.userContentController.removeScriptMessageHandler(forName: MapWebScript.messageHandlerName)
        }
        webView = nil
        coordinator = nil
        makeWebViewIfNeeded()
    }

    private func handleRendererTermination() {
        guard started else { return }
        rendererLossCount += 1
        guard rendererLossCount <= Self.rendererBackoffSeconds.count else {
            let message = "地图渲染进程连续退出，已停止自动重载，请点击重新加载"
            phase = .failed(message: message, offline: false)
            statusNote = message
            return
        }
        let delay = Self.rendererBackoffSeconds[rendererLossCount - 1]
        phase = .failed(message: "地图渲染进程已退出，\(Int(delay)) 秒后自动重新加载…", offline: false)
        rebuildWebView()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, let url = self.pageURL else { return }
            self.phase = .loading
            self.statusNote = "正在重新加载三维地图…"
            self.webView?.load(URLRequest(url: url))
        }
    }

    // MARK: 导航与入站事件

    private func handle(coordinatorEvent event: MapWebCoordinator.Event) {
        switch event {
        case .loading:
            if phase != .loading {
                phase = .loading
                statusNote = "正在加载三维地图…"
            }
        case .loaded:
            phase = .loaded
            statusNote = "地图已打开"
            rendererLossCount = 0
            // 页面就绪即归零：多天长驻页面不会累计锁死。
            authRecovery.reset()
            // P2-b：静默续签的成功信号在文档就绪后送达（只有有效 cookie 路径才会挂起它）。
            if let pending = pendingAuthNotification {
                pendingAuthNotification = nil
                evaluateAuthNotification(pending)
            }
        case .failed(let message, let offline):
            phase = .failed(message: message, offline: offline)
            statusNote = message
        case .httpError(let status):
            if status == 401 {
                // M39 U12：401 不直接判死，走滑动窗口熔断 + 静默续签。
                handleAuthExpired()
                return
            }
            if status == 404, connectionMode == .gatewayMounted {
                needsMapLinkageConfig = true
                let message = "主网关未挂载 /map（HTTP 404）。请点击「配置陪伴地图联动」直连陪伴地图插件服务，或通过本机统一 frp 反代接入。"
                phase = .failed(message: message, offline: false)
                statusNote = message
                return
            }
            let message = "地图服务响应异常（HTTP \(status)），可点击重试"
            phase = .failed(message: message, offline: false)
            statusNote = message
        case .blockedNavigation(let origin):
            appendLog("已拦截非同源跳转：" + origin)
        case .terminated:
            handleRendererTermination()
        case .inbound(let inbound):
            handle(inbound: inbound)
        }
    }

    private func handle(inbound: MapInboundEvent) {
        switch inbound {
        case .bridge(let call): handle(call: call)
        case .channel(let action): handle(channel: action)
        case .unknownBridgeMethod(let name): appendLog("忽略未知地图桥方法：" + name)
        case .unknownChannelAction(let action): appendLog("忽略未知地图通道 action：" + action)
        case .malformed(let reason): appendLog("忽略畸形桥消息：" + reason)
        }
    }

    private func handle(channel action: MapChannelAction) {
        switch action {
        case .mapReady: handle(call: .onMapReady(detail: nil))
        case .viewChanged(let view): handle(call: .onViewChanged(view: view))
        case .openSubView(let target): handle(call: .openNativeSubView(target: target))
        case .requestLocationSync: handle(call: .requestLocationSync)
        case .coBuildEvent(let detail): handle(call: .onCoBuildEvent(detail: detail))
        case .haptic(let style): loadHaptic(style: style)
        }
    }

    private func handle(call: MapBridgeCall) {
        switch call {
        case .onAuthExpired:
            // 页面脚本（WS 1006 / 接口 401）主动上报：与 native 401 走同一条自愈路径。
            handleAuthExpired()
        case .onMapReady:
            pageReportedReady = true
            appendLog("页面自报就绪 onMapReady（不信以为真就绪，加载态仍由导航回调判定）")
        case .onViewChanged(let view):
            // 网页回传视图变化 → 同步本地三段（Android syncSegmentFromWebView，MapStageViewModel.kt:480-489）。
            if let normalized = MapViewName.normalize(view) {
                selectedView = normalized
                appendLog("onViewChanged：" + normalized.rawValue + "（已同步顶部视图）")
            } else {
                appendLog("onViewChanged：忽略无法识别的 view " + (view ?? "-"))
            }
        case .onCoBuildEvent(let detail), .onRoomUpdated(let detail):
            appendLog("共建/拓扑变更事件：" + String((detail ?? "").prefix(240)))
            // beta.6：世界或房间拓扑变更时刷新室内与面板同步数据。
            indoorLoadStarted = false
            Task { await loadStageSync() }
        case .triggerHaptic(let style):
            loadHaptic(style: style)
        case .saveOrSharePostcard(let dataUrl, let title):
            handlePostcard(dataURL: dataUrl, title: title)
        case .savePostcardPng(let dataUrl, let filename):
            // Android savePostcardPng 是 saveOrSharePostcard 的纯别名（filename 当 title 用，:350-353）。
            handlePostcard(dataURL: dataUrl, title: filename)
        case .openNativePrivacy:
            openSubPanel(.privacyPlaces)
        case .openNativeRadar:
            openSubPanel(.localRadar)
        case .openNativeSubView(let target):
            if let resolved = MapSubViewTarget.resolve(target) {
                openSubPanel(resolved)
            } else {
                appendLog("忽略无法识别的子面板 target：" + (target ?? "-"))
            }
        case .requestLocationSync:
            handleLocationSync()
        case .openQuickChat(let contextJson):
            let context = MapQuickChatContext.parse(contextJson)
            activeSheet = .quickChat(context)
            appendLog("openQuickChat：打开场景轻聊（/map/api/scene/chat）")
        case .navigateToCottage:
            appendLog("navigateToCottage：返回陪伴小屋")
            leave()
            shouldDismiss = true
        case .closeMapView:
            appendLog("closeMapView：关闭地图视图")
            leave()
            shouldDismiss = true
        case .openExternalNavigation(let lat, let lng, let label):
            notImplemented("openExternalNavigation", detail: "坐标 \(lat),\(lng)，label " + (label ?? "-"))
        }
    }

    /// 发送地图场景快捷聊天（对齐 Android beta.6 `sendMapSceneChat` → `POST /map/api/scene/chat` 或独立地图 `/api/scene/chat`）。
    func sendSceneChat(message: String) async throws -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let standaloneBase = config.mapStandaloneBaseURL {
            guard let url = URL(string: "/api/scene/chat", relativeTo: standaloneBase)?.absoluteURL else {
                throw GatewayError.transport(.unknown)
            }
            var req = URLRequest(url: url, timeoutInterval: GatewayClient.longRequestTimeout)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let mapToken = await readMapStandaloneToken(), !mapToken.isEmpty {
                req.setValue(mapToken, forHTTPHeaderField: MapCookiePriming.standaloneTokenHeader)
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: ["text": trimmed, "message": trimmed])
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw GatewayError.transport(.unknown) }
            if http.statusCode == 404 || http.statusCode == 405 {
                throw GatewayError.endpointUnavailable(httpStatus: http.statusCode)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw GatewayError.httpStatus(code: http.statusCode, message: nil)
            }
            return GatewayClient.parseMapSceneChatReply(from: data) ?? "已收到你的话语。"
        }
        let store = tokenStore
        let client = GatewayClient(baseURL: config.baseURL, tokenProvider: { await store.read().accessToken })
        return try await client.sendMapSceneChat(message: trimmed)
    }

    /// 触觉（M26 A17 统一入口）：原「Android HapticFeedbackConstants 风格串 → 系统档位」
    /// 映射收敛到 App 层唯一入口 HapticEngine.performMapStyle（CompanionApp/System/HapticEngine.swift）。
    private func loadHaptic(style: String?) {
        HapticEngine.shared.performMapStyle(style)
        appendLog("triggerHaptic：" + (style ?? "-"))
    }

    /// 定位同步：只检查权限并如实回显。M12a 不接定位引擎（M13），也不伪造页面回传通道。
    private func handleLocationSync() {
        let status = CLLocationManager().authorizationStatus
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            note("定位权限已授予；但定位引擎（M13）与页面侧回传契约未验证，本轮不发送位置，也不假装已同步")
        case .denied, .restricted:
            note("未授予定位权限，无法同步位置；请在系统设置中允许定位后再试")
        case .notDetermined:
            note("尚未授予定位权限；本阶段不弹权限请求（Info.plist 无定位用途文案），请在系统设置中允许后重试")
        @unknown default:
            note("定位权限状态未知，无法同步位置")
        }
        appendLog("requestLocationSync：权限状态 " + String(describing: status.rawValue))
    }

    /// 从原生子面板「室内空间」跳到 2D 画布：与桥方法 openNativeSubView(indoor) 走同一条路由
    /// （Android handleBridgeSubViewRequest，MapStageViewModel.kt:513-543），子面板不复制切视图逻辑。
    func openIndoorStage() {
        openSubPanel(.indoorStage)
    }

    /// 子面板路由：Android handleBridgeSubViewRequest（MapStageViewModel.kt:513-543）。
    /// 隐私/雷达/足迹打开只读数据面板；室内 target 同步切到原生 2D 画布
    /// （M12c 起是原生画布，不是「请求网页切 indoor」）。
    private func openSubPanel(_ target: MapSubViewTarget) {
        switch target {
        case .indoorStage:
            selectView(.indoor)
            note("openNativeSubView(indoor)：已切到室内，并显示原生 2D 画布（M12c：数据来自 bootstrap/state 的 indoor_spaces，无数据显示空态）")
        case .privacyPlaces, .localRadar, .todayTrail:
            activeSheet = .subPanel(target)
            // M18：打开面板时懒加载一次 bootstrap/state（真实数据源；失败/404 → 面板中文空态）。
            loadPanelDataIfNeeded()
            note("openNativeSubView(" + target.rawValue + ")：打开只读原生子面板（数据源 bootstrap/state）")
        }
    }

    /// 明信片保存/分享：Android saveOrSharePostcard（CompanionAndroidBridge.kt:317-348）。
    /// 解码与文件名是纯逻辑（MapPostcardPayload）；相册写入与分享在 App 层 MapPostcardExporter。
    private func handlePostcard(dataURL: String?, title: String?) {
        guard let payload = MapPostcardPayload.decode(dataURL: dataURL) else {
            note("明信片图片格式暂不支持保存")
            return
        }
        let fileName = MapPostcardPayload.fileName(
            title: title,
            fileExtension: payload.fileExtension,
            timestampMillis: Int64(Date().timeIntervalSince1970 * 1000)
        )
        Task { [weak self] in
            guard let self else { return }
            let saved = await MapPostcardExporter.saveToPhotoLibrary(payload)
            let shareURL = try? MapPostcardExporter.writeShareFile(payload, fileName: fileName)
            if let shareURL {
                self.activeSheet = .postcard(MapPostcardShare(
                    fileURL: shareURL,
                    title: MapPostcardPayload.sanitizedFileTitle(title)
                ))
                if saved {
                    self.note("明信片已保存到系统相册，并打开系统分享面板")
                } else {
                    self.note("明信片未能写入相册（权限或存储原因），已准备系统分享")
                }
            } else if saved {
                self.note("明信片已保存到系统相册")
            } else {
                self.note("保存明信片失败，请检查存储空间")
            }
        }
    }

    /// 401 自愈：熔断许可 → 重新预置 cookie（Keychain 最新令牌）并重载一次。
    /// 许可被拒 = 60s 窗口内已达 2 次 → 明确提示重新配对，不再自动重试（上游同语义）。
    private func handleAuthExpired() {
        guard authRecovery.tryAcquire() else {
            let message = "地图登录态反复失效，请退出配对后重新扫码"
            phase = .failed(message: message, offline: false)
            statusNote = message
            appendLog("地图 401 熔断：60s 窗口内已达恢复上限")
            return
        }
        guard !authRecoveryInFlight else { return }
        authRecoveryInFlight = true
        appendLog("地图登录态过期，正在静默续签并重载")
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.renewMapSession()
        }
    }

    /// 静默续签（P2-b）：重取 Keychain 最新令牌 → 重预置 cookie → 过 `MapAuthRefreshGate` 判定。
    ///
    /// 语义严格对齐上游 beta.5（`RetainedMapWebViewHost.kt:105-170`）：
    /// - 服务端下发 Set-Cookie 且至少一个 cookie 通过 `MapSessionCookieValidity` 校验 ⇒
    ///   注入 `__MC_ON_AUTH_REFRESHED__` / `companion:auth-refreshed`，并 reset 熔断计数；
    /// - 抛异常 / 空 cookie / 仅合成兜底 / cookie 不匹配域或已过期 ⇒ **只**注入 FAILED，
    ///   不宣称成功、不 reset 熔断计数（等待 60s 窗口淘汰 / 15s 冷却）。
    private func renewMapSession() async {
        defer { authRecoveryInFlight = false }
        guard config.hasConfiguredBaseURL else {
            deliverAuthNotification(.failed(reason: .refreshThrew))
            authRecovery.onCompleted(resetCounterOnSuccess: false)
            return
        }
        do {
            let tokens = await tokenStore.read()
            guard let token = tokens.accessToken, !token.isEmpty else {
                throw MapStageError.missingSessionToken
            }
            let url = try MapPageURL.build(baseURL: config.baseURL, token: token, theme: currentTheme())
            let outcome = await primeCookies(baseURL: config.baseURL, token: token)
            let notification = MapAuthRefreshGate.evaluate(outcome, baseURL: config.baseURL, now: Date())
            switch notification {
            case .refreshed(let cookieNames):
                await install(cookies: outcome.cookies)
                authRecovery.onCompleted(resetCounterOnSuccess: true)
                pageURL = url
                makeWebViewIfNeeded()
                phase = .loading
                statusNote = "地图登录态已续签，正在加载三维地图…"
                // 成功信号等新文档 didFinish 再送（evaluateJavaScript 在主文档就绪后最稳）。
                pendingAuthNotification = notification
                webView?.load(URLRequest(url: url))
                appendLog("地图静默续签成功：有效 cookie " + cookieNames.joined(separator: ","))
            case .failed(let reason):
                authRecovery.onCompleted(resetCounterOnSuccess: false)
                // 失败信号对当前仍存活的文档有效；若文档已空白 evaluateJavaScript 是无害空操作。
                deliverAuthNotification(notification)
                let message = "地图登录态续签失败（" + MapAuthRefreshGate.text(for: reason) + "），请稍后重试或重新配对"
                phase = .failed(message: message, offline: false)
                statusNote = message
                appendLog("地图静默续签失败：" + reason.rawValue + "；保持熔断冷却，不注入成功信号")
            }
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            deliverAuthNotification(.failed(reason: .refreshThrew))
            authRecovery.onCompleted(resetCounterOnSuccess: false)
            let message = Self.message(for: error)
            phase = .failed(message: message, offline: false)
            statusNote = message
        }
    }

    /// 送达静默续签的页面通知：成功信号挂起到页面就绪，失败信号对当前文档立即执行。
    private func deliverAuthNotification(_ notification: MapAuthRefreshNotification) {
        switch notification {
        case .refreshed:
            pendingAuthNotification = notification
        case .failed:
            pendingAuthNotification = nil
            evaluateAuthNotification(notification)
        }
    }

    /// 注入页面通知脚本（Kit 侧 `MapWebScript` 构造，App 层只负责调用）。
    private func evaluateAuthNotification(_ notification: MapAuthRefreshNotification) {
        switch notification {
        case .refreshed(let names):
            appendLog("已通知地图页：登录态已续签（companion:auth-refreshed，" + names.joined(separator: ",") + "）")
            evaluate(MapWebScript.authRefreshedScript())
        case .failed(let reason):
            appendLog("已通知地图页：登录态续签失败（companion:auth-refresh-failed，" + reason.rawValue + "）")
            evaluate(MapWebScript.authRefreshFailedScript())
        }
    }

    private func notImplemented(_ name: String, detail: String? = nil) {
        let suffix = detail.map { "（" + $0 + "）" } ?? ""
        note("地图桥方法 " + name + " 已登记，本阶段未实现" + suffix)
        appendLog("未实现桥方法：" + name + suffix)
    }

    private func note(_ text: String) {
        lastBridgeNote = text
        appendLog(text)
    }

    private func appendLog(_ text: String) {
        bridgeLog.append(text)
        if bridgeLog.count > 80 { bridgeLog.removeFirst(bridgeLog.count - 80) }
    }

    private func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func currentTheme() -> MapTheme {
        UITraitCollection.current.userInterfaceStyle == .dark ? .dark : .light
    }

    static func setCookieHeaders(from response: HTTPURLResponse) -> [String] {
        response.allHeaderFields.compactMap { key, value in
            guard String(describing: key).lowercased() == "set-cookie" else { return nil }
            return String(describing: value)
        }
    }

    private static func message(for error: Error) -> String {
        if error is MapStageError {
            return "缺少会话令牌，请重新配对后再打开地图"
        }
        if let pageError = error as? MapPageURLError {
            switch pageError {
            case .invalidBaseURL: return "网关地址无效，无法拼出地图页地址"
            case .missingToken: return "缺少会话令牌，无法加载地图页"
            }
        }
        if let urlError = error as? URLError {
            if urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost {
                return "网络不可用，无法加载地图"
            }
            return "地图加载失败：" + urlError.localizedDescription
        }
        return "地图加载失败：" + error.localizedDescription
    }
}

/// WKWebView 导航/脚本消息代理：把非隔离协议回调收敛成 Event，交给 @MainActor Model。
final class MapWebCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    enum Event: Equatable {
        case loading
        case loaded
        case failed(message: String, offline: Bool)
        case httpError(Int)
        case blockedNavigation(String)
        case terminated
        case inbound(MapInboundEvent)
    }

    var onEvent: (@MainActor (Event) -> Void)?
    private var allowedOrigin: String?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == MapWebScript.messageHandlerName else { return }
        let event: MapInboundEvent
        if let body = message.body as? [String: Any],
           JSONSerialization.isValidJSONObject(body),
           let data = try? JSONSerialization.data(withJSONObject: body) {
            event = MapInboundParser.parse(data: data)
        } else if let text = message.body as? String {
            event = MapInboundParser.parse(json: text)
        } else {
            event = .malformed(reason: "message.body 类型不支持")
        }
        notify(.inbound(event))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            notify(.blockedNavigation(url.absoluteString))
            decisionHandler(.cancel)
            return
        }
        if allowedOrigin == nil { allowedOrigin = MapPageURL.origin(of: url) }
        if let origin = MapPageURL.origin(of: url), origin == allowedOrigin {
            decisionHandler(.allow)
            return
        }
        notify(.blockedNavigation(MapPageURL.origin(of: url) ?? url.absoluteString))
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse,
           http.statusCode >= 400 {
            notify(.httpError(http.statusCode))
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        notify(.loading)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        notify(.loaded)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        notify(.failed(message: Self.message(for: error), offline: Self.isOffline(error)))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        notify(.failed(message: Self.message(for: error), offline: Self.isOffline(error)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        notify(.terminated)
    }

    private func notify(_ event: Event) {
        let handler = onEvent
        Task { @MainActor in handler?(event) }
    }

    private static func isOffline(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost
    }

    private static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            if urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost {
                return "网络不可用，无法加载地图"
            }
            return "地图加载失败：" + urlError.localizedDescription
        }
        return "地图加载失败：" + error.localizedDescription
    }
}

/// 地图本地错误（不来自网关）。
enum MapStageError: Error, Equatable {
    case missingSessionToken
}
