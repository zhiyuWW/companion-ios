import Foundation

/// 传输层错误（URLSession / WS 层归类）。
public enum GatewayTransportError: String, Error, Equatable, Sendable {
    case timeout
    case offline
    case cancelled
    case tlsFailure
    case hostUnresolved
    case connectionRefused
    case unknown
}

/// 解码失败详情：保留类型名与路径，禁止把原始 JSON 正文写进日志（可能含令牌）。
public struct DecodingFailure: Error, Equatable, Sendable {
    public let type: String
    public let path: String?
    public let underlying: String

    public init(type: String, path: String? = nil, underlying: String) {
        self.type = type
        self.path = path
        self.underlying = underlying
    }
}

/// 错误分层：传输 / HTTP / 信封 / 解码。
///
/// 分层不合并：能力层的 404/405（endpointUnavailable）绝不冒泡成 UI 错误。
public enum GatewayError: Error, Equatable, Sendable {
    case transport(GatewayTransportError)
    case httpStatus(code: Int, message: String?)
    /// 非 2xx 且响应带失败信封：同时保留状态码与 code/message/uncertain
    /// （401/408/429/5xx 也要能拿到 code；状态码仍驱动重试/鉴权分支）。
    case httpFailure(httpStatus: Int, failure: GatewayFailure)
    case envelope(GatewayFailure)
    /// 服务端结果不确定（**只随 ok:false + HTTP 409** 出现，docs/12 §6）：
    /// 必须用**同一 request_id 原样重试**，不得当成功、也不得改参数重建。
    case uncertain(GatewayFailure)
    case decoding(DecodingFailure)
    case endpointUnavailable(httpStatus: Int)
    /// V1 端点换旧前缀后仍 404/405：baseURL 前缀配置错误（可弹错，不得静默丢弃写操作）。
    case configurationMismatch(path: String)

    public var httpStatus: Int? {
        switch self {
        case .transport, .envelope, .uncertain, .decoding, .configurationMismatch: return nil
        case .httpStatus(let code, _): return code
        case .httpFailure(let status, _): return status
        case .endpointUnavailable(let status): return status
        }
    }

    /// 失败信封字段（code/message/uncertain）；nil 表示该错误不带业务信封。
    public var failure: GatewayFailure? {
        switch self {
        case .envelope(let failure), .uncertain(let failure): return failure
        case .httpFailure(_, let failure): return failure
        default: return nil
        }
    }

    /// 服务端明确标记不确定：必须原样重试同一 request_id（不是「待核对」终态，docs/12 §6）。
    public var isUncertain: Bool {
        if case .uncertain = self { return true }
        return false
    }

    /// V1 端点连旧前缀都 404/405：配置错误（弹错/上报），不是能力缺失。
    public var isConfigurationMismatch: Bool {
        if case .configurationMismatch = self { return true }
        return false
    }

    /// 端点不存在（404/405）→ 上层静默降级并写能力位。
    public var isEndpointUnavailable: Bool {
        switch self {
        case .endpointUnavailable:
            return true
        case .httpStatus(let code, _):
            return CompanionKit.isEndpointUnavailable(httpStatus: code)
        default:
            return false
        }
    }

    /// 传输类与「结果不确定」可重试（后者必须原样重试同一 request_id）；4xx 中 408/409/429 由业务层决定。
    public var isRetryable: Bool {
        switch self {
        case .transport, .uncertain: return true
        case .httpStatus(let code, _): return code == 408 || code == 429 || code >= 500
        case .httpFailure(let code, _): return code == 408 || code == 429 || code >= 500
        default: return false
        }
    }

    /// 把 HTTP 状态映射到分层错误；404/405 直接落到 endpointUnavailable。
    public static func from(httpStatus: Int, envelope: GatewayEnvelope<some Decodable>?) -> GatewayError {
        if CompanionKit.isEndpointUnavailable(httpStatus: httpStatus) {
            return .endpointUnavailable(httpStatus: httpStatus)
        }
        if let envelope, !envelope.ok {
            return .envelope(GatewayFailure(envelope: envelope))
        }
        return .httpStatus(code: httpStatus, message: envelope?.message)
    }
}
