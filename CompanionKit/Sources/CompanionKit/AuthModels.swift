import Foundation

/// 配对请求：POST /pair（7.5.7 唯一可用的配对路径，鉴权 = 主 pairing_token）。
///
/// 服务端只读 `user_id` / `device_name`（M:1364-1391）；**`device_id` 不读、不存**（docs/12 §4），
/// 因此本类型不再编码该字段——设备身份完全由会话的 `device_name` 体现。
public struct PairRequest: Encodable, Equatable {
    public let deviceName: String
    public let userID: String
    /// 客户端平台标识（7.5.10+ PR #1323：android / ios / desktop / web；旧服务端忽略未知键）。
    public let platform: String?

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case userID = "user_id"
        case platform
    }

    public init(deviceName: String, userID: String, platform: String? = "ios") {
        self.deviceName = deviceName
        self.userID = userID
        self.platform = platform
    }

    /// 兼容旧调用方（App M1 传 `deviceID`）：该参数被**忽略**，不进请求体（服务端不读不存）。
    public init(deviceName: String, deviceID: String, userID: String, platform: String? = "ios") {
        self.init(deviceName: deviceName, userID: userID, platform: platform)
    }
}

/// /pair 与（V2-only 的）/auth/pair、/auth/refresh、/auth/qr-redeem 共用的会话数据（线缆字段）。
///
/// ⚠ 7.5.7 的 `/pair` 只回 `session_token` + `session_expires_at`（Double，带小数秒）；
/// `refresh_token` / `refresh_expires_at` / `device_id` / `role_name` **永不返回**（恒 nil），
/// 保留字段只为兼容 V2 报文，**不得**据此判定配对失败（docs/12 §4、fixtures README §4.2）。
public struct AuthSessionData: Decodable, Equatable, Sendable {
    public let sessionToken: String?
    public let sessionExpiresAt: Double?
    public let refreshToken: String?
    public let refreshExpiresAt: Double?
    public let deviceID: String?
    public let userID: String?
    public let apiVersion: String?
    public let roleName: String?
    public let platform: String?
    /// beta.4 弱网重试宽限窗命中标记（RFC 6819 15s 单次消费 retry_nonce）。
    public let graceRetry: Bool?

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case sessionExpiresAt = "session_expires_at"
        case refreshToken = "refresh_token"
        case refreshExpiresAt = "refresh_expires_at"
        case deviceID = "device_id"
        case userID = "user_id"
        case apiVersion = "api_version"
        case roleName = "role_name"
        case platform
        case graceRetry = "grace_retry"
    }

    public init(
        sessionToken: String? = nil,
        sessionExpiresAt: Double? = nil,
        refreshToken: String? = nil,
        refreshExpiresAt: Double? = nil,
        deviceID: String? = nil,
        userID: String? = nil,
        apiVersion: String? = nil,
        roleName: String? = nil,
        platform: String? = nil,
        graceRetry: Bool? = nil
    ) {
        self.sessionToken = sessionToken
        self.sessionExpiresAt = sessionExpiresAt
        self.refreshToken = refreshToken
        self.refreshExpiresAt = refreshExpiresAt
        self.deviceID = deviceID
        self.userID = userID
        self.apiVersion = apiVersion
        self.roleName = roleName
        self.platform = platform
        self.graceRetry = graceRetry
    }
}

/// POST /pair 的 data：会话字段平铺 + status 同构字段（spec/01 §2.3）。
///
/// ⚠ `refreshToken` / `deviceID` / `roleName` 在 7.5.7 **一个都不会返回**（docs/12 §7 P0-6）；
/// 字段保留 = `decodeIfPresent` 兼容，不是契约。真实 data = /status 的 13 段 + 2 个会话键。
public struct PairResponse: Decodable, Equatable {
    public let sessionToken: String?
    public let sessionExpiresAt: Double?
    public let refreshToken: String?
    public let deviceID: String?
    public let userID: String?
    public let apiVersion: String?
    public let roleName: String?
    public let paired: Bool?
    public let together: TogetherStatus?
    public let games: GamesStatus?
    public let capabilities: CapabilitySet?

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case sessionExpiresAt = "session_expires_at"
        case refreshToken = "refresh_token"
        case deviceID = "device_id"
        case userID = "user_id"
        case apiVersion = "api_version"
        case roleName = "role_name"
        case paired, together, games, capabilities
    }
}

/// POST /auth/refresh 请求（**V2-only**：7.5.7 无任何 `/auth/*` 路由 → 404/405；到期只能重新 /pair）。
public struct RefreshRequest: Encodable, Equatable {
    public let refreshToken: String
    /// 设备上下文可缺省：P1 刷新只持有 refresh token；服务端若强制要求会返回 400（原样透传）。
    public let deviceID: String?
    public let deviceName: String?
    public let platform: String?
    /// beta.4 一次性弱网重试宽限令牌：单次刷新尝试内复用同一 UUID，避免切网重试误吊销整机。
    public let retryNonce: String?

    enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
        case deviceID = "device_id"
        case deviceName = "device_name"
        case platform
        case retryNonce = "retry_nonce"
    }

    public init(
        refreshToken: String,
        deviceID: String? = nil,
        deviceName: String? = nil,
        platform: String? = "ios",
        retryNonce: String? = nil
    ) {
        self.refreshToken = refreshToken
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.retryNonce = retryNonce
    }
}

/// POST /auth/qr-redeem 请求（无鉴权；7.5.10+ 一次性扫码配对，旧版 7.5.2–7.5.9 无此端点 → 404/405）。
public struct QrRedeemRequest: Encodable, Equatable {
    public let code: String
    public let deviceName: String
    public let deviceID: String
    public let userID: String
    public let platform: String?

    enum CodingKeys: String, CodingKey {
        case code
        case deviceName = "device_name"
        case deviceID = "device_id"
        case userID = "user_id"
        case platform
    }

    public init(code: String, deviceName: String, deviceID: String, userID: String = "", platform: String? = "ios") {
        self.code = code
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.userID = userID
        self.platform = platform
    }
}

/// GET /auth/devices 的单个设备条目。
public struct PairedDevice: Decodable, Equatable {
    public let deviceID: String?
    public let deviceName: String?
    public let platform: String?
    public let createdAt: Double?
    public let lastSeenAt: Double?
    public let refreshExpiresAt: Double?
    public let current: Bool?

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case platform
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
        case refreshExpiresAt = "refresh_expires_at"
        case current
    }
}

/// GET /auth/devices 的 data：服务端可能返回裸数组，也可能返回 {devices:[...]}。
public struct DevicesPayload: Decodable, Equatable {
    public let devices: [PairedDevice]

    enum CodingKeys: String, CodingKey { case devices }

    public init(from decoder: Decoder) throws {
        if let array = try? decoder.singleValueContainer().decode([PairedDevice].self) {
            devices = array
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        devices = (try? c.decodeIfPresent([PairedDevice].self, forKey: .devices)) ?? nil ?? []
    }
}

/// POST /auth/revoke 请求（v7.5.2 无此端点）。
public struct RevokeRequest: Encodable, Equatable {
    public let deviceID: String

    enum CodingKeys: String, CodingKey { case deviceID = "device_id" }

    public init(deviceID: String) { self.deviceID = deviceID }
}

/// 只有 ok 布尔值的响应（/auth/revoke、/session/close）。
public struct OkResponse: Decodable, Equatable {
    public let ok: Bool

    enum CodingKeys: String, CodingKey { case ok }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
    }
}

/// POST /session/close 请求：登出时 revoke_refresh 由服务端能力决定。
/// 注：7.5.7 的 `/session/close` **不读 `revoke_refresh`**（M:2584-2593），发了被忽略。
public struct SessionCloseRequest: Encodable, Equatable {
    public let revokeRefresh: Bool

    enum CodingKeys: String, CodingKey { case revokeRefresh = "revoke_refresh" }

    public init(revokeRefresh: Bool) { self.revokeRefresh = revokeRefresh }
}
