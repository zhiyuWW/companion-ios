import Foundation

/// M31 局域网 mDNS 服务发现（A15）的**纯逻辑**层：服务类型、结果过滤/去重/排序、发现状态与用户文案。
///
/// 分层（R4）：本文件只 import Foundation，不 import Network / NetworkExtension / SwiftUI / UIKit。
/// 真正的 NWBrowser + NetService 胶水在 App 层 `CompanionApp/Pairing/LanDiscoveryBrowser.swift`，
/// 它实现本文件末尾的 `LanGatewayDiscovering` 协议。单测无需模拟器即可跑。
///
/// 上游证据（`/tmp/companion_android`，只读取证，D8）：
/// - `core/discovery/LanMdnsDiscovery.kt:177-180`：服务类型常量 `_companion._tcp.` / `_http._tcp.`。
/// - `LanMdnsDiscovery.kt:93-125`：两个 service type 各起一个发现；`_http._tcp` 的结果只在名称含
///   companion/astrbot/reality（忽略大小写）时才解析（:103-113）。
/// - `LanMdnsDiscovery.kt:54-66`：解析结果清洗（trim → 去一个前导 `/` → 端口 1..65535 →
///   `PrivateNetworkPolicy.isPrivateCleartextHost`）→ 以 `host:port` 为键去重（后写覆盖）→
///   serviceName 为空白时回落「局域网网关」。
/// - `LanMdnsDiscovery.kt:43-52`：排序 = 名称含 companion/astrbot 或端口 6322 的排前面（降序布尔），
///   其余按 serviceName 升序。
/// - `LanMdnsDiscovery.kt:115-119`：onServiceLost 按 serviceName 删除（可能一次删多条）。
/// - `core/model/LocalModels.kt:208-214`：`DiscoveredGateway.baseUrl = "http://$host:$port"`。
/// - `feature/pairing/PairingViewModel.kt:36-38,96-143`：发现状态 = isDiscoveringLan 初始 true、
///   6s 超时窗口置 false + lanDiscoveryTimedOut true；有结果时两者在 UI 侧被压制（:106-107）；
///   refresh 重置两者并重开 6s 窗口（:130-135）。
/// - `feature/pairing/PairingScreen.kt:591-677`：卡片标题/刷新/搜索中/未发现/填入按钮文案。
/// - `feature/pairing/PairingViewModel.kt:235-247`：填入 = 切手动 tab + 地址 + 提示「已填入…」。
/// - `core/security/PrivateNetworkPolicy.kt:186-338`：私网主机判定（本文件只取发现过滤所需的子集）。
///
/// 上游**没有**、因此本文件**不实现**（避免发明）：TXT 记录解析、失败态枚举（idle/searching/
/// found/failed）、发现重试次数、手动地址与发现结果的优先级竞争、发现结果持久化。
/// 详见 docs/02-code-map.md §4 的 M31 条目与任务回报的「降级说明」。

// MARK: - 服务类型

/// 上游 `LanMdnsDiscovery.SERVICE_TYPE_COMPANION / SERVICE_TYPE_HTTP`（LanMdnsDiscovery.kt:177-180）。
///
/// 这里保留上游**带尾点**的字面量（DNS-SD 规范写法），App 层按平台要求转换：
/// - `NWBrowser` 的 `.bonjour(type:domain:)` 用不带尾点的形式（Info.plist:119-123 同样不带尾点）；
/// - `NetService(domain:type:name:)` 的 type 用带尾点的形式。
public enum LanDiscoveryServiceType: String, Sendable, CaseIterable {
    case companion = "_companion._tcp."
    case http = "_http._tcp."

    /// 上游启动顺序 `startDiscoveryFor(COMPANION)` → `startDiscoveryFor(HTTP)`（:128-129）。
    public static let all: [LanDiscoveryServiceType] = [.companion, .http]

    /// NWBrowser / Info.plist 口径：去掉 DNS-SD 的结尾点。
    public var browseType: String {
        rawValue.hasSuffix(".") ? String(rawValue.dropLast()) : rawValue
    }

    /// NetService 口径：上游常量的原样（带结尾点）。
    public var netServiceType: String { rawValue }

    /// 该服务类型下发现结果是否要进入解析（LanMdnsDiscovery.kt:103-113）。
    ///
    /// - `_companion._tcp`：自己就是一个 Companion 服务，名字无关，直接解析。
    /// - `_http._tcp`：名字含 companion / astrbot / reality（忽略大小写）才解析，
    ///   避免把整屋子打印机、NAS、路由器都拉进来解析。
    public func shouldResolve(serviceName: String) -> Bool {
        switch self {
        case .companion:
            return true
        case .http:
            let lowered = serviceName.lowercased()
            return lowered.contains("companion") || lowered.contains("astrbot") || lowered.contains("reality")
        }
    }
}

// MARK: - 发现结果

/// 与上游 `core/model/LocalModels.kt:208-214` 的 `DiscoveredGateway` 一一对应。
public struct DiscoveredLanGateway: Equatable, Hashable, Sendable {
    /// mDNS 服务名；上游空白时回落「局域网网关」（LanMdnsDiscovery.kt:61）。
    public let serviceName: String
    /// 已清洗的主机（已 trim、已去掉一个前导 `/`）。
    public let host: String
    /// 来自 SRV 记录的端口（LanMdnsDiscovery.kt:85 的 `serviceInfo.port`）。
    public let port: Int

    public init(serviceName: String, host: String, port: Int) {
        self.serviceName = serviceName
        self.host = host
        self.port = port
    }

    /// 上游 `baseUrl = "http://$host:$port"`（LocalModels.kt:213）的逐字等价物。
    public var baseURLString: String { "http://\(host):\(port)" }

    /// 同上的 `URL` 形式；上游只存字符串，这里给出类型化访问（非法主机仍是 nil，不伪造）。
    public var baseURL: URL? { URL(string: baseURLString) }
}

// MARK: - 私网主机过滤（发现专用子集）

/// 上游 `LanMdnsDiscovery.kt:57` 调用的 `PrivateNetworkPolicy.isPrivateCleartextHost` 子集。
///
/// 只实现发现结果过滤需要的那部分（`PrivateNetworkPolicy.kt:186-338`）：
/// loopback、RFC1918、CGNAT/Tailscale 100.64/10、IPv4 link-local、IPv6 ULA/link-local、
/// 私网后缀主机名、单标签主机名；**不含**用户显式信任的公网 host（发现结果不参与信任判断）。
public enum LanDiscoveryHostFilter {

    /// 私网后缀，逐字取自 `PrivateNetworkPolicy.kt:45-53`。
    private static let privateSuffixes = [".ts.net", ".local", ".lan", ".home", ".home.arpa", ".internal"]

    /// `PrivateNetworkPolicy.kt:186-218` 的 Swift 等价实现。
    public static func isPrivateHost(_ rawHost: String) -> Bool {
        if isMalformedIPv4(rawHost) { return false }
        let host = normalizeHost(rawHost)
        if host.isEmpty { return false }

        // :195-198 loopback 主机名。
        if host == "localhost" || host == "localhost.localdomain" { return true }

        // :200-205 私网后缀（要求点号前至少有一个字符）。
        if privateSuffixes.contains(where: { host.count > $0.count && host.hasSuffix($0) }) { return true }

        // :202-205 字面 IPv4。
        if let octets = ipv4Octets(host) { return isPrivateIPv4(octets) }

        // :207-210 字面 IPv6。
        if host.contains(":") { return isPrivateIPv6(host) }

        // :212-215 单标签 LAN / MagicDNS 短主机名。
        if isSingleLabelHostname(host) { return true }

        return false
    }

    /// `PrivateNetworkPolicy.normalizeHost`（:241-252）：trim → 小写 → 去方括号 → 去 zone → 去结尾点。
    public static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.count >= 2, host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let percent = host.firstIndex(of: "%") {
            host = String(host[host.startIndex..<percent])
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// `PrivateNetworkPolicy.isMalformedIpv4Literal`（:167-175）：全是数字和点但不是合法 4 段 IPv4。
    public static func isMalformedIPv4(_ rawHost: String) -> Bool {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard trimmed.contains(where: { $0.isNumber }) else { return false }
        guard trimmed.allSatisfy({ $0.isNumber || $0 == "." }) else { return false }
        return ipv4Octets(trimmed) == nil
    }

    /// `parseIpv4Bytes`（:267-280）：4 段、每段 1-3 位、无前导零、0...255。
    static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isNumber }) else { return nil }
            if part.count > 1, part.first == "0" { return nil }
            guard let value = Int(part), (0...255).contains(value) else { return nil }
            octets.append(value)
        }
        return octets
    }

    /// `isPrivateIpv4Bytes`（:282-301）。
    static func isPrivateIPv4(_ octets: [Int]) -> Bool {
        guard octets.count == 4 else { return false }
        let b0 = octets[0], b1 = octets[1]
        if b0 == 127 { return true }                       // 127.0.0.0/8
        if b0 == 10 { return true }                        // 10.0.0.0/8
        if b0 == 172, (16...31).contains(b1) { return true } // 172.16.0.0/12
        if b0 == 192, b1 == 168 { return true }            // 192.168.0.0/16
        if b0 == 100, (64...127).contains(b1) { return true } // 100.64.0.0/10
        if b0 == 169, b1 == 254 { return true }            // 169.254.0.0/16
        return false
    }

    /// `isPrivateIpv6Literal`（:303-317）。
    static func isPrivateIPv6(_ host: String) -> Bool {
        if host == "::1" || host == "0:0:0:0:0:0:0:1" { return true }
        if host.hasPrefix("::ffff:") {
            let mapped = String(host.dropFirst("::ffff:".count))
            if let octets = ipv4Octets(mapped) { return isPrivateIPv4(octets) }
        }
        let firstHextetText = host.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let firstHextet = Int(firstHextetText.isEmpty ? "0" : firstHextetText, radix: 16)
        guard let firstHextet else { return false }
        if (firstHextet & 0xFE00) == 0xFC00 { return true }  // fc00::/7
        if (firstHextet & 0xFFC0) == 0xFE80 { return true }  // fe80::/10
        return false
    }

    /// `isSingleLabelHostname`（:234-239）：无点无冒号、至少一个字母、仅字母数字/-/_。
    static func isSingleLabelHostname(_ host: String) -> Bool {
        guard !host.isEmpty, !host.contains("."), !host.contains(":") else { return false }
        guard host.contains(where: { $0.isLetter }) else { return false }
        return host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

// MARK: - 去重 / 排序 / 状态累积

/// 上游 `LanMdnsDiscovery` 的 `discovered: ConcurrentHashMap<String, DiscoveredGateway>`（:39）
/// 的纯逻辑等价物：键 = `host:port`，后写覆盖；丢失按 serviceName 删除。
public struct LanDiscoveryRegistry: Equatable, Sendable {
    /// 空白服务名的回落文案（LanMdnsDiscovery.kt:61）。
    public static let fallbackServiceName = "局域网网关"

    private var discovered: [String: DiscoveredLanGateway] = [:]

    public init() {}

    public var count: Int { discovered.count }

    /// 排序后的快照，等价上游 `emitSnapshot()` 的 `trySend(sorted)`（:43-52）。
    public var gateways: [DiscoveredLanGateway] {
        discovered.values.sorted { lhs, rhs in
            let lhsPriority = LanDiscoveryRanking.isPriority(lhs)
            let rhsPriority = LanDiscoveryRanking.isPriority(rhs)
            if lhsPriority != rhsPriority { return lhsPriority }
            return lhs.serviceName < rhs.serviceName
        }
    }

    /// 上游 `recordResolved`（:54-66）：返回是否被接受（清洗后进入字典）。
    @discardableResult
    public mutating func recordResolved(serviceName: String, host: String?, port: Int) -> Bool {
        guard let rawHost = host else { return false }
        var cleanHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("/") { cleanHost.removeFirst() }   // removePrefix("/") 只去一个
        guard port >= 1, port <= 65535 else { return false }
        guard LanDiscoveryHostFilter.isPrivateHost(cleanHost) else { return false }

        let key = "\(cleanHost):\(port)"
        let name = serviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.fallbackServiceName
            : serviceName
        discovered[key] = DiscoveredLanGateway(serviceName: name, host: cleanHost, port: port)
        return true
    }

    /// 上游 `onServiceLost`（:115-119）：按 serviceName 删除**所有**同名的条目。
    public mutating func serviceLost(serviceName: String) {
        discovered = discovered.filter { $0.value.serviceName != serviceName }
    }

    /// 上游 `onServiceLost` 的等价批量入口（App 层从 NWBrowser 的 removedResults 聚合后调用）。
    public mutating func servicesLost(serviceNames: [String]) {
        for name in serviceNames { serviceLost(serviceName: name) }
    }
}

/// 上游排序口径（LanMdnsDiscovery.kt:44-50）：名称含 companion/astrbot 或端口 6322 优先。
public enum LanDiscoveryRanking {
    public static func isPriority(_ gateway: DiscoveredLanGateway) -> Bool {
        gateway.serviceName.range(of: "companion", options: .caseInsensitive) != nil
            || gateway.serviceName.range(of: "astrbot", options: .caseInsensitive) != nil
            || gateway.port == 6322
    }
}

/// 上游配对页的发现状态（PairingViewModel.kt:36-38, 96-143）的纯逻辑等价物。
///
/// 注意上游是**两个布尔**而不是状态枚举：`isDiscoveringLan`（初始 true，6s 后 false）与
/// `lanDiscoveryTimedOut`（6s 后 true）。有结果时两者在 `combine` 里被压制为 false（:106-107），
/// 但底层布尔**不被改写** —— 所以结果全部丢失后 UI 会回到「未发现」而不是「搜索中」。
/// 这里如实保留该语义，不用更漂亮的枚举替换。
public struct LanDiscoveryState: Equatable, Sendable {
    /// 上游超时窗口 `delay(6_000L)`（PairingViewModel.kt:140）。
    public static let discoveryTimeoutSeconds: TimeInterval = 6

    /// 当前排序后的结果（上游 `lanGateways` 的最近一次发射）。
    public private(set) var gateways: [DiscoveredLanGateway]
    /// 上游 `isDiscoveringLan` 底层布尔。
    public private(set) var isDiscovering: Bool
    /// 上游 `lanDiscoveryTimedOut` 底层布尔。
    public private(set) var timedOut: Bool

    public init(
        gateways: [DiscoveredLanGateway] = [],
        isDiscovering: Bool = true,
        timedOut: Bool = false
    ) {
        self.gateways = gateways
        self.isDiscovering = isDiscovering
        self.timedOut = timedOut
    }

    /// `combine` 的输出：有结果时 isDiscoveringLan 恒 false（:106）。
    public var displayIsDiscovering: Bool { gateways.isEmpty ? isDiscovering : false }
    /// `combine` 的输出：有结果时 lanDiscoveryTimedOut 恒 false（:107）。
    public var displayTimedOut: Bool { gateways.isEmpty ? timedOut : false }
    /// 卡片里显示「正在寻找…」转圈（PairingScreen.kt:622）。
    public var showsSearching: Bool { gateways.isEmpty && isDiscovering && !timedOut }
    /// 卡片里显示「暂未发现…」文案（PairingScreen.kt:633-639）。
    public var showsNotFound: Bool { gateways.isEmpty && (!isDiscovering || timedOut) }

    /// 上游 `lanGateways` 的新发射：只替换结果，不动两个布尔（:96-113）。
    public mutating func received(_ gateways: [DiscoveredLanGateway]) {
        self.gateways = gateways
    }

    /// 上游 `refreshLanDiscovery()`（:130-135）：两个布尔重置，超时窗口由调用方重开。
    public mutating func refreshed() {
        isDiscovering = true
        timedOut = false
    }

    /// 上游 6s 超时 Job（:137-143）：无条件置两个布尔。
    public mutating func timeoutFired() {
        isDiscovering = false
        timedOut = true
    }
}

// MARK: - 用户文案

/// 配对页发现卡片的用户可见文案，逐字取自上游（PairingScreen.kt / PairingViewModel.kt）。
///
/// 平台差异：iOS 配对页目前没有「扫一扫」入口（扫码依赖 V2 `/auth/qr-redeem`，7.5.7 404，
/// 见 docs/05 T15），所以 `notFound` 里「或直接点上方『扫一扫』」这句暂时指不到对应按钮；
/// 为满足 D7 逐字对齐仍保留原文，不自行改写用户可见文案。
public enum LanDiscoveryCopy {
    /// 卡片标题（PairingScreen.kt:591）。
    public static let cardTitle = "同一 Wi-Fi 自动发现"
    /// 刷新按钮（PairingScreen.kt:606）。
    public static let refresh = "刷新"
    /// 搜索中（PairingScreen.kt:629）。
    public static let searching = "正在寻找同一局域网内的陪伴小屋服务…"
    /// 超时未发现（PairingScreen.kt:635）。
    public static let notFound = "暂未发现同一 Wi-Fi 下的电脑端服务，请确认已开启电脑端连接服务，或直接点上方「扫一扫」与手动填写地址连接。"
    /// 填入按钮（PairingScreen.kt:677）。
    public static let fill = "填入"
    /// 填入后的提示（PairingViewModel.kt:242）。
    public static func filled(serviceName: String) -> String {
        "已填入同一 Wi-Fi 发现的服务：\(serviceName)"
    }
}

// MARK: - 平台胶水协议

/// App 层唯一实现点：`NWBrowser` 浏览两个服务类型 + `NetService` 解析主机/端口。
///
/// 与上游 `LanMdnsDiscovery.discoverGateways(): Flow<List<DiscoveredGateway>>`（:30）对应：
/// 取消 `AsyncStream` 的迭代即等价于上游 `awaitClose`（:131-141）——停止浏览并注销解析回调。
///
/// 标注 `@MainActor` 是因为 iOS 的 NetService 必须在带 RunLoop 的线程（主线程）解析，
/// 后续结果直接喂给主线程 UI 模型；本协议不涉及 SwiftUI。
@MainActor
public protocol LanGatewayDiscovering: AnyObject {
    /// 启动浏览并持续发射排序后的结果；上层取消迭代即停止。
    func gatewayUpdates() -> AsyncStream<[DiscoveredLanGateway]>
    /// 主动停止浏览与解析（幂等）。
    func stop()
}
