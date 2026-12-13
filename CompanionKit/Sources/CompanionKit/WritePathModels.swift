import Foundation

// 写路径 DTO（v7.5.7 实测字段；证据全部是 vendor 源码行号，见 docs/12 §2 与 docs/04 §3.3）。
// R6：显式 CodingKeys、字段名逐字 snake_case、响应字段一律可选（decodeIfPresent 语义，缺失不崩、未知忽略）。

// MARK: - 位置（POST /location、/location/heartbeat）

/// `POST /location` 请求体。服务端读取：latitude/longitude（必填且范围校验）、captured_at（±10min）、
/// accuracy_m/altitude_m/speed_mps/bearing/label/place（M:2168-2185）。
public struct LocationReport: Encodable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let capturedAt: Double?
    public let accuracyM: Double?
    public let altitudeM: Double?
    public let speedMps: Double?
    public let bearing: Double?
    public let label: String?
    public let place: PlacePayload?

    public init(
        latitude: Double,
        longitude: Double,
        capturedAt: Double? = nil,
        accuracyM: Double? = nil,
        altitudeM: Double? = nil,
        speedMps: Double? = nil,
        bearing: Double? = nil,
        label: String? = nil,
        place: PlacePayload? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.capturedAt = capturedAt
        self.accuracyM = accuracyM
        self.altitudeM = altitudeM
        self.speedMps = speedMps
        self.bearing = bearing
        self.label = label
        self.place = place
    }

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, label, place
        case capturedAt = "captured_at"
        case accuracyM = "accuracy_m"
        case altitudeM = "altitude_m"
        case speedMps = "speed_mps"
        case bearing
    }
}

/// `POST /location/heartbeat` 请求体：同一组键的子集（M:2546-2566），失联时服务端回 409 +
/// `mobile_location_reacquire_required`。
public struct LocationHeartbeatReport: Encodable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let capturedAt: Double?
    public let accuracyM: Double?
    public let label: String?

    public init(
        latitude: Double,
        longitude: Double,
        capturedAt: Double? = nil,
        accuracyM: Double? = nil,
        label: String? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.capturedAt = capturedAt
        self.accuracyM = accuracyM
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, label
        case capturedAt = "captured_at"
        case accuracyM = "accuracy_m"
    }
}

/// 位置匹配到的地点（请求 place 与快照 place 同构；M:911-928 决定响应里哪些可选键出现）。
public struct PlacePayload: Codable, Equatable {
    public let matched: Bool?
    public let name: String?
    public let kind: String?
    public let distanceM: Double?
    public let radiusM: Double?
    public let confidence: String?
    public let aliases: [String]?
    public let parentName: String?

    public init(
        matched: Bool? = nil,
        name: String? = nil,
        kind: String? = nil,
        distanceM: Double? = nil,
        radiusM: Double? = nil,
        confidence: String? = nil,
        aliases: [String]? = nil,
        parentName: String? = nil
    ) {
        self.matched = matched
        self.name = name
        self.kind = kind
        self.distanceM = distanceM
        self.radiusM = radiusM
        self.confidence = confidence
        self.aliases = aliases
        self.parentName = parentName
    }

    enum CodingKeys: String, CodingKey {
        case matched, name, kind, confidence, aliases
        case distanceM = "distance_m"
        case radiusM = "radius_m"
        case parentName = "parent_name"
    }
}

/// /location 与 /location/heartbeat 的成功 data = location 快照（M:933-954；不可用时 M:903/909 的 reason 形态）。
public struct LocationSnapshot: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let latitude: Double?
    public let longitude: Double?
    public let accuracyM: Double?
    public let altitudeM: Double?
    public let speedMps: Double?
    public let bearing: Double?
    public let label: String?
    public let place: PlacePayload?
    public let capturedAt: Double?
    public let receivedAt: Double?
    public let arrivedAt: Double?
    public let staySeconds: Int?
    public let ageSeconds: Int?
    public let source: String?
    public let activityNote: String?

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
        case activityNote = "activity_note"
    }
}

/// `POST /location/revoke` 成功 data：`{revoked: true}`（M:2582）。
public struct LocationRevokeResponse: Decodable, Equatable {
    public let revoked: Bool?
    enum CodingKeys: String, CodingKey { case revoked }
}

// MARK: - 设备状态 / 活动（POST /device/status、/device/activity）

/// `POST /device/status` 请求体（M:2274-2288）。
public struct DeviceStatusReport: Encodable, Equatable {
    public let deviceName: String?
    public let platform: String?
    public let appState: String?
    public let batteryPercent: Double?
    public let charging: Bool?
    public let capturedAt: Double?

    public init(
        deviceName: String? = nil,
        platform: String? = nil,
        appState: String? = nil,
        batteryPercent: Double? = nil,
        charging: Bool? = nil,
        capturedAt: Double? = nil
    ) {
        self.deviceName = deviceName
        self.platform = platform
        self.appState = appState
        self.batteryPercent = batteryPercent
        self.charging = charging
        self.capturedAt = capturedAt
    }

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case platform
        case appState = "app_state"
        case batteryPercent = "battery_percent"
        case charging
        case capturedAt = "captured_at"
    }
}

/// device 快照（M:1145-1157）。
public struct DeviceSnapshot: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let online: Bool?
    public let deviceName: String?
    public let platform: String?
    public let appState: String?
    public let batteryPercent: Int?
    public let charging: Bool?
    public let capturedAt: Double?
    public let lastReportAt: Double?
    public let ageSeconds: Int?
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

/// `POST /device/activity` 请求体（M:2308-2322）；`consent` 必须为 true，否则服务端拒绝。
public struct DeviceActivityReport: Encodable, Equatable {
    public let consent: Bool
    public let capturedAt: Double?
    public let appId: String?
    public let appLabel: String?
    public let displayTitle: String?
    public let category: String?
    public let privacyMode: Bool?
    public let musicPlaying: Bool?
    public let musicSource: String?
    public let appState: String?

    public init(
        consent: Bool,
        capturedAt: Double? = nil,
        appId: String? = nil,
        appLabel: String? = nil,
        displayTitle: String? = nil,
        category: String? = nil,
        privacyMode: Bool? = nil,
        musicPlaying: Bool? = nil,
        musicSource: String? = nil,
        appState: String? = nil
    ) {
        self.consent = consent
        self.capturedAt = capturedAt
        self.appId = appId
        self.appLabel = appLabel
        self.displayTitle = displayTitle
        self.category = category
        self.privacyMode = privacyMode
        self.musicPlaying = musicPlaying
        self.musicSource = musicSource
        self.appState = appState
    }

    enum CodingKeys: String, CodingKey {
        case consent, category
        case capturedAt = "captured_at"
        case appId = "app_id"
        case appLabel = "app_label"
        case displayTitle = "display_title"
        case privacyMode = "privacy_mode"
        case musicPlaying = "music_playing"
        case musicSource = "music_source"
        case appState = "app_state"
    }
}

public struct ActivityMusic: Decodable, Equatable {
    public let playing: Bool?
    public let source: String?
    enum CodingKeys: String, CodingKey { case playing, source }
}

/// activity 快照（M:987；prompt_safe 投影时才缺 app_id）。
public struct ActivitySnapshot: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let category: String?
    public let appId: String?
    public let appLabel: String?
    public let displayTitle: String?
    public let capturedAt: Double?
    public let lastReportAt: Double?
    public let ageSeconds: Int?
    public let stale: Bool?
    public let source: String?
    public let privacyMode: Bool?
    public let music: ActivityMusic?

    enum CodingKeys: String, CodingKey {
        case available, reason, category, stale, source, music
        case appId = "app_id"
        case appLabel = "app_label"
        case displayTitle = "display_title"
        case capturedAt = "captured_at"
        case lastReportAt = "last_report_at"
        case ageSeconds = "age_seconds"
        case privacyMode = "privacy_mode"
    }
}

// MARK: - 遥测（POST /telemetry）

public struct TelemetryMeasurement: Codable, Equatable {
    public let type: String?
    public let value: Double?
    public let unit: String?
    public let capturedAt: Double?
    public let label: String?

    public init(type: String? = nil, value: Double? = nil, unit: String? = nil, capturedAt: Double? = nil, label: String? = nil) {
        self.type = type
        self.value = value
        self.unit = unit
        self.capturedAt = capturedAt
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case type, value, unit, label
        case capturedAt = "captured_at"
    }
}

public struct TelemetryEventReport: Codable, Equatable {
    public let eventId: String?
    public let type: String?
    public let occurredAt: Double?
    public let label: String?

    public init(eventId: String? = nil, type: String? = nil, occurredAt: Double? = nil, label: String? = nil) {
        self.eventId = eventId
        self.type = type
        self.occurredAt = occurredAt
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case type, label
        case eventId = "event_id"
        case occurredAt = "occurred_at"
    }
}

/// 活动段（M:2459-2472 读取 type/state、label、duration_minutes、metrics 等时间戳键）。
public struct TelemetryActivity: Encodable, Equatable {
    public let type: String?
    public let label: String?
    public let durationMinutes: Double?

    public init(type: String? = nil, label: String? = nil, durationMinutes: Double? = nil) {
        self.type = type
        self.label = label
        self.durationMinutes = durationMinutes
    }

    enum CodingKeys: String, CodingKey {
        case type, label
        case durationMinutes = "duration_minutes"
    }
}

/// `POST /telemetry` 请求体（M:2448-2478；测量上限 32 条，M 常量 MOBILE_TELEMETRY_MAX_MEASUREMENTS）。
public struct TelemetryReport: Encodable, Equatable {
    public let capturedAt: Double?
    public let measurements: [TelemetryMeasurement]?
    public let events: [TelemetryEventReport]?
    public let activity: TelemetryActivity?
    public let source: String?

    public init(
        capturedAt: Double? = nil,
        measurements: [TelemetryMeasurement]? = nil,
        events: [TelemetryEventReport]? = nil,
        activity: TelemetryActivity? = nil,
        source: String? = nil
    ) {
        self.capturedAt = capturedAt
        self.measurements = measurements
        self.events = events
        self.activity = activity
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case measurements, events, activity, source
        case capturedAt = "captured_at"
    }
}

/// telemetry 快照（M:1159-1205 的前半逐字段可见；后半投影键用 JSONValue 兜底，避免猜错类型）。
public struct TelemetrySnapshot: Decodable, Equatable {
    public let available: Bool?
    public let reason: String?
    public let capturedAt: Double?
    public let receivedAt: Double?
    public let ageSeconds: Int?
    public let measurements: [TelemetryMeasurement]?
    public let events: [TelemetryEventReport]?
    public let activity: JSONValue?
    public let summary: String?
    public let source: String?

    enum CodingKeys: String, CodingKey {
        case available, reason, measurements, events, activity, summary, source
        case capturedAt = "captured_at"
        case receivedAt = "received_at"
        case ageSeconds = "age_seconds"
    }
}

// MARK: - 屏幕（POST /screen/heartbeat）

/// `POST /screen/heartbeat` 请求体（M:2540-2541）。
public struct ScreenHeartbeatReport: Encodable, Equatable {
    public let streaming: Bool?
    public let clientId: String?

    public init(streaming: Bool? = nil, clientId: String? = nil) {
        self.streaming = streaming
        self.clientId = clientId
    }

    enum CodingKeys: String, CodingKey {
        case streaming
        case clientId = "client_id"
    }
}

/// screen 状态（M:1101-1114）。
public struct ScreenStatusSnapshot: Decodable, Equatable {
    public let available: Bool?
    public let streaming: Bool?
    public let online: Bool?
    public let clientId: String?
    public let ageSeconds: Int?
    public let lastReportAt: Double?
    public let reason: String?

    enum CodingKeys: String, CodingKey {
        case available, streaming, online, reason
        case clientId = "client_id"
        case ageSeconds = "age_seconds"
        case lastReportAt = "last_report_at"
    }
}

/// `POST /session/close` 成功 data：`{closed: true}`（M:2593）；服务端不读 `revoke_refresh`。
public struct SessionCloseResponse: Decodable, Equatable {
    public let closed: Bool?
    enum CodingKeys: String, CodingKey { case closed }
}

// MARK: - 房间（POST /room/prepare|create|invite|join、/game/room/create）

/// `POST /room/prepare` 成功 data：`{ready: bool}`（M:1890）。服务端**不读** request_id（M:1871-1890）。
public struct RoomPrepareResponse: Decodable, Equatable {
    public let ready: Bool?
    enum CodingKeys: String, CodingKey { case ready }
}

/// `POST /room/create` 请求体（M:1531/1551/1558）。`mode` 非法值服务端**静默降级为 call**（M:1531-1533），
/// 客户端必须显式传四值之一；`request_id` 建议由 Outbox 入队键提供（T:260-263 允许 legacy create 不传）。
public struct RoomCreateRequest: Encodable, Equatable {
    public let mode: String?
    public let client: String?
    public let requestId: String?

    public init(mode: String? = nil, client: String? = nil, requestId: String? = nil) {
        self.mode = mode
        self.client = client
        self.requestId = requestId
    }

    enum CodingKeys: String, CodingKey {
        case mode, client
        case requestId = "request_id"
    }
}

/// `POST /room/create` 与 `POST /game/room/{room_id}/rematch` 的成功 data
/// （上游 `RoomCreateResult`，`GatewayModels.kt:723-738`；M:1594-1596 为旧 10 键）。
///
/// M38 补齐上游 7 个键：room_url / room_id / game_type / engine / reused_room /
/// switched_game / uncertain。旧网关不返回它们 ⇒ 全部 decodeIfPresent（nil = 未声明，
/// 不得当成 false 冒充「新建房间」）。resolvedUrl 对应上游 :737 `url.ifBlank { room_url }`。
public struct RoomCreateResponse: Decodable, Equatable {
    public let url: String?
    public let roomUrl: String?
    public let roomID: String?
    public let mode: String?
    public let gameType: String?
    public let engine: String?
    public let reusedRoom: Bool?
    public let switchedGame: Bool?
    public let uncertain: Bool?
    public let expiresAt: Double?
    public let requestId: String?
    public let executionPath: String?
    public let capability: String?
    public let state: String?
    public let effect: JSONValue?
    public let operationId: String?
    public let receiptRef: JSONValue?

    enum CodingKeys: String, CodingKey {
        case url, mode, state, effect, capability, engine, uncertain
        case roomUrl = "room_url"
        case roomID = "room_id"
        case gameType = "game_type"
        case reusedRoom = "reused_room"
        case switchedGame = "switched_game"
        case expiresAt = "expires_at"
        case requestId = "request_id"
        case executionPath = "execution_path"
        case operationId = "operation_id"
        case receiptRef = "receipt_ref"
    }

    /// 上游 resolvedUrl（GatewayModels.kt:737）：先 url，空则 room_url。
    public var resolvedUrl: String? {
        if let url, !url.isEmpty { return url }
        if let roomUrl, !roomUrl.isEmpty { return roomUrl }
        return nil
    }
}

/// `POST /game/room/{room_id}/rematch` 请求体（与上游 `GameRoomCreateRequest` 同形：
/// game_type + request_id，`GatewayModels.kt:773-777`；路径见 `GatewayApiClient.kt:994-1018`）。
///
/// M38 只落协议侧 DTO：端点注册、调用编排与 404/405 回落 createGameRoom 属 M40，本批不做。
public struct GameRoomRematchRequest: Encodable, Equatable {
    public let gameType: String
    public let requestId: String

    public init(gameType: String, requestId: String) {
        self.gameType = gameType
        self.requestId = requestId
    }

    enum CodingKeys: String, CodingKey {
        case gameType = "game_type"
        case requestId = "request_id"
    }
}

/// `POST /room/invite` 请求体（M:1615-1616）。request_id 必填（T:260-263）。
public struct RoomInviteRequest: Encodable, Equatable {
    public let requestId: String
    public let expiresInSeconds: Int?

    public init(requestId: String, expiresInSeconds: Int? = nil) {
        self.requestId = requestId
        self.expiresInSeconds = expiresInSeconds
    }

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case expiresInSeconds = "expires_in_seconds"
    }
}

/// invite 成功 data = 透传 invitation + request_id（M:1647）；上游 invitation 字段未逐条核对，
/// 用 `payload` 原样保留（未知键不丢），`requestId` 是唯一已核对键。
public struct RoomInviteResponse: Decodable, Equatable {
    public let requestId: String?
    public let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey { case requestId = "request_id" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestId = try container.decodeIfPresent(String.self, forKey: .requestId)
        payload = (try? decoder.singleValueContainer().decode([String: JSONValue].self)) ?? [:]
    }
}

/// `POST /room/join` 请求体（M:1661-1669）：invitation_id 必填，request_id 必填（T:260-263）。
public struct RoomJoinRequest: Encodable, Equatable {
    public let invitationId: String
    public let requestId: String
    public let client: String?

    public init(invitationId: String, requestId: String, client: String? = nil) {
        self.invitationId = invitationId
        self.requestId = requestId
        self.client = client
    }

    enum CodingKeys: String, CodingKey {
        case client
        case invitationId = "invitation_id"
        case requestId = "request_id"
    }
}

/// join 成功 data = 透传 joined（join_url 已换成网关地址）+ request_id（M:1699-1704）。
public struct RoomJoinResponse: Decodable, Equatable {
    public let requestId: String?
    public let joinUrl: String?
    public let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case joinUrl = "join_url"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestId = try container.decodeIfPresent(String.self, forKey: .requestId)
        joinUrl = try container.decodeIfPresent(String.self, forKey: .joinUrl)
        payload = (try? decoder.singleValueContainer().decode([String: JSONValue].self)) ?? [:]
    }
}

/// `POST /game/room/create` 请求体（M:1772）：request_id 必填（T:52/260-263）、game_type。
public struct GameRoomCreateRequest: Encodable, Equatable {
    public let requestId: String
    public let gameType: String?

    public init(requestId: String, gameType: String? = nil) {
        self.requestId = requestId
        self.gameType = gameType
    }

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case gameType = "game_type"
    }
}

/// game room create 成功 data = 原生结果透传（M:1813-1817，至少含 url）；其余键原样保留在 `payload`。
public struct GameRoomCreateResponse: Decodable, Equatable {
    public let url: String?
    public let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey { case url }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        payload = (try? decoder.singleValueContainer().decode([String: JSONValue].self)) ?? [:]
    }
}
