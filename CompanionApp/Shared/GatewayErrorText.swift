import Foundation
import CompanionKit

/// 网关错误的展示分类（配对页 / 首页共用的唯一映射入口）。
public enum GatewayErrorKind: Equatable, Sendable {
    /// 地址不可达：连接被拒 / 主机解析失败 / 离线 / 超时 / TLS。
    case unreachable
    /// 401：配对页=配对码错误；首页=登录态失效。
    case unauthorized
    /// 404/405：端点未在服务端启用（能力层降级，不是网络错误）。
    case endpointUnavailable
    case rateLimited
    case userMismatch
    case missingTargetUser
    case contextValidationFailed
    /// 信封 ok=false（业务拒绝，code/message 原样透传）。
    case serverRejected
    /// 响应不是合法信封 / 字段漂移。
    case decoding
    /// 其它 HTTP 状态码。
    case httpStatus(Int)
    /// 服务端结果不确定（HTTP 409 + ok:false + uncertain）：维持原样重试，不得当成功、不得改参数重建。
    case uncertain
    /// baseURL 前缀配置错误（V1 端点连旧前缀都 404/405）：不是能力缺失，必须弹错。
    case configurationMismatch
    case invalidBaseURL
    case invalidInput
    case keychainWriteFailed
    case pairingSucceededWithoutToken
    case unknown
}

/// 一条可直接渲染的中文错误文案。
public struct GatewayErrorPresentation: Equatable, Sendable {
    public let kind: GatewayErrorKind
    public let title: String
    public let detail: String?

    public init(kind: GatewayErrorKind, title: String, detail: String? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

/// 网关错误 → 中文文案的唯一映射（分类依据是枚举分支，不解析 message 文本）。
///
/// 不变量：404/405 必须落在 endpointUnavailable（展示为「该端点未在服务端启用」），
/// 绝不能说成网络错误（docs/04 §3「铁律」）。
public enum GatewayErrorText {
    /// 请求上下文：同一个 401 在配对页是配对码错误，在首页是登录态失效。
    public enum Context: Sendable {
        case pairing
        case status
    }

    public static func presentation(for error: Error, context: Context) -> GatewayErrorPresentation {
        if let gatewayError = error as? GatewayError {
            return presentation(forGateway: gatewayError, context: context)
        }
        if let pairError = error as? PairError {
            switch pairError {
            case .rateLimited(let message, let code):
                return .init(
                    kind: .rateLimited,
                    title: "配对过于频繁",
                    detail: detail(fallback: "同一 IP 60 秒窗口内只能配对一次，请稍后再试。", code: code, message: message)
                )
            case .userMismatch(let message, let code):
                return .init(
                    kind: .userMismatch,
                    title: "用户不符",
                    detail: detail(fallback: "服务端判定当前用户不匹配，请核对配对目标。", code: code, message: message)
                )
            case .missingTargetUser(let message, let code):
                return .init(
                    kind: .missingTargetUser,
                    title: "服务端未配置目标用户",
                    detail: detail(fallback: "请先在服务端完成目标用户配置后再配对。", code: code, message: message)
                )
            case .contextValidationFailed(let message, let code):
                return .init(
                    kind: .contextValidationFailed,
                    title: "服务端上下文校验失败",
                    detail: detail(fallback: "服务端上下文校验未通过，请检查服务端状态。", code: code, message: message)
                )
            case .invalidPairingToken(let message, let code):
                return .init(
                    kind: .unauthorized,
                    title: "配对码错误",
                    detail: detail(fallback: "主配对令牌未通过服务端校验（HTTP 401），请核对后重试。", code: code, message: message)
                )
            }
        }

        let mapped = UserFacingErrorMapper.map(error)
        return .init(kind: .unknown, title: mapped.title, detail: mapped.displayText)
    }

    /// 本地校验：地址无效。
    public static func invalidBaseURL() -> GatewayErrorPresentation {
        .init(
            kind: .invalidBaseURL,
            title: "网关地址无效",
            detail: "需要 http(s)://主机[:端口]；无 scheme 时按 http 处理，结尾斜杠会被去掉。"
        )
    }

    /// 本地校验：配对码为空。
    public static func missingPairingCode() -> GatewayErrorPresentation {
        .init(kind: .invalidInput, title: "请填写配对码", detail: "配对码就是服务端给的主配对令牌。")
    }

    /// Keychain 写入失败（读回校验不一致）：不能假装配对成功。
    public static func keychainWriteFailed() -> GatewayErrorPresentation {
        .init(kind: .keychainWriteFailed, title: "无法把令牌写入钥匙串", detail: "配对未生效，请重试；若持续失败请检查设备钥匙串状态。")
    }

    /// /pair 返回成功但没有 session_token：视为协议异常，不落库。
    public static func pairingSucceededWithoutToken() -> GatewayErrorPresentation {
        .init(kind: .pairingSucceededWithoutToken, title: "配对响应缺少 session_token", detail: "服务端返回 ok=true 但未给会话令牌，已放弃写入。")
    }

    /// 统一映射（CompanionKit/UserFacingError.swift）→ 既有 GatewayErrorKind 展示类型。
    private static func presentation(forGateway error: GatewayError, context: Context) -> GatewayErrorPresentation {
        let mapped = UserFacingErrorMapper.map(error, context: context == .pairing ? .pairing : .general)
        let kind: GatewayErrorKind
        switch mapped.category {
        case .needsRePair:
            kind = .unauthorized
        case .offline:
            kind = .unreachable
        case .retryable:
            if case .transport = error { kind = .unreachable }
            else if let status = error.httpStatus { kind = .httpStatus(status) }
            else { kind = .unknown }
        case .unsupported:
            kind = .endpointUnavailable
        case .uncertain:
            kind = .uncertain
        case .notRetryable:
            if error.isConfigurationMismatch { kind = .configurationMismatch }
            else if case .decoding = error { kind = .decoding }
            else if case .envelope = error { kind = .serverRejected }
            else if let status = error.httpStatus { kind = .httpStatus(status) }
            else { kind = .unknown }
        case .unknown:
            kind = .unknown
        }
        return .init(kind: kind, title: mapped.title, detail: mapped.message + " " + mapped.actionHint)
    }

    private static func transportPresentation(_ kind: GatewayTransportError) -> GatewayErrorPresentation {
        switch kind {
        case .connectionRefused:
            return .init(kind: .unreachable, title: "地址不可达：连接被拒绝", detail: "网关地址可达但端口未监听，或服务未启动。")
        case .hostUnresolved:
            return .init(kind: .unreachable, title: "地址不可达：无法解析主机名", detail: "请检查地址拼写与当前网络。")
        case .timeout:
            return .init(kind: .unreachable, title: "地址不可达：连接超时", detail: "请确认手机与网关在同一网络，且服务已启动。")
        case .offline:
            return .init(kind: .unreachable, title: "地址不可达：网络离线", detail: "设备当前没有可用网络。")
        case .tlsFailure:
            return .init(kind: .unreachable, title: "TLS 握手失败", detail: "https 证书不被信任；局域网明文按 docs/09-release.md 精确放行 ATS。")
        case .cancelled:
            return .init(kind: .unreachable, title: "请求已取消", detail: nil)
        case .unknown:
            return .init(kind: .unreachable, title: "地址不可达：网络错误", detail: nil)
        }
    }

    private static func detail(fallback: String, code: String?, message: String?) -> String {
        var extra: [String] = []
        if let message = UserFacingErrorMapper.sanitizedServerMessage(message) { extra.append(message) }
        if let code = UserFacingErrorMapper.sanitizedServerCode(code) { extra.append("错误码 " + code) }
        return extra.isEmpty ? fallback : fallback + "（服务端：" + extra.joined(separator: "；") + "）"
    }
}
