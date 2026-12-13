import Foundation

public enum CapabilityRadarStatus: String, Sendable, Equatable { case available, unsupported, unknown }

/// 连接诊断能力雷达一行（上游 DiagnosticsSheet.kt:70-190 buildServerCapabilityRadar 6 项）。
public struct CapabilityRadarItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let status: CapabilityRadarStatus
    public let detail: String
    public init(id: String, label: String, status: CapabilityRadarStatus, detail: String) {
        self.id = id; self.label = label; self.status = status; self.detail = detail
    }
    public var statusText: String {
        switch status {
        case .available: return "已接入"
        case .unsupported: return "未接入"
        case .unknown: return "未接入（未探测）"
        }
    }
}

/// 能力雷达 6 项：网关 / 实时事件 / 语音通话 / 游戏大厅 / 此刻 / 地图。
/// 数据源 = ServerCapabilities；无能力位的项如实标未接入，不伪造可用。
public enum ServerCapabilityRadar {
    public static let itemCount = 6
    public static func build(capabilities: ServerCapabilities?) -> [CapabilityRadarItem] {
        let probed = capabilities?.statusProbed == true
        func row(_ id: String, _ label: String, _ available: Bool?, _ detail: String) -> CapabilityRadarItem {
            let status: CapabilityRadarStatus
            switch available {
            case .some(true): status = .available
            case .some(false): status = .unsupported
            case .none: status = probed ? .unsupported : .unknown
            }
            return CapabilityRadarItem(id: id, label: label, status: status, detail: detail)
        }
        return [
            row("gateway", "网关", probed ? true : nil, "GET /health · GET /status"),
            row("events", "实时事件", capabilities?.eventsWsSupported == true ? true : nil, capabilities?.eventsWsSupported == true ? "GET /events/ws（已支持实时推送与 CEP 扩展事件）" : "GET /events/ws（当前服务端未声明）"),
            row("voice", "语音通话", probed ? true : nil, "房间 WS（V1 本机能力）"),
            row("games", "游戏大厅", capabilities?.gamesAvailable, "/status games 三流"),
            row("moment", "此刻", capabilities?.momentSupported, "POST /moment（V2-only）"),
            row("map", "地图", capabilities?.mapAvailable, "/map/api/*"),
        ]
    }

    /// 7.6.0+ CEP v1 生态扩展动态摘要（供设置/诊断展示当前接入的外部插件能力，不改变雷达固定 6 项）。
    public static func extensionSummary(capabilities: ServerCapabilities?) -> String? {
        guard let catalog = capabilities?.extensionCatalog, !catalog.isEmpty else { return nil }
        var parts: [String] = []
        if !catalog.gatewayExtensions.isEmpty {
            let names = catalog.gatewayExtensions.map(\.namespace).joined(separator: "、")
            parts.append("网关扩展：\(names)")
        }
        if !catalog.gameProviders.isEmpty {
            parts.append("外置游戏：\(catalog.gameProviders.count) 个")
        }
        if !catalog.mediaResolvers.isEmpty {
            parts.append("媒体解析：\(catalog.mediaResolvers.count) 个")
        }
        let actionCount = catalog.actions.values.reduce(0) { $0 + $1.count }
        if actionCount > 0 {
            parts.append("扩展动作：\(actionCount) 项")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}