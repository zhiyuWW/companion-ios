import Foundation

/// App 层唯一共享能力位入口的**纯逻辑装配层**（M36）。
///
/// 为什么在 CompanionKit：App target 不参与 `swift test`，只有放进包里才能被单测覆盖
/// （与 M34 的 `HealthUploadCoordinator` / `ImageLoadFallbackText` 同一先例）。
///
/// 职责边界：
/// - 持有**一个** `ServerCapabilityCache` 实例（App 注入 `AppCapabilities.coordinator`）；
/// - `activate` 切服务器时按归一化 serverURL 取该服务器自己的快照，不继承旧服务器降级位；
/// - `ingest(health:)` / `ingest(status:)` 只在对应请求**成功后**调用（失败不写能力位）。
public struct ServerCapabilityCoordinator: Sendable {
    public let cache: ServerCapabilityCache

    public init(cache: ServerCapabilityCache = ServerCapabilityCache()) {
        self.cache = cache
    }

    /// 切到目标服务器（App 每次 /health 探测前调用）：返回该 serverURL 自己的快照。
    @discardableResult
    public func activate(_ serverURL: String) async -> ServerCapabilities {
        await cache.setActiveServer(serverURL)
    }

    /// `/health` 成功后喂入（`updateFromHealth`，只做「声明 true ⇒ true，否则保留」；v1 样本不再整块置 false）。
    @discardableResult
    public func ingest(health: HealthResponse, for serverURL: String) async -> ServerCapabilities {
        await cache.update(fromHealth: health, for: serverURL)
    }

    /// `/status` 成功后喂入（`updateFromStatus`，读 `capabilities`+顶层 `features`+`games`，显式值覆盖、缺键保留）。
    /// StatusData 不是 Sendable：先在本隔离域抽成 `StatusCapabilityFlags` 再送 actor。
    @discardableResult
    public func ingest(status: StatusData, for serverURL: String) async -> ServerCapabilities {
        await cache.update(fromStatus: StatusCapabilityFlags(status: status), for: serverURL)
    }

    /// 读某服务器当前快照（未探测过 = 乐观默认值）。
    public func snapshot(for serverURL: String) async -> ServerCapabilities {
        await cache.capabilities(for: serverURL)
    }

    /// 读当前生效服务器的快照。
    public func activeSnapshot() async -> ServerCapabilities {
        await cache.activeCapabilities
    }

    /// 该能力是否被明确标为不支持（未探测过的乐观默认值不算）。
    public func isUnsupported(_ kind: ServerCapabilityKind, for serverURL: String) async -> Bool {
        let caps = await cache.capabilities(for: serverURL)
        return !ServerCapabilityText.isSupported(kind, capabilities: caps)
    }
}

/// 「服务端能力位」卡片里的一行降级提示。
public struct ServerCapabilityDegradationRow: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let note: String
}

/// 能力位 → 用户可见文案的唯一映射点（M36 UI 降级文案，逐字清单见 docs/15 §7）。
///
/// 铁律：**只有「不支持」才出文案**；能力位可用（含乐观默认 true）时返回 nil，
/// 不伪造「已同步 / 已上报 / 已投递」等成功态（服务端 7.5.7/7.5.8 没有这些端点）。
public enum ServerCapabilityText {
    /// 瞬间 / 旅行事件 / 行程计划 / 生活信号不支持时的统一文案。
    public static let savedLocalOnly = "仅存本机 · 未同步"
    /// 临场（presence）不支持时：客户端用本地合成形态，未从服务端取到实时在场数据。
    public static let localPresence = "本地合成 · 未同步"
    /// 扫码配对不支持时：只保留 V1 手输地址 + 配对码路径。
    public static let qrPairingFallback = "仅沿用 V1 配对 · 未接入扫码"
    /// 地图代理不支持时：用本机面板，不用服务端 /map 代理。
    public static let mapProxyUnavailable = "地图代理不可用 · 用本机面板"

    public static func isSupported(_ kind: ServerCapabilityKind, capabilities: ServerCapabilities) -> Bool {
        switch kind {
        case .healthSnapshot: return capabilities.healthSnapshotSupported
        case .map: return capabilities.mapAvailable
        case .lifeSignals: return capabilities.lifeSignalsSupported
        case .travelEvents: return capabilities.travelEventsSupported
        case .travelPlan: return capabilities.travelPlanSupported
        case .moment: return capabilities.momentSupported
        case .qrPairing: return capabilities.qrPairingSupported
        case .presence: return capabilities.presenceSupported
        }
    }

    /// 单个能力位的降级文案；能力位可用或无 UI 落点时返回 nil。
    public static func degradation(for kind: ServerCapabilityKind, capabilities: ServerCapabilities) -> String? {
        guard !isSupported(kind, capabilities: capabilities) else { return nil }
        switch kind {
        case .moment, .lifeSignals, .travelEvents, .travelPlan, .healthSnapshot: return savedLocalOnly
        case .presence: return localPresence
        case .qrPairing: return qrPairingFallback
        case .map: return mapProxyUnavailable
        }
    }

    /// 需要展示在「服务端能力位」卡片里的降级行：只含明确不支持的 V2 能力。
    public static func degradationRows(for capabilities: ServerCapabilities) -> [ServerCapabilityDegradationRow] {
        let rows: [(ServerCapabilityKind, String)] = [
            (.moment, "瞬间"),
            (.travelPlan, "行程计划"),
            (.presence, "临场"),
            (.lifeSignals, "生活信号")
        ]
        return rows.compactMap { kind, title in
            guard let note = degradation(for: kind, capabilities: capabilities) else { return nil }
            return ServerCapabilityDegradationRow(id: "v2:" + title, title: title, note: note)
        }
    }
}
