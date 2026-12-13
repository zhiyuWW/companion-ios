import Foundation

/// 统一深链路由（M43，纯逻辑，CompanionKit 只依赖 Foundation）。
///
/// 负责把两类输入归一成一个路由枚举：
/// 1. 自定义 scheme：`companion://home`、`companion://settings`、`companion://games`、
///    `companion://game/room?link=<房间链接>`；
/// 2. 完整房间链接：`https://…/native/{房间码}` 或 `https://…/room/{房间码}`（复用 `GameRoomLink`，
///    不重写 token 解析，见 GameRoomLink.swift:25-31 的服务端取值）。
///
/// 纪律：
/// - 非法输入不抛异常、不崩溃，一律返回 `.unknown(reason:)` 且 reason 是可直接展示的中文；
/// - 本类型只做**可达性已知**的路由，不据深链推测服务端能力（房间是否可用仍由服务端 404/410 决定）。
public enum DeepLinkRouter {
    /// 已注册的自定义 scheme（CompanionApp/Info.plist:97-105 CFBundleURLSchemes）。
    public static let scheme = "companion"
    /// 房间深链携带房间链接的查询参数名。
    public static let roomLinkQueryItem = "link"
    /// 首页深链的主机名（`companion://home`）。
    ///
    /// 与通知目标 `CompanionNotificationTarget.home` 同一字面量 `"home"`，由
    /// `WidgetDeepLink` 复用为小组件点按 URL；不新增第二份 "home" 字符串
    /// （单测锁定两者相等，改一处必须同时改另一处）。
    public static let homeHost = "home"

    /// 路由结果。
    public enum Route: Equatable, Sendable {
        /// 游戏房间：带已解析的房间链接（native / room 两种路由族）。
        case gameRoom(GameRoomLink)
        /// 游戏大厅（不带房间）。
        case gameLobby
        /// 首页（App 根页 / Tab 0）。小组件点按 `companion://home` 的目标。
        case home
        /// 设置页。
        case settings
        /// 扫码配对 / 一键配置深链（`companion://pair?...` 或 `companion://setup?...`）。
        case setupLink(SetupLinkPayload)
        /// 无法识别：reason 是可直接展示的中文原因。
        case unknown(reason: String)
    }

    /// URL → 路由（App 层 `.onOpenURL` 的唯一入口）。
    public static func route(for url: URL) -> Route {
        route(forURLString: url.absoluteString)
    }

    /// 字符串 → 路由；先按房间链接解析，再按 `companion://` 解析。
    public static func route(forURLString rawURLString: String) -> Route {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unknown(reason: "深链为空：请提供 companion://home、companion://settings、companion://games 或完整的房间链接。")
        }
        // 1) 完整房间链接优先（GameRoomLink 已代服务端校验 token 形态）。
        if let link = GameRoomLink(urlString: trimmed) {
            return .gameRoom(link)
        }
        guard let url = URL(string: trimmed) else {
            return .unknown(reason: "深链不是合法 URL：" + trimmed)
        }
        guard let urlScheme = url.scheme?.lowercased(), !urlScheme.isEmpty else {
            return .unknown(reason: "深链缺少协议前缀：" + trimmed + "（示例 companion://settings）")
        }
        if urlScheme == "http" || urlScheme == "https" {
            return .unknown(reason: "房间链接无法识别：" + trimmed
                + "（应为 …/native/{房间码} 或 …/room/{房间码}，房间码 24–80 位字母/数字/下划线/连字符）。")
        }
        guard urlScheme == scheme else {
            return .unknown(reason: "不支持的深链协议：" + urlScheme + "（只接受 companion:// 或房间链接）")
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return .unknown(reason: "深链缺少主机名：" + trimmed + "（示例 companion://settings）")
        }
        let pathSegments = url.path.split(separator: "/").map { $0.lowercased() }
        let segments = [host] + pathSegments
        switch segments {
        case [homeHost]:
            return .home
        case ["settings"]:
            return .settings
        case ["pair"], ["setup"]:
            switch SetupLinkPayload.parse(trimmed) {
            case .valid(let payload):
                return .setupLink(payload)
            case .invalid(let reason):
                return .unknown(reason: reason)
            }
        case ["games"], ["game", "lobby"], ["lobby"]:
            return .gameLobby
        case ["game", "room"], ["room"]:
            switch roomLinkLookup(in: url) {
            case .link(let link):
                return .gameRoom(link)
            case .missing:
                return .unknown(reason: "深链缺少 link 参数：房间深链应形如 companion://game/room?link=<房间链接>。")
            case .invalid(let raw):
                return .unknown(reason: "深链里的房间链接无法识别：" + raw
                    + "（应为 …/native/{房间码} 或 …/room/{房间码}）。")
            }
        default:
            return .unknown(reason: "未识别的深链路径：" + segments.joined(separator: "/")
                + "（支持 home / settings / games / game/room?link=）。")
        }
    }

    /// 房间深链的 link 参数三态。
    private enum RoomLinkLookup {
        case missing
        case invalid(String)
        case link(GameRoomLink)
    }

    private static func roomLinkLookup(in url: URL) -> RoomLinkLookup {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .missing
        }
        guard let value = components.queryItems?
            .first(where: { $0.name.lowercased() == roomLinkQueryItem })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty else {
            return .missing
        }
        guard let link = GameRoomLink(urlString: value) else {
            return .invalid(value)
        }
        return .link(link)
    }
}
