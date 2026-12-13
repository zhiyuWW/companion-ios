import Foundation

/// 应用内网页对局的纯逻辑（M44 A1）。
///
/// 只回答三个问题：房间地址能否在 App 内 WKWebView 载入、是否与已配置网关同源（决定是否预置
/// 会话 Cookie）、渲染进程退出后第几次自动重载。宿主生命周期、Cookie 预置与桥方法复用 App 层
/// 地图宿主既有实现（CompanionApp/Map/MapStageModel.swift），本文件不重写地图几何或桥。
public enum GameRoomWebPolicy {
    /// 渲染进程连续退出后的自动重载退避（与地图宿主 MapStageModel.rendererBackoffSeconds 同口径 1s/2s/5s）。
    public static let rendererBackoffSeconds: [Double] = [1, 2, 5]

    /// 服务端房间链接 → 可载入地址。只接受 http/https 且有主机；data:/javascript:/file: 返回 nil，
    /// 由调用方保留系统浏览器 Link 兜底（不把非 http(s) 塞进 WKWebView）。
    public static func loadableURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else { return nil }
        return url
    }

    /// 同源判定（scheme + host + port 全等）；baseURL 缺失时返回 false（不预置 Cookie）。
    public static func isSameOrigin(_ url: URL, baseURL: URL?) -> Bool {
        guard let baseURL,
              let lhs = origin(of: url),
              let rhs = origin(of: baseURL) else { return false }
        return lhs == rhs
    }

    /// `scheme://host:port`，端口按 scheme 补默认值；缺 scheme/host 返回 nil。
    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return scheme + "://" + host + ":" + String(port)
    }

    /// 把服务端返回的房间链接（可能是内网 IP、127.0.0.1 或旧端口）安全改写为当前已配置网关的同源地址，
    /// 保留 `/room/{token}` 或 `/native/{token}` 路径与查询串，从而在应用内 WKWebView 直接完成同源鉴权与代理。
    public static func rebasedToGatewayOrigin(_ roomURL: URL, gatewayBaseURL: URL?) -> URL {
        guard let gatewayBaseURL,
              !isSameOrigin(roomURL, baseURL: gatewayBaseURL),
              let gwScheme = gatewayBaseURL.scheme?.lowercased(),
              gwScheme == "http" || gwScheme == "https",
              let gwHost = gatewayBaseURL.host, !gwHost.isEmpty else {
            return roomURL
        }
        let path = roomURL.path
        guard path.hasPrefix("/room/") || path.hasPrefix("/native/") || path.hasPrefix("/join/") else {
            return roomURL
        }
        guard var comps = URLComponents(url: roomURL, resolvingAgainstBaseURL: false) else {
            return roomURL
        }
        comps.scheme = gwScheme
        comps.host = gwHost
        comps.port = gatewayBaseURL.port
        let gwBasePath = gatewayBaseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !gwBasePath.isEmpty && !path.hasPrefix("/" + gwBasePath + "/") {
            comps.path = "/" + gwBasePath + path
        }
        return comps.url ?? roomURL
    }

    /// 第 count 次（从 1 起）渲染进程退出后的重载延迟；nil = 自动重载额度用尽，交给用户手动重试。
    public static func retryDelay(afterRendererLoss count: Int) -> Double? {
        guard count >= 1, count <= rendererBackoffSeconds.count else { return nil }
        return rendererBackoffSeconds[count - 1]
    }
}
