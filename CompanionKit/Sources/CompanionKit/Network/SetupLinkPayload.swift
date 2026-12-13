import Foundation

/// 一键配置 / 扫码配对链接载荷。
///
/// 同时支持两类官方链接格式（对齐 ADR-0004 §9、R7 与 PR #1323 `docs/MOBILE_GATEWAY_PROTOCOL.md`）：
/// 1. 统一反代配置链接：`companion://setup?lan=...&remote=...&pair_code=...&map=...`（主配对令牌流 `POST /pair`）；
/// 2. 陪伴小屋原生扫码链接：`companion://pair?url=...&code=...&v=2&name=...&urls=...`（一次性码流 `POST /auth/qr-redeem`）。
///
/// 安全边界：
/// - 只携带连接地址与短时效/主配对码，**绝不承载**长期 session token 或地图内部令牌；
/// - 公网地址强制校验 `https://`（复用 `RemoteEndpointPolicy`），守住 iOS ATS 红线；
/// - 局域网/Tailscale 私网地址允许 `http://` 或 `https://`；
/// - 至少包含 `lan` 或 `remote` 之一，否则判定无效。
public struct SetupLinkPayload: Equatable, Sendable {
    /// 配对链路形态：`.setup` 走主令牌 `/pair`，`.qrPair` 走 7.5.10+ 一次性码 `/auth/qr-redeem`。
    public enum Kind: String, Equatable, Sendable {
        case setup
        case qrPair
    }

    public let kind: Kind
    public let lanBaseURL: URL?
    public let remoteBaseURL: URL?
    public let mapStandaloneURL: URL?
    public let pairingCode: String?
    /// `companion://pair?...&name=...` 携带的可选角色名提示。
    public let companionName: String?
    /// 候选地址有序列表（去重；含主地址与备选 `urls`）。
    public let candidateURLs: [URL]

    public init(
        kind: Kind = .setup,
        lanBaseURL: URL? = nil,
        remoteBaseURL: URL? = nil,
        mapStandaloneURL: URL? = nil,
        pairingCode: String? = nil,
        companionName: String? = nil,
        candidateURLs: [URL] = []
    ) {
        self.kind = kind
        self.lanBaseURL = lanBaseURL
        self.remoteBaseURL = remoteBaseURL
        self.mapStandaloneURL = mapStandaloneURL
        let trimmed = pairingCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pairingCode = (trimmed?.isEmpty == false) ? trimmed : nil
        let trimmedName = companionName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.companionName = (trimmedName?.isEmpty == false) ? trimmedName : nil
        if candidateURLs.isEmpty {
            self.candidateURLs = RemoteEndpointPolicy.orderedCandidates(lanBaseURL: lanBaseURL, remoteBaseURL: remoteBaseURL)
        } else {
            self.candidateURLs = candidateURLs
        }
    }

    /// 优先展示的主地址（有局域网优先填局域网，否则填远程 HTTPS）。
    public var primaryAddress: URL? {
        lanBaseURL ?? remoteBaseURL ?? candidateURLs.first
    }

    /// 是否为陪伴小屋原生一次性扫码链接（应走 `POST /auth/qr-redeem`）。
    public var isOneTimeQRPair: Bool {
        kind == .qrPair
    }

    public enum ParseResult: Equatable, Sendable {
        case valid(SetupLinkPayload)
        case invalid(reason: String)
    }

    /// 从扫码文本、剪贴板整段文案或深链 URL 中提取并校验 `companion://setup?...` 或 `companion://pair?...`。
    public static func parse(_ raw: String) -> ParseResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(reason: "未检测到一键配置或扫码配对链接。")
        }
        guard let extracted = extractSupportedURLString(from: trimmed),
              let components = URLComponents(string: extracted) else {
            return .invalid(reason: "未识别到 companion://pair?... 或 companion://setup?... 链接。")
        }
        guard components.scheme?.lowercased() == "companion",
              let host = components.host?.lowercased(),
              host == "setup" || host == "pair" else {
            return .invalid(reason: "只支持 companion://pair?... 或 companion://setup?... 格式的链接。")
        }

        let queryMap: [String: String] = Dictionary(
            (components.queryItems ?? []).compactMap { item in
                guard let value = item.value else { return nil }
                return (item.name.lowercased(), value.trimmingCharacters(in: .whitespacesAndNewlines))
            },
            uniquingKeysWith: { _, latest in latest }
        )

        if host == "pair" {
            return parseNativePairQuery(queryMap)
        }
        return parseSetupQuery(queryMap)
    }

    private static func parseSetupQuery(_ queryMap: [String: String]) -> ParseResult {
        var lanURL: URL?
        if let rawLan = queryMap["lan"], !rawLan.isEmpty {
            guard let parsedLan = normalizeLanURL(rawLan) else {
                return .invalid(reason: "配置中的局域网地址（lan）格式无效。")
            }
            lanURL = parsedLan
        }

        var remoteURL: URL?
        if let rawRemote = queryMap["remote"], !rawRemote.isEmpty {
            switch RemoteEndpointPolicy.validateRemoteBaseURL(rawRemote) {
            case .valid(let url):
                remoteURL = url
            case .empty:
                break
            case .invalid(let reason):
                return .invalid(reason: "远程地址校验未通过：\(reason)")
            }
        }

        var mapURL: URL?
        if let rawMap = queryMap["map"], !rawMap.isEmpty {
            switch RemoteEndpointPolicy.validateMapStandaloneURL(rawMap) {
            case .valid(let url):
                mapURL = url
            case .empty:
                break
            case .invalid(let reason):
                return .invalid(reason: "陪伴地图地址校验未通过：\(reason)")
            }
        }

        guard lanURL != nil || remoteURL != nil else {
            return .invalid(reason: "配置链接中至少需要包含 lan 或 remote 地址之一。")
        }

        let code = queryMap["pair_code"] ?? queryMap["code"]
        return .valid(
            SetupLinkPayload(
                kind: .setup,
                lanBaseURL: lanURL,
                remoteBaseURL: remoteURL,
                mapStandaloneURL: mapURL,
                pairingCode: code
            )
        )
    }

    /// 解析陪伴小屋原生二维码：`companion://pair?url=<primary>&code=<one_time>&v=2&name=<role>&urls=<alt1,alt2>`。
    private static func parseNativePairQuery(_ queryMap: [String: String]) -> ParseResult {
        guard let code = queryMap["code"], !code.isEmpty else {
            return .invalid(reason: "配对二维码缺少一次性配对码（code）。")
        }

        var rawCandidates: [String] = []
        if let primary = queryMap["url"], !primary.isEmpty {
            rawCandidates.append(primary)
        }
        if let extras = queryMap["urls"], !extras.isEmpty {
            for piece in extras.split(separator: ",") {
                let item = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !item.isEmpty { rawCandidates.append(item) }
            }
        }
        guard !rawCandidates.isEmpty else {
            return .invalid(reason: "配对二维码缺少网关地址（url）。")
        }

        var lanURL: URL?
        var remoteURL: URL?
        var allCandidates: [URL] = []
        var rejectedPublicHTTP = false

        for rawURL in rawCandidates {
            guard let normalized = normalizeLanURL(rawURL),
                  let host = normalized.host,
                  let scheme = normalized.scheme?.lowercased() else {
                continue
            }
            let isLocalOrPrivate = RemoteEndpointPolicy.isPrivateOrLocalHost(host)
            if isLocalOrPrivate {
                if lanURL == nil { lanURL = normalized }
                if !allCandidates.contains(normalized) { allCandidates.append(normalized) }
            } else if scheme == "https" {
                if case .valid(let safeRemote) = RemoteEndpointPolicy.validateRemoteBaseURL(normalized.absoluteString) {
                    if remoteURL == nil { remoteURL = safeRemote }
                    if !allCandidates.contains(safeRemote) { allCandidates.append(safeRemote) }
                }
            } else {
                // 公网明文 http:// 触发 iOS ATS 拦截：记录原因，若无其它合规地址则明确提示用户改用 HTTPS。
                rejectedPublicHTTP = true
            }
        }

        guard lanURL != nil || remoteURL != nil else {
            if rejectedPublicHTTP {
                return .invalid(reason: "二维码中的公网地址为明文 HTTP，iOS ATS 要求公网入口必须使用 https://（请在陪伴小屋开启反代/frp 自动 HTTPS 或改选局域网地址）。")
            }
            return .invalid(reason: "配对二维码中没有可用的网关地址。")
        }

        return .valid(
            SetupLinkPayload(
                kind: .qrPair,
                lanBaseURL: lanURL,
                remoteBaseURL: remoteURL,
                mapStandaloneURL: nil,
                pairingCode: code,
                companionName: queryMap["name"],
                candidateURLs: allCandidates
            )
        )
    }

    /// 生成规范的 `companion://setup?...` URL（用于电脑端输出与单测往返）。
    public func buildURL() -> URL? {
        guard lanBaseURL != nil || remoteBaseURL != nil else { return nil }
        var components = URLComponents()
        components.scheme = "companion"
        components.host = kind == .qrPair ? "pair" : "setup"
        var items: [URLQueryItem] = []
        if kind == .qrPair {
            if let primary = primaryAddress {
                items.append(URLQueryItem(name: "url", value: primary.absoluteString))
            }
            if let pairingCode, !pairingCode.isEmpty {
                items.append(URLQueryItem(name: "code", value: pairingCode))
            }
            items.append(URLQueryItem(name: "v", value: "2"))
            if let companionName, !companionName.isEmpty {
                items.append(URLQueryItem(name: "name", value: companionName))
            }
            let extras = candidateURLs.filter { $0 != primaryAddress }.map(\.absoluteString)
            if !extras.isEmpty {
                items.append(URLQueryItem(name: "urls", value: extras.joined(separator: ",")))
            }
        } else {
            if let lanBaseURL {
                items.append(URLQueryItem(name: "lan", value: lanBaseURL.absoluteString))
            }
            if let remoteBaseURL {
                items.append(URLQueryItem(name: "remote", value: remoteBaseURL.absoluteString))
            }
            if let mapStandaloneURL {
                items.append(URLQueryItem(name: "map", value: mapStandaloneURL.absoluteString))
            }
            if let pairingCode, !pairingCode.isEmpty {
                items.append(URLQueryItem(name: "pair_code", value: pairingCode))
            }
        }
        components.queryItems = items
        return components.url
    }

    private static func extractSupportedURLString(from text: String) -> String? {
        let pattern = #"companion://(?:setup|pair)\?[^\s<>"'`]+"#
        guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return String(text[range])
    }

    private static func normalizeLanURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let host = components.host, !host.isEmpty else {
            return nil
        }
        return components.url
    }
}