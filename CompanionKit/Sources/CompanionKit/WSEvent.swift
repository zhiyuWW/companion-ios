import Foundation

/// GET /events/ws 事件帧：{type, data}（spec/01 §4.1），另兼容 {event: "..."} 形态。
///
/// event_id 是 iOS 侧去重键：优先取顶层 event_id，缺失时取 payload.event_id；
/// 都没有时用 type + payload canonical 串兜底。spec 未把 event_id 定义为 WS 必填字段，
/// 此处按幂等语义补强（见 docs/fixtures/README.md）。
public struct WSEvent: Decodable, Equatable, Sendable {
    public let type: String
    public let payload: JSONValue?
    public let eventID: String?
    public let apiVersion: String?
    public let serverTime: Double?
    /// 7.6.0+ CEP v1 WS `ext_action_result` 回执字段。
    public let requestID: String?
    public let namespace: String?
    public let action: String?
    public let ok: Bool?
    public let code: String?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case type, data, event, namespace, action, ok, code, message
        case eventID = "event_id"
        case apiVersion = "api_version"
        case serverTime = "server_time"
        case requestID = "request_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let typed: String? = try? c.decodeIfPresent(String.self, forKey: .type)
        let named: String? = try? c.decodeIfPresent(String.self, forKey: .event)
        type = typed ?? named ?? "unknown"
        payload = try? c.decodeIfPresent(JSONValue.self, forKey: .data)
        apiVersion = try? c.decodeIfPresent(String.self, forKey: .apiVersion)
        serverTime = try? c.decodeIfPresent(Double.self, forKey: .serverTime)
        requestID = try? c.decodeIfPresent(String.self, forKey: .requestID)
        namespace = try? c.decodeIfPresent(String.self, forKey: .namespace)
        action = try? c.decodeIfPresent(String.self, forKey: .action)
        ok = try? c.decodeIfPresent(Bool.self, forKey: .ok)
        code = try? c.decodeIfPresent(String.self, forKey: .code)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        var id: String? = try? c.decodeIfPresent(String.self, forKey: .eventID)
        if id == nil, let req = requestID, !req.isEmpty {
            id = req
        }
        if id == nil, case .object(let object)? = payload, case .string(let inner)? = object["event_id"] {
            id = inner
        }
        eventID = id
    }

    /// 去重键：event_id 优先，否则 type + payload 稳定串（unknown type 静默忽略由上层负责）。
    public var dedupKey: String {
        if let eventID { return type + "#" + eventID }
        return type + "#" + (payload?.canonicalString ?? "")
    }

    /// 事件是否属于 spec/01 §4.1 列出的 10 类核心事件；未知 type 应静默忽略。
    public var isKnownType: Bool {
        Self.knownTypes.contains(type)
    }

    /// CEP v1 外部插件命名空间事件前缀（PR #1325：`ext.<namespace>.<event_type>`）。
    /// 合法格式至少包含 3 段且 namespace/event 均非空。
    public var extensionNamespace: String? {
        let parts = type.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "ext", !parts[1].isEmpty, !parts[2].isEmpty else {
            return nil
        }
        return String(parts[1])
    }

    /// CEP v1 外部插件事件名（去掉 `ext.<namespace>.` 前缀后的部分）。
    public var extensionEventName: String? {
        let parts = type.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "ext", !parts[1].isEmpty, !parts[2].isEmpty else {
            return nil
        }
        return String(parts[2])
    }

    /// 是否为 CEP v1 外部插件命名空间实时事件。
    public var isExtensionEvent: Bool {
        extensionNamespace != nil
    }

    /// 是否为 CEP v1 WS 双向动作回执（`ext_action_result`）。
    public var isExtensionActionResult: Bool {
        type == "ext_action_result"
    }

    public static let knownTypes: Set<String> = [
        "hello", "presence_update", "location_enriched", "handoff_offer",
        "room_cobuild_delta", "room_proposal_created", "room_proposal_decided",
        "indoor_layout_updated", "photo_pinned", "memory_added",
    ]
}

/// 有界去重器：重复的 event_id 只放行一次，容量满了淘汰最旧键（避免无限增长）。
public struct EventDeduplicator {
    public let capacity: Int
    private var seen: Set<String> = []
    private var order: [String] = []

    public init(capacity: Int = 512) {
        self.capacity = max(1, capacity)
    }

    /// 返回 true 表示首次见到，可上屏/落库；false 表示重复，丢弃。
    @discardableResult
    public mutating func accept(_ event: WSEvent) -> Bool {
        let key = event.dedupKey
        if seen.contains(key) { return false }
        seen.insert(key)
        order.append(key)
        if order.count > capacity {
            let evicted = order.removeFirst()
            seen.remove(evicted)
        }
        return true
    }

    public var count: Int { seen.count }
}
