import Foundation

// M12a 地图协议/纯逻辑层。契约取自 .dsh-switchman/research/m12-map-contracts.md（下称取证）。
// 证据：Android SafeWebViewResourceInterceptor.kt:183-192、CompanionRepositoryImpl.kt:462-520、
// CompanionAndroidBridge.kt、RetainedMapWebViewHost.kt。

/// 地图页主题参数（Android refreshMapUrl(colors.isDark) → dark/light）。
public enum MapTheme: String, Sendable, CaseIterable {
    case light
    case dark
}

/// 地图页 URL 构造失败原因（Android 取不到 base/token 时整页不加载）。
public enum MapPageURLError: Error, Equatable, Sendable {
    case invalidBaseURL
    case missingToken
}

/// 地图连接模式：主网关挂载（/map/*）或直连独立「陪伴地图」插件服务（astrbot_plugin_map_companion）。
public enum MapConnectionMode: Equatable, Sendable {
    case gatewayMounted
    case standalone
}

/// 地图页 URL 构造：
/// - 主网关挂载：{base}/map/?token=..&embed=android&theme=..（参数名逐字，取证 §1）；
/// - 独立陪伴地图：{mapBase}/?embed=android&theme=..（可选 ?token=.. 供首次 Cookie 引导，对齐 web_server.py:523）。
public enum MapPageURL {
    public static let pagePathComponent = "map"
    public static let embedValue = "android"
    public static let tokenQueryName = "token"
    public static let embedQueryName = "embed"
    public static let themeQueryName = "theme"

    /// 按取证模板拼主网关挂载 URL；base 非 http(s)/无 host 或 token 空白则抛错。
    public static func build(baseURL: URL, token: String, theme: MapTheme) throws -> URL {
        let mapRoot = try mapRootURL(baseURL)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { throw MapPageURLError.missingToken }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encodedToken = trimmedToken.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw MapPageURLError.invalidBaseURL
        }
        let text = mapRoot.absoluteString + "/map/?token=" + encodedToken
            + "&embed=" + embedValue + "&theme=" + theme.rawValue
        guard let url = URL(string: text) else { throw MapPageURLError.invalidBaseURL }
        return url
    }

    /// beta.6 零明文 Token URL：仅携带 `embed=android&theme=...`，鉴权由预置并刷盘的 `HttpOnly` Cookie（`mc_map_sid`）与请求头完成。
    public static func buildCookieAuthenticated(baseURL: URL, theme: MapTheme) throws -> URL {
        let mapRoot = try mapRootURL(baseURL)
        let text = mapRoot.absoluteString + "/map/?embed=" + embedValue + "&theme=" + theme.rawValue
        guard let url = URL(string: text) else { throw MapPageURLError.invalidBaseURL }
        return url
    }

    /// 构造独立「陪伴地图」页面 URL（直连 `astrbot_plugin_map_companion` 端口，无 `/map` 前缀）。
    public static func buildStandalone(baseURL: URL, token: String?, theme: MapTheme) throws -> URL {
        let normalized = try normalizedBaseURL(baseURL)
        var query = "embed=" + embedValue + "&theme=" + theme.rawValue
        if let rawToken = token?.trimmingCharacters(in: .whitespacesAndNewlines), !rawToken.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            if let encoded = rawToken.addingPercentEncoding(withAllowedCharacters: allowed) {
                query = "token=" + encoded + "&" + query
            }
        }
        let text = normalized.absoluteString + "/?" + query
        guard let url = URL(string: text) else { throw MapPageURLError.invalidBaseURL }
        return url
    }

    /// 校验并去尾斜杠的 base。
    public static func normalizedBaseURL(_ baseURL: URL) throws -> URL {
        guard let scheme = baseURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = baseURL.host, !host.isEmpty else {
            throw MapPageURLError.invalidBaseURL
        }
        var text = baseURL.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text) else { throw MapPageURLError.invalidBaseURL }
        return url
    }

    /// 幂等地图根：base 已带 /map 时先剥掉，保证最终 URL 最多一层 /map。
    ///
    /// beta.4 服务端同时接受 /map/、/map，并可能带 X-Forwarded-Prefix；
    /// 若用户/二维码给的 base 已含 /map，旧实现会拼出 /map/map/（404）。
    public static func mapRootURL(_ baseURL: URL) throws -> URL {
        var text = try normalizedBaseURL(baseURL).absoluteString
        while text.lowercased().hasSuffix("/map") { text.removeLast(4) }
        guard let url = URL(string: text) else { throw MapPageURLError.invalidBaseURL }
        return url
    }

    /// scheme://host[:port]，用于同源导航判定（Android trustedOrigin）。
    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        var value = scheme + "://" + host
        if let port = url.port { value = value + ":" + String(port) }
        return value
    }
}

/// 网页可见的 13 个桥方法名（14 个 @JavascriptInterface，onMapReady 两个重载合并）。
public enum MapBridgeMethod: String, Sendable, CaseIterable {
    case onMapReady
    case onViewChanged
    case onCoBuildEvent
    case onRoomUpdated
    case triggerHaptic
    case saveOrSharePostcard
    case savePostcardPng
    case openNativePrivacy
    case openNativeRadar
    case openNativeSubView
    case requestLocationSync
    case openQuickChat
    case openExternalNavigation
    /// M39 U12：地图前端探测到 401（WS 1006/接口 401）时主动要求 native 静默续签。
    case onAuthExpired
    /// beta.6：网页请求返回陪伴小屋/首页（CompanionAndroidBridge.kt:533）。
    case navigateToCottage
    /// beta.6：网页请求关闭当前地图视图（CompanionAndroidBridge.kt:539）。
    case closeMapView

    /// Android WebMessageListener 通道名。
    public static let channelName = "CompanionAndroidChannel"
}

/// 一次桥调用；参数顺序逐字对齐取证 §2。
public enum MapBridgeCall: Equatable, Sendable {
    case onMapReady(detail: String?)
    case onViewChanged(view: String?)
    case onCoBuildEvent(detail: String?)
    case onRoomUpdated(detail: String?)
    case triggerHaptic(style: String?)
    case saveOrSharePostcard(dataUrl: String?, title: String?)
    case savePostcardPng(dataUrl: String?, filename: String?)
    case openNativePrivacy
    case openNativeRadar
    case openNativeSubView(target: String?)
    case requestLocationSync
    case openQuickChat(contextJson: String?)
    case openExternalNavigation(lat: Double, lng: Double, label: String?)
    /// 页面脚本调用 `onAuthExpired()`：请求 native 走 401 自愈（熔断 + 静默续签）。
    case onAuthExpired
    /// beta.6：跳转回陪伴小屋/首页。
    case navigateToCottage
    /// beta.6：关闭地图视图。
    case closeMapView
}

/// CompanionAndroidChannel 消息通道 action（取证 §3 表）。
public enum MapChannelAction: Equatable, Sendable {
    case mapReady
    case viewChanged(view: String?)
    case openSubView(target: String?)
    case requestLocationSync
    case coBuildEvent(detail: String)
    case haptic(style: String?)
}

/// 入站解析结果；未知方法名单独成案，由调用方记录日志后忽略。
public enum MapInboundEvent: Equatable, Sendable {
    case bridge(MapBridgeCall)
    case channel(MapChannelAction)
    case unknownBridgeMethod(String)
    case unknownChannelAction(String)
    case malformed(reason: String)
}

/// CompanionAndroidChannel 收到的 JSON → 强类型事件（字段逐字，R6）。
/// 接受 {"method":..,"args":[..]}（本仓库 shim）与 {"action":..}（Android 通道原文）。
public enum MapInboundParser {
    public static func parse(json: String) -> MapInboundEvent {
        guard let data = json.data(using: .utf8) else { return .malformed(reason: "非 UTF-8 文本") }
        return parse(data: data)
    }

    public static func parse(data: Data) -> MapInboundEvent {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .malformed(reason: "JSON 解析失败")
        }
        guard let root = object as? [String: Any] else { return .malformed(reason: "根节点不是对象") }
        if let method = root["method"] as? String { return parseBridge(method: method, root: root) }
        if let action = root["action"] as? String { return parseChannel(action: action, root: root) }
        return .malformed(reason: "缺少 method/action")
    }

    private static func parseBridge(method: String, root: [String: Any]) -> MapInboundEvent {
        let args: [Any]
        switch rawArguments(root) {
        case .success(let value): args = value
        case .failure(let reason): return .malformed(reason: reason.message)
        }
        guard let name = MapBridgeMethod(rawValue: method) else { return .unknownBridgeMethod(method) }
        switch name {
        case .onMapReady: return .bridge(.onMapReady(detail: string(args, 0)))
        case .onViewChanged: return .bridge(.onViewChanged(view: string(args, 0)))
        case .onCoBuildEvent: return .bridge(.onCoBuildEvent(detail: string(args, 0)))
        case .onRoomUpdated: return .bridge(.onRoomUpdated(detail: string(args, 0)))
        case .triggerHaptic: return .bridge(.triggerHaptic(style: string(args, 0)))
        case .saveOrSharePostcard: return .bridge(.saveOrSharePostcard(dataUrl: string(args, 0), title: string(args, 1)))
        case .savePostcardPng: return .bridge(.savePostcardPng(dataUrl: string(args, 0), filename: string(args, 1)))
        case .openNativePrivacy: return .bridge(.openNativePrivacy)
        case .openNativeRadar: return .bridge(.openNativeRadar)
        case .openNativeSubView: return .bridge(.openNativeSubView(target: string(args, 0)))
        case .requestLocationSync: return .bridge(.requestLocationSync)
        case .openQuickChat: return .bridge(.openQuickChat(contextJson: string(args, 0)))
        case .onAuthExpired: return .bridge(.onAuthExpired)
        case .navigateToCottage: return .bridge(.navigateToCottage)
        case .closeMapView: return .bridge(.closeMapView)
        case .openExternalNavigation:
            guard let lat = number(args, 0), let lng = number(args, 1) else {
                return .malformed(reason: "openExternalNavigation 缺少数值坐标")
            }
            guard (-90...90).contains(lat), (-180...180).contains(lng) else {
                return .malformed(reason: "openExternalNavigation 坐标越界")
            }
            return .bridge(.openExternalNavigation(lat: lat, lng: lng, label: string(args, 2)))
        }
    }

    private static func rawArguments(_ root: [String: Any]) -> Result<[Any], MapArgumentError> {
        for key in ["args", "params", "arguments"] {
            guard let value = root[key] else { continue }
            if value is NSNull { continue }
            guard let array = value as? [Any] else { return .failure(.notArray) }
            return .success(array)
        }
        return .success([])
    }

    private static func parseChannel(action: String, root: [String: Any]) -> MapInboundEvent {
        switch action {
        case "map_ready": return .channel(.mapReady)
        case "view_changed": return .channel(.viewChanged(view: channelString(root, "view")))
        case "open_sub_view": return .channel(.openSubView(target: channelString(root, "target")))
        case "request_location_sync": return .channel(.requestLocationSync)
        case "cobuild_event":
            guard let detail = channelString(root, "detail") else {
                return .malformed(reason: "cobuild_event 缺少 detail")
            }
            return .channel(.coBuildEvent(detail: detail))
        case "haptic": return .channel(.haptic(style: channelString(root, "style")))
        default: return .unknownChannelAction(action)
        }
    }

    private static func string(_ args: [Any], _ index: Int) -> String? {
        guard index < args.count else { return nil }
        let value = args[index]
        if value is NSNull { return nil }
        return value as? String
    }

    private static func number(_ args: [Any], _ index: Int) -> Double? {
        guard index < args.count, let value = args[index] as? NSNumber else { return nil }
        return value.doubleValue
    }

    private static func channelString(_ root: [String: Any], _ key: String) -> String? {
        guard let value = root[key], !(value is NSNull) else { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return nil
    }
}

/// 待写入 WKHTTPCookieStore 的 cookie（name/value/domain/path + 属性）。
public struct MapCookie: Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let isSecure: Bool
    public let expiresAt: Date?

    public init(name: String, value: String, domain: String, path: String, isSecure: Bool = false, expiresAt: Date? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.isSecure = isSecure
        self.expiresAt = expiresAt
    }

    /// 转 Foundation HTTPCookie 供 WKHTTPCookieStore.setCookie 使用。
    public var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if let expiresAt { properties[.expires] = expiresAt }
        if isSecure { properties[.secure] = "TRUE" }
        return HTTPCookie(properties: properties)
    }
}

/// Cookie 预置纯逻辑：HEAD 请求构造 / Set-Cookie 解析 / 合成 mc_map_sid 兜底。
/// Android 序列：HEAD $base/map/?token=..（Bearer + X-Companion-Mobile-Token），405 回退 GET /map/health
/// （CompanionRepositoryImpl.kt:473-518）。
public enum MapCookiePriming {
    public static let authorizationHeader = "Authorization"
    public static let mobileTokenHeader = "X-Companion-Mobile-Token"
    /// beta.5 起上游兜底 cookie 名改为 mc_map_sid（CompanionRepositoryImpl.kt:631）。
    public static let synthesizedCookieName = "mc_map_sid"
    public static let synthesizedCookiePath = "/map"
    /// 独立「陪伴地图」插件服务请求头与会话 Cookie（astrbot_plugin_map_companion/bridges/web_server.py:70-71）。
    public static let standaloneTokenHeader = "X-Map-Companion-Token"
    public static let standaloneCookieName = "mc_standalone_session"
    public static let standaloneBootstrapPath = "/api/bootstrap"
    public static let standaloneStatePath = "/api/state"

    public static func primingRequest(baseURL: URL, token: String, sessionToken: String) throws -> URLRequest {
        let pageURL = try MapPageURL.build(baseURL: baseURL, token: token, theme: .dark)
        return makeRequest(url: pageURL, method: "HEAD", token: token, sessionToken: sessionToken)
    }

    public static func healthRequest(baseURL: URL, token: String, sessionToken: String) throws -> URLRequest {
        let base = try MapPageURL.mapRootURL(baseURL)
        return makeRequest(url: base.appendingPathComponent("map/health"), method: "GET", token: token, sessionToken: sessionToken)
    }

    /// 独立「陪伴地图」预置请求：GET {mapBase}/?token=... + X-Map-Companion-Token（触发 Set-Cookie: mc_standalone_session）。
    public static func standalonePrimingRequest(baseURL: URL, token: String?) throws -> URLRequest {
        let pageURL = try MapPageURL.buildStandalone(baseURL: baseURL, token: token, theme: .dark)
        var request = URLRequest(url: pageURL)
        request.httpMethod = "GET"
        if let raw = token?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            request.setValue(raw, forHTTPHeaderField: standaloneTokenHeader)
        }
        request.timeoutInterval = 10
        return request
    }

    private static func makeRequest(url: URL, method: String, token: String, sessionToken: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + sessionToken, forHTTPHeaderField: authorizationHeader)
        request.setValue(token, forHTTPHeaderField: mobileTokenHeader)
        request.timeoutInterval = 10
        return request
    }

    public static func parseSetCookieHeaders(_ headers: [String], baseURL: URL) -> [MapCookie] {
        let host = baseURL.host ?? ""
        var cookies: [MapCookie] = []
        for header in headers {
            for chunk in splitSetCookieHeader(header) {
                if let cookie = parseSingleCookie(chunk, host: host) { cookies.append(cookie) }
            }
        }
        return cookies
    }

    public static func resolveCookies(setCookieHeaders: [String], baseURL: URL, token: String) -> [MapCookie] {
        let parsed = parseSetCookieHeaders(setCookieHeaders, baseURL: baseURL)
        if !parsed.isEmpty { return parsed }
        let isSecure = baseURL.scheme?.lowercased() == "https"
        return [MapCookie(name: synthesizedCookieName, value: token, domain: baseURL.host ?? "",
                          path: synthesizedCookiePath, isSecure: isSecure)]
    }

    private static func splitSetCookieHeader(_ header: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        let characters = Array(header)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "," {
                var lookahead = index + 1
                while lookahead < characters.count, characters[lookahead] == " " { lookahead += 1 }
                var tokenEnd = lookahead
                while tokenEnd < characters.count,
                      characters[tokenEnd].isLetter || characters[tokenEnd].isNumber
                        || characters[tokenEnd] == "_" || characters[tokenEnd] == "-" {
                    tokenEnd += 1
                }
                if tokenEnd > lookahead, tokenEnd < characters.count, characters[tokenEnd] == "=" {
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { chunks.append(trimmed) }
                    current = ""
                    index = lookahead
                    continue
                }
            }
            current.append(character)
            index += 1
        }
        let trimmed = current.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { chunks.append(trimmed) }
        return chunks
    }

    private static func parseSingleCookie(_ raw: String, host: String) -> MapCookie? {
        let segments = raw.split(separator: ";", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = segments.first, let separator = first.firstIndex(of: "=") else { return nil }
        let name = String(first[..<separator]).trimmingCharacters(in: .whitespaces)
        let value = String(first[first.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        var domain = host
        var path = "/"
        var isSecure = false
        var expiresAt: Date?
        for segment in segments.dropFirst() {
            let lower = segment.lowercased()
            if lower.hasPrefix("domain=") {
                let rawDomain = String(segment.dropFirst("domain=".count)).trimmingCharacters(in: .whitespaces)
                if !rawDomain.isEmpty { domain = rawDomain.hasPrefix(".") ? String(rawDomain.dropFirst()) : rawDomain }
            } else if lower.hasPrefix("path=") {
                let rawPath = String(segment.dropFirst("path=".count)).trimmingCharacters(in: .whitespaces)
                if !rawPath.isEmpty { path = rawPath }
            } else if lower == "secure" {
                isSecure = true
            } else if lower.hasPrefix("expires=") {
                expiresAt = parseHTTPDate(String(segment.dropFirst("expires=".count)).trimmingCharacters(in: .whitespaces))
            } else if lower.hasPrefix("max-age=") {
                if let seconds = Double(String(segment.dropFirst("max-age=".count))) {
                    expiresAt = Date(timeIntervalSinceNow: seconds)
                }
            }
        }
        return MapCookie(name: name, value: value, domain: domain, path: path, isSecure: isSecure, expiresAt: expiresAt)
    }

    private static func parseHTTPDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}

/// 地图 WebView 的 JS 脚本构造（documentStart shim + native→web 通道；纯字符串可单测）。
public enum MapWebScript {
    public static let bridgeObjectName = "CompanionAndroidBridge"
    public static let messageHandlerName = "CompanionAndroidChannel"

    /// documentStart 注入：14 个方法转发到 WKScriptMessageHandler 通道（M39 增 onAuthExpired）。
    public static func documentStartScript() -> String {
        var parts: [String] = []
        parts.append("(function () {")
        parts.append("if (window." + bridgeObjectName + ") { return; }")
        parts.append("function post(method, args) { try { window.webkit.messageHandlers." + messageHandlerName + ".postMessage({ method: method, args: args }); } catch (error) {} }")
        parts.append("function optionalString(value) { return (value === null || value === undefined) ? null : String(value); }")
        parts.append("var bridge = {};")
        parts.append("bridge.onMapReady = function (detail) { post('onMapReady', arguments.length > 0 ? [optionalString(detail)] : []); };")
        parts.append("bridge.onViewChanged = function (view) { post('onViewChanged', [optionalString(view)]); };")
        parts.append("bridge.onCoBuildEvent = function (detail) { post('onCoBuildEvent', [optionalString(detail)]); };")
        parts.append("bridge.onRoomUpdated = function (detail) { post('onRoomUpdated', [optionalString(detail)]); };")
        parts.append("bridge.triggerHaptic = function (style) { post('triggerHaptic', [optionalString(style)]); };")
        parts.append("bridge.saveOrSharePostcard = function (dataUrl, title) { post('saveOrSharePostcard', [optionalString(dataUrl), optionalString(title)]); };")
        parts.append("bridge.savePostcardPng = function (dataUrl, filename) { post('savePostcardPng', [optionalString(dataUrl), optionalString(filename)]); };")
        parts.append("bridge.openNativePrivacy = function () { post('openNativePrivacy', []); };")
        parts.append("bridge.openNativeRadar = function () { post('openNativeRadar', []); };")
        parts.append("bridge.openNativeSubView = function (target) { post('openNativeSubView', [optionalString(target)]); };")
        parts.append("bridge.requestLocationSync = function () { post('requestLocationSync', []); };")
        parts.append("bridge.openQuickChat = function (contextJson) { post('openQuickChat', [optionalString(contextJson)]); };")
        parts.append("bridge.openExternalNavigation = function (lat, lng, label) { post('openExternalNavigation', [Number(lat), Number(lng), optionalString(label)]); };")
        parts.append("bridge.onAuthExpired = function () { post('onAuthExpired', []); };")
        parts.append("bridge.navigateToCottage = function () { post('navigateToCottage', []); };")
        parts.append("bridge.closeMapView = function () { post('closeMapView', []); };")
        parts.append("window." + bridgeObjectName + " = bridge;")
        parts.append("})();")
        return parts.joined(separator: ";")
    }

    /// 视图切换（取证 §3-1）。
    public static func switchView(_ view: String) -> String {
        "window.__MC_SWITCH_VIEW__ && window.__MC_SWITCH_VIEW__(" + jsString(view) + ")"
    }

    /// 渲染模式切换：2d / 3d / voxel（取证 §3-2）。
    public static func switchRenderMode(_ mode: MapRenderMode) -> String {
        "window.__MC_SWITCH_RENDER_MODE__ && window.__MC_SWITCH_RENDER_MODE__(" + jsString(mode.rawValue) + ")"
    }

    /// 事件推送（取证 §3-3）：type 受 ^[a-z0-9_]{1,48}$ 约束，data 为 JSON 原文；不合格返回 nil。
    public static func dispatchNativePush(type: String, dataJSON: String) -> String? {
        guard type.range(of: "^[a-z0-9_]{1,48}$", options: .regularExpression) != nil else { return nil }
        guard let data = dataJSON.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil else { return nil }
        var parts: [String] = []
        parts.append("(function () {")
        parts.append("var type = " + jsString(type) + ";")
        parts.append("var data = JSON.parse(" + jsString(dataJSON) + ");")
        parts.append("if (typeof window.__MC_ON_NATIVE_EVENT__ === 'function') { window.__MC_ON_NATIVE_EVENT__(type, data); }")
        parts.append("window.dispatchEvent(new CustomEvent('mc:native-push', { detail: { type: type, data: data } }));")
        parts.append("})();")
        return parts.joined(separator: ";")
    }

    // MARK: 静默 401 续签页面通知（P2-b；上游 RetainedMapWebViewHost.kt:418-436）

    /// 静默续签**成功且拿到有效 cookie**后通知页面（WKWebView 下最稳方案 = evaluateJavaScript，
    /// 与 `window.__MC_SWITCH_VIEW__` 等既有 native→web 调用同一条机制；不用自定义 scheme：
    /// 那需要 navigation 拦截，会与 `allowedOrigin` 同源策略纠缠，且页面必须配合跳转才生效）。
    ///
    /// 契约与上游逐字同名，页面侧无需区分平台：先调 `window.__MC_ON_AUTH_REFRESHED__()`（若存在），
    /// 再派发 `companion:auth-refreshed` 自定义事件。整段 try/catch 包裹，页面脚本异常不影响宿主。
    public static func authRefreshedScript() -> String {
        "(function(){try{"
            + "if(typeof window.__MC_ON_AUTH_REFRESHED__==='function'){window.__MC_ON_AUTH_REFRESHED__();}"
            + "window.dispatchEvent(new CustomEvent('companion:auth-refreshed'));"
            + "}catch(e){}})()"
    }

    /// 静默续签**失败**（抛异常 / 空 cookie / 仅合成兜底 / cookie 不匹配域或已过期）时通知页面。
    ///
    /// 上游语义（RetainedMapWebViewHost.kt:743-755）：失败时**绝不**注入 AUTH_REFRESHED，
    /// 而是给前端一个可退避的失败信号，避免整页 401 瓦片风暴。本脚本不含任何"成功"字样。
    public static func authRefreshFailedScript() -> String {
        "(function(){try{"
            + "if(typeof window.__MC_ON_AUTH_REFRESH_FAILED__==='function'){window.__MC_ON_AUTH_REFRESH_FAILED__();}"
            + "window.dispatchEvent(new CustomEvent('companion:auth-refresh-failed'));"
            + "}catch(e){}})()"
    }

    public static func pauseWebGL() -> String { "window.__MC_PAUSE_WEBGL__ && window.__MC_PAUSE_WEBGL__()" }
    public static func resumeWebGL() -> String { "window.__MC_RESUME_WEBGL__ && window.__MC_RESUME_WEBGL__()" }
    public static func trimGPUCache() -> String { "window.__MC_TRIM_GPU_CACHE__ && window.__MC_TRIM_GPU_CACHE__()" }
    /// 就绪探针（取证 §3-4）。
    public static let readyProbeScript = "window.__MC_READY__ === true"

    private static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let text = String(data: data, encoding: .utf8), text.count >= 2 else {
            return "\"\""
        }
        return String(text.dropFirst().dropLast())
    }
}

/// 原生可切换的渲染模式（取证 §3-2）。
public enum MapRenderMode: String, Sendable, CaseIterable {
    case twoD = "2d"
    case threeD = "3d"
    case voxel
}

private enum MapArgumentError: Error {
    case notArray
    var message: String { "参数不是数组" }
}
