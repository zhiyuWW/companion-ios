import Foundation

/// 游戏房间链接（纯逻辑，无 UI）：房间凭据是 URL 路径里的 access token。
///
/// 服务端事实（vendor 7.5.7，只为取证不复制代码）：
/// - 房间页路由：`GET /native/{access_token}`（V2 原生页）与 `GET /room/{access_token}`（V1 页）
///   （`astrbot_host/native_extensions/game/server.py:91-93`）。
/// - token 合法形态 `[A-Za-z0-9_-]{24,80}`（同文件 :21 `TOKEN_PATTERN`；不合法一律 404）。
/// - 房间状态/操作走 HTTP 拉取：`GET /api/native/{access_token}/state`、
///   `POST /api/native/{access_token}/action`（同文件 :97-98、:189-201），不是 WS。
/// - 移动网关把房间链接改写为网关自身 origin（`mobile_gateway.py:1957-1972`），
///   并按 `/native/{token}`、`/api/native/{tail}` 代理转发（同文件 :2695）。
///
/// 本类型只做客户端可判定的两件事：从房间 URL 取出房间码、按房间码重建房间 URL。
/// 不据此推测服务端行为（房间是否还能打开只能由服务端返回 404/410 决定）。
public struct GameRoomLink: Sendable, Equatable {
    /// 房间页路由族（对应 vendor 的两条路由）。
    public enum Route: String, Sendable, Equatable {
        /// V2 原生游戏页（`/native/{token}`，status.games.mode = native_v2 时使用）。
        case native
        /// V1 网页房间（`/room/{token}`）。
        case room
    }

    /// 代服务端校验的 token 规则（vendor game/server.py:21）：24–80 个 URL-safe 字符。
    public static let tokenLengthRange = 24...80

    public let url: URL
    public let token: String
    public let route: Route

    /// 房间码：即 URL 里的 access token（展示/复制给第二台设备用）。
    public var code: String { token }

    /// 用新 ticket 生成同源新链接（rematch 返回新 ticket 后继续轮询；provider.py:2149-2158）。
    /// 保留原 URL 的前缀路径与 scheme/host/port，只替换最后一段 token。
    public func replacingCode(_ rawCode: String) -> GameRoomLink? {
        let newToken = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidToken(newToken) else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var parts = components.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        parts[parts.count - 1] = newToken
        components.path = "/" + parts.joined(separator: "/")
        guard let newURL = components.url else { return nil }
        return GameRoomLink(urlString: newURL.absoluteString)
    }

    /// 房间状态拉取路径（vendor game/server.py:97/102）；对局推进也走同源 HTTP，不需要 WS。
    public var statePath: String { "/api/\(route.rawValue)/\(token)/state" }

    /// 从服务端返回的房间 URL 解析；路径最后两段必须是 `native/{token}` 或 `room/{token}`。
    public init?(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil else { return nil }
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard components.count >= 2 else { return nil }
        let routeLiteral = components[components.count - 2]
        let token = components[components.count - 1]
        guard let route = Route(rawValue: routeLiteral) else { return nil }
        guard Self.isValidToken(token) else { return nil }
        self.url = url
        self.token = token
        self.route = route
    }

    /// 用房间码 + 网关 baseURL 重建房间 URL（默认 native 路由；网关 baseURL 可带插件前缀路径）。
    public init?(code rawCode: String, baseURL: URL, route: Route = .native) {
        let token = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidToken(token) else { return nil }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              components.scheme != nil, components.host != nil else { return nil }
        let basePath = components.path
        let prefix = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        components.path = prefix + "/" + route.rawValue + "/" + token
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { return nil }
        self.url = url
        self.token = token
        self.route = route
    }

    /// 房间码是否满足服务端 token 规则（引用了服务端同一规则，供输入框即时校验）。
    public static func isValidToken(_ token: String) -> Bool {
        guard tokenLengthRange.contains(token.count) else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", "_", "-":
                return true
            default:
                return false
            }
        }
    }
}
