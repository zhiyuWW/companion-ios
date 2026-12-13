import Foundation
import Observation
import WebKit
import CompanionKit

/// 应用内网页对局状态机（M44 A1）：复用地图宿主既有经验（同源 Cookie 预置 / 渲染进程终止
/// 退避重建 / 加载与失败中文态），加载服务端房间页；不重写地图几何，也不伪造网页桥能力。
@MainActor
@Observable
final class GameRoomWebModel {
    enum Phase: Equatable {
        case loading
        case loaded
        case failed(message: String, offline: Bool)
    }

    let room: GameLobbyModel.RoomInfo
    private(set) var phase: Phase = .loading
    private(set) var statusNote = "正在打开对局页面…"
    /// 非致命提示（Cookie 预置失败 / 拦截外链 / 401），不打断对局页。
    private(set) var note: String?
    private(set) var webView: WKWebView?

    private let baseURL: URL?
    private let tokenStore: any TokenStore
    private var coordinator: GameRoomWebCoordinator?
    private var pageURL: URL?
    private var started = false
    private var rendererLossCount = 0

    init(room: GameLobbyModel.RoomInfo, config: GatewayConfig, tokenStore: any TokenStore) {
        self.room = room
        self.baseURL = config.hasConfiguredBaseURL ? config.baseURL : nil
        self.tokenStore = tokenStore
    }

    func start() async {
        guard !started else { return }
        guard let rawURL = GameRoomWebPolicy.loadableURL(from: room.urlString) else {
            let message = "房间链接无效，请关闭后重新创建房间。"
            phase = .failed(message: message, offline: false)
            statusNote = message
            return
        }
        let url = GameRoomWebPolicy.rebasedToGatewayOrigin(rawURL, gatewayBaseURL: baseURL)
        started = true
        pageURL = url
        makeWebViewIfNeeded()
        var request = URLRequest(url: url)
        let sameOrigin = baseURL.map { GameRoomWebPolicy.isSameOrigin(url, baseURL: $0) } ?? false
        if let baseURL, sameOrigin,
           let token = await tokenStore.read().accessToken, !token.isEmpty {
            statusNote = "正在连接对局房间…"
            let cookies = await primeCookies(baseURL: baseURL, token: token)
            await install(cookies: cookies)
            request.setValue("Bearer " + token, forHTTPHeaderField: MapCookiePriming.authorizationHeader)
            request.setValue(token, forHTTPHeaderField: MapCookiePriming.mobileTokenHeader)
        }
        phase = .loading
        statusNote = "正在加载对局…"
        webView?.load(request)
    }

    func retry() {
        rendererLossCount = 0
        note = nil
        guard let url = pageURL else {
            started = false
            Task { await start() }
            return
        }
        if webView == nil { makeWebViewIfNeeded() }
        phase = .loading
        statusNote = "正在重新加载对局页面…"
        webView?.load(URLRequest(url: url))
    }

    /// 关闭返回大厅：通知服务端关闭/离开房间，再停载并清空页面，避免音频/定时器与旧房间残留。
    func close() {
        let wasStarted = started
        started = false
        if wasStarted, let url = pageURL {
            Self.notifyRoomExitIfNeeded(pageURL: url)
        }
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
    }

    private static func notifyRoomExitIfNeeded(pageURL: URL) {
        guard let link = GameRoomLink(urlString: pageURL.absoluteString) else { return }
        if link.route == .native, let client = NativeGameClient(link: link) {
            Task.detached { _ = try? await client.closeRoom() }
            return
        }
        // legacy /room/{token} 路径：向 /api/room/{token}/leave 发送最佳努力离开通知。
        guard var comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else { return }
        comps.path = "/api/room/" + link.code + "/leave"
        comps.query = nil
        comps.fragment = nil
        guard let leaveURL = comps.url else { return }
        var req = URLRequest(url: leaveURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let scheme = comps.scheme, let host = comps.host {
            let port = comps.port.map { ":\($0)" } ?? ""
            req.setValue("\(scheme)://\(host)\(port)", forHTTPHeaderField: "Origin")
        }
        req.httpBody = Data("{}".utf8)
        Task.detached { _ = try? await URLSession.shared.data(for: req) }
    }

    // MARK: - 同源 Cookie 预置（与 MapStageModel.primeCookies 同一套既有 Kit 契约）

    private func primeCookies(baseURL: URL, token: String) async -> [MapCookie] {
        var headers: [String] = []
        do {
            let request = try MapCookiePriming.primingRequest(baseURL: baseURL, token: token, sessionToken: token)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 10
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 405 {
                    let fallback = try MapCookiePriming.healthRequest(baseURL: baseURL, token: token, sessionToken: token)
                    let (_, fallbackResponse) = try await session.data(for: fallback)
                    if let fallbackHTTP = fallbackResponse as? HTTPURLResponse {
                        headers = Self.setCookieHeaders(from: fallbackHTTP)
                    }
                } else if http.statusCode < 500 {
                    headers = Self.setCookieHeaders(from: http)
                }
            }
        } catch {
            // /room/{access_token} 自身以 URL token 鉴权，Cookie 预置失败静默兜底即可，不弹噪声提示。
        }
        return MapCookiePriming.resolveCookies(setCookieHeaders: headers, baseURL: baseURL, token: token)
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
        let coordinator = GameRoomWebCoordinator()
        coordinator.onEvent = { [weak self] event in
            self?.handle(coordinatorEvent: event)
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView?.navigationDelegate = coordinator
        webView?.allowsBackForwardNavigationGestures = false
        self.coordinator = coordinator
    }

    /// 渲染进程死亡后 WKWebView 不可复用，必须重建实例（等价 Android onRenderProcessGone）。
    private func rebuildWebView() {
        if let old = webView {
            old.stopLoading()
            old.navigationDelegate = nil
        }
        webView = nil
        coordinator = nil
        makeWebViewIfNeeded()
    }

    private func handleRendererTermination() {
        guard started else { return }
        rendererLossCount += 1
        guard let delay = GameRoomWebPolicy.retryDelay(afterRendererLoss: rendererLossCount),
              let url = pageURL else {
            let message = "对局页面连接中断，请点击重试重新进入。"
            phase = .failed(message: message, offline: false)
            statusNote = message
            return
        }
        phase = .failed(message: "对局渲染进程已退出，" + String(Int(delay)) + " 秒后自动重新加载…", offline: false)
        rebuildWebView()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.started else { return }
            self.phase = .loading
            self.statusNote = "正在重新加载对局页面…"
            self.webView?.load(URLRequest(url: url))
        }
    }

    private func handle(coordinatorEvent event: GameRoomWebCoordinator.Event) {
        switch event {
        case .loading:
            if phase != .loading {
                phase = .loading
                statusNote = "正在加载对局页面…"
            }
        case .loaded:
            phase = .loaded
            statusNote = "对局页面已打开"
            rendererLossCount = 0
        case .failed(let message, let offline):
            phase = .failed(message: message, offline: offline)
            statusNote = message
        case .httpError(let status):
            if status == 401 || status == 403 {
                note = "房间会话可能已过期，请关闭后重新发起对局。"
            }
            let message = "对局服务响应异常（HTTP " + String(status) + "），可点击重试"
            phase = .failed(message: message, offline: false)
            statusNote = message
        case .blockedNavigation(let origin):
            note = "已拦截外部跳转，保持在当前对局内。"
        case .terminated:
            handleRendererTermination()
        }
    }

    static func setCookieHeaders(from response: HTTPURLResponse) -> [String] {
        response.allHeaderFields.compactMap { key, value in
            guard String(describing: key).lowercased() == "set-cookie" else { return nil }
            return String(describing: value)
        }
    }
}

/// WKWebView 导航代理：把非隔离回调收敛成 Event，交给 @MainActor Model。
final class GameRoomWebCoordinator: NSObject, WKNavigationDelegate {
    enum Event: Equatable {
        case loading
        case loaded
        case failed(message: String, offline: Bool)
        case httpError(Int)
        case blockedNavigation(String)
        case terminated
    }

    var onEvent: (@MainActor (Event) -> Void)?
    private var allowedOrigin: String?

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
        if allowedOrigin == nil { allowedOrigin = GameRoomWebPolicy.origin(of: url) }
        if let origin = GameRoomWebPolicy.origin(of: url), origin == allowedOrigin {
            decisionHandler(.allow)
            return
        }
        notify(.blockedNavigation(GameRoomWebPolicy.origin(of: url) ?? url.absoluteString))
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
                return "网络不可用，无法加载对局页面"
            }
            return "对局页面加载失败：" + urlError.localizedDescription
        }
        return "对局页面加载失败：" + error.localizedDescription
    }
}
