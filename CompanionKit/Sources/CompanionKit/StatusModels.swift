import Foundation

/// 「/health」与「/status」**共用**的顶层 features 能力位（11 键，上游 GatewayFeaturesV2
/// GatewayModels.kt:47-60；/health 挂在 GatewayHealthData.features，/status 挂在
/// GatewayStatusData.features（:116），两侧字段逐字相同 ⇒ iOS 只保留这一个类型，避免两套真相。
///
/// 全部可选：7.5.7/7.5.8 的 /health 不返回该段（nil）；/status 缺失该段等价于全 false
///（Android DTO 用非空默认值 GatewayFeaturesV2()）。
public struct GatewayFeatures: Decodable, Equatable, Sendable {
    public let presence: Bool?
    public let refreshToken: Bool?
    public let qrRedeem: Bool?
    public let qrPairing: Bool?
    public let mapProxy: Bool?
    public let moment: Bool?
    public let lifeSignals: Bool?
    public let travel: Bool?
    public let locationPreview: Bool?
    public let activityV2: Bool?
    public let eventsWs: Bool?
    /// PR #1324：跨平台健康快照端点 POST /health/snapshot 显式能力位。
    public let healthSnapshot: Bool?

    enum CodingKeys: String, CodingKey {
        case presence
        case refreshToken = "refresh_token"
        case qrRedeem = "qr_redeem"
        case qrPairing = "qr_pairing"
        case mapProxy = "map_proxy"
        case moment
        case lifeSignals = "life_signals"
        case travel
        case locationPreview = "location_preview"
        case activityV2 = "activity_v2"
        case eventsWs = "events_ws"
        case healthSnapshot = "health_snapshot"
    }
}

/// 旧名保留：M35/M36 代码与文档写 HealthFeatures，就是同一个类型（/health 是它最早的来源）。
public typealias HealthFeatures = GatewayFeatures

/// GET /health 响应（data 部分）。
///
/// 实测（docs/12 §2 表 #1）：7.5.7 返回 `api_version = "1.0"`，但 `execution_path = "v2_native"`；
/// 是否 V2 必须以 `execution_path`（或 `reality.managed_by_v2`）判定，**不能**看 `api_version` 前缀。
public struct HealthResponse: Decodable, Equatable, Sendable {
    public let service: String?
    public let apiVersion: String?
    public let minSupportedAPIVersion: String?
    public let pairingRequired: Bool?
    public let owner: String?
    public let executionPath: String?
    public let gatewayVersion: String?
    /// V2 快照里可能出现的显式标志（7.5.7 的 /health 不返回，V2 host 可能返回）。
    public let managedByV2: Bool?
    public let features: GatewayFeatures?
    /// 上游 beta.5 新增：/health 的 capabilities（GatewayModels.kt:42）。
    /// 与 /status.capabilities 同一类型 CapabilitySet；缺失/类型不符一律 nil，
    /// 且不参与清零：update(fromHealth:) 只把 true 并进已有能力位。
    public let capabilities: CapabilitySet?
    /// PR #1323：服务端显式声明支持的移动端平台集合（如 ["android", "ios"]）。
    public let supportedPlatforms: [String]?

    enum CodingKeys: String, CodingKey {
        case service
        case apiVersion = "api_version"
        case minSupportedAPIVersion = "min_supported_api_version"
        case pairingRequired = "pairing_required"
        case owner
        case executionPath = "execution_path"
        case gatewayVersion = "gateway_version"
        case managedByV2 = "managed_by_v2"
        case features
        case capabilities
        case supportedPlatforms = "supported_platforms"
    }

    /// 逐键容错解码：任一键缺失或类型不符都只降级为 nil，不抛错（并集语义的前置条件）。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(type, forKey: key)) ?? nil
        }
        service = value(String.self, .service)
        apiVersion = value(String.self, .apiVersion)
        minSupportedAPIVersion = value(String.self, .minSupportedAPIVersion)
        pairingRequired = value(Bool.self, .pairingRequired)
        owner = value(String.self, .owner)
        executionPath = value(String.self, .executionPath)
        gatewayVersion = value(String.self, .gatewayVersion)
        managedByV2 = value(Bool.self, .managedByV2)
        features = value(GatewayFeatures.self, .features)
        capabilities = value(CapabilitySet.self, .capabilities)
        supportedPlatforms = value([String].self, .supportedPlatforms)
    }

    /// 协议代际判定：`execution_path` 含 "v2" 或 `managed_by_v2 == true` 即 V2；
    /// 其次是 V2 独有 features 位。**api_version 一律不参与判定**（7.5.7 = "1.0" 但已是 v2_native）。
    public var isProtocolV2: Bool {
        if let path = executionPath, path.lowercased().contains("v2") { return true }
        if managedByV2 == true { return true }
        guard let features else { return false }
        return features.presence == true || features.refreshToken == true
    }
}

/// GET /status 的能力位集合（Android `GatewayCapabilities`（`GatewayModels.kt:142-164`）同名逐字）。
///
/// 12 个 V1 业务位 + 8 个 V2 能力位。**所有键缺失一律 nil（不是 false）**：
/// `updateFromStatus` 必须区分「服务端明确说 false」与「服务端没报这个键」——
/// 前者覆盖能力位，后者保留旧值（上游语义见 `ServerCapabilities.kt:153-204`，docs/15 §7）。
public struct CapabilitySet: Decodable, Equatable, Sendable {
    public let room: Bool?
    public let call: Bool?
    public let watch: Bool?
    public let novel: Bool?
    public let work: Bool?
    public let invite: Bool?
    public let join: Bool?
    public let location: Bool?
    public let telemetry: Bool?
    public let activity: Bool?
    public let screenUpload: Bool?
    public let games: Bool?
    /// `/map/*` 代理（服务端可能给裸布尔，也可能给 `{available|enabled}` 对象）。
    public let map: Bool?
    /// `map_proxy`（上游 GatewayCapabilities map_proxy；beta.5 的 updateFromHealth 会读它）。
    public let mapProxy: Bool?
    public let presence: Bool?
    public let moment: Bool?
    public let lifeSignals: Bool?
    public let travel: Bool?
    public let qrPairing: Bool?
    public let qrRedeem: Bool?
    public let refreshToken: Bool?
    public let healthSnapshot: Bool?

    enum CodingKeys: String, CodingKey {
        case room, call, watch, novel, work, invite, join, location, telemetry, activity, games
        case screenUpload = "screen_upload"
        case map, presence, moment, travel
        case mapProxy = "map_proxy"
        case lifeSignals = "life_signals"
        case qrPairing = "qr_pairing"
        case qrRedeem = "qr_redeem"
        case refreshToken = "refresh_token"
        case healthSnapshot = "health_snapshot"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) -> Bool? {
            (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? nil
        }
        room = flag(.room)
        call = flag(.call)
        watch = flag(.watch)
        novel = flag(.novel)
        work = flag(.work)
        invite = flag(.invite)
        join = flag(.join)
        location = flag(.location)
        telemetry = flag(.telemetry)
        activity = flag(.activity)
        screenUpload = flag(.screenUpload)
        games = flag(.games)
        presence = flag(.presence)
        moment = flag(.moment)
        lifeSignals = flag(.lifeSignals)
        travel = flag(.travel)
        qrPairing = flag(.qrPairing)
        qrRedeem = flag(.qrRedeem)
        refreshToken = flag(.refreshToken)
        healthSnapshot = flag(.healthSnapshot)
        // Android `FlexibleCapabilityFlagSerializer`：`"map": false` 与 `"map": {"available": false}`
        // 两种形态都接受；对象里的 `enabled` 是第二兜底。
        if let plain = flag(.map) {
            map = plain
        } else if let nested = (try? c.decodeIfPresent(FlexibleCapabilityFlag.self, forKey: .map)) ?? nil {
            map = nested.available ?? nested.enabled
        } else {
            map = nil
        }
        mapProxy = flag(.mapProxy)
    }

    /// `map` 的嵌套对象形态（Android `GatewayModels.kt:120-139`）。
    private struct FlexibleCapabilityFlag: Decodable {
        let available: Bool?
        let enabled: Bool?
    }
}

/// /status 里的 together 段。blockers/reason 是中文人话（不是 machine code），只能展示或按「非空=有阻塞」判断。
public struct TogetherStatus: Decodable, Equatable {
    public let available: Bool?
    public let enabled: Bool?
    public let running: Bool?
    public let execution: String?
    public let ready: Bool?
    public let modes: [String]?
    public let reason: String?
    public let blockers: [String]?
    public let capabilities: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case available, enabled, running, execution, ready, modes, reason, blockers, capabilities
    }
}

/// games.games[] 的真实元素（服务端对象数组，不是字符串数组；docs/12 §2.1、fixtures README §4-11）。
///
/// 字段集与上游 GameDescriptor（GatewayModels.kt:190-213）逐字对齐：M38 补齐 M36 缺失的
/// 目录元数据（category/tags/engine/source/min_players/max_players/supports_lite_ui）与
/// 身份别名（type/id/name/title/icon，上游 resolvedId/resolvedTitle 的原料）。
/// 全部 decodeIfPresent：旧网关只发 5 键时其余为 nil，未知键安全丢弃（R6）。
public struct GameDescriptor: Decodable, Equatable, Sendable {
    public let gameType: String?
    public let label: String?
    public let description: String?
    public let enabled: Bool?
    public let mode: String?
    public let type: String?
    public let id: String?
    public let name: String?
    public let title: String?
    public let icon: String?
    public let category: String?
    public let tags: [String]?
    public let engine: String?
    public let source: String?
    public let minPlayers: Int?
    public let maxPlayers: Int?
    public let supportsLiteUI: Bool?

    enum CodingKeys: String, CodingKey {
        case gameType = "game_type"
        case label, description, enabled, mode, type, id, name, title, icon, category, tags, engine, source
        case minPlayers = "min_players"
        case maxPlayers = "max_players"
        case supportsLiteUI = "supports_lite_ui"
    }

    public init(
        gameType: String? = nil, label: String? = nil, description: String? = nil,
        enabled: Bool? = nil, mode: String? = nil, type: String? = nil, id: String? = nil,
        name: String? = nil, title: String? = nil, icon: String? = nil, category: String? = nil,
        tags: [String]? = nil, engine: String? = nil, source: String? = nil,
        minPlayers: Int? = nil, maxPlayers: Int? = nil, supportsLiteUI: Bool? = nil
    ) {
        self.gameType = gameType
        self.label = label
        self.description = description
        self.enabled = enabled
        self.mode = mode
        self.type = type
        self.id = id
        self.name = name
        self.title = title
        self.icon = icon
        self.category = category
        self.tags = tags
        self.engine = engine
        self.source = source
        self.minPlayers = minPlayers
        self.maxPlayers = maxPlayers
        self.supportsLiteUI = supportsLiteUI
    }

    /// 上游 resolvedId（GatewayModels.kt:210）：game_type → type → id，第一个非空者。
    /// games 三流推断与 catalog 去重都以它为准（空串 = 该条目没有可用 id，不计入 availableGames）。
    public var resolvedID: String {
        for candidate in [gameType, type, id] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return ""
    }

    /// 上游 resolvedTitle（:211）：label → name → title → resolvedId。
    public var resolvedTitle: String {
        for candidate in [label, name, title] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return resolvedID
    }
}

/// /status 里的 games 段。
///
/// 兼容三种形态：
/// 1. 7.6.0+ 外置 CEP 游戏 Provider：`game_items` 为完整对象数组，`games` 为字符串数组（优先使用 `game_items`）；
/// 2. 7.5.7–7.5.10 网关：`games` 为 `[{game_type,label,description,enabled,mode}]` 对象数组；
/// 3. spec 旧快照：`games` 为 `["tictactoe"]` 字符串数组兜底。
public struct GamesStatus: Decodable, Equatable {
    public let available: Bool?
    public let enabled: Bool?
    public let running: Bool?
    public let ready: Bool?
    public let games: [GameDescriptor]?
    public let blockers: [String]?
    /// 服务端声明的游戏引擎/provider 列表（M38；上游 GamesStatus.providers GatewayModels.kt:186）。
    public let providers: [String]?
    /// 7.6.0+ 外置 CEP 游戏引擎与 provider_id（如 `external_game_companion` / `astrbot_plugin_game_companion`）。
    public let engine: String?
    public let providerID: String?

    enum CodingKeys: String, CodingKey {
        case available, enabled, running, ready, games, blockers, providers, engine
        case gameItems = "game_items"
        case providerID = "provider_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? nil
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil
        running = (try? c.decodeIfPresent(Bool.self, forKey: .running)) ?? nil
        ready = (try? c.decodeIfPresent(Bool.self, forKey: .ready)) ?? nil
        blockers = (try? c.decodeIfPresent([String].self, forKey: .blockers)) ?? nil
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine)) ?? nil
        providerID = (try? c.decodeIfPresent(String.self, forKey: .providerID)) ?? nil
        var parsedProviders = (try? c.decodeIfPresent([String].self, forKey: .providers)) ?? nil
        if (parsedProviders == nil || parsedProviders?.isEmpty == true),
           let pid = providerID?.trimmingCharacters(in: .whitespacesAndNewlines), !pid.isEmpty {
            parsedProviders = [pid]
        }
        providers = parsedProviders
        if let richItems = (try? c.decodeIfPresent([GameDescriptor].self, forKey: .gameItems)) ?? nil,
           !richItems.isEmpty {
            games = richItems
        } else if let descriptors = (try? c.decodeIfPresent([GameDescriptor].self, forKey: .games)) ?? nil {
            games = descriptors
        } else if let names = (try? c.decodeIfPresent([String].self, forKey: .games)) ?? nil {
            games = names.map { GameDescriptor(gameType: $0) }
        } else {
            games = nil
        }
    }

    /// 游戏类型清单（兼容旧 DTO 的 `[String]` 消费方式）。
    public var gameTypes: [String] { (games ?? []).compactMap(\.gameType) }
}

/// /status 里的 location 段（真实快照字段见 docs/12 §2.1、M:933-954）。
public struct StatusLocation: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let latitude: Double?
    public let longitude: Double?
    public let accuracyM: Double?
    public let altitudeM: Double?
    public let speedMps: Double?
    public let bearing: Double?
    public let label: String?
    public let place: JSONValue?
    public let capturedAt: Double?
    public let receivedAt: Double?
    public let arrivedAt: Double?
    public let staySeconds: Double?
    public let ageSeconds: Double?
    public let source: String?
    /// spec 快照遗留字段：7.5.7 **不返回**（真实用 available/received_at 表达同一语义），仅为旧样本兼容保留。
    public let sharing: Bool?
    /// spec 快照遗留字段：7.5.7 **不返回**（真实用 received_at/captured_at/age_seconds）。
    public let updatedAt: Double?

    enum CodingKeys: String, CodingKey {
        case available, reason, latitude, longitude, label, place, source
        case accuracyM = "accuracy_m"
        case altitudeM = "altitude_m"
        case speedMps = "speed_mps"
        case bearing
        case capturedAt = "captured_at"
        case receivedAt = "received_at"
        case arrivedAt = "arrived_at"
        case staySeconds = "stay_seconds"
        case ageSeconds = "age_seconds"
        case sharing
        case updatedAt = "updated_at"
    }
}

/// /status 里的 device 段（真实快照字段见 docs/12 §2.1、M:1157）。
public struct StatusDevice: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let online: Bool?
    public let deviceName: String?
    public let platform: String?
    public let appState: String?
    public let batteryPercent: Double?
    public let charging: Bool?
    public let capturedAt: Double?
    public let lastReportAt: Double?
    public let ageSeconds: Double?
    public let stale: Bool?
    public let source: String?

    enum CodingKeys: String, CodingKey {
        case available, reason, online, platform, charging, stale, source
        case deviceName = "device_name"
        case appState = "app_state"
        case batteryPercent = "battery_percent"
        case capturedAt = "captured_at"
        case lastReportAt = "last_report_at"
        case ageSeconds = "age_seconds"
    }
}

/// /status 里的 activity 段（无上报时为 `{available:false, reason:"no_recent_activity"}`）。
public struct StatusActivity: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let appID: String?
    public let appLabel: String?
    public let displayTitle: String?
    public let category: String?
    public let appState: String?
    public let privacyMode: String?

    enum CodingKeys: String, CodingKey {
        case available, reason, category
        case appID = "app_id"
        case appLabel = "app_label"
        case displayTitle = "display_title"
        case appState = "app_state"
        case privacyMode = "privacy_mode"
    }
}

/// /status 里的 telemetry 段（docs/12 §2.1 此前未建模；7.5.7 无上报时为 {available:false,reason}）。
public struct StatusTelemetry: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    /// 测量数组的宽松建模（服务端字段本轮未逐字段取证，先按 JSONValue 容纳）。
    public let measurements: [JSONValue]?

    enum CodingKeys: String, CodingKey { case available, reason, measurements }
}

/// /status 里的 screen 段（docs/12 §2.1、M:1107-1114）。
public struct StatusScreen: Decodable, Equatable {
    public let available: Bool?
    public let streaming: Bool?
    public let online: Bool?
    public let clientID: String?
    public let ageSeconds: Double?
    public let lastReportAt: Double?
    public let reason: String?

    enum CodingKeys: String, CodingKey {
        case available, streaming, online, reason
        case clientID = "client_id"
        case ageSeconds = "age_seconds"
        case lastReportAt = "last_report_at"
    }
}

/// connections.devices[] 的单台已配对设备（M:1116-1134）。
public struct ConnectedDevice: Decodable, Equatable {
    public let deviceName: String?
    public let pairedAt: Double?
    public let lastSeenAt: Double?
    public let ageSeconds: Double?
    public let online: Bool?
    public let reports: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case pairedAt = "paired_at"
        case lastSeenAt = "last_seen_at"
        case ageSeconds = "age_seconds"
        case online, reports
    }
}

/// /status 里的 connections 段：服务端视角的会话/设备连接快照（M:1116-1134）。
public struct StatusConnections: Decodable, Equatable {
    public let owner: String?
    public let executionPath: String?
    public let activeSessions: Int?
    public let devices: [ConnectedDevice]?

    enum CodingKeys: String, CodingKey {
        case owner, devices
        case executionPath = "execution_path"
        case activeSessions = "active_sessions"
    }
}

/// reality.mobile 子块：移动网关的 TTL / 限流参数（客户端应读这里而不是写死）。
public struct StatusRealityMobile: Decodable, Equatable {
    public let enabled: Bool?
    public let running: Bool?
    public let host: String?
    public let port: Int?
    public let pairingConfigured: Bool?
    public let sessionTTLHours: Double?
    public let locationTTLSeconds: Double?
    public let telemetryEnabled: Bool?
    public let telemetryTTLSeconds: Double?
    public let activityEnabled: Bool?
    public let activityTTLSeconds: Double?
    public let screenUploadEnabled: Bool?
    public let activeSessions: Int?
    public let allowPromptCoordinates: Bool?

    enum CodingKeys: String, CodingKey {
        case enabled, running, host, port
        case pairingConfigured = "pairing_configured"
        case sessionTTLHours = "session_ttl_hours"
        case locationTTLSeconds = "location_ttl_seconds"
        case telemetryEnabled = "telemetry_enabled"
        case telemetryTTLSeconds = "telemetry_ttl_seconds"
        case activityEnabled = "activity_enabled"
        case activityTTLSeconds = "activity_ttl_seconds"
        case screenUploadEnabled = "screen_upload_enabled"
        case activeSessions = "active_sessions"
        case allowPromptCoordinates = "allow_prompt_coordinates"
    }
}

/// /status 里的 reality 段（V2 host 快照；其中 `managed_by_v2` 是代际判据之一）。
/// audio/camera 结构本轮未逐字段取证，先按 JSONValue 宽松容纳。
public struct StatusReality: Decodable, Equatable {
    public let available: Bool?
    public let enabled: Bool?
    public let owner: String?
    public let executionPath: String?
    public let managedByV2: Bool?
    public let cameraEnabled: Bool?
    public let homeEnabled: Bool?
    public let homeAvailable: Bool?
    public let healthEnabled: Bool?
    /// 真实类型是 int（M；实测 16 = 已注册用户数），不是数组。
    public let users: Int?
    public let audio: JSONValue?
    public let camera: JSONValue?
    public let mobile: StatusRealityMobile?

    enum CodingKeys: String, CodingKey {
        case available, enabled, owner, users, audio, camera, mobile
        case executionPath = "execution_path"
        case managedByV2 = "managed_by_v2"
        case cameraEnabled = "camera_enabled"
        case homeEnabled = "home_enabled"
        case homeAvailable = "home_available"
        case healthEnabled = "health_enabled"
    }
}

/// /status 里的 map 段；7.5.7 **不返回**（客户端多声明的 V2 预留块），全部可选。
public struct MapStatus: Decodable, Equatable {
    public let available: Bool?
    public let featureMode: String?
    public let healthy: Bool?

    enum CodingKeys: String, CodingKey {
        case available
        case featureMode = "feature_mode"
        case healthy
    }
}

// MARK: - CEP v1 移动扩展目录（private_companion 7.6.0+ GET /extensions & /status.data.extensions）

public struct CEPGatewayExtensionItem: Decodable, Equatable, Sendable {
    public let namespace: String
    public let prefix: String
    public let hasWS: Bool?
    public let manifest: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case namespace, prefix, manifest
        case hasWS = "has_ws"
    }

    public init(namespace: String, prefix: String, hasWS: Bool? = nil, manifest: [String: JSONValue]? = nil) {
        self.namespace = namespace
        self.prefix = prefix
        self.hasWS = hasWS
        self.manifest = manifest
    }
}

public struct CEPMobileActionItem: Decodable, Equatable, Sendable {
    public let action: String
    public let description: String?

    public init(action: String, description: String? = nil) {
        self.action = action
        self.description = description
    }
}

public struct CEPMediaResolverItem: Decodable, Equatable, Sendable {
    public let providerID: String
    public let namespace: String?
    public let priority: Int?

    enum CodingKeys: String, CodingKey {
        case namespace, priority
        case providerID = "provider_id"
    }

    public init(providerID: String, namespace: String? = nil, priority: Int? = nil) {
        self.providerID = providerID
        self.namespace = namespace
        self.priority = priority
    }
}

public struct CEPGameProviderItem: Decodable, Equatable, Sendable {
    public let providerID: String
    public let namespace: String?

    enum CodingKeys: String, CodingKey {
        case namespace
        case providerID = "provider_id"
    }

    public init(providerID: String, namespace: String? = nil) {
        self.providerID = providerID
        self.namespace = namespace
    }
}

public struct CEPExtensionCatalog: Decodable, Equatable, Sendable {
    public let cepVersion: String?
    public let gatewayExtensions: [CEPGatewayExtensionItem]
    public let actions: [String: [CEPMobileActionItem]]
    public let mediaResolvers: [CEPMediaResolverItem]
    public let gameProviders: [CEPGameProviderItem]

    enum CodingKeys: String, CodingKey {
        case actions
        case cepVersion = "cep_version"
        case gatewayExtensions = "gateway_extensions"
        case mediaResolvers = "media_resolvers"
        case gameProviders = "game_providers"
    }

    public init(
        cepVersion: String? = "cep.v1",
        gatewayExtensions: [CEPGatewayExtensionItem] = [],
        actions: [String: [CEPMobileActionItem]] = [:],
        mediaResolvers: [CEPMediaResolverItem] = [],
        gameProviders: [CEPGameProviderItem] = []
    ) {
        self.cepVersion = cepVersion
        self.gatewayExtensions = gatewayExtensions
        self.actions = actions
        self.mediaResolvers = mediaResolvers
        self.gameProviders = gameProviders
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cepVersion = (try? c.decodeIfPresent(String.self, forKey: .cepVersion)) ?? nil
        gatewayExtensions = (try? c.decodeIfPresent([CEPGatewayExtensionItem].self, forKey: .gatewayExtensions)) ?? []
        actions = (try? c.decodeIfPresent([String: [CEPMobileActionItem]].self, forKey: .actions)) ?? [:]
        mediaResolvers = (try? c.decodeIfPresent([CEPMediaResolverItem].self, forKey: .mediaResolvers)) ?? []
        gameProviders = (try? c.decodeIfPresent([CEPGameProviderItem].self, forKey: .gameProviders)) ?? []
    }

    public func hasAction(namespace: String, action: String) -> Bool {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return actions[ns]?.contains(where: { $0.action == action }) == true
    }

    public var isEmpty: Bool {
        gatewayExtensions.isEmpty && actions.isEmpty && mediaResolvers.isEmpty && gameProviders.isEmpty
    }

    public var activeNamespaces: [String] {
        var set = Set<String>()
        for item in gatewayExtensions where !item.namespace.isEmpty { set.insert(item.namespace) }
        for ns in actions.keys where !ns.isEmpty { set.insert(ns) }
        for item in mediaResolvers { if let ns = item.namespace, !ns.isEmpty { set.insert(ns) } }
        for item in gameProviders { if let ns = item.namespace, !ns.isEmpty { set.insert(ns) } }
        return set.sorted()
    }
}

/// `POST /ext/{namespace}/{action}` 响应 data 信封。
public struct CEPActionResponse: Decodable, Equatable, Sendable {
    public let namespace: String
    public let action: String
    public let result: JSONValue?
}

/// GET /status 的 data：iOS 的主数据源（真实 13 键，见 docs/12 §2.1），必须容忍未知字段与部分缺失。
public struct StatusData: Decodable, Equatable {
    public let apiVersion: String?
    public let paired: Bool?
    public let userID: String?
    public let connections: StatusConnections?
    public let reality: StatusReality?
    public let location: StatusLocation?
    public let device: StatusDevice?
    public let activity: StatusActivity?
    public let telemetry: StatusTelemetry?
    public let screen: StatusScreen?
    public let together: TogetherStatus?
    public let games: GamesStatus?
    /// V2 预留下的 map 段（7.5.7 从不返回，恒 nil）。
    public let map: MapStatus?
    public let capabilities: CapabilitySet?
    /// 顶层 features 段（M38；上游 GatewayStatusData.features GatewayModels.kt:116）。
    /// 与 /health.features 同类型同字段（GatewayFeatures）⇒ 能力位只有一个真相来源。
    public let features: GatewayFeatures?
    /// 7.6.0+ CEP v1 生态扩展目录（存在活跃扩展时由服务端随 /status 下发）。
    public let extensions: CEPExtensionCatalog?

    enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version"
        case paired
        case userID = "user_id"
        case connections, reality, location, device, activity, telemetry, screen
        case together, games, map, capabilities, features, extensions
    }

    /// 真实代际判据：connections.execution_path / reality.managed_by_v2 任一表明 V2 原生。
    /// **不看 api_version**（7.5.7 返回 "1.0" 却是 v2_native）。
    public var isV2Native: Bool {
        if let path = connections?.executionPath, path.lowercased().contains("v2") { return true }
        if let path = reality?.executionPath, path.lowercased().contains("v2") { return true }
        if reality?.managedByV2 == true { return true }
        return false
    }
}
