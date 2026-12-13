import Foundation

/// 静默 401 续签这一次网络动作的**证据**（App 层归纳，供纯判定使用）。
///
/// 为什么需要它：iOS 的「静默续签」= 重取 Keychain 最新令牌 → 重新预置地图 cookie →
/// 重载页面（`MapStageModel.primeCookies`）。上游 beta.5（`RetainedMapWebViewHost.kt:680-790`）
/// 明确了一条铁律：**只有"续签成功且拿到有效 cookie"才允许注入 `__MC_ON_AUTH_REFRESHED__`**，
/// 空 cookie / 抛异常时必须注入 FAILED，且不得 reset 熔断计数。iOS 没有 `CookieManager`，
/// 但同样存在"看起来成功其实没拿到会话"的情形，所以判定必须基于可验证证据而不是"没抛异常"。
public struct MapSilentRefreshOutcome: Equatable, Sendable {
    /// 预置请求本身没抛错。仅此一条 **不构成** 续签成功的证据（上游 `refreshSucceeded` 同义）。
    public let refreshSucceeded: Bool
    /// 服务端响应里是否真的带了 `Set-Cookie`（false = 只有本地合成兜底 cookie）。
    public let serverIssuedCookieHeaders: Bool
    /// 本次可写入 `WKHTTPCookieStore` 的 cookie（含 `MapCookiePriming.resolveCookies` 的合成兜底）。
    public let cookies: [MapCookie]

    public init(refreshSucceeded: Bool, serverIssuedCookieHeaders: Bool, cookies: [MapCookie]) {
        self.refreshSucceeded = refreshSucceeded
        self.serverIssuedCookieHeaders = serverIssuedCookieHeaders
        self.cookies = cookies
    }
}

/// 不允许向页面宣称"已续签"的具体原因（写进日志/中文提示，不含令牌与 cookie 值，R7）。
public enum MapAuthRefreshFailureReason: String, Equatable, Sendable {
    /// 续签请求抛异常（断网/超时/拼 URL 失败）。
    case refreshThrew
    /// 响应成功但没有任何 cookie。
    case noCookies
    /// 只有本地合成的兜底 cookie，服务端没有下发 `Set-Cookie`（无法证明会话已刷新）。
    case serverDidNotIssueCookie
    /// 有 cookie，但没有一个能通过 `MapSessionCookieValidity` 的结构/域/路径/有效期校验。
    case noValidCookie
}

/// 页面通知判定结果：成功才允许 reset 熔断计数并注入已续签信号。
public enum MapAuthRefreshNotification: Equatable, Sendable {
    /// 已续签：携带通过校验的 cookie 名（只记名，不记值）。
    case refreshed(cookieNames: [String])
    /// 未续签：只允许注入 FAILED 信号。
    case failed(reason: MapAuthRefreshFailureReason)

    /// 是否可宣称续签成功（= 可 reset 熔断计数 + 可注入 REFRESHED）。
    public var didRefresh: Bool {
        if case .refreshed = self { return true }
        return false
    }

    /// 是否应归零 401 熔断计数（上游 `resetCounterOnSuccess` 的唯一条件）。
    public var shouldResetRecoveryCounter: Bool { didRefresh }
}

/// 地图会话 cookie 的**可验证有效性**（Foundation-only，可单测）。
///
/// 判据全部来自 WKWebView 的真实行为，不是"字符串非空"这种弱判据：
/// 1. `HTTPCookie(properties:)` 能构造成功 —— WKHTTPCookieStore 会丢弃构造失败的 cookie，
///    构造失败 = 该 cookie 永远不会随 `/map/` 请求发出（Foundation 是解析权威）。
/// 2. `domain` 覆盖网关 host —— 域不匹配的 cookie 不会被 WebKit 附到地图页请求上。
/// 3. `path` 覆盖地图页路径（`/` 或 `/map` 前缀）—— 路径不覆盖等于没带 cookie。
/// 4. 未过期（`expiresDate` 为空表示会话 cookie，或晚于当前时刻）—— 过期 cookie 会被删除。
/// 5. `value` 非空且不含 CR/LF（防 header 注入；WKHTTPCookieStore 也会拒绝）。
public enum MapSessionCookieValidity {
    /// 过滤出真正能鉴权地图页的 cookie。
    public static func validSessionCookies(
        _ cookies: [MapCookie],
        baseURL: URL,
        now: Date = Date()
    ) -> [MapCookie] {
        guard let gatewayHost = baseURL.host?.lowercased(), !gatewayHost.isEmpty else { return [] }
        return cookies.filter { cookie in
            valid(cookie, gatewayHost: gatewayHost, now: now)
        }
    }

    static func valid(_ cookie: MapCookie, gatewayHost: String, now: Date) -> Bool {
        let trimmedValue = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty,
              !cookie.value.contains("\r"),
              !cookie.value.contains("\n") else { return false }
        // 判据 1：Foundation 自己的 cookie 解析器（同时校验 name 是合法 token）。
        guard let httpCookie = cookie.httpCookie else { return false }
        // 判据 2：domain 覆盖网关 host（允许前导点与子域）。
        let cookieDomain = httpCookie.domain.lowercased().hasPrefix(".")
            ? String(httpCookie.domain.lowercased().dropFirst())
            : httpCookie.domain.lowercased()
        guard !cookieDomain.isEmpty,
              gatewayHost == cookieDomain || gatewayHost.hasSuffix("." + cookieDomain) else { return false }
        // 判据 3：path 覆盖地图页 /map/ 或 /map。
        guard pathApplies(cookiePath: httpCookie.path, to: "/map")
            || pathApplies(cookiePath: httpCookie.path, to: "/map/") else { return false }
        // 判据 4：未过期。
        if let expires = httpCookie.expiresDate, expires <= now { return false }
        return true
    }

    /// RFC 6265 path-match：请求路径 == cookie path，或 cookie path 是它的前缀且以 / 结尾。
    static func pathApplies(cookiePath: String, to requestPath: String) -> Bool {
        let cookie = cookiePath.isEmpty ? "/" : cookiePath
        guard cookie.hasPrefix("/") else { return false }
        if cookie == "/" { return true }
        if requestPath == cookie { return true }
        guard requestPath.hasPrefix(cookie) else { return false }
        return cookie.hasSuffix("/") || requestPath.hasPrefix(cookie + "/")
    }
}

/// 静默续签注入门槛（iOS 等价实现；上游 `RetainedMapWebViewHelper.shouldNotifyWebViewAuthRefreshed`）。
///
/// 与上游的差异（写在 docs/04-protocol.md §4.3）：
/// - 机制：上游是 `CookieManager.flush()` + `evaluateJavascript`；iOS 是
///   `WKHTTPCookieStore.setCookie`（已 await）+ `WKWebView.evaluateJavaScript`。
/// - 判据更严：上游只判 `url.isNotBlank() && cookie.isNotBlank()`；iOS 额外要求
///   **服务端下发过 Set-Cookie**（合成兜底 cookie 复用刚被 401 拒绝的令牌，不能当续签证据），
///   且 cookie 必须通过 `MapSessionCookieValidity` 的域/路径/有效期校验。
public enum MapAuthRefreshGate {
    public static func evaluate(
        _ outcome: MapSilentRefreshOutcome,
        baseURL: URL,
        now: Date = Date()
    ) -> MapAuthRefreshNotification {
        guard outcome.refreshSucceeded else { return .failed(reason: .refreshThrew) }
        guard !outcome.cookies.isEmpty else { return .failed(reason: .noCookies) }
        // 合成兜底 cookie（mc_map_sid=<同一枚旧令牌>）不是续签证据：它来自本地猜测而非服务端。
        guard outcome.serverIssuedCookieHeaders else { return .failed(reason: .serverDidNotIssueCookie) }
        let valid = MapSessionCookieValidity.validSessionCookies(outcome.cookies, baseURL: baseURL, now: now)
        guard !valid.isEmpty else { return .failed(reason: .noValidCookie) }
        return .refreshed(cookieNames: valid.map(\.name))
    }

    /// 续签失败对应的中文提示（App 层展示用；不夸大、不宣称已续签）。
    public static func text(for reason: MapAuthRefreshFailureReason) -> String {
        switch reason {
        case .refreshThrew: return "续签请求失败"
        case .noCookies: return "服务端未返回会话 cookie"
        case .serverDidNotIssueCookie: return "服务端未下发会话 cookie"
        case .noValidCookie: return "会话 cookie 与地图网关不匹配或已过期"
        }
    }
}
