import Foundation
import Testing
@testable import CompanionKit

/// M31 局域网 mDNS 服务发现纯逻辑测试：服务类型 / 名称过滤 / 主机私网过滤 / 去重 / 丢失 /
/// 排序 / baseURL 拼装 / 两布尔状态机与 6s 超时窗口 / 中文文案。
/// 上游口径见 `Network/LanDiscovery.swift` 头注释（行号即 Android 证据）。
@Suite("LAN 局域网发现（M31）")
struct LanDiscoveryTests {

    // MARK: - 服务类型（LanMdnsDiscovery.kt:177-180, 128-129）

    @Test("服务类型字面量保留上游尾点且按 companion→http 顺序启动")
    func serviceTypeLiterals() {
        #expect(LanDiscoveryServiceType.companion.rawValue == "_companion._tcp.")
        #expect(LanDiscoveryServiceType.http.rawValue == "_http._tcp.")
        #expect(LanDiscoveryServiceType.all == [.companion, .http])
    }

    @Test("NWBrowser 口径去尾点，NetService 口径保留尾点")
    func browseAndNetServiceForms() {
        #expect(LanDiscoveryServiceType.companion.browseType == "_companion._tcp")
        #expect(LanDiscoveryServiceType.http.browseType == "_http._tcp")
        #expect(LanDiscoveryServiceType.companion.netServiceType == "_companion._tcp.")
        #expect(LanDiscoveryServiceType.http.netServiceType == "_http._tcp.")
    }

    // MARK: - 解析前的名称过滤（LanMdnsDiscovery.kt:103-113）

    @Test("_companion._tcp 的名字无关，一律解析")
    func companionTypeAlwaysResolves() {
        #expect(LanDiscoveryServiceType.companion.shouldResolve(serviceName: "打印机"))
        #expect(LanDiscoveryServiceType.companion.shouldResolve(serviceName: ""))
    }

    @Test("_http._tcp 仅在名字含 companion/astrbot/reality 时解析（忽略大小写）")
    func httpTypeNameFilter() {
        #expect(LanDiscoveryServiceType.http.shouldResolve(serviceName: "Companion Gateway"))
        #expect(LanDiscoveryServiceType.http.shouldResolve(serviceName: "astrbot-reality"))
        #expect(LanDiscoveryServiceType.http.shouldResolve(serviceName: "REALITY"))
        #expect(!LanDiscoveryServiceType.http.shouldResolve(serviceName: "HP LaserJet"))
        #expect(!LanDiscoveryServiceType.http.shouldResolve(serviceName: "homeassistant"))
    }

    // MARK: - 解析结果清洗（LanMdnsDiscovery.kt:54-66）

    @Test("主机 trim 并去掉一个前导斜杠")
    func recordTrimsAndStripsSlash() {
        var registry = LanDiscoveryRegistry()
        let accepted = registry.recordResolved(serviceName: "Companion", host: "  /192.168.1.10 ", port: 6322)
        #expect(accepted)
        #expect(registry.gateways.map(\.host) == ["192.168.1.10"])
    }

    @Test("端口必须 1...65535，非法端口整条丢弃")
    func recordRejectsInvalidPorts() {
        var registry = LanDiscoveryRegistry()
        let rejected1 = registry.recordResolved(serviceName: "Companion", host: "192.168.1.10", port: 0)
        #expect(!rejected1)
        let rejected2 = registry.recordResolved(serviceName: "Companion", host: "192.168.1.10", port: 65536)
        #expect(!rejected2)
        let rejected3 = registry.recordResolved(serviceName: "Companion", host: "192.168.1.10", port: -1)
        #expect(!rejected3)
        #expect(registry.count == 0)
    }

    @Test("公网主机与空主机被私网过滤拒绝")
    func recordRejectsPublicAndEmptyHosts() {
        var registry = LanDiscoveryRegistry()
        let rejected4 = registry.recordResolved(serviceName: "Companion", host: "8.8.8.8", port: 6322)
        #expect(!rejected4)
        let rejected5 = registry.recordResolved(serviceName: "Companion", host: "192.0.2.10", port: 6322)
        #expect(!rejected5)
        let rejected6 = registry.recordResolved(serviceName: "Companion", host: "gateway.example.test", port: 6322)
        #expect(!rejected6)
        let rejected7 = registry.recordResolved(serviceName: "Companion", host: nil, port: 6322)
        #expect(!rejected7)
        let rejected8 = registry.recordResolved(serviceName: "Companion", host: "", port: 6322)
        #expect(!rejected8)
        #expect(registry.count == 0)
    }

    @Test("RFC1918 / CGNAT / link-local / loopback 被接受")
    func recordAcceptsPrivateIPv4() {
        var registry = LanDiscoveryRegistry()
        for host in ["192.168.1.10", "10.0.0.5", "172.16.3.4", "172.31.255.254", "100.64.0.9", "169.254.7.8", "127.0.0.1"] {
            let accepted = registry.recordResolved(serviceName: "Companion", host: host, port: 6322)
            #expect(accepted, "应接受 \(host)")
        }
        #expect(registry.count == 7)
    }

    @Test("相邻但不在私网段的地址被拒绝")
    func recordRejectsNonPrivateNeighbours() {
        var registry = LanDiscoveryRegistry()
        let rejected9 = registry.recordResolved(serviceName: "Companion", host: "172.32.0.1", port: 6322)
        #expect(!rejected9)
        let rejected10 = registry.recordResolved(serviceName: "Companion", host: "100.128.0.1", port: 6322)
        #expect(!rejected10)
        let rejected11 = registry.recordResolved(serviceName: "Companion", host: "192.169.0.1", port: 6322)
        #expect(!rejected11)
        #expect(registry.count == 0)
    }

    @Test("IPv6 ULA / link-local / loopback 被接受，公网 IPv6 被拒绝")
    func recordHandlesIPv6() {
        #expect(LanDiscoveryHostFilter.isPrivateHost("fd00::1"))
        #expect(LanDiscoveryHostFilter.isPrivateHost("fe80::1%en0"))
        #expect(LanDiscoveryHostFilter.isPrivateHost("::1"))
        #expect(LanDiscoveryHostFilter.isPrivateHost("::ffff:192.168.1.10"))
        #expect(!LanDiscoveryHostFilter.isPrivateHost("2001:db8::1"))
    }

    @Test("私网后缀主机名与单标签主机名被接受，公网域名被拒绝")
    func recordHandlesHostNames() {
        #expect(LanDiscoveryHostFilter.isPrivateHost("companion.local."))
        #expect(LanDiscoveryHostFilter.isPrivateHost("desktop.lan"))
        #expect(LanDiscoveryHostFilter.isPrivateHost("my-desktop"))
        #expect(LanDiscoveryHostFilter.isPrivateHost("box.ts.net"))
        #expect(!LanDiscoveryHostFilter.isPrivateHost("example.com"))
        #expect(!LanDiscoveryHostFilter.isPrivateHost("a.b.local.example.com"))
    }

    @Test("畸形 IPv4 字面量一律拒绝（如 192.168.1.256 与 10.0.0.1.2）")
    func malformedIPv4Rejected() {
        #expect(LanDiscoveryHostFilter.isMalformedIPv4("192.168.1.256"))
        #expect(LanDiscoveryHostFilter.isMalformedIPv4("10.0.0.1.2"))
        #expect(LanDiscoveryHostFilter.isMalformedIPv4("192.168.01.1"))
        #expect(!LanDiscoveryHostFilter.isMalformedIPv4("192.168.1.10"))
        #expect(!LanDiscoveryHostFilter.isPrivateHost("192.168.1.256"))
    }

    @Test("空白服务名回落「局域网网关」，非空白保留原样")
    func blankNameFallsBack() {
        var registry = LanDiscoveryRegistry()
        registry.recordResolved(serviceName: "   ", host: "192.168.1.10", port: 6322)
        registry.recordResolved(serviceName: "", host: "192.168.1.11", port: 6322)
        registry.recordResolved(serviceName: "Desk", host: "192.168.1.12", port: 6322)
        #expect(registry.gateways.map(\.serviceName).sorted() == ["Desk", "局域网网关", "局域网网关"])
        #expect(LanDiscoveryRegistry.fallbackServiceName == "局域网网关")
    }

    // MARK: - 去重与丢失（LanMdnsDiscovery.kt:39, 59-60, 115-119）

    @Test("host:port 相同视为同一条，后解析的名字覆盖先前的")
    func dedupeByHostPort() {
        var registry = LanDiscoveryRegistry()
        registry.recordResolved(serviceName: "First", host: "192.168.1.10", port: 6322)
        registry.recordResolved(serviceName: "Second", host: "192.168.1.10", port: 6322)
        #expect(registry.count == 1)
        #expect(registry.gateways.first?.serviceName == "Second")
    }

    @Test("同 host 不同端口是两条结果")
    func differentPortKeepsBoth() {
        var registry = LanDiscoveryRegistry()
        registry.recordResolved(serviceName: "A", host: "192.168.1.10", port: 6322)
        registry.recordResolved(serviceName: "B", host: "192.168.1.10", port: 8080)
        #expect(registry.count == 2)
    }

    @Test("serviceLost 按名字删除所有同名的条目")
    func serviceLostRemovesAllMatches() {
        var registry = LanDiscoveryRegistry()
        registry.recordResolved(serviceName: "Companion", host: "192.168.1.10", port: 6322)
        registry.recordResolved(serviceName: "Companion", host: "192.168.1.11", port: 6322)
        registry.recordResolved(serviceName: "Other", host: "192.168.1.12", port: 6322)
        registry.serviceLost(serviceName: "Companion")
        #expect(registry.count == 1)
        #expect(registry.gateways.first?.serviceName == "Other")
    }

    @Test("servicesLost 批量删除等价于逐条 serviceLost")
    func servicesLostBatch() {
        var registry = LanDiscoveryRegistry()
        registry.recordResolved(serviceName: "A", host: "192.168.1.10", port: 6322)
        registry.recordResolved(serviceName: "B", host: "192.168.1.11", port: 6322)
        registry.servicesLost(serviceNames: ["A", "B"])
        #expect(registry.count == 0)
    }

    // MARK: - 排序（LanMdnsDiscovery.kt:43-52）

    @Test("名字含 companion/astrbot 或端口 6322 的排前面，其余按名字升序")
    func sortingPriorityThenName() {
        var registry = LanDiscoveryRegistry()
        registry.recordResolved(serviceName: "Zeta", host: "192.168.1.10", port: 8080)
        registry.recordResolved(serviceName: "Alpha", host: "192.168.1.11", port: 8080)
        registry.recordResolved(serviceName: "My Companion", host: "192.168.1.12", port: 9000)
        registry.recordResolved(serviceName: "NAS", host: "192.168.1.13", port: 6322)
        registry.recordResolved(serviceName: "AstrBot", host: "192.168.1.14", port: 9001)
        let names = registry.gateways.map(\.serviceName)
        #expect(names.prefix(3) == ["AstrBot", "My Companion", "NAS"])
        #expect(names.suffix(2) == ["Alpha", "Zeta"])
    }

    @Test("isPriority 只看名字关键字与 6322 端口")
    func rankingPredicate() {
        #expect(LanDiscoveryRanking.isPriority(DiscoveredLanGateway(serviceName: "companion box", host: "192.168.1.10", port: 1)))
        #expect(LanDiscoveryRanking.isPriority(DiscoveredLanGateway(serviceName: "x", host: "192.168.1.10", port: 6322)))
        #expect(!LanDiscoveryRanking.isPriority(DiscoveredLanGateway(serviceName: "printer", host: "192.168.1.10", port: 80)))
    }

    // MARK: - baseURL（LocalModels.kt:208-214）

    @Test("baseURL 逐字为 http://host:port")
    func baseURLAssembly() {
        let gateway = DiscoveredLanGateway(serviceName: "Companion", host: "192.168.1.10", port: 6322)
        #expect(gateway.baseURLString == "http://192.168.1.10:6322")
        #expect(gateway.baseURL?.absoluteString == "http://192.168.1.10:6322")
    }

    // MARK: - 状态机与 6s 超时窗口（PairingViewModel.kt:36-38, 96-143）

    @Test("初始为搜索中，未超时")
    func stateInitial() {
        let state = LanDiscoveryState()
        #expect(state.isDiscovering)
        #expect(!state.timedOut)
        #expect(state.showsSearching)
        #expect(!state.showsNotFound)
        #expect(state.gateways.isEmpty)
        #expect(LanDiscoveryState.discoveryTimeoutSeconds == 6)
    }

    @Test("有结果时 UI 层压制搜索/超时标志，但底层布尔不被改写")
    func stateResultsMaskFlagsWithoutMutating() {
        var state = LanDiscoveryState()
        state.timeoutFired()
        #expect(!state.isDiscovering)
        #expect(state.timedOut)
        state.received([DiscoveredLanGateway(serviceName: "Companion", host: "192.168.1.10", port: 6322)])
        #expect(!state.displayIsDiscovering)
        #expect(!state.displayTimedOut)
        #expect(!state.showsSearching)
        #expect(!state.showsNotFound)
        // 底层仍保持超时后的值：结果丢失后 UI 回到「未发现」而不是「搜索中」。
        #expect(!state.isDiscovering)
        #expect(state.timedOut)
    }

    @Test("结果丢失后回到未发现文案（上游真实行为）")
    func stateReturnsToNotFoundAfterLoss() {
        var state = LanDiscoveryState()
        state.received([DiscoveredLanGateway(serviceName: "Companion", host: "192.168.1.10", port: 6322)])
        state.received([])
        #expect(state.showsSearching) // 尚未超时：继续转圈
        state.timeoutFired()
        #expect(!state.showsSearching)
        #expect(state.showsNotFound)
    }

    @Test("refresh 重置两个布尔并重新进入搜索中")
    func refreshResetsFlags() {
        var state = LanDiscoveryState()
        state.timeoutFired()
        state.refreshed()
        #expect(state.isDiscovering)
        #expect(!state.timedOut)
        #expect(state.showsSearching)
    }

    // MARK: - 文案（PairingScreen.kt:591-677 / PairingViewModel.kt:242）

    @Test("卡片文案逐字对齐上游")
    func copyVerbatim() {
        #expect(LanDiscoveryCopy.cardTitle == "同一 Wi-Fi 自动发现")
        #expect(LanDiscoveryCopy.refresh == "刷新")
        #expect(LanDiscoveryCopy.searching == "正在寻找同一局域网内的陪伴小屋服务…")
        #expect(LanDiscoveryCopy.notFound == "暂未发现同一 Wi-Fi 下的电脑端服务，请确认已开启电脑端连接服务，或直接点上方「扫一扫」与手动填写地址连接。")
        #expect(LanDiscoveryCopy.fill == "填入")
    }

    @Test("填入后的提示逐字带服务名")
    func filledCopy() {
        #expect(LanDiscoveryCopy.filled(serviceName: "Companion") == "已填入同一 Wi-Fi 发现的服务：Companion")
    }
}