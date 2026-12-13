import Foundation

/// 「我会牵起你的手」支持的多模态交互手势（纯值，R4）。
public enum TouchGestureKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case tap = "tap"
    case stroke = "stroke"
    case holdHand = "hold_hand"
    case pat = "pat"
    case longPress = "long_press"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tap: return "轻触"
        case .stroke: return "轻抚"
        case .holdHand: return "牵手"
        case .pat: return "拍一拍"
        case .longPress: return "轻按"
        }
    }

    public var symbolName: String {
        switch self {
        case .tap: return "hand.tap.fill"
        case .stroke: return "hand.draw.fill"
        case .holdHand: return "hand.raised.fingers.spread.fill"
        case .pat: return "hand.wave.fill"
        case .longPress: return "hand.point.up.left.fill"
        }
    }

    public var defaultHaptic: TouchHapticPattern {
        switch self {
        case .tap: return .gentlePresence
        case .stroke: return .shyFlutter
        case .holdHand: return .warmHeartbeat
        case .pat: return .playfulTap
        case .longPress: return .softHold
        }
    }
}

/// 互动触觉波形枚举（由服务端识别部位动态下发，客户端映射为 Core Haptics 曲线）。
public enum TouchHapticPattern: String, Codable, Sendable, Equatable {
    case warmHeartbeat = "warm_heartbeat"
    case shyFlutter = "shy_flutter"
    case gentlePresence = "gentle_presence"
    case softHold = "soft_hold"
    case playfulTap = "playful_tap"

    public static func from(raw: String?) -> TouchHapticPattern {
        guard let raw else { return .gentlePresence }
        return TouchHapticPattern(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            ?? .gentlePresence
    }
}

/// 用户自定义交互方式（同步自服务端，支持名称 + 生图/改图提示词 + 触觉波形）。
public struct CustomTouchGesture: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let promptHint: String
    public let hapticPattern: TouchHapticPattern

    public init(id: String, title: String, promptHint: String, hapticPattern: TouchHapticPattern = .gentlePresence) {
        self.id = id
        self.title = title
        self.promptHint = promptHint
        self.hapticPattern = hapticPattern
    }
}

/// 「我会牵起你的手」CEP v2 动态发现与载荷构造器（纯逻辑，R4）。
public enum TouchCompanionDiscovery {
    public static let namespace = "touch_companion"

    /// 严格按 CEP v2 `GET /extensions` 判定插件是否已安装并活跃；未安装时返回 false，「与你」不展示高级互动入口。
    public static func isInstalled(catalog: CEPExtensionCatalog) -> Bool {
        if let actions = catalog.actions[namespace], !actions.isEmpty {
            return true
        }
        return catalog.gatewayExtensions.contains { $0.namespace.lowercased() == namespace }
    }

    /// 构造触摸互动请求体（支持内置手势与自定义交互方式/提示词），自动钳制归一化坐标 [0, 1]。
    public static func makeTouchPayload(
        x: Double,
        y: Double,
        gesture: TouchGestureKind,
        customGestureID: String? = nil,
        customPrompt: String? = nil,
        userNote: String? = nil,
        wantImage: Bool = true,
        wantVoice: Bool = true
    ) -> [String: JSONValue] {
        let nx = min(max(x.isFinite ? x : 0.5, 0.0), 1.0)
        let ny = min(max(y.isFinite ? y : 0.5, 0.0), 1.0)
        let effectiveGesture = (customGestureID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? gesture.rawValue
        var body: [String: JSONValue] = [
            "x": .double(nx),
            "y": .double(ny),
            "gesture": .string(effectiveGesture),
            "want_image": .bool(wantImage),
            "want_voice": .bool(wantVoice),
        ]
        if let prompt = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            body["custom_prompt"] = .string(String(prompt.prefix(300)))
        }
        if let note = userNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            body["user_note"] = .string(String(note.prefix(160)))
        }
        return body
    }

    /// 构造拉取形象图请求体，自动联动省电状态降带宽。
    public static func makePortraitFetchPayload(
        imageID: String? = nil,
        isPowerSaving: Bool
    ) -> [String: JSONValue] {
        var body: [String: JSONValue] = [
            "max_edge": .int(isPowerSaving ? 768 : 1152),
            "quality": .int(isPowerSaving ? 68 : 84),
        ]
        if let id = imageID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            body["image_id"] = .string(id)
        }
        return body
    }
}
