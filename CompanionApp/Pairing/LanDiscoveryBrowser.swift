import Foundation
import Network
import Observation
import CompanionKit

/// M31 局域网 mDNS 服务发现的 **App 层胶水**（唯一允许 `import Network` 的文件，R4 边界）。
///
/// 上游：`core/discovery/LanMdnsDiscovery.kt`（Android `NsdManager`）。本文件只做平台动作：
/// 1. `NWBrowser` 分别浏览 `_companion._tcp` / `_http._tcp`（上游 :128-129 各起一个发现）；
/// 2. 命中后按上游规则判断要不要解析（:103-113，规则在 Kit 的 `LanDiscoveryServiceType`）；
/// 3. `NetService` 解析 host/port（Android `resolveService` / API34 `ServiceInfoCallback` 的等价物）；
/// 4. 清洗/私网过滤/去重/排序全部交回 Kit `LanDiscoveryRegistry`（纯逻辑，可单测）。
///
/// 平台差异（如实降级，代码注释里标明上游行号）：
/// - Android API34 的 `ServiceInfoCallback.onServiceUpdated` 会一次给多个 `hostAddresses`，
///   并优先挑私网 IPv4（:156-159）；iOS `NetService` 解析只给一个 `hostName` + `port`，
///   没有「多地址里挑一个」的等价回调 → 这里拿到 hostName 后交给 Kit 的私网过滤，
///   不做多地址择优（不伪造）。
/// - Android 由系统 NsdManager 管解析超时；iOS `NetService.resolve(withTimeout:)` 必须显式给超时，
///   这里取 5s（平台必要性，不是上游机制）。
/// - 上游没有 TXT 记录读取（逐行核对 `LanMdnsDiscovery.kt` 全文），因此这里也不读 TXT。
/// - 上游 `onStartDiscoveryFailed` 只停掉该 service type 的监听（:95-97）；这里同样只 cancel
///   当前失败的 NWBrowser，不影响另一路。
@MainActor
public final class LanDiscoveryBrowser: NSObject, LanGatewayDiscovering, NetServiceDelegate {

    /// NetService 解析超时（无上游对应机制，iOS 必需）。
    private static let resolveTimeout: TimeInterval = 5

    private var registry = LanDiscoveryRegistry()
    private var browsers: [NWBrowser] = []
    private var resolvers: [String: NetService] = [:]
    private var continuation: AsyncStream<[DiscoveredLanGateway]>.Continuation?
    /// 流代际：旧流的 onTermination 不能停掉刷新后新建的浏览。
    private var generation = 0

    public override init() {
        super.init()
    }

    // MARK: - LanGatewayDiscovering

    public func gatewayUpdates() -> AsyncStream<[DiscoveredLanGateway]> {
        stop()
        generation += 1
        let currentGeneration = generation
        return AsyncStream { continuation in
            self.continuation = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == currentGeneration else { return }
                    self.stop()
                }
            }
            // 上游先发一次空列表再开始两个发现（LanMdnsDiscovery.kt:127-129）。
            continuation.yield(self.registry.gateways)
            self.startBrowsers()
        }
    }

    public func stop() {
        let active = continuation
        continuation = nil
        active?.finish()
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        resolvers.values.forEach { $0.stop() }
        resolvers.removeAll()
    }

    // MARK: - 浏览（LanMdnsDiscovery.kt:93-125）

    private func startBrowsers() {
        for serviceType in LanDiscoveryServiceType.all {
            startBrowser(for: serviceType)
        }
    }

    private func startBrowser(for serviceType: LanDiscoveryServiceType) {
        let parameters = NWParameters.tcp
        let browser = NWBrowser(
            for: .bonjour(type: serviceType.browseType, domain: "local."),
            using: parameters
        )
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated {
                // 上游 onStartDiscoveryFailed 只停该监听（:95-97）。
                browser?.cancel()
                if let browser { self?.browsers.removeAll { $0 === browser } }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, changes in
            MainActor.assumeIsolated {
                self?.handle(results: results, changes: changes, serviceType: serviceType)
            }
        }
        browsers.append(browser)
        browser.start(queue: .main)
    }

    private func handle(
        results: Set<NWBrowser.Result>,
        changes: Set<NWBrowser.Result.Change>,
        serviceType: LanDiscoveryServiceType
    ) {
        var lostNames: [String] = []
        for change in changes {
            switch change {
            case .added(let result):
                resolveIfRelevant(result.endpoint, serviceType: serviceType)
            case .changed(_, let newResult, _):
                resolveIfRelevant(newResult.endpoint, serviceType: serviceType)
            case .removed(let result):
                if let name = Self.serviceName(of: result.endpoint) { lostNames.append(name) }
            case .identical:
                break
            @unknown default:
                break
            }
        }
        if !lostNames.isEmpty {
            // 上游 onServiceLost 按名字删（LanMdnsDiscovery.kt:115-119）。
            registry.servicesLost(serviceNames: lostNames)
            emit()
        }
        _ = results
    }

    private func resolveIfRelevant(_ endpoint: NWEndpoint, serviceType: LanDiscoveryServiceType) {
        guard let name = Self.serviceName(of: endpoint) else { return }
        guard serviceType.shouldResolve(serviceName: name) else { return }
        // NetService 的 type 用带尾点的上游字面量；domain 用浏览到的 domain。
        let domain = Self.domain(of: endpoint) ?? "local."
        let key = "\(serviceType.netServiceType)|\(domain)|\(name)"
        guard resolvers[key] == nil else { return }
        let service = NetService(domain: domain, type: serviceType.netServiceType, name: name)
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        resolvers[key] = service
        service.resolve(withTimeout: Self.resolveTimeout)
    }

    // MARK: - 解析（LanMdnsDiscovery.kt:68-91 的等价物）

    public nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated {
            defer { removeResolver(for: sender) }
            let host: String? = sender.hostName
            let port = sender.port
            // 清洗/端口/私网过滤/去重/排序都在 Kit 里，和单测打的是同一套代码。
            if registry.recordResolved(serviceName: sender.name, host: host, port: port) {
                emit()
            }
        }
    }

    public nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated {
            removeResolver(for: sender)
        }
    }

    private func removeResolver(for service: NetService) {
        service.stop()
        if let key = resolvers.first(where: { $0.value === service })?.key {
            resolvers.removeValue(forKey: key)
        }
    }

    private func emit() {
        continuation?.yield(registry.gateways)
    }

    // MARK: - NWEndpoint 拆解

    private static func serviceName(of endpoint: NWEndpoint) -> String? {
        guard case let .service(name: name, type: _, domain: _, interface: _) = endpoint else { return nil }
        return name
    }

    private static func domain(of endpoint: NWEndpoint) -> String? {
        guard case let .service(name: _, type: _, domain: domain, interface: _) = endpoint else { return nil }
        return domain
    }
}

/// 配对页发现卡片的可观察状态（对应上游 `PairingViewModel` 的发现部分）。
///
/// 6s 超时窗口与「有结果时压制两个布尔」的语义都在 Kit `LanDiscoveryState` 里单测，
/// 这里只负责启动流、定时器和刷新。
@MainActor
@Observable
public final class LanDiscoveryModel {
    public private(set) var state: LanDiscoveryState
    private let browser: any LanGatewayDiscovering
    private var streamTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    public init(browser: (any LanGatewayDiscovering)? = nil) {
        self.browser = browser ?? LanDiscoveryBrowser()
        self.state = LanDiscoveryState()
    }

    /// 页面出现时启动（等价上游 init 里的 startDiscoveryTimeoutWindow，PairingViewModel.kt:127-128）。
    public func start() {
        guard streamTask == nil else { return }
        startStream()
        scheduleTimeout()
    }

    /// 刷新按钮（PairingViewModel.kt:130-135）：重置标志、重开 6s 窗口、重启发现。
    public func refresh() {
        state.refreshed()
        streamTask?.cancel()
        streamTask = nil
        browser.stop()
        startStream()
        scheduleTimeout()
    }

    /// 页面离开时停止浏览/解析/定时器（上游 awaitClose，LanMdnsDiscovery.kt:131-141）。
    public func stop() {
        timeoutTask?.cancel()
        timeoutTask = nil
        streamTask?.cancel()
        streamTask = nil
        browser.stop()
    }

    /// 把某条发现结果填进手动地址（PairingViewModel.kt:235-247 的地址部分；iOS 无 tab 可切）。
    public func fillMessage(for gateway: DiscoveredLanGateway) -> String {
        LanDiscoveryCopy.filled(serviceName: gateway.serviceName)
    }

    private func startStream() {
        let updates = browser.gatewayUpdates()
        streamTask = Task { [weak self] in
            for await gateways in updates {
                guard let self else { return }
                self.state.received(gateways)
            }
        }
    }

    private func scheduleTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LanDiscoveryState.discoveryTimeoutSeconds))
            guard !Task.isCancelled else { return }
            self?.state.timeoutFired()
        }
    }
}
