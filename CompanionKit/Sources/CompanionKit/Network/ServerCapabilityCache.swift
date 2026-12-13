import Foundation

/// 一台网关的能力快照（M35）。
///
/// 1:1 复刻 Android `core/preferences/ServerCapabilities.kt:21-31` 的字段与默认值：
/// 除 `mapAvailable` 外全部**乐观默认 true**——V2-only 端点先按「可能有」尝试一次，
/// 收到 404/405 才翻成 false 并缓存（不把「没探测过」当成「不支持」）。
/// 能力位含义见 docs/15-v2-capability-gating.md §1。
public struct ServerCapabilities: Sendable, Equatable {
    /// 归一化后的 serverURL（缓存 key，也是发布给 UI 的标识）。
    public var serverURL: String
    /// `/map/*` 代理可用（Android 默认 false，仅 `/status.map.available` 或 features.map_proxy 置 true）。
    public var mapAvailable: Bool
    /// 游戏大厅可用（Android 默认 false；`/status.games` 的 ready/available + 有条目才置 true）。
    public var gamesAvailable: Bool
    /// 服务端下发的游戏目录（只含 `enabled && resolvedID 非空`，上游 `ServerCapabilities.kt:144`）。
    public var availableGames: [GameDescriptor]
    /// 游戏引擎/provider 集合：服务端声明值 + 按引擎推断（见 `inferGameProviders`）。
    public var gameProviders: Set<String>
    /// `POST /device/life-signals`。
    public var lifeSignalsSupported: Bool
    /// `POST /travel/event`。
    public var travelEventsSupported: Bool
    /// `GET/POST/DELETE /travel/plan`。
    public var travelPlanSupported: Bool
    /// `POST /moment`。
    public var momentSupported: Bool
    /// `/auth/qr-redeem` 等扫码配对端点。
    public var qrPairingSupported: Bool
    /// `GET /companion/presence`。
    public var presenceSupported: Bool
    /// `POST /health/snapshot`（M37；V2-only，7.5.7 上稳定 404/405，见 docs/15 §7.7）。
    ///
    /// M38：**只能由运行时探测决定**（`HealthEndpointProbe` 的 404/405 → false、200 → true）。
    /// /health 与 /status 都不再推断该位（上游没有这个位）；真实网关是否支持 /health/snapshot
    /// 至今未验证，所以 UI 不得宣称「已同步」。
    public var healthSnapshotSupported: Bool
    /// `GET /events/ws` 实时事件长连可用（仅由 `/health` 或 `/status` 的 `features.events_ws == true` 显式置 true）。
    public var eventsWsSupported: Bool
    /// 是否已用 `/status` 探过（Android 同名字段；M36 起由 `updateFromStatus` 置 true）。
    public var statusProbed: Bool
    /// 7.6.0+ CEP v1 活跃生态扩展目录（由 /status.extensions 或 /extensions 更新）。
    public var extensionCatalog: CEPExtensionCatalog?

    public init(
        serverURL: String = "",
        mapAvailable: Bool = false,
        gamesAvailable: Bool = false,
        availableGames: [GameDescriptor] = [],
        gameProviders: Set<String> = [],
        lifeSignalsSupported: Bool = true,
        travelEventsSupported: Bool = true,
        travelPlanSupported: Bool = true,
        momentSupported: Bool = true,
        qrPairingSupported: Bool = true,
        presenceSupported: Bool = true,
        healthSnapshotSupported: Bool = true,
        eventsWsSupported: Bool = false,
        statusProbed: Bool = false,
        extensionCatalog: CEPExtensionCatalog? = nil
    ) {
        self.serverURL = serverURL
        self.mapAvailable = mapAvailable
        self.gamesAvailable = gamesAvailable
        self.availableGames = availableGames
        self.gameProviders = gameProviders
        self.lifeSignalsSupported = lifeSignalsSupported
        self.travelEventsSupported = travelEventsSupported
        self.travelPlanSupported = travelPlanSupported
        self.momentSupported = momentSupported
        self.qrPairingSupported = qrPairingSupported
        self.presenceSupported = presenceSupported
        self.healthSnapshotSupported = healthSnapshotSupported
        self.eventsWsSupported = eventsWsSupported
        self.statusProbed = statusProbed
        self.extensionCatalog = extensionCatalog
    }
}

/// `/status` 里与本缓存相关的字段的 **Sendable 投影**（M36）。
///
/// `StatusData` 不是 Sendable（含 JSONValue 宽松字段），不能直接跨 actor 送进
/// `ServerCapabilityCache`；调用方先在本地抽出这份纯 Bool 投影再送（Swift 6 隔离规则）。
public struct StatusCapabilityFlags: Sendable, Equatable {
    /// `status.map.available || capabilities.map || features.map_proxy`。
    public let mapAvailable: Bool
    public let presence: Bool?
    public let moment: Bool?
    public let lifeSignals: Bool?
    public let travel: Bool?
    public let qrPairing: Bool?
    public let qrRedeem: Bool?
    public let refreshToken: Bool?
    public let healthSnapshot: Bool?

    // features 组：/status 顶层 features（与 /health 同类型 GatewayFeatures，11+1 键；缺失 = 全 false）
    public let featurePresence: Bool
    public let featureRefreshToken: Bool
    public let featureQrRedeem: Bool
    public let featureQrPairing: Bool
    public let featureMapProxy: Bool
    public let featureMoment: Bool
    public let featureLifeSignals: Bool
    public let featureTravel: Bool
    public let featureLocationPreview: Bool
    public let featureActivityV2: Bool
    public let featureEventsWs: Bool
    public let featureHealthSnapshot: Bool

    // games 组：三流推断的原料（上游 ServerCapabilities.kt:144-158）
    public let gamesReady: Bool
    public let gamesAvailable: Bool
    public let games: [GameDescriptor]
    public let gameProviders: [String]
    public let extensionCatalog: CEPExtensionCatalog?

    public init(status: StatusData) {
        let caps = status.capabilities
        let feats = status.features
        mapAvailable = (status.map?.available == true) || (caps?.map == true) || (feats?.mapProxy == true)
        presence = caps?.presence
        moment = caps?.moment
        lifeSignals = caps?.lifeSignals
        travel = caps?.travel
        qrPairing = caps?.qrPairing
        qrRedeem = caps?.qrRedeem
        refreshToken = caps?.refreshToken
        healthSnapshot = caps?.healthSnapshot
        featurePresence = feats?.presence == true
        featureRefreshToken = feats?.refreshToken == true
        featureQrRedeem = feats?.qrRedeem == true
        featureQrPairing = feats?.qrPairing == true
        featureMapProxy = feats?.mapProxy == true
        featureMoment = feats?.moment == true
        featureLifeSignals = feats?.lifeSignals == true
        featureTravel = feats?.travel == true
        featureLocationPreview = feats?.locationPreview == true
        featureActivityV2 = feats?.activityV2 == true
        featureEventsWs = feats?.eventsWs == true
        featureHealthSnapshot = feats?.healthSnapshot == true
        gamesReady = status.games?.ready == true
        gamesAvailable = status.games?.available == true
        games = status.games?.games ?? []
        gameProviders = status.games?.providers ?? []
        extensionCatalog = status.extensions
    }
}

/// 按 serverURL 隔离的能力位缓存（actor = 串行写，对齐 Android `ConcurrentHashMap` + `@Volatile`）。
///
/// 语义来源：Android `ServerCapabilityCache`（`ServerCapabilities.kt:41-273`）：
/// - key = 归一化 serverURL（小写、去空白、去尾 `/`），切服务器自动隔离，**不继承**旧降级标记；
/// - `/health` / `/status` 的显式声明：true ⇒ 置 true，缺失 ⇒ 保留旧值（M38 已删除 v1-pure blanket）；
/// - `/status` 顶层的 `features` 与 `games.providers` 也参与推断；
/// - `/status` 的显式能力键覆盖、缺失键保留旧值（`updateFromStatus`）；
/// - 运行时 404/405 ⇒ `mark*Unsupported`；成功 ⇒ `mark*Supported`（只翻对应位）。
/// 可跨 actor 传递的能力位标识（KeyPath 不是 Sendable，不能当 actor 方法参数）。
public enum ServerCapabilityKind: Sendable {
    case map
    case lifeSignals
    case travelEvents
    case travelPlan
    case moment
    case qrPairing
    case presence
    /// POST /health/snapshot（M37 新增；M38 起只由运行时应答翻它：404/405 ⇒ 不支持，路由存在 ⇒ 支持）。
    case healthSnapshot
}

public actor ServerCapabilityCache {
    private var cacheByServer: [String: ServerCapabilities] = [:]
    private var activeServerKey = ""

    public init() {}

    /// 归一化缓存 key：去空白 → 小写 → 去尾部 `/`（Android `normalizeServerKey` 口径）。
    public static func normalizeServerKey(_ serverURL: String) -> String {
        var key = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// 读一台服务器当前的能力快照；未探测过返回乐观默认值（serverURL 已归一化）。
    public func capabilities(for serverURL: String) -> ServerCapabilities {
        let key = Self.normalizeServerKey(serverURL)
        guard !key.isEmpty else { return ServerCapabilities() }
        return cacheByServer[key] ?? ServerCapabilities(serverURL: key)
    }

    /// 当前「生效」服务器（最后 setActiveServer / 探测过的服务器）。
    public var activeCapabilities: ServerCapabilities {
        guard !activeServerKey.isEmpty else { return ServerCapabilities() }
        return cacheByServer[activeServerKey] ?? ServerCapabilities(serverURL: activeServerKey)
    }

    /// 切换生效服务器：key 变化时清掉旧 active 状态（Android `setActiveServer`）。
    @discardableResult
    public func setActiveServer(_ serverURL: String) -> ServerCapabilities {
        let key = Self.normalizeServerKey(serverURL)
        activeServerKey = key
        if key.isEmpty { return ServerCapabilities() }
        let caps = cacheByServer[key] ?? ServerCapabilities(serverURL: key)
        cacheByServer[key] = caps
        return caps
    }

    /// 清一台（或全部）服务器的缓存，强制下次重新探测（Android `resetForServer`）。
    public func resetForServer(_ serverURL: String? = nil) {
        guard let serverURL, !Self.normalizeServerKey(serverURL).isEmpty else {
            cacheByServer.removeAll()
            activeServerKey = ""
            return
        }
        let key = Self.normalizeServerKey(serverURL)
        cacheByServer.removeValue(forKey: key)
        if activeServerKey == key { activeServerKey = "" }
    }

    /// `/health` 的 `isV2` 判据（Android `GatewayModels.kt:41-49` 逐字）：
    /// `api_version` 以 `2.` 开头 **或** 任一侧的 presence / refresh_token（beta.5 起
    /// `features` 与 `capabilities` 都参与；两侧任一 true 即 true）。
    ///
    /// `execution_path == "v2_native"` 且 `api_version == "1.0"` 的 7.5.7 样本
    /// **不是** 这里的 isV2（那是 `HealthResponse.isProtocolV2` 回答的问题）。
    public static func isV2(_ health: HealthResponse) -> Bool {
        let features = health.features
        let capabilities = health.capabilities
        return (health.apiVersion?.hasPrefix("2.") == true)
            || (features?.presence == true)
            || (features?.refreshToken == true)
            || (capabilities?.presence == true)
            || (capabilities?.refreshToken == true)
    }

    // M38：已删除 isExplicitV1Pure / isV1Pure（及 explicitV1Pure 形参）。
    // 上游 ServerCapabilities.kt:118-200 删除了「api_version 以 1. 开头就一次性关掉
    // moment / life-signals / travel」的 blanket（注释 :122-124 明写 CEP v1 网关仍可能暴露 /moment）。
    // iOS 按新口径只做「声明 true ⇒ true；否则保留旧值」；不支持由 /status 显式 false 或运行时 404/405 证明。

    /// 用 `GET /health` 的能力位更新（Android `updateFromHealth`，`ServerCapabilities.kt:118-136`）。
    ///
    /// M38 语义反转（对齐上游）：**删除 v1-pure blanket** —— 不再因为 `api_version` 以 `1.` 开头
    /// 就一次关掉 moment / life-signals / travel。上游注释（`:122-124`）明写「CEP v1 网关仍可能
    /// 在 v1.0 暴露 /moment」，因此只做「声明 true ⇒ true，否则保留旧值」。
    ///
    /// 健康快照位（M37 的 healthSnapshotSupported）**不**由 /health 推断（上游没有该位），
    /// 只由运行时探测改写（见 `ServerCapabilities.healthSnapshotSupported` 注释）。
    @discardableResult
    public func update(fromHealth health: HealthResponse, for serverURL: String) -> ServerCapabilities {
        let key = Self.normalizeServerKey(serverURL)
        guard !key.isEmpty else { return ServerCapabilities() }
        let features = health.features
        let capability = health.capabilities
        var caps = cacheByServer[key] ?? ServerCapabilities(serverURL: key)
        // beta.5：features 与 capabilities 取并集（任一侧 true ⇒ true；缺键保留旧值）。
        if features?.mapProxy == true || capability?.map == true || capability?.mapProxy == true {
            caps.mapAvailable = true
        }
        caps.lifeSignalsSupported = Self.resolve(
            current: caps.lifeSignalsSupported,
            declared: (features?.lifeSignals == true || capability?.lifeSignals == true) ? true : nil
        )
        let travelDeclared: Bool? = (features?.travel == true || features?.lifeSignals == true
            || capability?.travel == true || capability?.lifeSignals == true) ? true : nil
        caps.travelEventsSupported = Self.resolve(current: caps.travelEventsSupported, declared: travelDeclared)
        caps.travelPlanSupported = Self.resolve(current: caps.travelPlanSupported, declared: travelDeclared)
        caps.momentSupported = Self.resolve(
            current: caps.momentSupported,
            declared: (features?.moment == true || capability?.moment == true) ? true : nil
        )
        caps.qrPairingSupported = Self.resolve(
            current: caps.qrPairingSupported,
            declared: (features?.qrPairing == true || features?.qrRedeem == true
                || capability?.qrPairing == true || capability?.qrRedeem == true) ? true : nil
        )
        caps.presenceSupported = Self.resolve(
            current: caps.presenceSupported,
            declared: (features?.presence == true || capability?.presence == true) ? true : nil
        )
        caps.healthSnapshotSupported = Self.resolve(
            current: caps.healthSnapshotSupported,
            declared: (features?.healthSnapshot == true || capability?.healthSnapshot == true) ? true : nil
        )
        if features?.eventsWs == true {
            caps.eventsWsSupported = true
        }
        cacheByServer[key] = caps
        if activeServerKey.isEmpty || activeServerKey == key { activeServerKey = key }
        return caps
    }

    /// presence_update 回写地图可用态（beta.5；上游 CompanionRepositoryImpl.kt:262-278）。
    ///
    /// 语义：
    /// - 仅在该 serverURL **尚未** `statusProbed` 时生效；已探测过返回 nil，不覆盖 /status 的结论；
    /// - `effectiveMapAvailable = gating && serverHasMap`（serverHasMap = 事件里的 map 标记）；
    /// - `mapAvailable == nil` 表示事件缺键 ⇒ 不动该位（缺键不覆盖）；
    /// - 按 serverURL 隔离，与其它位写入共用同一个归一化 key。
    @discardableResult
    public func applyPresenceUpdate(
        serverURL: String,
        mapAvailable: Bool?,
        gating: Bool = true
    ) -> ServerCapabilities? {
        let key = Self.normalizeServerKey(serverURL)
        guard !key.isEmpty else { return nil }
        var caps = cacheByServer[key] ?? ServerCapabilities(serverURL: key)
        guard !caps.statusProbed else { return nil }
        if let serverHasMap = mapAvailable {
            caps.mapAvailable = gating && serverHasMap
        }
        cacheByServer[key] = caps
        if activeServerKey.isEmpty || activeServerKey == key { activeServerKey = key }
        return caps
    }

    /// 用 `GET /status` 的能力位更新（Android `updateFromStatus`，`ServerCapabilities.kt:138-200` 逐字复刻；
    /// M38 起同时消费**顶层 features 段**与 **games 段**）。
    ///
    /// 覆盖规约（与上游 `when` 分支一一对应，不再有 v1-pure blanket）：
    /// - `map`：`status.map.available || capabilities.map || features.map_proxy` 总是写回（可翻回 false）；
    /// - `games`：三流推断（`gamesAvailable` / `availableGames` / `gameProviders`）；
    /// - `life_signals`：给了值（含显式 false）就覆盖；`features.life_signals` 为 true 则置 true；否则保留；
    /// - `travel`：`capabilities.travel` 有值就覆盖；否则 `life_signals == true || features.travel ||
    ///   features.life_signals` 置 true；否则保留；
    /// - `moment` / `presence`：`capabilities` 为 true 或 `features` 为 true 才置 true（缺键保留旧值）；
    /// - `qr_pairing`：`qr_pairing ?? qr_redeem` 有值就覆盖；否则 `refresh_token == true`（capabilities）
    ///   或 `features.qr_pairing/qr_redeem` 置 true；否则保留；
    /// - `healthSnapshotSupported` **不**在此推断（上游无该位）；
    /// - 末尾 `statusProbed = true`。
    @discardableResult
    public func update(fromStatus flags: StatusCapabilityFlags, for serverURL: String) -> ServerCapabilities {
        let key = Self.normalizeServerKey(serverURL)
        guard !key.isEmpty else { return ServerCapabilities() }
        let qrDeclared = flags.qrPairing ?? flags.qrRedeem
        var current = cacheByServer[key] ?? ServerCapabilities(serverURL: key)

        current.mapAvailable = flags.mapAvailable

        // games 三流（上游 ServerCapabilities.kt:144-158 与 :269-275）。
        let enabledGames = flags.games.filter { $0.enabled != false && !$0.resolvedID.isEmpty }
        current.gamesAvailable = (flags.gamesReady || flags.gamesAvailable) && !enabledGames.isEmpty
        current.availableGames = enabledGames
        current.gameProviders = Self.inferGameProviders(declared: flags.gameProviders, games: enabledGames)

        if let declared = flags.lifeSignals {
            current.lifeSignalsSupported = declared
        } else if flags.featureLifeSignals {
            current.lifeSignalsSupported = true
        }
        let travelDeclared: Bool?
        if let declared = flags.travel {
            travelDeclared = declared
        } else if flags.lifeSignals == true || flags.featureTravel || flags.featureLifeSignals {
            travelDeclared = true
        } else {
            travelDeclared = nil
        }
        if let declared = travelDeclared {
            current.travelEventsSupported = declared
            current.travelPlanSupported = declared
        }
        if flags.moment == true || flags.featureMoment { current.momentSupported = true }
        if let declared = qrDeclared {
            current.qrPairingSupported = declared
        } else if flags.refreshToken == true || flags.featureQrPairing || flags.featureQrRedeem {
            current.qrPairingSupported = true
        }
        if flags.presence == true || flags.featurePresence { current.presenceSupported = true }
        if let declared = flags.healthSnapshot {
            current.healthSnapshotSupported = declared
        } else if flags.featureHealthSnapshot {
            current.healthSnapshotSupported = true
        }
        if flags.featureEventsWs {
            current.eventsWsSupported = true
        }
        if let catalog = flags.extensionCatalog {
            current.extensionCatalog = catalog
        }
        current.statusProbed = true
        cacheByServer[key] = current
        if activeServerKey.isEmpty || activeServerKey == key { activeServerKey = key }
        return current
    }

    /// games providers 推断（上游 `ServerCapabilities.kt:146-158`）：先放服务端声明值（trim 后非空），
    /// 再按每个 enabled 游戏推断 —— `engine` 非空 ⇒ engine；`resolvedID` 以 `native_v2:` 开头 ⇒
    /// `native_v2`；其余 ⇒ `external_plugin`（顺序 engine → native_v2 → external_plugin）。
    static func inferGameProviders(declared: [String], games: [GameDescriptor]) -> Set<String> {
        var providers = Set<String>()
        for provider in declared {
            let clean = provider.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { providers.insert(clean) }
        }
        for game in games {
            let engine = game.engine?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !engine.isEmpty {
                providers.insert(engine)
            } else if game.resolvedID.lowercased().hasPrefix("native_v2:") {
                providers.insert("native_v2")
            } else {
                providers.insert("external_plugin")
            }
        }
        return providers
    }

    /// Android `if (declared == true) true else current`（`ServerCapabilities.kt:125-135` 覆盖规约）。
    private static func resolve(current: Bool, declared: Bool?) -> Bool {
        declared == true ? true : current
    }

    /// 通用能力位写入（mark* 的唯一实现点；Android 12 个 mark 方法等价物）。
    @discardableResult
    public func set(_ keyPath: WritableKeyPath<ServerCapabilities, Bool>, to value: Bool, for serverURL: String) -> ServerCapabilities? {
        let key = Self.normalizeServerKey(serverURL)
        guard !key.isEmpty else { return nil }
        var caps = cacheByServer[key] ?? ServerCapabilities(serverURL: key)
        caps[keyPath: keyPath] = value
        cacheByServer[key] = caps
        if activeServerKey.isEmpty || activeServerKey == key { activeServerKey = key }
        return caps
    }

    /// 发送端（GatewayClient）的唯一写入口：Kind 是 Sendable，可安全跨 actor。
    @discardableResult
    public func mark(_ kind: ServerCapabilityKind, _ value: Bool, for serverURL: String) -> ServerCapabilities? {
        let keyPath: WritableKeyPath<ServerCapabilities, Bool>
        switch kind {
        case .map: keyPath = \.mapAvailable
        case .lifeSignals: keyPath = \.lifeSignalsSupported
        case .travelEvents: keyPath = \.travelEventsSupported
        case .travelPlan: keyPath = \.travelPlanSupported
        case .moment: keyPath = \.momentSupported
        case .qrPairing: keyPath = \.qrPairingSupported
        case .presence: keyPath = \.presenceSupported
        case .healthSnapshot: keyPath = \.healthSnapshotSupported
        }
        return set(keyPath, to: value, for: serverURL)
    }

    public func markMomentUnsupported(for serverURL: String) { set(\.momentSupported, to: false, for: serverURL) }
    public func markMomentSupported(for serverURL: String) { set(\.momentSupported, to: true, for: serverURL) }
    public func markTravelEventsUnsupported(for serverURL: String) { set(\.travelEventsSupported, to: false, for: serverURL) }
    public func markTravelEventsSupported(for serverURL: String) { set(\.travelEventsSupported, to: true, for: serverURL) }
    public func markTravelPlanUnsupported(for serverURL: String) { set(\.travelPlanSupported, to: false, for: serverURL) }
    public func markTravelPlanSupported(for serverURL: String) { set(\.travelPlanSupported, to: true, for: serverURL) }
    public func markPresenceUnsupported(for serverURL: String) { set(\.presenceSupported, to: false, for: serverURL) }
    public func markPresenceSupported(for serverURL: String) { set(\.presenceSupported, to: true, for: serverURL) }
    public func markHealthSnapshotUnsupported(for serverURL: String) { set(\.healthSnapshotSupported, to: false, for: serverURL) }
    public func markHealthSnapshotSupported(for serverURL: String) { set(\.healthSnapshotSupported, to: true, for: serverURL) }
    public func markLifeSignalsUnsupported(for serverURL: String) { set(\.lifeSignalsSupported, to: false, for: serverURL) }
    public func markLifeSignalsSupported(for serverURL: String) { set(\.lifeSignalsSupported, to: true, for: serverURL) }
}
