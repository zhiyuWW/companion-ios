import Foundation

// V2-only 端点的 DTO（M35）。服务端 7.5.7 / 7.5.8 **没有**这些路由（docs/15 §2）：
// 客户端按能力位门控，404/405 静默降级，绝不把降级结果说成「已同步」。
//
// 合约来源（Android，只读参考）：core/model/GatewayModels.kt:214（presence）/ :353（travel event response）/
// :497-585（life-signals）/ :652-700（moment）。字段逐字 snake_case（R6 显式 CodingKeys）；
// 未知字段忽略、缺失字段容忍（Optional + encode 时省略）。

// MARK: - /moment（GatewayModels.kt:652-700）

public struct MomentLocationPayload: Encodable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let coordSystem: String
    public let label: String

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, label
        case coordSystem = "coord_system"
    }

    public init(latitude: Double, longitude: Double, coordSystem: String = "wgs84", label: String = "") {
        self.latitude = latitude
        self.longitude = longitude
        self.coordSystem = coordSystem
        self.label = label
    }
}

/// `POST /moment` 请求体。幂等键 `idempotency_key` 由 `GatewayClient.uploadMoment` 统一注入
/// （字段名来自 `Endpoints.idempotencyKeyField(forPath:)`），不在本结构里重复声明。
public struct MomentUploadRequest: Encodable, Sendable, Equatable {
    public let kind: String
    public let caption: String
    public let mediaBase64: String?
    public let mimeType: String?
    public let durationMs: Int
    public let capturedAt: Double
    public let location: MomentLocationPayload?
    public let weatherHint: String
    public let pinToMap: Bool
    /// beta.6 CEP v2 语音动态字段（GatewayModels.kt:692-696 & mobile_gateway.py:2547-2623）。
    public let mediaType: String?
    public let audioBase64: String?
    public let audioDurationSec: Double?
    public let transcript: String?
    /// true 时 CEP v2 网关额外把该瞬间摘要写入伴侣私聊上下文（mobile_gateway.py:2614）。
    public let deliverToChat: Bool?

    enum CodingKeys: String, CodingKey {
        case kind, caption, location, transcript
        case mediaBase64 = "media_base64"
        case mimeType = "mime_type"
        case durationMs = "duration_ms"
        case capturedAt = "captured_at"
        case weatherHint = "weather_hint"
        case pinToMap = "pin_to_map"
        case mediaType = "media_type"
        case audioBase64 = "audio_base64"
        case audioDurationSec = "audio_duration_sec"
        case deliverToChat = "deliver_to_chat"
    }

    public init(
        kind: String,
        caption: String = "",
        mediaBase64: String? = nil,
        mimeType: String? = nil,
        durationMs: Int = 0,
        capturedAt: Double,
        location: MomentLocationPayload? = nil,
        weatherHint: String = "",
        pinToMap: Bool = false,
        mediaType: String? = nil,
        audioBase64: String? = nil,
        audioDurationSec: Double? = nil,
        transcript: String? = nil,
        deliverToChat: Bool? = nil
    ) {
        self.kind = kind
        self.caption = caption
        self.mediaBase64 = mediaBase64
        self.mimeType = mimeType
        self.durationMs = durationMs
        self.capturedAt = capturedAt
        self.location = location
        self.weatherHint = weatherHint
        self.pinToMap = pinToMap
        self.mediaType = mediaType
        self.audioBase64 = audioBase64
        self.audioDurationSec = audioDurationSec
        self.transcript = transcript
        self.deliverToChat = deliverToChat
    }
}

/// `POST /moment` 响应 data；降级时本地构造（`savedLocalOnly` 语义，见 docs/15 §4.1）。
public struct MomentUploadResult: Decodable, Sendable, Equatable {
    public let momentID: String?
    public let kind: String?
    public let deliveredToChat: Bool?
    public let pinnedToMap: Bool?
    public let mapPinID: String?
    public let mapPinReason: String?
    public let receivedAt: Double?
    public let unsupportedOnServer: Bool?
    public let savedLocalOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case kind
        case momentID = "moment_id"
        case deliveredToChat = "delivered_to_chat"
        case pinnedToMap = "pinned_to_map"
        case mapPinID = "map_pin_id"
        case mapPinReason = "map_pin_reason"
        case receivedAt = "received_at"
        case unsupportedOnServer = "unsupported_on_server"
        case savedLocalOnly = "saved_local_only"
        // 上游 @JsonNames 旧别名（M38；GatewayModels.kt:684-689）。
        case pinnedToMapAlias = "pinned"
        case mapPinIDAlias = "pin_id"
    }

    /// 降级结果：`savedLocalOnly=true, unsupportedOnServer=true`（Android `MomentUploadResult.savedLocalOnly`）。
    /// `momentID` 留空，**不伪造**服务端 id。
    public static func makeSavedLocalOnly(kind: String, localMomentID: String = "") -> MomentUploadResult {
        MomentUploadResult(
            momentID: localMomentID, kind: kind, deliveredToChat: false, pinnedToMap: false,
            mapPinID: nil, mapPinReason: "saved_local_only", receivedAt: 0,
            unsupportedOnServer: true, savedLocalOnly: true
        )
    }

    /// 降级判据（`savedLocalOnly || unsupportedOnServer`）：UI 据此显示「仅本地留存 · 未同步」。
    public var isSavedLocalOnly: Bool { savedLocalOnly == true || unsupportedOnServer == true }
}

extension MomentUploadResult {
    /// 别名容错（M38）：上游同一字段接受 pinned_to_map / pinned、map_pin_id / pin_id
    ///（@JsonNames，GatewayModels.kt:684-689）。契约键优先，缺失才读旧别名；
    /// 两边都没有 = nil（缺键 ≠ false），交由降级判据处理。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinnedToMap)) ?? nil
            ?? ((try? c.decodeIfPresent(Bool.self, forKey: .pinnedToMapAlias)) ?? nil)
        let pinID = (try? c.decodeIfPresent(String.self, forKey: .mapPinID)) ?? nil
            ?? ((try? c.decodeIfPresent(String.self, forKey: .mapPinIDAlias)) ?? nil)
        self.init(
            momentID: (try? c.decodeIfPresent(String.self, forKey: .momentID)) ?? nil,
            kind: (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil,
            deliveredToChat: (try? c.decodeIfPresent(Bool.self, forKey: .deliveredToChat)) ?? nil,
            pinnedToMap: pinned,
            mapPinID: pinID,
            mapPinReason: (try? c.decodeIfPresent(String.self, forKey: .mapPinReason)) ?? nil,
            receivedAt: (try? c.decodeIfPresent(Double.self, forKey: .receivedAt)) ?? nil,
            unsupportedOnServer: (try? c.decodeIfPresent(Bool.self, forKey: .unsupportedOnServer)) ?? nil,
            savedLocalOnly: (try? c.decodeIfPresent(Bool.self, forKey: .savedLocalOnly)) ?? nil
        )
    }
}

// MARK: - /companion/presence（GatewayModels.kt:214-260）

public struct CompanionWeather: Decodable, Sendable, Equatable {
    public let condition: String?
    public let label: String?
    public let icon: String?
    public let temperatureC: Double?
    public let isNight: Bool?
    /// M40：WMO 天气代码（上游 `GatewayApiClient.kt:1698,1766` 会下发 `weather_code`）；
    /// **优先于**文本 `condition`/`label` 的天气映射（`BotanicalAtmosphereCanvas.kt:260-279`）。
    public let weatherCode: Int?

    enum CodingKeys: String, CodingKey {
        case condition, label, icon
        case temperatureC = "temperature_c"
        case isNight = "is_night"
        case weatherCode = "weather_code"
    }

    public init(
        condition: String? = nil, label: String? = nil, icon: String? = nil,
        temperatureC: Double? = nil, isNight: Bool? = nil, weatherCode: Int? = nil
    ) {
        self.condition = condition
        self.label = label
        self.icon = icon
        self.temperatureC = temperatureC
        self.isNight = isNight
        self.weatherCode = weatherCode
    }

    /// 归类来源：`wmo_code`（服务端给了可识别天气码）/ `text`（回落文本）/ `unknown`。
    public var conditionSource: String {
        if WMOWeatherCode.kind(for: weatherCode) != .unknown, weatherCode != nil { return "wmo_code" }
        if WMOWeatherCode.kind(fromText: condition ?? label) != .unknown { return "text" }
        return "unknown"
    }

    /// 天气族：天气码优先，其次文本；都没有 = `.unknown`（不猜）。
    public var resolvedConditionKind: WeatherConditionKind {
        let byCode = WMOWeatherCode.kind(for: weatherCode)
        if byCode != .unknown { return byCode }
        return WMOWeatherCode.kind(fromText: condition ?? label)
    }

    /// 中文文案：已知族用族标签；未知时原样透出服务端文本，最后才「未知」。
    public var resolvedConditionLabel: String {
        let kind = resolvedConditionKind
        if kind != .unknown { return kind.label }
        return condition ?? label ?? icon ?? "未知"
    }
}

/// WMO 天气代码族（上游 `BotanicalAtmosphereCanvas.kt:260-279` 的 9 段映射 + 兜底 unknown）。
public enum WeatherConditionKind: String, CaseIterable, Sendable, Equatable {
    case clear, partlyCloudy, cloudy, fog, drizzle, rain, snow, showers, thunderstorm, unknown

    public var label: String {
        switch self {
        case .clear: return "晴"
        case .partlyCloudy: return "多云"
        case .cloudy: return "阴"
        case .fog: return "雾"
        case .drizzle: return "毛毛雨"
        case .rain: return "雨"
        case .snow: return "雪"
        case .showers: return "阵雨"
        case .thunderstorm: return "雷暴"
        case .unknown: return "未知"
        }
    }
}

/// WMO 天气代码 → 天气族（code 未知时返回 `.unknown`，**不**臆测晴/雨）。
public enum WMOWeatherCode {
    public static func kind(for code: Int?) -> WeatherConditionKind {
        guard let code else { return .unknown }
        switch code {
        case 0: return .clear
        case 1, 2: return .partlyCloudy
        case 3: return .cloudy
        case 45, 48: return .fog
        case 51...57: return .drizzle
        case 61...67: return .rain
        case 71...77, 85, 86: return .snow
        case 80...82: return .showers
        case 95...99: return .thunderstorm
        default: return .unknown
        }
    }

    /// 文本兜底（服务端只给中文/英文文本时）。顺序有讲究：雷 → 雪 → 雾 → 阵雨 → 雨 → 多云 → 阴 → 晴。
    public static func kind(fromText text: String?) -> WeatherConditionKind {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return .unknown }
        if t.contains("雷") { return .thunderstorm }
        if t.contains("雪") || t.contains("冰雹") || t.contains("snow") { return .snow }
        if t.contains("雾") || t.contains("霾") || t.contains("fog") { return .fog }
        if t.contains("毛毛雨") || t.contains("细雨") || t.contains("drizzle") { return .drizzle }
        if t.contains("阵雨") || t.contains("shower") { return .showers }
        if t.contains("雨") || t.contains("rain") { return .rain }
        if t.contains("多云") || t.contains("局部多") || t.contains("cloud") { return .partlyCloudy }
        if t.contains("阴") || t.contains("overcast") { return .cloudy }
        if t.contains("晴") || t.contains("clear") || t.contains("sun") { return .clear }
        return .unknown
    }
}

/// 地理坐标：同时接受长键 latitude/longitude 与短键 lat/lng（上游 beta.5 的
/// @JsonNames("lat") / @JsonNames("lng")，GatewayModels.kt:279-282）。
/// 显式 CodingKeys + 手写 init（R6：不依赖 .convertFromSnakeCase）；两套都缺时保持 nil 不崩。
public struct GeoPoint: Decodable, Sendable, Equatable {
    public let latitude: Double?
    public let longitude: Double?

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, lat, lng
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> Double? {
            (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil
        }
        latitude = value(.latitude) ?? value(.lat)
        longitude = value(.longitude) ?? value(.lng)
    }
}

/// `GET /companion/presence` 响应 data。降级时用 `fallback()` 本地合成（`source == "fallback"`）。
public struct CompanionPresence: Decodable, Sendable, Equatable {
    public let roleName: String?
    public let avatarURL: String?
    public let mood: String?
    public let moodLabel: String?
    public let moodEmoji: String?
    public let localCity: String?
    public let timezone: String?
    public let localTimeISO: String?
    public let localTimeDisplay: String?
    public let weather: CompanionWeather?
    public let room: String?
    public let activity: String?
    public let shortQuote: String?
    public let companionCoords: GeoPoint?
    public let userCity: String?
    public let distanceKM: Double?
    public let mapAvailable: Bool?
    public let worldMode: String?
    public let worldName: String?
    public let placeName: String?
    /// beta.4 新增：服务端当前是否可开一起房间。
    public let roomAvailable: Bool?
    public let updatedAt: Double?
    public let source: String?

    enum CodingKeys: String, CodingKey {
        case room, activity, timezone, weather, source
        case roleName = "role_name"
        case avatarURL = "avatar_url"
        case mood
        case moodLabel = "mood_label"
        case moodEmoji = "mood_emoji"
        case localCity = "local_city"
        case localTimeISO = "local_time_iso"
        case localTimeDisplay = "local_time_display"
        case shortQuote = "short_quote"
        case companionCoords = "companion_coords"
        case userCity = "user_city"
        case distanceKM = "distance_km"
        case mapAvailable = "map_available"
        case worldMode = "world_mode"
        case worldName = "world_name"
        case placeName = "place_name"
        case roomAvailable = "room_available"
        case updatedAt = "updated_at"
    }

    /// V1 降级形态：只给本机默认值 + `source="fallback"`，**不编造**服务端字段。
    /// （Android 还会用 `/persona`+`/status` 合成；iOS 未移植，见 docs/15 §1.3。）
    public static func fallback() -> CompanionPresence {
        CompanionPresence(
            roleName: "伙伴", avatarURL: nil, mood: "calm_warm", moodLabel: "安静陪伴中",
            moodEmoji: "🌿", localCity: nil, timezone: nil, localTimeISO: nil, localTimeDisplay: nil,
            weather: nil, room: nil, activity: nil, shortQuote: nil, companionCoords: nil,
            userCity: nil, distanceKM: nil, mapAvailable: false, worldMode: nil, worldName: nil,
            placeName: nil, roomAvailable: nil, updatedAt: nil, source: "fallback"
        )
    }

    public var isFallback: Bool { source == "fallback" }
}

// MARK: - /travel/event（GatewayModels.kt:322-365）

public struct TravelPlaceRef: Encodable, Sendable, Equatable {
    public let name: String
    public let kind: String
    public let city: String

    public init(name: String = "", kind: String = "custom", city: String = "") {
        self.name = name
        self.kind = kind
        self.city = city
    }
}

/// `POST /travel/event` 请求体。**幂等键 = `event_id` 字段本身**（Android 同口径，无独立幂等字段）。
public struct TravelEventRequest: Encodable, Sendable, Equatable {
    public let schema: String
    public let eventID: String
    public let eventType: String
    /// 服务端同时读 `type` 与 `event_type`（Android DTO 冗余两个字段）。
    public let type: String
    public let occurredAt: Double
    public let mode: String
    public let fromPlace: TravelPlaceRef?
    public let toPlace: TravelPlaceRef?
    public let lat: Double?
    public let lng: Double?
    public let coordSystem: String
    public let altitudeM: Double?
    public let speedMps: Double?
    public let distanceKM: Double?
    public let durationMin: Int
    public let offlineGapMin: Int
    public let confidence: Double
    public let tripPlanID: String?
    public let reactionMode: String
    public let proactiveTravelMode: String?
    public let source: String?
    public let trailPoints: [[Double]]

    enum CodingKeys: String, CodingKey {
        case schema, type, mode, lat, lng, confidence, source
        case eventID = "event_id"
        case eventType = "event_type"
        case occurredAt = "occurred_at"
        case fromPlace = "from_place"
        case toPlace = "to_place"
        case coordSystem = "coord_system"
        case altitudeM = "altitude_m"
        case speedMps = "speed_mps"
        case distanceKM = "distance_km"
        case durationMin = "duration_min"
        case offlineGapMin = "offline_gap_min"
        case tripPlanID = "trip_plan_id"
        case reactionMode = "reaction_mode"
        case proactiveTravelMode = "proactive_travel_mode"
        case trailPoints = "trail_points"
    }

    public init(
        eventID: String,
        eventType: String,
        occurredAt: Double,
        schema: String = "companion.user-travel-event.v1",
        mode: String = "unknown",
        fromPlace: TravelPlaceRef? = nil,
        toPlace: TravelPlaceRef? = nil,
        lat: Double? = nil,
        lng: Double? = nil,
        coordSystem: String = "wgs84",
        altitudeM: Double? = nil,
        speedMps: Double? = nil,
        distanceKM: Double? = nil,
        durationMin: Int = 0,
        offlineGapMin: Int = 0,
        confidence: Double = 0.85,
        tripPlanID: String? = nil,
        reactionMode: String = "milestones",
        proactiveTravelMode: String? = nil,
        source: String? = nil,
        trailPoints: [[Double]] = []
    ) {
        self.schema = schema
        self.eventID = eventID
        self.eventType = eventType
        self.type = eventType
        self.occurredAt = occurredAt
        self.mode = mode
        self.fromPlace = fromPlace
        self.toPlace = toPlace
        self.lat = lat
        self.lng = lng
        self.coordSystem = coordSystem
        self.altitudeM = altitudeM
        self.speedMps = speedMps
        self.distanceKM = distanceKM
        self.durationMin = durationMin
        self.offlineGapMin = offlineGapMin
        self.confidence = confidence
        self.tripPlanID = tripPlanID
        self.reactionMode = reactionMode
        self.proactiveTravelMode = proactiveTravelMode
        self.source = source
        self.trailPoints = trailPoints
    }

    /// 出网前归一：坐标六位小数、轨迹点只保留最后 64 个（Android `GatewayApiClient.kt:680-685`）。
    public func normalizedForWire() -> TravelEventRequest {
        TravelEventRequest(
            eventID: eventID, eventType: eventType, occurredAt: occurredAt, schema: schema, mode: mode,
            fromPlace: fromPlace, toPlace: toPlace,
            lat: lat.map(Self.round6), lng: lng.map(Self.round6), coordSystem: coordSystem,
            altitudeM: altitudeM, speedMps: speedMps, distanceKM: distanceKM,
            durationMin: durationMin, offlineGapMin: offlineGapMin, confidence: confidence,
            tripPlanID: tripPlanID, reactionMode: reactionMode,
            proactiveTravelMode: proactiveTravelMode, source: source,
            trailPoints: Array(trailPoints.suffix(64))
        )
    }

    private static func round6(_ value: Double) -> Double {
        (value * 1_000_000).rounded() / 1_000_000
    }
}

/// `POST /travel/event` 响应 data；降级时 `accepted=false` + `eventID` 回显 + `serverUnsupported=true`。
public struct TravelEventResponse: Decodable, Sendable, Equatable {
    public let accepted: Bool?
    public let deduplicated: Bool?
    public let eventID: String?
    public let phase: String?
    public let serverUnsupported: Bool?

    enum CodingKeys: String, CodingKey {
        case accepted, deduplicated, phase
        case eventID = "event_id"
        case serverUnsupported = "server_unsupported"
    }

    public static func unsupported(eventID: String) -> TravelEventResponse {
        TravelEventResponse(accepted: false, deduplicated: false, eventID: eventID, phase: "", serverUnsupported: true)
    }
}

// MARK: - /device/life-signals（GatewayModels.kt:497-585）

public struct LifeSignalCardPayload: Encodable, Sendable, Equatable {
    public let cardKey: String
    public let kind: String
    public let category: String
    public let stage: String
    public let appPackage: String?
    public let appLabel: String?
    public let detailLevel: String?
    public let extractionTier: String?
    public let isOngoing: Bool?
    public let etaMinutes: Int?
    public let etaBucket: String?
    public let progressPercent: Int?
    public let destination: String?
    public let trainOrFlightNo: String?
    public let carriageSeat: String?
    public let gatePlatform: String?
    public let pickupCode: String?
    public let storeOrBrand: String?
    public let delayMinutes: Int?
    public let summary: String?
    public let rawTitle: String?
    public let ttlSeconds: Int?
    public let persist: Bool?
    public let capturedAt: Double?

    enum CodingKeys: String, CodingKey {
        case kind, category, stage, destination, summary, persist
        case cardKey = "card_key"
        case appPackage = "app_package"
        case appLabel = "app_label"
        case detailLevel = "detail_level"
        case extractionTier = "extraction_tier"
        case isOngoing = "is_ongoing"
        case etaMinutes = "eta_minutes"
        case etaBucket = "eta_bucket"
        case progressPercent = "progress_percent"
        case trainOrFlightNo = "train_or_flight_no"
        case carriageSeat = "carriage_seat"
        case gatePlatform = "gate_platform"
        case pickupCode = "pickup_code"
        case storeOrBrand = "store_or_brand"
        case delayMinutes = "delay_minutes"
        case rawTitle = "raw_title"
        case ttlSeconds = "ttl_seconds"
        case capturedAt = "captured_at"
    }

    public init(
        cardKey: String,
        kind: String,
        category: String,
        stage: String,
        summary: String? = nil,
        isOngoing: Bool? = nil,
        ttlSeconds: Int? = nil,
        capturedAt: Double? = nil
    ) {
        self.cardKey = cardKey
        self.kind = kind
        self.category = category
        self.stage = stage
        self.appPackage = nil
        self.appLabel = nil
        self.detailLevel = nil
        self.extractionTier = nil
        self.isOngoing = isOngoing
        self.etaMinutes = nil
        self.etaBucket = nil
        self.progressPercent = nil
        self.destination = nil
        self.trainOrFlightNo = nil
        self.carriageSeat = nil
        self.gatePlatform = nil
        self.pickupCode = nil
        self.storeOrBrand = nil
        self.delayMinutes = nil
        self.summary = summary
        self.rawTitle = nil
        self.ttlSeconds = ttlSeconds
        self.persist = nil
        self.capturedAt = capturedAt
    }
}

public struct SystemContextSignalPayload: Encodable, Sendable, Equatable {
    public let wifiAnchor: String?
    public let wifiSSID: String?
    public let audioRoute: String?
    public let bluetoothDeviceName: String?
    public let carBluetoothConnected: Bool?
    public let drivingQuietShield: Bool?
    public let dndActive: Bool?
    public let dndFilterMode: String?
    public let nextAlarmHourBucket: String?
    public let nextAlarmEpochSec: Double?
    public let isEarlyRise: Bool?
    public let batteryPercent: Double?
    public let charging: Bool?
    public let lowBatteryAlert: Bool?
    public let morningUnplug: Bool?
    public let capturedAt: Double?

    enum CodingKeys: String, CodingKey {
        case charging
        case wifiAnchor = "wifi_anchor"
        case wifiSSID = "wifi_ssid"
        case audioRoute = "audio_route"
        case bluetoothDeviceName = "bluetooth_device_name"
        case carBluetoothConnected = "car_bluetooth_connected"
        case drivingQuietShield = "driving_quiet_shield"
        case dndActive = "dnd_active"
        case dndFilterMode = "dnd_filter_mode"
        case nextAlarmHourBucket = "next_alarm_hour_bucket"
        case nextAlarmEpochSec = "next_alarm_epoch_sec"
        case isEarlyRise = "is_early_rise"
        case batteryPercent = "battery_percent"
        case lowBatteryAlert = "low_battery_alert"
        case morningUnplug = "morning_unplug"
        case capturedAt = "captured_at"
    }

    public init(
        wifiAnchor: String? = nil,
        wifiSSID: String? = nil,
        audioRoute: String? = nil,
        bluetoothDeviceName: String? = nil,
        carBluetoothConnected: Bool? = nil,
        drivingQuietShield: Bool? = nil,
        dndActive: Bool? = nil,
        dndFilterMode: String? = nil,
        nextAlarmHourBucket: String? = nil,
        nextAlarmEpochSec: Double? = nil,
        isEarlyRise: Bool? = nil,
        batteryPercent: Double? = nil,
        charging: Bool? = nil,
        lowBatteryAlert: Bool? = nil,
        morningUnplug: Bool? = nil,
        capturedAt: Double? = nil
    ) {
        self.wifiAnchor = wifiAnchor
        self.wifiSSID = wifiSSID
        self.audioRoute = audioRoute
        self.bluetoothDeviceName = bluetoothDeviceName
        self.carBluetoothConnected = carBluetoothConnected
        self.drivingQuietShield = drivingQuietShield
        self.dndActive = dndActive
        self.dndFilterMode = dndFilterMode
        self.nextAlarmHourBucket = nextAlarmHourBucket
        self.nextAlarmEpochSec = nextAlarmEpochSec
        self.isEarlyRise = isEarlyRise
        self.batteryPercent = batteryPercent
        self.charging = charging
        self.lowBatteryAlert = lowBatteryAlert
        self.morningUnplug = morningUnplug
        self.capturedAt = capturedAt
    }
}

/// `POST /device/life-signals` 请求体。**无独立幂等字段**（批量快照语义，Android 同口径）。
public struct LifeSignalBatchRequest: Encodable, Sendable, Equatable {
    public let schema: String
    public let capturedAt: Double
    public let detailLevel: String
    public let proactiveTravelMode: String
    public let cards: [LifeSignalCardPayload]
    public let removedCardKeys: [String]
    public let systemContext: SystemContextSignalPayload?

    enum CodingKeys: String, CodingKey {
        case schema, cards
        case capturedAt = "captured_at"
        case detailLevel = "detail_level"
        case proactiveTravelMode = "proactive_travel_mode"
        case removedCardKeys = "removed_card_keys"
        case systemContext = "system_context"
    }

    public init(
        capturedAt: Double,
        schema: String = "companion.life-signal.v1",
        detailLevel: String = "balanced",
        proactiveTravelMode: String = "minimal_quiet",
        cards: [LifeSignalCardPayload] = [],
        removedCardKeys: [String] = [],
        systemContext: SystemContextSignalPayload? = nil
    ) {
        self.schema = schema
        self.capturedAt = capturedAt
        self.detailLevel = detailLevel
        self.proactiveTravelMode = proactiveTravelMode
        self.cards = cards
        self.removedCardKeys = removedCardKeys
        self.systemContext = systemContext
    }
}

/// `POST /device/life-signals` 响应 data；降级时 `accepted=false, count=0, serverUnsupported=true`。
public struct LifeSignalPushResponse: Decodable, Sendable, Equatable {
    public let accepted: Bool?
    public let count: Int?
    public let serverUnsupported: Bool?

    enum CodingKeys: String, CodingKey {
        case accepted, count
        case serverUnsupported = "server_unsupported"
    }

    public static let unsupported = LifeSignalPushResponse(accepted: false, count: 0, serverUnsupported: true)
}
