import Foundation

/// 网络传输抽象：GatewayClient 只依赖它，测试用脚本化实现替代真实 URLSession。
///
/// 本层只负责「发出请求 / 拿回原始字节 + HTTP 响应」，不解析网关信封；
/// 信封解析、降级与鉴权分支在 `GatewayClient`。纯 Foundation（R4）。
public protocol HTTPTransport: Sendable {
    /// 发送请求；成功返回响应体与 HTTP 响应，失败抛 `GatewayError`（传输层）。
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// URLSession 实现：默认请求超时 10s，把 `URLError` 收敛为 `GatewayError.transport`，
/// 不让 `URLError`/`NSError` 泄漏到上层（上层只认 `GatewayError` 分层）。
///
/// 长请求（建房等 90s 级，见 `GatewayClient.longRequestTimeout`）靠**每个 URLRequest 自己的
/// `timeoutInterval`** 覆盖 `timeoutIntervalForRequest`；URLSession 的资源超时是独立上限，必须够长，
/// 否则 90s 的请求会被资源超时先掐断——这就是默认配置里资源超时 ≥ 90s 的原因。
public struct URLSessionTransport: HTTPTransport {
    /// 默认单次请求超时（04-protocol §0：普通请求 10s 量级；长请求由调用方另行配置 session）。
    public static let defaultRequestTimeout: TimeInterval = 10

    /// 默认配置：ephemeral + `timeoutIntervalForRequest = 10`，不走 URL 缓存。
    public static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = defaultRequestTimeout
        // 资源超时是整条请求的上限，不会因 URLRequest.timeoutInterval 变大；必须覆盖最长请求（90s）。
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    private let session: URLSession
    private let redirectDelegate: CrossOriginRedirectGuard

    /// 用配置构造（冒烟测试通过 `protocolClasses` 注入 MockURLProtocol）。
    public init(configuration: URLSessionConfiguration = URLSessionTransport.defaultConfiguration()) {
        let guardDelegate = CrossOriginRedirectGuard()
        self.redirectDelegate = guardDelegate
        self.session = URLSession(configuration: configuration, delegate: guardDelegate, delegateQueue: nil)
    }

    /// 注入已配置的 session（L3 集成测试 / App 层共享 session 时使用）。
    public init(session: URLSession) {
        self.redirectDelegate = CrossOriginRedirectGuard()
        self.session = session
    }

    /// beta.6 跨源重定向凭证剥离（对齐 Android `CrossOriginAuthHeaderStripInterceptor.kt`）：
    /// 301/302/303/307/308 跳转跨越 scheme/host/port 边界时，剥离 Authorization / X-Companion-Mobile-Token / Cookie。
    public static func sanitizedRedirectRequest(from original: URLRequest, to proposed: URLRequest) -> URLRequest {
        guard let originalURL = original.url, let proposedURL = proposed.url else {
            return stripSensitiveAuthHeaders(from: proposed)
        }
        if isSameOrigin(originalURL, proposedURL) {
            return proposed
        }
        return stripSensitiveAuthHeaders(from: proposed)
    }

    public static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let s1 = lhs.scheme?.lowercased(), let s2 = rhs.scheme?.lowercased(), s1 == s2,
              let h1 = lhs.host?.lowercased(), let h2 = rhs.host?.lowercased(), h1 == h2 else {
            return false
        }
        let p1 = lhs.port ?? (s1 == "https" ? 443 : (s1 == "http" ? 80 : -1))
        let p2 = rhs.port ?? (s2 == "https" ? 443 : (s2 == "http" ? 80 : -1))
        return p1 == p2
    }

    public static func stripSensitiveAuthHeaders(from request: URLRequest) -> URLRequest {
        var copy = request
        copy.setValue(nil, forHTTPHeaderField: "Authorization")
        copy.setValue(nil, forHTTPHeaderField: "X-Companion-Mobile-Token")
        copy.setValue(nil, forHTTPHeaderField: "Cookie")
        return copy
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw GatewayError.transport(.unknown)
            }
            return (data, http)
        } catch let error as GatewayError {
            throw error
        } catch let urlError as URLError {
            throw GatewayError.transport(GatewayTransportError.from(urlError))
        } catch {
            throw GatewayError.transport(.unknown)
        }
    }
}

private final class CrossOriginRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest else {
            completionHandler(URLSessionTransport.stripSensitiveAuthHeaders(from: request))
            return
        }
        completionHandler(URLSessionTransport.sanitizedRedirectRequest(from: original, to: request))
    }
}

public extension GatewayTransportError {
    /// `URLError` → 传输层分类。不保留 NSError 原始域，避免把系统路径带进日志。
    static func from(_ error: URLError) -> GatewayTransportError {
        switch error.code {
        case .timedOut:
            return .timeout
        case .cancelled:
            return .cancelled
        case .notConnectedToInternet:
            return .offline
        case .cannotFindHost, .dnsLookupFailed:
            return .hostUnresolved
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired:
            return .tlsFailure
        case .cannotConnectToHost:
            return .connectionRefused
        case .networkConnectionLost:
            return .offline
        default:
            return .unknown
        }
    }

    /// 网关不可达（连接被拒 / DNS 失败 / 离线 / 超时）：上层据此显示「连不上」，
    /// 绝不把空 Data 当成成功响应。传输类错误一律可重试（`GatewayError.isRetryable`）。
    var isGatewayUnreachable: Bool {
        switch self {
        case .connectionRefused, .hostUnresolved, .offline, .timeout:
            return true
        case .tlsFailure, .cancelled, .unknown:
            return false
        }
    }
}
