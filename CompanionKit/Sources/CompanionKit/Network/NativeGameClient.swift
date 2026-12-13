import Foundation

/// 原生对局页 HTTP 客户端（不带网关账号鉴权：native 页面只认 URL 里的房间 token，
/// vendor game/server.py:147-169、:189-219）。复用注入的 HTTPTransport，不自己造 URLSession。
///
/// 失败映射：
/// - 404/405 -> endpointUnavailable（网关未开 mobile.proxy_rooms 或链接无效；调用方显式提示）；
/// - 其它非 2xx 且 message 是原生错误码（如 game_still_active）-> NativeGameError(code:httpStatus:)；
/// - 其它非 2xx -> GatewayError.httpStatus（410 = 链接过期，provider.py _web_session :1747-1749）；
/// - 2xx 但 status != ok / data 缺失 / 棋盘非法 -> decoding。
public struct NativeGameClient: Sendable {
    public let link: GameRoomLink
    public let transport: any HTTPTransport
    private let origin: String

    public init?(link: GameRoomLink, transport: any HTTPTransport = URLSessionTransport()) {
        guard link.route == .native else { return nil }
        guard let scheme = link.url.scheme, let host = link.url.host else { return nil }
        var value = scheme + "://" + host
        if let port = link.url.port { value += ":" + String(port) }
        self.link = link
        self.transport = transport
        self.origin = value
    }

    /// GET /api/native/{token}/state (game/server.py:97, :189-193)。
    public func fetchState() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "GET", path: link.statePath, body: nil)
    }

    /// 井字棋落子（0..2），body {"action":"move","row":r,"column":c}
    /// (game/server.py:98, :195-201; 字段校验 provider.py:1818-1825)。
    public func move(row: Int, column: Int) async throws -> NativeGameSnapshot {
        guard (0...2).contains(row), (0...2).contains(column) else {
            throw NativeGameError(code: "invalid_game_arguments", httpStatus: 400)
        }
        let body = try JSONEncoder().encode(NativeMoveRequest(row: row, column: column))
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }


    /// 关闭并结束当前原生对局房间（退出对局页时调用，对应 provider.py:1793-1806 的 `{"action":"close"}`）。
    public func closeRoom() async throws -> NativeGameSnapshot {
        struct CloseRequest: Encodable, Sendable { let action = "close" }
        let body = try JSONEncoder().encode(CloseRequest())
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }

    /// /action 路径由 /state 路径替换末段（两者同 ticket，game/server.py:97-98）。
    var actionPath: String { link.statePath.replacingOccurrences(of: "/state", with: "/action") }

    /// /rematch 路径（game/server.py:99、:203-219）。
    var rematchPath: String { link.statePath.replacingOccurrences(of: "/state", with: "/rematch") }

    /// 伴侣头像的绝对 URL。state.partner.avatar_url 由 vendor 生成的是相对路径
    /// /api/native/{ticket}/avatar（native_extensions/game/rooms_methods.py:69），
    /// 网页端把它直接当 img src 交给浏览器按页面 origin 解析（native.js:214-224）。
    /// iOS 必须基于房间 URL 的 origin 拼成绝对地址；协议相对（// 开头）或带控制字符的值一律拒绝，
    /// 由 App 层回退到首字占位。
    public func resolveAvatarURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !trimmed.hasPrefix("//"),
              trimmed.hasPrefix("/") else { return nil }
        guard let base = URL(string: origin) else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    /// 拉快照并做棋种结构校验（action/rematch 的 data 与 state 同构）。
    func sendSnapshot(method: String, path: String, body: Data?) async throws -> NativeGameSnapshot {
        let snapshot: NativeGameSnapshot = try await send(method: method, path: path, body: body)
        return try snapshot.validated()
    }

    /// 通用请求：解 {status,data,message} 信封；成功返回 data 的 T。
    func send<T: Decodable>(method: String, path: String, body: Data?) async throws -> T {
        guard let scheme = link.url.scheme, let host = link.url.host else {
            throw GatewayError.httpStatus(code: 0, message: "房间链接缺少可用主机")
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = link.url.port
        components.path = path
        guard let url = components.url else {
            throw GatewayError.httpStatus(code: 0, message: "房间链接无法拼出请求地址")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        // 服务端对 POST /action、/rematch 校验同源 Origin (game/server.py:710-747)；
        // 经移动网关代理时网关改写 Origin 为上游 origin (mobile_gateway.py:1945-1955)；
        // 直连时本值等于 request host，两种情况都能过。
        request.setValue(origin, forHTTPHeaderField: "Origin")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await transport.send(request)
        let status = response.statusCode
        let message = Self.failureMessage(from: data)
        guard (200..<300).contains(status) else {
            if status == 404 || status == 405 {
                throw GatewayError.endpointUnavailable(httpStatus: status)
            }
            if let message, Self.isNativeErrorCode(message) {
                throw NativeGameError(code: message, httpStatus: status)
            }
            throw GatewayError.httpStatus(code: status, message: message)
        }
        guard let envelope = try? JSONDecoder().decode(NativeGameEnvelope<T>.self, from: data) else {
            throw GatewayError.decoding(DecodingFailure(type: "NativeGameEnvelope", path: nil, underlying: "响应不是合法 JSON 信封"))
        }
        guard envelope.isOK else {
            throw GatewayError.decoding(DecodingFailure(type: "NativeGameEnvelope", path: "status", underlying: envelope.message ?? "status 不是 ok"))
        }
        guard let payload = envelope.data else {
            throw GatewayError.decoding(DecodingFailure(type: "NativeGameEnvelope", path: "data", underlying: "data 缺失"))
        }
        return payload
    }

    /// 失败信封 {"status":"error","message":...} (game/server.py:652-690)。
    static func failureMessage(from data: Data) -> String? {
        struct Failure: Decodable {
            let message: String?
            enum CodingKeys: String, CodingKey { case message }
        }
        return (try? JSONDecoder().decode(Failure.self, from: data))?.message
    }

    /// 服务端业务错误码形态：小写 snake_case 的 ASCII 字符串（如 invalid_game_arguments）。
    /// 中文 message（房间来源校验失败/对局链接无效）不是错误码，仍走 GatewayError 分层。
    static func isNativeErrorCode(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64, value.first?.isLowercase == true else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "0"..."9", "_":
                return true
            default:
                return false
            }
        }
    }
}

/// 井字棋 action 请求体（provider.py:1818-1831 只接受 action/row/column 三键）。
struct NativeMoveRequest: Encodable, Sendable {
    let action = "move"
    let row: Int
    let column: Int

    enum CodingKeys: String, CodingKey { case action, row, column }
}
