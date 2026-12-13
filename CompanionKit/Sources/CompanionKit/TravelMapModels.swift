import Foundation

/// 行程计划（GET/POST /travel/plan，spec/01 §3.4）；v7.5.2 无该端点 → serverUnsupported + 本地队列。
public struct TripPlan: Decodable, Encodable, Equatable {
    public let planID: String?
    public let title: String?
    public let mode: String?
    public let flightNo: String?
    public let originCity: String?
    public let destCity: String?
    public let originLat: Double?
    public let originLng: Double?
    public let destLat: Double?
    public let destLng: Double?
    public let departureAt: String?
    public let etaAt: String?
    public let status: String?
    public let carriageSeat: String?
    public let gatePlatform: String?
    public let delayMinutes: Int?
    public let source: String?

    enum CodingKeys: String, CodingKey {
        case planID = "plan_id"
        case title, mode
        case flightNo = "flight_no"
        case originCity = "origin_city"
        case destCity = "dest_city"
        case originLat = "origin_lat"
        case originLng = "origin_lng"
        case destLat = "dest_lat"
        case destLng = "dest_lng"
        case departureAt = "departure_at"
        case etaAt = "eta_at"
        case status
        case carriageSeat = "carriage_seat"
        case gatePlatform = "gate_platform"
        case delayMinutes = "delay_minutes"
        case source
    }

    public init(
        planID: String? = nil,
        title: String? = nil,
        mode: String? = nil,
        flightNo: String? = nil,
        originCity: String? = nil,
        destCity: String? = nil,
        originLat: Double? = nil,
        originLng: Double? = nil,
        destLat: Double? = nil,
        destLng: Double? = nil,
        departureAt: String? = nil,
        etaAt: String? = nil,
        status: String? = nil,
        carriageSeat: String? = nil,
        gatePlatform: String? = nil,
        delayMinutes: Int? = nil,
        source: String? = nil
    ) {
        self.planID = planID
        self.title = title
        self.mode = mode
        self.flightNo = flightNo
        self.originCity = originCity
        self.destCity = destCity
        self.originLat = originLat
        self.originLng = originLng
        self.destLat = destLat
        self.destLng = destLng
        self.departureAt = departureAt
        self.etaAt = etaAt
        self.status = status
        self.carriageSeat = carriageSeat
        self.gatePlatform = gatePlatform
        self.delayMinutes = delayMinutes
        self.source = source
    }
}

/// /travel/plan 的 data：兼容 data.plan.xxx 与 data.xxx 两种包裹（spec/01 §3.4）。
public struct TravelPlanPayload: Decodable, Equatable {
    public let plan: TripPlan?

    enum CodingKeys: String, CodingKey { case plan }

    public init(from decoder: Decoder) throws {
        if let nested = try? decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent(TripPlan.self, forKey: .plan) {
            plan = nested
            return
        }
        plan = try? TripPlan(from: decoder)
    }
}

/// /map/api/scene 的动作按钮（type 是动作标识，label 是展示文案）。
public struct MapAction: Decodable, Equatable {
    public let type: String?
    public let label: String?

    enum CodingKeys: String, CodingKey { case type, label }
}

/// /map/api/scene 的最小可用子集；完整字段极多且强容错（spec/01 §3.5），iOS 分阶段补齐。
public struct MapSceneState: Decodable, Equatable {
    public let statusLine: String?
    public let latitude: Double?
    public let longitude: Double?
    public let actions: [MapAction]?
    public let placeName: String?

    enum CodingKeys: String, CodingKey {
        case statusLine = "status_line"
        case latitude, longitude, actions
        case placeName = "place_name"
    }
}
