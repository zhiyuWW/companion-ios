import Foundation

// 迁移自上游（只读参考）core/security/CrashReportStore.kt:19-21,61-65 的脱敏口径，
// 并按本仓库既有口径（UserFacingError.swift:431-486）补齐 cookie / password / UDID。
// 纯逻辑：不落盘、不读系统信息。

/// 脱敏规则：token / 密码 / cookie / IPv4 / 设备 UDID / 坐标。
public enum DiagnosticRedactor {
    /// 上游 :19-21 替换词逐字（凭证/IP/坐标），另加设备标识。
    public static let credentialPlaceholder = "[已脱敏凭证]"
    public static let ipPlaceholder = "[已脱敏IP]"
    public static let coordinatePlaceholder = "[已脱敏坐标]"
    public static let deviceIdentifierPlaceholder = "[已脱敏设备ID]"

    private struct Rule {
        let pattern: String
        let replacement: String
    }

    /// 顺序对齐上游 :61-65（先凭证、再 IP、再坐标），并在其前插 UDID。
    private static let rules: [Rule] = [
        Rule(pattern: #"(?i)bearer\s+\S+"#, replacement: credentialPlaceholder),
        Rule(pattern: #"(?i)(?:access_|refresh_|pairing_)?token\s*[=:]\s*\S+"#,
             replacement: credentialPlaceholder),
        Rule(pattern: #"(?i)(?:password|passwd|pwd|secret|cookie)\s*[=:]\s*\S+"#,
             replacement: credentialPlaceholder),
        Rule(pattern: #"(?i)cookie\s*:\s*[^\r\n]+"#, replacement: credentialPlaceholder),
        Rule(pattern: #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#,
             replacement: deviceIdentifierPlaceholder),
        Rule(pattern: #"\b[A-Za-z0-9_\-]{32,}\b"#, replacement: credentialPlaceholder),
        Rule(pattern: #"\b\d{1,3}(?:\.\d{1,3}){3}\b"#, replacement: ipPlaceholder),
        Rule(pattern: #"-?\d{1,3}\.\d{4,}"#, replacement: coordinatePlaceholder),
    ]

    /// 对任意文本套用全部脱敏规则（纯字符串处理）。
    public static func sanitize(_ raw: String) -> String {
        var text = raw
        for rule in rules {
            text = replacing(pattern: rule.pattern, in: text, with: rule.replacement)
        }
        return text
    }

    /// 主机脱敏：IPv4/IPv6 形态整段替换；普通域名原样保留（不含真实 IP）。
    public static func sanitizeHost(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "未配置" }
        if trimmed.contains(":") && trimmed.contains(".") { return ipPlaceholder }
        if isIPv4Literal(trimmed) { return ipPlaceholder }
        return trimmed
    }

    private static func isIPv4Literal(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count != 4 { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3,
                  let number = Int(part), number >= 0, number <= 255 else { return false }
            return true
        }
    }

    private static func replacing(pattern: String, in text: String,
                                  with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let full = NSRange(location: 0, length: (text as NSString).length)
        let matches = regex.matches(in: text, range: full)
        if matches.isEmpty { return text }
        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }
}

/// 完整诊断快照（纯内存模型 + 文本序列化；本批不落盘）。
public struct DiagnosticSnapshot: Sendable, Equatable {
    public var capturedAtSeconds: Double
    public var appVersion: String
    public var buildNumber: String
    public var platformName: String
    public var platformVersion: String
    public var deviceModel: String
    public var connectionState: String
    public var gatewayHost: String
    public var apiVersion: String
    public var isV2Capable: Bool
    public var serverFeatures: [String: Bool]
    public var outboxPendingCount: Int
    public var healthStatus: String
    public var lastErrorCode: String?
    public var lastErrorMessage: String?

    public init(
        capturedAtSeconds: Double = 0,
        appVersion: String = "0.0.0",
        buildNumber: String = "0",
        platformName: String = "iOS",
        platformVersion: String = "0.0",
        deviceModel: String = "unknown",
        connectionState: String = "unknown",
        gatewayHost: String = "",
        apiVersion: String = "",
        isV2Capable: Bool = false,
        serverFeatures: [String: Bool] = [:],
        outboxPendingCount: Int = 0,
        healthStatus: String = "unknown",
        lastErrorCode: String? = nil,
        lastErrorMessage: String? = nil
    ) {
        self.capturedAtSeconds = capturedAtSeconds
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.platformName = platformName
        self.platformVersion = platformVersion
        self.deviceModel = deviceModel
        self.connectionState = connectionState
        self.gatewayHost = gatewayHost
        self.apiVersion = apiVersion
        self.isV2Capable = isV2Capable
        self.serverFeatures = serverFeatures
        self.outboxPendingCount = outboxPendingCount
        self.healthStatus = healthStatus
        self.lastErrorCode = lastErrorCode
        self.lastErrorMessage = lastErrorMessage
    }

    /// 导出文本（逐行固定、能力位按 key 排序、全部值先脱敏）。不含真实 IP / 凭证 / UDID。
    public func exportText() -> String {
        func clean(_ value: String) -> String {
            DiagnosticRedactor.sanitize(value)
        }
        let features = serverFeatures.keys.sorted().map { key -> String in
            let on = serverFeatures[key] == true
            return clean(key) + (on ? "=是" : "=否")
        }.joined(separator: " ")
        var lines: [String] = [
            "=== 陪伴空间 · 诊断快照（已自动脱敏）===",
            "采集时间：" + DiagnosticText.iso8601(capturedAtSeconds),
            "应用：" + clean(appVersion) + " (" + clean(buildNumber) + ")",
            "系统：" + clean(platformName) + " " + clean(platformVersion)
                + " / " + clean(deviceModel),
            "连接：" + clean(connectionState),
            "网关：" + DiagnosticRedactor.sanitizeHost(gatewayHost)
                + " / API " + clean(apiVersion)
                + " / V2 " + (isV2Capable ? "是" : "否"),
            "能力位：" + (features.isEmpty ? "无" : features),
            "待发队列：" + String(outboxPendingCount) + " 条",
            "健康：" + clean(healthStatus),
        ]
        if let code = lastErrorCode {
            var errorLine = "最近错误：" + clean(code)
            if let message = lastErrorMessage {
                errorLine += " " + clean(message)
            }
            lines.append(errorLine)
        }
        return lines.joined(separator: "\n")
    }
}

/// 时间文本工具（纯函数：只格式化传入的 epoch 秒，不取当前时间）。
public enum DiagnosticText {
    public static func iso8601(_ timestampSeconds: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: timestampSeconds))
    }
}
