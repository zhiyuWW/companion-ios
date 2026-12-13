import Foundation
import Observation
import CompanionKit

/// App 级 CEP 生态插件可用性真源：
/// - 统一聚合 `GET /status` 与 `GET /extensions` 的探测结果，驱动全 App（底部分栏 / 首页卡片 / 「与你」按钮与菜单 / 设置项 / 全局与设置搜索）的动态显隐；
/// - 未安装的外部 CEP 插件自动不展示任何对应入口，实现用户侧完全无感；
/// - 按归一化 serverURL 缓存非敏感布尔值以消除二次启动闪烁，并在每次回前台或刷新时立刻与电脑端对齐。
@MainActor
@Observable
final class CEPEcosystemStore {
    static let shared = CEPEcosystemStore()

    private(set) var availability: CEPEcosystemAvailability = .unprobed
    private(set) var isRefreshing: Bool = false

    private var lastServerKey: String = ""
    private var lastStatus: StatusData?
    private var lastCatalog: CEPExtensionCatalog?
    private var lastRefreshAt: Date = .distantPast
    private let defaults: UserDefaults
    private static let cacheKeyPrefix = "companion.cep.ecosystem.v1."

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 预载该服务器上次已知的可用性快照（仅非敏感布尔，零令牌/PII），切换服务器自动隔离。
    func activateServer(config: GatewayConfig) {
        let key = normalizedServerKey(config.baseURL)
        guard key != lastServerKey else { return }
        lastServerKey = key
        lastStatus = nil
        lastCatalog = nil
        lastRefreshAt = .distantPast
        if let cached = loadCached(for: key) {
            availability = cached
        } else {
            availability = .unprobed
        }
    }

    /// 首页或设置页拿到新 `/status` 时立即喂入，零额外网络请求即可同步游戏/地图/一起看/扩展目录状态。
    func ingest(status: StatusData, config: GatewayConfig) {
        let key = normalizedServerKey(config.baseURL)
        if key != lastServerKey {
            lastServerKey = key
            lastCatalog = nil
        }
        lastStatus = status
        if let ext = status.extensions {
            lastCatalog = ext
        }
        recompute(config: config)
    }

    /// 独立刷新 `GET /extensions`（及必要时补拉 `GET /status`），确保卸载或新装任意 CEP 插件后立刻生效。
    func refresh(config: GatewayConfig, tokenStore: any TokenStore, force: Bool = false) async {
        guard config.hasConfiguredBaseURL else { return }
        activateServer(config: config)
        if !force, Date().timeIntervalSince(lastRefreshAt) < 4.0, availability.hasProbed {
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let token = (await tokenStore.read()).accessToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else { return }

        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { token }
        )

        async let fetchedCatalog: CEPExtensionCatalog? = try? await client.fetchExtensions()
        async let fetchedStatus: StatusData? = (lastStatus == nil || force) ? (try? await client.status()) : lastStatus

        let catalog = await fetchedCatalog
        let status = await fetchedStatus

        if let status {
            lastStatus = status
        }
        if let catalog {
            lastCatalog = catalog
        } else if let statusExt = status?.extensions {
            lastCatalog = statusExt
        } else if status != nil {
            // /status 成功但既无 extensions 也拉不到 /extensions：显式清空旧缓存目录，防止已卸载插件残留
            lastCatalog = CEPExtensionCatalog()
        }

        if status != nil || catalog != nil {
            lastRefreshAt = Date()
            recompute(config: config)
        }
    }

    /// 收到 `/events/ws` 的 `presence_update` 时即时更新地图插件在线态。
    func applyPresenceUpdate(mapAvailable: Bool, config: GatewayConfig?) {
        let hasStandalone = (config?.mapStandaloneBaseURL != nil)
        availability = availability.updating(mapAvailable: mapAvailable || hasStandalone)
        if let config {
            saveCached(availability, for: normalizedServerKey(config.baseURL))
        }
    }

    /// 退出配对时彻底重置，确保下次配对新主机不沿用旧主机的插件可见性。
    func reset() {
        if !lastServerKey.isEmpty {
            defaults.removeObject(forKey: Self.cacheKeyPrefix + lastServerKey)
        }
        lastServerKey = ""
        lastStatus = nil
        lastCatalog = nil
        lastRefreshAt = .distantPast
        availability = .unprobed
    }

    private func recompute(config: GatewayConfig) {
        let hasStandaloneMap = (config.mapStandaloneBaseURL != nil)
        let resolved = CEPEcosystemAvailability.resolve(
            status: lastStatus,
            catalog: lastCatalog,
            hasStandaloneMapConfig: hasStandaloneMap
        )
        availability = resolved
        saveCached(resolved, for: normalizedServerKey(config.baseURL))
    }

    private func normalizedServerKey(_ url: URL) -> String {
        url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func loadCached(for serverKey: String) -> CEPEcosystemAvailability? {
        guard let data = defaults.data(forKey: Self.cacheKeyPrefix + serverKey) else { return nil }
        return try? JSONDecoder().decode(CEPEcosystemAvailability.self, from: data)
    }

    private func saveCached(_ value: CEPEcosystemAvailability, for serverKey: String) {
        guard !serverKey.isEmpty, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.cacheKeyPrefix + serverKey)
    }
}
