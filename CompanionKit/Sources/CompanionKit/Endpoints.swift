import Foundation

/// 一个网关端点：路径 + 是否在公开服务端 v7.5.2 存在。
///
/// availableOnV752 = false 即“客户端实现了、服务端没有”的 V2 端点；
/// 调用方收到 404/405 必须静默降级（不弹错、不重试、写能力位）。
public struct GatewayEndpoint: Sendable, Equatable {
    public let path: String
    public let availableOnV752: Bool

    public init(_ path: String, availableOnV752: Bool = true) {
        self.path = path
        self.availableOnV752 = availableOnV752
    }

    public var isV2Only: Bool { !availableOnV752 }
}

/// 端点路径集中一处（R1：先登记后实现）。注释标出公开服务端 v7.5.2 缺失者。
public enum Endpoints {
    // MARK: v7.5.2 原生（V1 一等公民）
    public static let health = GatewayEndpoint("/health")
    public static let pair = GatewayEndpoint("/pair")
    public static let status = GatewayEndpoint("/status")
    public static let snapshot = GatewayEndpoint("/snapshot")
    public static let persona = GatewayEndpoint("/persona")
    public static let location = GatewayEndpoint("/location")
    public static let locationHeartbeat = GatewayEndpoint("/location/heartbeat")
    public static let locationRevoke = GatewayEndpoint("/location/revoke")
    public static let deviceStatus = GatewayEndpoint("/device/status")
    public static let deviceActivity = GatewayEndpoint("/device/activity")
    public static let telemetry = GatewayEndpoint("/telemetry")
    public static let screenHeartbeat = GatewayEndpoint("/screen/heartbeat")
    public static let sessionClose = GatewayEndpoint("/session/close")
    public static let roomPrepare = GatewayEndpoint("/room/prepare")
    public static let roomCreate = GatewayEndpoint("/room/create")
    public static let roomInvite = GatewayEndpoint("/room/invite")
    public static let roomJoin = GatewayEndpoint("/room/join")
    public static let gameRoomCreate = GatewayEndpoint("/game/room/create")
    /// `POST /game/room/{room_id}/rematch`：原生「再来一局」（上游 `GatewayApiClient.kt:994-1018`，path :1014）。
    /// 与 `NativeGameRematch` 的 `POST /api/native/{ticket}/rematch` **不是同一个端点**。
    /// 路径含动态 `{room_id}`，不能进 `all` 逐条探测，故单列 `dynamicEndpoints`。
    public static let gameRoomRematch = GatewayEndpoint("/game/room/{room_id}/rematch", availableOnV752: false)
    /// 房间 WS：`GET /ws`，7.5.7 **唯一注册**的 WS；代理到 together 服务，仅 `mobile.proxy_rooms` 开启时可用（docs/12 §3）。
    public static let roomWebSocket = GatewayEndpoint("/ws")
    public static let avatar = GatewayEndpoint("/avatar")
    public static let novelsImport = GatewayEndpoint("/api/novels/import")

    // MARK: 仅 V2 有（v7.5.2 全 404 → 静默降级）
    public static let authPair = GatewayEndpoint("/auth/pair", availableOnV752: false)
    public static let authRefresh = GatewayEndpoint("/auth/refresh", availableOnV752: false)
    public static let authQrRedeem = GatewayEndpoint("/auth/qr-redeem", availableOnV752: false)
    public static let authDevices = GatewayEndpoint("/auth/devices", availableOnV752: false)
    public static let authRevoke = GatewayEndpoint("/auth/revoke", availableOnV752: false)
    public static let companionPresence = GatewayEndpoint("/companion/presence", availableOnV752: false)
    public static let moment = GatewayEndpoint("/moment", availableOnV752: false)
    public static let deviceLifeSignals = GatewayEndpoint("/device/life-signals", availableOnV752: false)
    public static let travelEvent = GatewayEndpoint("/travel/event", availableOnV752: false)
    public static let travelPlan = GatewayEndpoint("/travel/plan", availableOnV752: false)
    /// `/events/ws`：7.5.7 **不存在**（M 路由表 2683-2695 无此路径，全仓 0 命中）；
    /// 保留为 V2 预留常量，7.5.7 上**不得启动**（docs/12 §3）。事件推送能力位只能由服务端 V2 未来提供。
    public static let eventsWebSocket = GatewayEndpoint("/events/ws", availableOnV752: false)
    public static let mapHealth = GatewayEndpoint("/map/health", availableOnV752: false)
    public static let mapScene = GatewayEndpoint("/map/api/scene", availableOnV752: false)
    public static let mapBootstrap = GatewayEndpoint("/map/api/bootstrap", availableOnV752: false)
    public static let mapState = GatewayEndpoint("/map/api/state", availableOnV752: false)
    public static let mapSceneChat = GatewayEndpoint("/map/api/scene/chat", availableOnV752: false)
    public static let mapPresenceAction = GatewayEndpoint("/map/api/presence/action", availableOnV752: false)
    /// `/health/snapshot`：健康快照上报（docs/13 §3）。7.5.7 无此路由（M:2683 路由表 0 命中）→
    /// 404/405 → `.endpointUnavailable` 静默降级，只在本机留存待发快照，**不得**声称已上报。
    public static let healthSnapshot = GatewayEndpoint("/health/snapshot", availableOnV752: false)

    // MARK: CEP v1 移动枢纽（private_companion 7.6.0+）
    /// `GET /extensions`：读取活跃 CEP v1 生态扩展目录（gateway_extensions / actions / media_resolvers / game_providers）。
    public static let extensions = GatewayEndpoint("/extensions", availableOnV752: false)
    /// `POST /ext/{namespace}/{action}`：调用生态插件注册的移动端动作 RPC（动态路径）。
    public static let extAction = GatewayEndpoint("/ext/{namespace}/{action}", availableOnV752: false)

    /// 全量清单（用于能力探测与文档核对：7.5.7 原生 21 条 + V2-only 18 条）。
    public static let all: [GatewayEndpoint] = [
        health, pair, status, snapshot, persona, location, locationHeartbeat, locationRevoke,
        deviceStatus, deviceActivity, telemetry, screenHeartbeat, sessionClose, roomPrepare,
        roomCreate, roomInvite, roomJoin, gameRoomCreate, roomWebSocket, avatar, novelsImport,
        authPair, authRefresh, authQrRedeem, authDevices, authRevoke, companionPresence,
        moment, deviceLifeSignals, travelEvent, travelPlan, eventsWebSocket, mapHealth,
        mapScene, mapBootstrap, mapState, mapSceneChat, mapPresenceAction, healthSnapshot,
    ]

    /// 含路径参数的端点（不参与逐条能力探测，与 `all` 的静态路径清单分开）。
    public static let dynamicEndpoints: [GatewayEndpoint] = [gameRoomRematch, extAction]

    /// CEP v1 移动枢纽端点清单（7.6.0+）。
    public static let cepEndpoints: [GatewayEndpoint] = [extensions, extAction]

    /// 裸路径前缀：7.5.7 的**正式可用路径**（官方检查脚本 C:76-121 全程 `base + "/health"`）。
    /// base = `http://host:6322` 时直接拼端点 path；这也是客户端默认口径（docs/12 §1）。
    public static let barePrefix = ""

    /// 插件前缀（baseURL 用 AstrBot 面板地址时才需要）：插件名常量带 `.reality` 后缀
    /// （M:41 `astrbot_plugin_private_companion.reality`），服务端注册的是 `/{PLUGIN_NAME}/mobile`（M:2684）。
    public static let currentPrefix = "/astrbot_plugin_private_companion.reality/mobile"

    /// 旧前缀兜底（早期插件名）：V1 端点 404 时换一次再试（04-protocol §1「拼接」、docs/12 §1）。
    public static let legacyPrefix = "/astrbot_plugin_reality_companion/mobile"

    /// 服务端实际注册、客户端可启动的 WS（7.5.7 只有房间 `/ws`；`/events/ws` 不在此列）。
    public static let webSockets: [GatewayEndpoint] = [roomWebSocket]

    /// 路径拼接唯一入口：`basePath` 为空 = 裸路径（推荐）；非空 = 插件前缀模式。
    /// 端点 path 一律以 `/` 开头，`basePath` 的尾 `/` 先去重，避免出现 `//`。
    public static func path(_ endpoint: GatewayEndpoint, basePath: String = barePrefix) -> String {
        let base = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        let suffix = endpoint.path.hasPrefix("/") ? endpoint.path : "/" + endpoint.path
        return base + suffix
    }

    /// 404 时是否值得换旧前缀（/astrbot_plugin_reality_companion/mobile）重试一次：
    /// 排除 /map/* 与 V2-only（spec/01 §1.1、§3.5）。
    public static func shouldRetryWithLegacyPrefix(_ endpoint: GatewayEndpoint) -> Bool {
        endpoint.availableOnV752 && !endpoint.path.hasPrefix("/map/")
    }

    /// 幂等键在**请求体**里的字段名（04-protocol §6；HTTP 头不是协议规定的载体）。
    /// 建房/游戏房间用 request_id、行程事件用 event_id、其它写操作（动态/照片）用 idempotency_key。
    public static func idempotencyKeyField(forPath path: String) -> String {
        let requestIDPaths = [roomPrepare.path, roomCreate.path, roomJoin.path, gameRoomCreate.path, healthSnapshot.path]
        if requestIDPaths.contains(path) { return "request_id" }
        if path == travelEvent.path { return "event_id" }
        return "idempotency_key"
    }

    /// 按路径查端点（未知路径返回 nil）。
    public static func endpoint(forPath path: String) -> GatewayEndpoint? {
        all.first { $0.path == path }
    }
}
