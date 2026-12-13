import Foundation

/// CEP v2 生态扩展动态中心纯逻辑（R4：纯 Foundation，零 UI 依赖）。
///
/// 将 `GET /extensions` 返回的 `gateway_extensions`、`actions`、`media_resolvers`、`game_providers`
/// 按命名空间归并成统一卡片列表，无需客户端硬编码插件清单即可动态发现未来任意新接入的 CEP 插件。
public struct CEPExtensionCard: Identifiable, Equatable, Sendable {
    public struct CapabilityBadge: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let symbolName: String

        public init(id: String, label: String, symbolName: String) {
            self.id = id
            self.label = label
            self.symbolName = symbolName
        }
    }

    public let id: String
    public let namespace: String
    public let displayName: String
    public let subtitle: String
    public let symbolName: String
    public let gatewayPrefix: String?
    public let supportsWebSocket: Bool
    public let actions: [CEPMobileActionItem]
    public let mediaResolvers: [String]
    public let gameProviders: [String]
    public let badges: [CapabilityBadge]

    public init(
        namespace: String,
        displayName: String,
        subtitle: String,
        symbolName: String,
        gatewayPrefix: String? = nil,
        supportsWebSocket: Bool = false,
        actions: [CEPMobileActionItem] = [],
        mediaResolvers: [String] = [],
        gameProviders: [String] = [],
        badges: [CapabilityBadge] = []
    ) {
        self.id = namespace
        self.namespace = namespace
        self.displayName = displayName
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.gatewayPrefix = gatewayPrefix
        self.supportsWebSocket = supportsWebSocket
        self.actions = actions
        self.mediaResolvers = mediaResolvers
        self.gameProviders = gameProviders
        self.badges = badges
    }
}

/// `/events/ws` 实时扩展事件流条目（纯值，供生态中心只读展示）。
public struct CEPLiveEventItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let type: String
    public let namespace: String
    public let summary: String
    public let receivedAt: Date

    public init(
        id: UUID = UUID(),
        type: String,
        namespace: String,
        summary: String,
        receivedAt: Date = Date()
    ) {
        self.id = id
        self.type = type
        self.namespace = namespace
        self.summary = summary
        self.receivedAt = receivedAt
    }
}

public enum CEPExtensionHubPolicy {
    public static let maxRecentEvents = 25

    /// 把 `CEPExtensionCatalog` 归并为按命名空间聚合的扩展卡片数组。
    public static func buildCards(from catalog: CEPExtensionCatalog) -> [CEPExtensionCard] {
        var namespaces = Set<String>()
        var gatewayByNS: [String: CEPGatewayExtensionItem] = [:]
        var actionsByNS: [String: [CEPMobileActionItem]] = [:]
        var mediaByNS: [String: [String]] = [:]
        var gamesByNS: [String: [String]] = [:]

        func normalizeNS(_ raw: String?) -> String {
            let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.isEmpty ? "extension" : trimmed
        }

        for item in catalog.gatewayExtensions {
            let ns = normalizeNS(item.namespace)
            namespaces.insert(ns)
            gatewayByNS[ns] = item
        }
        for (rawNS, list) in catalog.actions {
            let ns = normalizeNS(rawNS)
            namespaces.insert(ns)
            actionsByNS[ns] = list.sorted { $0.action < $1.action }
        }
        for item in catalog.mediaResolvers {
            let ns = normalizeNS(item.namespace ?? item.providerID.split(separator: ".").first.map(String.init))
            namespaces.insert(ns)
            mediaByNS[ns, default: []].append(item.providerID)
        }
        for item in catalog.gameProviders {
            let ns = normalizeNS(item.namespace ?? item.providerID.split(separator: ":").first.map(String.init))
            namespaces.insert(ns)
            gamesByNS[ns, default: []].append(item.providerID)
        }

        return namespaces.sorted().map { ns in
            let gw = gatewayByNS[ns]
            let acts = actionsByNS[ns] ?? []
            let media = mediaByNS[ns] ?? []
            let games = gamesByNS[ns] ?? []
            let meta = friendlyMetadata(for: ns, manifest: gw?.manifest)

            var badges: [CEPExtensionCard.CapabilityBadge] = []
            if let gw {
                badges.append(.init(id: "gw", label: "网关 \(gw.prefix)", symbolName: "network"))
                if gw.hasWS == true {
                    badges.append(.init(id: "ws", label: "实时通道", symbolName: "bolt.horizontal.fill"))
                }
            }
            if !acts.isEmpty {
                badges.append(.init(id: "act", label: "\(acts.count) 项动作", symbolName: "slider.horizontal.3"))
            }
            if !media.isEmpty {
                badges.append(.init(id: "media", label: "媒体解析", symbolName: "play.tv.fill"))
            }
            if !games.isEmpty {
                badges.append(.init(id: "game", label: "游戏供给", symbolName: "gamecontroller.fill"))
            }

            return CEPExtensionCard(
                namespace: ns,
                displayName: meta.title,
                subtitle: meta.subtitle,
                symbolName: meta.symbol,
                gatewayPrefix: gw?.prefix,
                supportsWebSocket: gw?.hasWS == true,
                actions: acts,
                mediaResolvers: media,
                gameProviders: games,
                badges: badges
            )
        }
    }

    /// 向有界环形缓冲区头插一条最新事件，保持不超过 `maxRecentEvents` 条。
    public static func appendEvent(_ event: CEPLiveEventItem, to list: [CEPLiveEventItem]) -> [CEPLiveEventItem] {
        var next = list
        next.insert(event, at: 0)
        if next.count > maxRecentEvents {
            next.removeLast(next.count - maxRecentEvents)
        }
        return next
    }

    private static func friendlyMetadata(
        for namespace: String,
        manifest: [String: JSONValue]?
    ) -> (title: String, subtitle: String, symbol: String) {
        if let manifest, case .string(let name)? = manifest["display_name"], !name.isEmpty {
            let desc: String = {
                if case .string(let d)? = manifest["description"], !d.isEmpty { return d }
                return "通过 CEP 动态接入的生态扩展"
            }()
            return (name, desc, symbolForNamespace(namespace))
        }
        switch namespace {
        case "map", "map_companion":
            return ("陪伴地图", "3D 世界、室内平面与场景轻聊", "globe.asia.australia.fill")
        case "game", "game_companion":
            return ("星光游戏伴侣", "多款桌游与互动小游戏供给", "gamecontroller.fill")
        case "video_watch":
            return ("一起刷视频", "B站 / 抖音链接与短链解析透传", "play.tv.fill")
        case "pc_companion":
            return ("我来帮你实现AGI", "电脑操作实时画面旁路协同（零额外 Token）", "macbook.and.iphone")
        case "touch_companion":
            return ("我会牵起你的手", "陪伴形象多模态触摸互动、识图部位识别与实时形象反馈", "hand.raised.fingers.spread.fill")
        case "singing_companion":
            return ("我生来一副好嗓音", "专属翻唱曲库与实时点歌联动", "music.mic")
        default:
            return (namespace, "通过 CEP 协议动态挂载的外部扩展", "puzzlepiece.extension.fill")
        }
    }

    private static func symbolForNamespace(_ namespace: String) -> String {
        switch namespace {
        case "map", "map_companion": return "globe.asia.australia.fill"
        case "game", "game_companion": return "gamecontroller.fill"
        case "video_watch": return "play.tv.fill"
        case "pc_companion": return "macbook.and.iphone"
        case "touch_companion": return "hand.raised.fingers.spread.fill"
        case "singing_companion": return "music.mic"
        default: return "puzzlepiece.extension.fill"
        }
    }
}
