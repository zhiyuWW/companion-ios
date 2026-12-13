import Foundation

// MARK: - 图片 Bearer 鉴权（B3；上游证据 GatewayImageAuthInterceptor.kt:1-38）

/// 一次网关图片请求的**纯逻辑**结果：绝对 URL、鉴权头、缓存键。
public struct GatewayImageRequest: Sendable, Equatable {
    /// 绝对 URL（已按网关 origin 解析）。
    public let url: URL
    /// 请求头：仅**同源**且令牌非空时含双鉴权头，否则为空。
    public let headers: [String: String]
    /// 内存/磁盘缓存键：绝对 URL 字符串（不同 origin 不共享缓存）。
    public var cacheKey: String { url.absoluteString }
}

/// 图片加载失败分类（App 层据此决定「换令牌重试 / 立即兜底 / 退避重试」）。
public enum ImageLoadFailure: String, Sendable, Equatable {
    /// 401/403：令牌缺失或过期 → 不反复重试，走兜底并等刷新。
    case unauthorized
    /// 404：资源不存在 → 直接兜底。
    case notFound
    /// 408/429/5xx：可重试。
    case retryable
    /// 其它 4xx：确定性失败 → 兜底。
    case unrecoverable
}

/// 图片 URL 解析 + 鉴权头装配 + 失败分类（与 UI 无关，CompanionKit 可纯测试）。
///
/// 上游行为（`/tmp/companion_android`）：
/// - `core/network/GatewayImageAuthInterceptor.kt:8-38`：仅当请求 origin == 已配对网关 origin 时
///   追加 `Authorization: Bearer <t>` 与 `X-Companion-Mobile-Token: <t>`；已有 Authorization 不覆盖；
/// - `core/network/GatewayApiClient.kt:2197-2213`：相对资源路径按网关基地址解析；
/// - `ui/components/CompanionAvatar.kt:56-85`：非 http(s)（data:/file:/content:）走本地兜底，不联网。
public enum ImageAuthPolicy {
    /// 解析资源地址：绝对 http(s) 原样返回；以 `/` 开头的路径拼到网关 origin；
    /// 裸路径拼到 origin 根。拒绝空串、控制字符、协议相对 `//host` 与非 http(s) scheme。
    public static func resolveURL(raw: String?, baseURL: URL) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512 else { return nil }
        guard trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        guard !trimmed.hasPrefix("//") else { return nil }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
            guard scheme == "http" || scheme == "https", url.host != nil else { return nil }
            return url
        }
        guard let origin = originComponents(baseURL) else { return nil }
        let path = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        var components = URLComponents()
        components.scheme = origin.scheme
        components.host = origin.host
        components.port = origin.port
        components.percentEncodedPath = path
        return components.url
    }

    /// 是否同源：scheme + host（大小写不敏感）+ 有效端口（http 80 / https 443 归一）都相等。
    public static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = originComponents(lhs), let right = originComponents(rhs) else { return false }
        return left == right
    }

    /// 组装请求：不可解析 → nil；同源且令牌非空才带双鉴权头（绝不给第三方 CDN 带令牌）。
    public static func makeRequest(raw: String?, baseURL: URL, token: String?) -> GatewayImageRequest? {
        guard let url = resolveURL(raw: raw, baseURL: baseURL) else { return nil }
        var headers: [String: String] = [:]
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedToken.isEmpty, isSameOrigin(url, baseURL) {
            headers["Authorization"] = "Bearer \(trimmedToken)"
            headers["X-Companion-Mobile-Token"] = trimmedToken
        }
        return GatewayImageRequest(url: url, headers: headers)
    }

    /// HTTP 状态分类；2xx/3xx 返回 nil（成功或交给系统重定向）。
    public static func classify(httpStatus: Int) -> ImageLoadFailure? {
        switch httpStatus {
        case 200..<400: return nil
        case 401, 403: return .unauthorized
        case 404: return .notFound
        case 408, 429: return .retryable
        case 500..<600: return .retryable
        default: return .unrecoverable
        }
    }

    // MARK: - 内部

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int
    }

    private static func originComponents(_ url: URL) -> Origin? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return Origin(scheme: scheme, host: host, port: port)
    }
}

/// 图片加载失败 → 中文兜底文案的唯一映射（App 层直接消费；纯逻辑可单测）。
///
/// 分类来自 ImageAuthPolicy.classify：401/403 需要重新配对、404 资源不存在、
/// 408/429/5xx 可稍后重试、其它 4xx 确定性失败。文案只用于本地兜底提示，不含令牌。
public enum ImageLoadFallbackText {
    public static func message(for failure: ImageLoadFailure) -> String {
        switch failure {
        case .unauthorized: return "需要重新配对后才能加载图片"
        case .notFound: return "图片不存在"
        case .retryable: return "图片暂时加载失败"
        case .unrecoverable: return "图片无法加载"
        }
    }
}
