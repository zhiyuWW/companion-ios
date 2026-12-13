import Foundation

/// 远程公网入口（frp / 反向代理）与局域网双线路校验策略（纯逻辑，Foundation-only / R4）。
///
/// 安全与 App Store 合规不变量（参考 `astrbot_plugin_pc_companion/pc_plugin/pc_link.py` 与 ADR-0004 §9）：
/// 1. 公网远程地址**强制 HTTPS**：满足 iOS ATS 默认策略，无需放开 `NSAllowsArbitraryLoads`；
/// 2. 禁止在地址中携带用户信息（`user:pass@`）、查询参数（`?...`）或片段（`#...`），防止令牌泄漏；
/// 3. 禁止公网远程字段填写 loopback（`127.0.0.1` / `localhost`），避免真机误配后不可达；
/// 4. 局域网地址允许 `http://` 或 `https://`（由 `NSAllowsLocalNetworking = true` 精确放行）。
public enum RemoteEndpointPolicy {
    /// 远程公网基址校验结果。
    public enum ValidationResult: Equatable, Sendable {
        case empty
        case valid(URL)
        case invalid(reason: String)
    }

    /// 校验并归一化远程公网 HTTPS 基址（例如 frp 绑定的 `https://companion.example.com`）。
    public static func validateRemoteBaseURL(_ raw: String) -> ValidationResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if trimmed.contains(where: { $0.isWhitespace }) {
            return .invalid(reason: "远程地址不能包含空白字符。")
        }
        guard let components = URLComponents(string: trimmed) else {
            return .invalid(reason: "远程地址格式无效，请输入完整的 https:// 域名。")
        }
        let scheme = (components.scheme ?? "").lowercased()
        guard scheme == "https" else {
            return .invalid(reason: "为了符合 iOS ATS 安全规范，远程公网地址必须使用 https://。")
        }
        if components.user != nil || components.password != nil {
            return .invalid(reason: "远程地址不能包含用户信息（user:pass@）。")
        }
        guard let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return .invalid(reason: "远程地址缺少主机名。")
        }
        let lowerHost = host.lowercased()
        if isMalformedIPv4Literal(lowerHost) {
            return .invalid(reason: "远程地址包含非规范或疑似伪装的数字 IP（例如十六进制/八进制/整型 IP），请输入标准域名或 IPv4。")
        }
        if lowerHost == "localhost" || lowerHost == "127.0.0.1" || lowerHost == "::1" || lowerHost.hasPrefix("127.") {
            return .invalid(reason: "远程地址不能指向本机回环（127.0.0.1 / localhost）。")
        }
        if let port = components.port, !(1...65535).contains(port) {
            return .invalid(reason: "远程地址端口超出 1–65535 范围。")
        }
        if components.query != nil {
            return .invalid(reason: "远程地址不能包含查询参数（?...），令牌仅走安全请求头。")
        }
        if components.fragment != nil {
            return .invalid(reason: "远程地址不能包含片段（#...）。")
        }
        var normalized = components
        var path = normalized.path
        while path.hasSuffix("/") { path.removeLast() }
        normalized.path = path
        guard let url = normalized.url else {
            return .invalid(reason: "无法构造规范的远程 HTTPS 地址。")
        }
        return .valid(url)
    }

    /// 校验陪伴地图独立服务地址（局域网允许 http/https，公网强制 https）。
    public static func validateMapStandaloneURL(_ raw: String) -> ValidationResult {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if trimmed.contains(where: { $0.isWhitespace }) {
            return .invalid(reason: "地图地址不能包含空白字符。")
        }
        if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return .invalid(reason: "请输入有效的陪伴地图地址（例如 http://192.168.x.x:18768 或 https://域名）。")
        }
        if components.user != nil || components.password != nil {
            return .invalid(reason: "地图地址不能包含用户信息（user:pass@）。")
        }
        if components.query != nil || components.fragment != nil {
            return .invalid(reason: "地图地址请只填根地址，不要附带令牌查询串。")
        }
        if isMalformedIPv4Literal(host) {
            return .invalid(reason: "地图地址包含非规范或伪装数字 IP，请检查输入格式。")
        }
        if scheme == "http" && !isPrivateOrLocalHost(host) {
            return .invalid(reason: "公网地图地址必须使用 https://，仅局域网地址允许 http://。")
        }
        var normalized = components
        var path = normalized.path
        while path.hasSuffix("/") { path.removeLast() }
        normalized.path = path
        guard let url = normalized.url else {
            return .invalid(reason: "无法解析陪伴地图地址。")
        }
        return .valid(url)
    }

    /// 按「局域网优先、远程 HTTPS 兜底」顺序组装候选基址（可直接传给 `EndpointFailoverCoordinator`）。
    public static func orderedCandidates(lanBaseURL: URL?, remoteBaseURL: URL?) -> [URL] {
        var result: [URL] = []
        if let lan = lanBaseURL {
            result.append(lan)
        }
        if let remote = remoteBaseURL, !result.contains(remote) {
            result.append(remote)
        }
        return result
    }

    /// 检测非规范/伪装 IPv4 写法（对齐 Android beta.6 `PrivateNetworkPolicy.isMalformedIpv4Literal`）：
    /// 拒绝十六进制（`0x08080808`）、八进制（`01002004010`、`010.8.8.8`）、十进制整型（`134744072`）、
    /// 或位数/范围错误的纯数字点分串（如 `100.0.9.80.4` / `192.168.1.999`）。
    public static func isMalformedIPv4Literal(_ rawHost: String) -> Bool {
        var trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        guard !trimmed.isEmpty, !trimmed.contains(":") else { return false }
        if trimmed.hasPrefix("0x") {
            let hexPart = trimmed.dropFirst(2)
            if !hexPart.isEmpty && hexPart.allSatisfy({ $0.isHexDigit }) { return true }
        }
        if trimmed.allSatisfy({ $0.isNumber }) {
            return true
        }
        if trimmed.contains(".") {
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let looksNumeric = parts.allSatisfy { part in
                guard !part.isEmpty else { return false }
                if part.hasPrefix("0x") {
                    let h = part.dropFirst(2)
                    return !h.isEmpty && h.allSatisfy({ $0.isHexDigit })
                }
                return part.allSatisfy({ $0.isNumber })
            }
            if looksNumeric {
                guard parts.count == 4 else { return true }
                for part in parts {
                    if part.hasPrefix("0x") { return true }
                    if part.count > 1 && part.hasPrefix("0") { return true }
                    guard let val = Int(part), (0...255).contains(val) else { return true }
                }
                return false
            }
            if trimmed.contains(where: { $0.isNumber }) && trimmed.allSatisfy({ $0.isNumber || $0 == "." }) {
                return true
            }
        }
        return false
    }

    /// 判断主机名是否属于局域网 / 本地网络（RFC1918、CGNAT、.local、loopback）。
    public static func isPrivateOrLocalHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "localhost" || lower == "::1" || lower.hasSuffix(".local") {
            return true
        }
        let parts = lower.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        switch (parts[0], parts[1]) {
        case (10, _): return true
        case (127, _): return true
        case (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        case (169, 254): return true
        default: return false
        }
    }
}
