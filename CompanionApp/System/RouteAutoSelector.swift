import Foundation
import Network
import CompanionKit

/// 双线路无感切换与一键连接体检协调器（App 层，负责 NWPathMonitor 与 URLSession 探测）。
///
/// 当用户同时配置了局域网地址与远程 HTTPS 地址时：
/// - 在 App 启动、切回前台、Wi-Fi ↔ 蜂窝网络变化时，自动调用 CompanionKit 的 `LanFirstRace`
///   （150ms 局域网优先竞速）探测 `/health`；
/// - 局域网胜出 → 自动走局域网直连（低延迟、不占 frp 带宽）；
/// - 局域网不可达而远程 HTTPS 胜出 → 自动切到远程 HTTPS 加密隧道，全程无感。
@MainActor
final class RouteAutoSelector {
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.companion.space.route-monitor", qos: .utility)
    private let race = EndpointFailoverCoordinator()
    private var isMonitoring = false
    private weak var config: GatewayConfig?

    func start(config: GatewayConfig) {
        self.config = config
        guard !isMonitoring else { return }
        isMonitoring = true
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                await self?.selectBestRouteNow()
            }
        }
        monitor.start(queue: monitorQueue)
        Task { await selectBestRouteNow() }
    }

    func stop() {
        guard isMonitoring else { return }
        isMonitoring = false
        monitor.cancel()
    }

    /// 触发一次双线路无感竞速（仅在同时配置了 LAN 与 Remote HTTPS 时生效）。
    func selectBestRouteNow() async {
        guard let config,
              config.hasConfiguredLanBaseURL,
              let remote = config.remoteBaseURL else { return }
        let candidates = config.orderedRouteCandidates
        guard candidates.count >= 2 else { return }
        let winner = await race.failover(candidates: candidates) { url in
            await Self.probeHealthReachable(baseURL: url)
        }
        guard let winner else { return }
        let shouldPreferRemote = (winner == remote)
        if config.preferRemoteRoute != shouldPreferRemote {
            config.setPreferRemoteRoute(shouldPreferRemote)
        }
    }

    // MARK: - 一键连接体检

    /// 并发探测主网关、陪伴地图与远程 HTTPS 隧道，产出普通用户可直接操作的体检报告。
    static func runPreflight(
        config: GatewayConfig,
        tokenStore: KeychainTokenStore
    ) async -> [ConnectionPreflight.Item] {
        let usingRemote = config.preferRemoteRoute && config.remoteBaseURL != nil
        let hasStandaloneMap = config.mapStandaloneBaseURL != nil

        let gatewayTask = Task<ConnectionPreflight.ProbeOutcome, Never> {
            guard config.hasConfiguredBaseURL else { return .notConfigured }
            return await Self.probeEndpoint(baseURL: config.baseURL, path: "/health", headers: [:])
        }

        let mapTask = Task<ConnectionPreflight.ProbeOutcome, Never> {
            if let standalone = config.mapStandaloneBaseURL {
                var headers: [String: String] = [:]
                if let tok = await tokenStore.readMapStandaloneToken(), !tok.isEmpty {
                    headers[MapCookiePriming.standaloneTokenHeader] = tok
                }
                return await Self.probeEndpoint(baseURL: standalone, path: "/health", headers: headers)
            }
            guard config.hasConfiguredBaseURL else { return .notConfigured }
            var headers: [String: String] = [:]
            if let sessionToken = (await tokenStore.read()).accessToken,
               !sessionToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                headers["Authorization"] = "Bearer " + sessionToken
                headers["X-Companion-Mobile-Token"] = sessionToken
            }
            return await Self.probeEndpoint(baseURL: config.baseURL, path: "/map/health", headers: headers)
        }

        let remoteTask = Task<ConnectionPreflight.ProbeOutcome, Never> {
            guard let remote = config.remoteBaseURL else { return .notConfigured }
            return await Self.probeEndpoint(baseURL: remote, path: "/health", headers: [:])
        }

        let gatewayOutcome = await gatewayTask.value
        let mapOutcome = await mapTask.value
        let remoteOutcome = await remoteTask.value

        return ConnectionPreflight.evaluate(
            gatewayOutcome: gatewayOutcome,
            mapOutcome: mapOutcome,
            remoteOutcome: remoteOutcome,
            usingRemoteAsPrimary: usingRemote,
            hasStandaloneMap: hasStandaloneMap
        )
    }

    private nonisolated static func probeHealthReachable(baseURL: URL) async -> Bool {
        let outcome = await probeEndpoint(baseURL: baseURL, path: "/health", headers: [:])
        if case .ok = outcome { return true }
        return false
    }

    private nonisolated static func probeEndpoint(
        baseURL: URL,
        path: String,
        headers: [String: String]
    ) async -> ConnectionPreflight.ProbeOutcome {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            return .otherError("地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 6
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .otherError("非 HTTP 响应")
            }
            if (200..<300).contains(http.statusCode) {
                return .ok(httpStatus: http.statusCode)
            }
            return .httpStatus(http.statusCode)
        } catch let urlError as URLError {
            switch urlError.code {
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
                return .tlsError
            case .timedOut:
                return .timedOut
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return .cannotConnect
            default:
                return .otherError(urlError.localizedDescription)
            }
        } catch {
            return .otherError(error.localizedDescription)
        }
    }
}
