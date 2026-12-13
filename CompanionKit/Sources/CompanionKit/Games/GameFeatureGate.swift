import Foundation

/// 游戏入口三态（上游 GameFeatureMode.kt:14-46，M40 U9）。auto = 服务端有游戏才显示；
/// hidden = 永不显示；enabled = 总是显示（服务端无游戏时入口内必须显示未接入降级）。
public enum GameFeatureMode: String, CaseIterable, Codable, Sendable, Equatable {
    case auto, hidden, enabled
    public static let fallback: GameFeatureMode = .auto
    public var label: String {
        switch self {
        case .auto: return "跟随服务端"
        case .hidden: return "隐藏入口"
        case .enabled: return "总是显示"
        }
    }
    public static func parse(_ raw: String?) -> GameFeatureMode {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else { return .fallback }
        return GameFeatureMode(rawValue: v) ?? .fallback
    }
}

/// 入口可见性判定结果。
public enum GameEntryDecision: Equatable, Sendable {
    case visible(serverBacked: Bool)
    case hidden(reason: String)
    public var isVisible: Bool { if case .visible = self { return true }; return false }
    public var isServerBacked: Bool { if case .visible(let b) = self { return b }; return false }
    public var hiddenReason: String? { if case .hidden(let r) = self { return r }; return nil }
}

/// 三态门控判定（纯逻辑，无 UI 依赖）。
public enum GameFeatureGate {
    public static func decision(
        mode: GameFeatureMode,
        capabilities: ServerCapabilities?,
        serverReportedGames: Bool? = nil
    ) -> GameEntryDecision {
        let backed = serverBacked(capabilities: capabilities, serverReportedGames: serverReportedGames)
        switch mode {
        case .hidden: return .hidden(reason: "游戏入口已按设置隐藏")
        case .enabled: return .visible(serverBacked: backed ?? false)
        case .auto:
            guard let backed else { return .hidden(reason: "尚未探测到服务端游戏能力") }
            guard backed else { return .hidden(reason: "服务端未提供游戏大厅") }
            return .visible(serverBacked: true)
        }
    }
    public static func serverBacked(capabilities: ServerCapabilities?, serverReportedGames: Bool?) -> Bool? {
        if let reported = serverReportedGames { return reported }
        guard let caps = capabilities, caps.statusProbed else { return nil }
        return caps.gamesAvailable
    }
}