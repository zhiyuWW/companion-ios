import Foundation

/// 网关统一响应信封：{ok, data, message, code, uncertain}。
///
/// 实测（docs/12 §6、fixtures README §4.1）：成功体通常只有 `ok`+`data`；失败体多为 `{ok:false,message}`
/// （常无 code）；`uncertain:true` 只出现在 **`ok:false` + HTTP 409** 的信封上（M:1493-1494）。
/// 容错策略：缺字段/类型漂移不抛错；ok 缺失视为 false；data 解不出来时为 nil。
/// 遵循 R6：不使用 .convertFromSnakeCase，字段名逐字 snake_case，未知字段忽略。
public struct GatewayEnvelope<T: Decodable>: Decodable {
    public let ok: Bool
    public let data: T?
    public let message: String?
    public let code: String?
    public let uncertain: Bool

    enum CodingKeys: String, CodingKey {
        case ok, data, message, code, uncertain
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = Self.decodeBool(c, .ok) ?? false
        uncertain = Self.decodeBool(c, .uncertain) ?? false
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        code = try? c.decodeIfPresent(String.self, forKey: .code)
        data = try? c.decodeIfPresent(T.self, forKey: .data)
    }

    /// 只认 Bool / 0|1 整数，其它类型当缺失（避免 "true" 之类字符串被误判成功）。
    private static func decodeBool(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool? {
        if let b = try? c.decodeIfPresent(Bool.self, forKey: key) { return b }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i != 0 }
        return nil
    }
}

public extension GatewayEnvelope {
    /// 业务成功：ok 为真且 data 解出。
    var isSuccess: Bool { ok && data != nil }

    // 注：`isUncertainSuccess`（ok && uncertain）已删除——7.5.7 实测从不出现该形态；
    // 真实 uncertain 只随 `ok:false` + **HTTP 409** 出现（docs/12 §6），必须原样重试同一 request_id。

}

/// 失败信封的业务信息（ok:false 或 HTTP 错误时的 message/code）。
public struct GatewayFailure: Error, Equatable {
    public let message: String?
    public let code: String?
    public let uncertain: Bool

    public init(message: String?, code: String?, uncertain: Bool = false) {
        self.message = message
        self.code = code
        self.uncertain = uncertain
    }

    public init(envelope: GatewayEnvelope<some Decodable>) {
        self.init(message: envelope.message, code: envelope.code, uncertain: envelope.uncertain)
    }
}

/// 404/405 静默降级判定：公开服务端 v7.5.2 缺 V2 端点时必须走这里，不弹错、不重试。
public func isEndpointUnavailable(httpStatus: Int) -> Bool {
    httpStatus == 404 || httpStatus == 405
}

/// 无 data 的信封载荷（例如 /session/close 只关心 ok）。
public struct EmptyPayload: Decodable, Equatable {
    public init() {}
}
