import Foundation

/// 用户可见错误分类：UI 只需按类别决定「重试 / 重新配对 / 检查网络 / 不重试」。
public enum UserFacingErrorCategory: Equatable, Sendable {
    /// 需要重新配对（HTTP 401/403）。
    case needsRePair
    /// 可重试的临时失败（超时、网关不可达、5xx、429 等）。
    case retryable
    /// 不可重试的请求被拒（参数错误、业务拒绝、配置错误等）。
    case notRetryable
    /// 设备离线：恢复网络后可重试。
    case offline
    /// 服务端未启用该端点（404/405）：静默降级，不弹成网络错误。
    case unsupported
    /// 服务端标记结果不确定：必须用同一请求标识原样重试，不得当成功。
    case uncertain
    /// 未归类错误的兜底。
    case unknown
}

/// 建议的下一步动作；retry / waitAndRetry 对应 UI 的「重试」按钮，rePair 引导回配对页。
public enum UserFacingErrorAction: String, Equatable, Sendable {
    case retry
    case rePair
    case checkNetwork
    case checkServerAddress
    case checkInput
    case waitAndRetry
    case none
}

/// 文案上下文：同一个 401 在配对页表示配对码错误，在其它页面表示登录态失效。
public enum UserFacingErrorContext: Equatable, Sendable {
    case general
    case pairing
}

/// 一条用户可见错误：标题 + 正文 + 是否可重试 + 建议动作。
///
/// 纯 Foundation（R4），不依赖 SwiftUI/UIKit；由 App 层映射成 banner。
/// 不变量：只含脱敏后的中文文案，不含原始 JSON、令牌值、内网 IP、内部类型名。
public struct UserFacingError: Equatable, Sendable {
    public let category: UserFacingErrorCategory
    public let title: String
    public let message: String
    public let isRetryable: Bool
    public let action: UserFacingErrorAction
    public let actionHint: String

    public init(
        category: UserFacingErrorCategory,
        title: String,
        message: String,
        isRetryable: Bool,
        action: UserFacingErrorAction,
        actionHint: String
    ) {
        self.category = category
        self.title = title
        self.message = message
        self.isRetryable = isRetryable
        self.action = action
        self.actionHint = actionHint
    }

    /// 一行文案（既有 banner 可直接使用）：标题 + 正文 + 建议动作。
    public var displayText: String {
        let base = title + "：" + message
        return actionHint.isEmpty ? base : base + " " + actionHint
    }
}

/// GatewayError / 传输层错误 → 用户可见中文文案的唯一映射（纯 Foundation，R4）。
///
/// 设计口径（docs/01 §5）：
/// * 传输层 → 可重试（离线/超时/DNS/连接被拒）；
/// * 鉴权层 401/403 → 需重新配对，不重试；
/// * 能力层 404/405 → 服务端未启用（静默降级），不重试；
/// * 协议层 ok:false → 透传服务端 message/code，但必须脱敏（令牌/IP/JSON/长标识）；
/// * uncertain → 可重试但必须原样重试，不得当成功；
/// * 解码失败/配置错误 → 不可重试，引导检查网关地址；
/// * 其它 Error → 兜底文案，不显示内部类型名。
public enum UserFacingErrorMapper {

    // MARK: - 入口

    /// 把任意错误映射成用户文案；未识别的错误走兜底分支。
    public static func map(_ error: Error, context: UserFacingErrorContext = .general) -> UserFacingError {
        if let gateway = error as? GatewayError {
            return map(gateway, context: context)
        }
        if let transport = error as? GatewayTransportError {
            return map(transport)
        }
        if error is DecodingFailure {
            return decodingFailure()
        }
        return unknownError()
    }

    /// GatewayError 的逐分支映射。
    public static func map(_ error: GatewayError, context: UserFacingErrorContext = .general) -> UserFacingError {
        switch error {
        case .transport(let kind):
            return map(kind)
        case .httpStatus(let code, let message):
            return status(
                code,
                failure: GatewayFailure(message: message, code: nil, uncertain: false),
                context: context
            )
        case .httpFailure(let code, let failure):
            if failure.uncertain { return uncertainFailure(failure) }
            return status(code, failure: failure, context: context)
        case .envelope(let failure):
            if failure.uncertain { return uncertainFailure(failure) }
            return rejected(failure)
        case .uncertain(let failure):
            return uncertainFailure(failure)
        case .decoding:
            return decodingFailure()
        case .endpointUnavailable:
            return unsupported()
        case .configurationMismatch:
            return make(
                .notRetryable,
                title: "网关地址配置不正确",
                message: "当前地址的接口前缀与服务端不匹配。请到设置页检查网关地址，不要当成「功能未开放」。",
                isRetryable: false,
                action: .checkServerAddress
            )
        }
    }

    /// 传输层错误的映射。
    public static func map(_ kind: GatewayTransportError) -> UserFacingError {
        switch kind {
        case .timeout:
            return make(
                .retryable,
                title: "连接超时",
                message: "网关在预期时间内没有响应（长请求最多等待 90 秒）。请确认手机与网关在同一网络后重试。",
                isRetryable: true,
                action: .retry
            )
        case .offline:
            return make(
                .offline,
                title: "当前网络不可用",
                message: "设备没有可用网络，或与网关的连接已经断开。恢复网络后重试。",
                isRetryable: true,
                action: .checkNetwork
            )
        case .hostUnresolved:
            return make(
                .retryable,
                title: "无法解析网关主机名",
                message: "请检查网关地址是否拼写正确，并确认当前网络能访问该主机。",
                isRetryable: true,
                action: .checkNetwork
            )
        case .connectionRefused:
            return make(
                .retryable,
                title: "网关拒绝连接",
                message: "地址可达但端口没有服务在监听。请确认网关已启动，并检查设置里的地址与端口。",
                isRetryable: true,
                action: .retry
            )
        case .tlsFailure:
            return make(
                .notRetryable,
                title: "安全连接失败",
                message: "HTTPS 证书不被信任。请检查网关证书；局域网明文调试请按文档精确放行，不要关闭 ATS。",
                isRetryable: false,
                action: .checkServerAddress
            )
        case .cancelled:
            return make(
                .notRetryable,
                title: "请求已取消",
                message: "操作已取消，可以重新发起。",
                isRetryable: false,
                action: .none
            )
        case .unknown:
            return make(
                .retryable,
                title: "网络请求失败",
                message: "请求没有完成。请检查网络后重试；连续失败请到设置页查看连接诊断。",
                isRetryable: true,
                action: .retry
            )
        }
    }

    // MARK: - HTTP 状态

    private static func status(
        _ code: Int,
        failure: GatewayFailure,
        context: UserFacingErrorContext
    ) -> UserFacingError {
        if code == 401 || code == 403 {
            if context == .pairing && code == 401 {
                return make(
                    .needsRePair,
                    title: "配对码错误或已失效",
                    message: "配对码没有通过服务端校验。请重新输入配对码并再次配对。",
                    isRetryable: false,
                    action: .rePair
                )
            }
            return make(
                .needsRePair,
                title: "登录状态已失效",
                message: "当前会话没有通过服务端校验。请重新配对后再试。",
                isRetryable: false,
                action: .rePair
            )
        }
        switch code {
        case 404, 405:
            return unsupported()
        case 408:
            return map(.timeout)
        case 429:
            return make(
                .retryable,
                title: "操作太频繁",
                message: "服务端要求稍后再试。请等待约 1 分钟再操作。",
                isRetryable: true,
                action: .waitAndRetry
            )
        case 400, 409, 422:
            return rejected(failure)
        default:
            if code >= 500 {
                return make(
                    .retryable,
                    title: "服务端暂时不可用",
                    message: "网关暂时无法处理请求。请稍后重试；连续失败请检查网关服务是否在运行。",
                    isRetryable: true,
                    action: .retry
                )
            }
            if (400..<500).contains(code) {
                return rejected(failure)
            }
            return make(
                .unknown,
                title: "请求没有完成",
                message: "请稍后重试；如果反复失败，请到设置页查看连接诊断。",
                isRetryable: true,
                action: .retry
            )
        }
    }

    private static func rejected(_ failure: GatewayFailure) -> UserFacingError {
        if let mapped = businessFailure(failure) { return mapped }
        return make(
            .notRetryable,
            title: "请求未被接受",
            message: sanitizedDetail(failure) ?? "服务端拒绝了这次请求。请根据提示调整后重试。",
            isRetryable: false,
            action: .checkInput
        )
    }

    // MARK: - 业务错误码优先（M40；上游 NetworkErrorFormatter.kt:109-116）

    /// 先按失败信封的 `error_code` 家族判定，服务端没给码时再按 message 关键词兜底；
    /// 两者都不命中返回 nil，交回通用「请求未被接受」（保持 M14 行为不变）。
    /// 判据只看服务端**结构化码**，不猜 HTTP 状态码（状态码分支在 `status(_:failure:context:)`）。
    public static func businessFailure(_ failure: GatewayFailure) -> UserFacingError? {
        let detail = sanitizedDetail(failure)
        let code = failure.code?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if !code.isEmpty, let mapped = businessFailure(familyOf: code, detail: detail) { return mapped }
        return businessFailure(keywordIn: failure.message, detail: detail)
    }

    private static func businessFailure(familyOf code: String, detail: String?) -> UserFacingError? {
        let head = detail.map { $0 + "；" } ?? ""
        if matches(code, ["auth", "token", "unauthorized", "session_expired", "pair", "credential"]) {
            return make(.needsRePair, title: "配对状态已失效",
                        message: head + "请重新扫码配对后再试。",
                        isRetryable: false, action: .rePair)
        }
        if matches(code, ["rate_limit", "ratelimit", "too_many", "throttle", "busy", "in_progress",
                          "pending", "retry_later", "cooldown", "starting", "game_starting"]) {
            return make(.retryable, title: "服务端正在处理",
                        message: head + "请等几秒后重试，不要重复提交。",
                        isRetryable: true, action: .waitAndRetry)
        }
        if matches(code, ["not_supported", "unsupported", "endpoint_missing", "feature_disabled"]) {
            return make(.unsupported, title: "当前服务端不支持该功能",
                        message: head + "这是服务端版本差异，不会重试；App 的其它功能不受影响。",
                        isRetryable: false, action: .none)
        }
        if matches(code, ["invalid", "bad_request", "validation", "missing_param", "param",
                          "illegal", "format", "bad_type"]) {
            return make(.notRetryable, title: "请求参数不被接受",
                        message: head + "请按提示修改后重试。",
                        isRetryable: false, action: .checkInput)
        }
        if matches(code, ["timeout", "deadline"]) {
            return make(.retryable, title: "服务端处理超时",
                        message: head + "请重试；连续超时请检查网关负载。",
                        isRetryable: true, action: .retry)
        }
        if matches(code, ["uncertain", "conflict", "unknown_result"]) {
            return make(.uncertain, title: "操作结果未确认",
                        message: head + "服务端未确认结果，App 会用同一请求标识原样重试，请不要重复提交。",
                        isRetryable: true, action: .retry)
        }
        if matches(code, ["not_found", "missing_target", "no_such", "gone"]) {
            return make(.notRetryable, title: "服务端找不到目标",
                        message: head + "请确认对方在线、邀请仍然有效后再试。",
                        isRetryable: false, action: .checkInput)
        }
        return nil
    }

    private static func businessFailure(keywordIn message: String?, detail: String?) -> UserFacingError? {
        guard let raw = message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let head = detail.map { $0 + "；" } ?? ""
        if raw.contains("频繁") || raw.contains("稍后") || raw.contains("正在处理") {
            return make(.retryable, title: "操作太频繁",
                        message: head + "服务端要求稍后再试，请等待约 1 分钟。",
                        isRetryable: true, action: .waitAndRetry)
        }
        if raw.contains("不支持") || raw.contains("未开放") || raw.contains("未实现") {
            return make(.unsupported, title: "当前服务端不支持该功能",
                        message: head + "这是服务端版本差异，不会重试。",
                        isRetryable: false, action: .none)
        }
        if raw.contains("超时") {
            return make(.retryable, title: "服务端处理超时",
                        message: head + "请重试；连续超时请检查网关负载。",
                        isRetryable: true, action: .retry)
        }
        if raw.contains("参数") || raw.contains("格式") || raw.contains("无效") {
            return make(.notRetryable, title: "请求参数不被接受",
                        message: head + "请按提示修改后重试。",
                        isRetryable: false, action: .checkInput)
        }
        if raw.contains("配对") || raw.contains("登录") || raw.contains("令牌") {
            return make(.needsRePair, title: "配对状态已失效",
                        message: head + "请重新扫码配对后再试。",
                        isRetryable: false, action: .rePair)
        }
        return nil
    }

    private static func matches(_ code: String, _ needles: [String]) -> Bool {
        needles.contains { code.contains($0) }
    }

    private static func uncertainFailure(_ failure: GatewayFailure) -> UserFacingError {
        let detail = sanitizedDetail(failure)
        let head = detail.map { $0 + "；" } ?? ""
        return make(
            .uncertain,
            title: "操作结果未确认",
            message: head + "服务端未确认结果。App 会用同一请求标识原样重试，请不要重复提交。",
            isRetryable: true,
            action: .retry
        )
    }

    private static func unsupported() -> UserFacingError {
        make(
            .unsupported,
            title: "当前服务端不支持该功能",
            message: "这是服务端版本差异，不会重试；App 的其它功能不受影响。",
            isRetryable: false,
            action: .none
        )
    }

    private static func decodingFailure() -> UserFacingError {
        make(
            .notRetryable,
            title: "响应无法解析",
            message: "服务端返回的内容不符合协议。可能不是陪伴网关，或协议版本不一致。请检查网关地址后重试。",
            isRetryable: false,
            action: .checkServerAddress
        )
    }

    private static func unknownError() -> UserFacingError {
        make(
            .unknown,
            title: "出了点问题",
            message: "操作没有完成。请稍后重试；如果反复失败，请到设置页查看连接诊断。",
            isRetryable: true,
            action: .retry
        )
    }

    private static func make(
        _ category: UserFacingErrorCategory,
        title: String,
        message: String,
        isRetryable: Bool,
        action: UserFacingErrorAction
    ) -> UserFacingError {
        UserFacingError(
            category: category,
            title: title,
            message: message,
            isRetryable: isRetryable,
            action: action,
            actionHint: hint(for: action)
        )
    }

    private static func hint(for action: UserFacingErrorAction) -> String {
        switch action {
        case .retry: return "可点击重试。"
        case .rePair: return "请前往配对页重新配对。"
        case .checkNetwork: return "请检查网络连接。"
        case .checkServerAddress: return "请检查网关地址。"
        case .checkInput: return "请修改后重试。"
        case .waitAndRetry: return "请稍后再试。"
        case .none: return "该功能暂不可用，其它功能不受影响。"
        }
    }

    // MARK: - 脱敏

    /// 服务端 message 脱敏后透传：保留可读中文语义，抹掉令牌值、内网 IP、UUID/长标识、URL 与原始 JSON。
    /// 空串返回 nil；超长截断到 160 字符。
    public static func sanitizedServerMessage(_ raw: String?) -> String? {
        guard var text = raw, !text.isEmpty else { return nil }

        // 控制字符 → 空格（避免把换行/ANSI 带进 UI）。
        text = replacing(#"[\u0000-\u001F\u007F]"#, in: text, with: " ")

        for rule in sanitizeRules {
            text = replacing(rule.pattern, in: text, with: rule.replacement)
        }

        // 原始 JSON 结构不展示（只进诊断日志）。
        if text.contains("{") || text.contains("}") || looksLikeJSON(text) {
            return "服务端返回了详细错误信息（已记录诊断日志）"
        }

        text = replacing(#"\s+"#, in: text, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.count > 160 {
            text = String(text.prefix(160)) + "…"
        }
        return text
    }

    /// 服务端业务 code 脱敏：只允许短的字母/数字/下划线/点/连字符；过长或含敏感形态返回 nil。
    public static func sanitizedServerCode(_ raw: String?) -> String? {
        guard let text = sanitizedServerMessage(raw) else { return nil }
        guard text.count <= 64 else { return nil }
        guard text.range(of: #"^[A-Za-z0-9_.\- ]+$"#, options: .regularExpression) != nil else { return nil }
        return text
    }

    private static func sanitizedDetail(_ failure: GatewayFailure) -> String? {
        var parts: [String] = []
        if let message = sanitizedServerMessage(failure.message) {
            parts.append(message)
        }
        if let code = sanitizedServerCode(failure.code) {
            parts.append("错误码 " + code)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "；")
    }

    private static let sanitizeRules: [(pattern: String, replacement: String)] = [
        // 具名凭据：token=xxx / session_token: xxx / Authorization: Bearer xxx 等。
        (#"(?i)\b(?:session_token|pairing_token|access_token|refresh_token|token|ticket|secret|password|passwd|authorization|bearer)\b\s*[:=]?\s*[A-Za-z0-9._~+/=\-]{4,}"#, "[已隐藏凭据]"),
        // JWT 形态。
        (#"eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#, "[已隐藏凭据]"),
        // IPv4（内网/公网一律隐藏）。
        (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "[已隐藏地址]"),
        // URL（可能含内网主机名/端口/查询串）。
        (#"https?://[^\s]+"#, "[已隐藏链接]"),
        // UUID。
        (#"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, "[已隐藏标识]"),
        // 长十六进制/不透明标识（token、request_id 等）。
        (#"\b[0-9a-fA-F]{24,}\b"#, "[已隐藏标识]"),
        // 其它长 ASCII 串（32 位以上）按不透明标识处理。
        (#"\b[A-Za-z0-9_\-]{32,}\b"#, "[已隐藏标识]")
    ]

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func looksLikeJSON(_ text: String) -> Bool {
        text.range(of: #""\s*[A-Za-z_][A-Za-z0-9_]*\s*"\s*:"#, options: .regularExpression) != nil
    }
}
