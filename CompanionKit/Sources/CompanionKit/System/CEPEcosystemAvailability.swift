import Foundation

/// CEP 生态插件运行态可用性快照（纯 Foundation，遵守 R4）。
///
/// 设计原则（「用户侧无感」）：
/// - 只要用户在电脑端**没有安装或未启用**某个 CEP 生态插件，App 内对应的底部 Tab、首页卡片、
///   「与你」快捷入口、设置项与搜索结果一律自动隐去，不留灰置占位或报错干扰；
/// - 仅依赖标准 CEP v2 `GET /status` 与 `GET /extensions` 动态探测结果，零侵入陪伴插件。
public struct CEPEcosystemAvailability: Codable, Equatable, Sendable {
    /// 是否已完成至少一次服务端能力探测。
    public let hasProbed: Bool
    /// 陪伴地图插件（`astrbot_plugin_map_companion`）或独立地图地址是否可用。
    public let mapAvailable: Bool
    /// 陪伴游戏插件（`astrbot_plugin_game_companion`）是否可用。
    public let gamesAvailable: Bool
    /// 一起刷视频链接解析插件（`astrbot_plugin_video_watch`）是否挂载。
    public let videoWatchResolverAvailable: Bool
    /// 「我来帮你实现 AGI」实时电脑画面旁路插件（`astrbot_plugin_pc_companion`）是否挂载。
    public let pcCompanionAvailable: Bool
    /// 「我会牵起你的手」全尺寸互动插件（`astrbot_plugin_touch_companion`）是否挂载。
    public let touchCompanionAvailable: Bool
    /// 「我生来一副好嗓音」翻唱插件（`astrbot_plugin_singing_companion`）是否挂载。
    public let singingCompanionAvailable: Bool
    /// 服务端「一起看」基础能力是否可用。
    public let watchTogetherAvailable: Bool
    /// 服务端「一起读」基础能力是否可用。
    public let readTogetherAvailable: Bool
    /// 当前通过 CEP 动态挂载的外部扩展命名空间数量。
    public let activeExtensionCount: Int

    /// 冷启动尚未探测前的静默初态：所有可选外部 CEP 插件默认隐藏，避免未装插件用户看到闪现入口。
    public static let unprobed = CEPEcosystemAvailability(
        hasProbed: false,
        mapAvailable: false,
        gamesAvailable: false,
        videoWatchResolverAvailable: false,
        pcCompanionAvailable: false,
        touchCompanionAvailable: false,
        singingCompanionAvailable: false,
        watchTogetherAvailable: false,
        readTogetherAvailable: true,
        activeExtensionCount: 0
    )

    public init(
        hasProbed: Bool,
        mapAvailable: Bool,
        gamesAvailable: Bool,
        videoWatchResolverAvailable: Bool,
        pcCompanionAvailable: Bool,
        touchCompanionAvailable: Bool,
        singingCompanionAvailable: Bool = false,
        watchTogetherAvailable: Bool,
        readTogetherAvailable: Bool,
        activeExtensionCount: Int
    ) {
        self.hasProbed = hasProbed
        self.mapAvailable = mapAvailable
        self.gamesAvailable = gamesAvailable
        self.videoWatchResolverAvailable = videoWatchResolverAvailable
        self.pcCompanionAvailable = pcCompanionAvailable
        self.touchCompanionAvailable = touchCompanionAvailable
        self.singingCompanionAvailable = singingCompanionAvailable
        self.watchTogetherAvailable = watchTogetherAvailable
        self.readTogetherAvailable = readTogetherAvailable
        self.activeExtensionCount = max(0, activeExtensionCount)
    }

    /// 首页 / 房间是否应提供「一起看」入口（需要服务端支持一起看或已装 video_watch 插件）。
    public var canShowWatchTogether: Bool {
        watchTogetherAvailable || videoWatchResolverAvailable
    }

    /// 设置页是否应展示「CEP 生态扩展中心」（至少存在 1 个已挂载的外部 CEP 扩展）。
    public var shouldShowExtensionsHub: Bool {
        activeExtensionCount > 0
    }

    /// 合并 `/status` 与 `/extensions` 的真实返回，生成确定的插件可见性快照。
    public static func resolve(
        status: StatusData?,
        catalog: CEPExtensionCatalog?,
        hasStandaloneMapConfig: Bool = false
    ) -> CEPEcosystemAvailability {
        let effectiveCatalog = catalog ?? status?.extensions
        let namespaces: Set<String> = Set(
            (effectiveCatalog?.activeNamespaces ?? []).map { $0.lowercased() }
        )

        let hasMapExtension = namespaces.contains("map") || namespaces.contains("map_companion")
        let mapFlagFromStatus = (status?.map?.available == true)
            || (status?.capabilities?.map == true)
            || (status?.capabilities?.mapProxy == true)
            || (status?.features?.mapProxy == true)
        let mapAvailable = hasMapExtension || mapFlagFromStatus || hasStandaloneMapConfig

        let hasGameProvider = !(effectiveCatalog?.gameProviders.isEmpty ?? true)
            || namespaces.contains("game")
            || namespaces.contains("game_companion")
        let hasEnabledGameInStatus = (status?.games?.games?.contains(where: { $0.enabled != false }) == true)
        let gameFlagFromStatus = (status?.games?.available == true)
            || (status?.games?.ready == true)
            || (status?.capabilities?.games == true)
            || hasEnabledGameInStatus
        let gamesAvailable = hasGameProvider || gameFlagFromStatus

        let hasMediaResolver = !(effectiveCatalog?.mediaResolvers.isEmpty ?? true)
            || namespaces.contains("video_watch")
            || (effectiveCatalog?.actions["video_watch"]?.isEmpty == false)

        let pcAvailable = (effectiveCatalog?.actions["pc_companion"]?.isEmpty == false)
            || namespaces.contains("pc_companion")

        let touchAvailable = effectiveCatalog.map { TouchCompanionDiscovery.isInstalled(catalog: $0) } ?? false
        let singingAvailable = (effectiveCatalog?.actions["singing_companion"]?.isEmpty == false)
            || namespaces.contains("singing_companion")

        let togetherModes = Set((status?.together?.modes ?? []).map { $0.lowercased() })
        let watchAvailable = (status?.capabilities?.watch == true)
            || togetherModes.contains("watch")
            || hasMediaResolver

        let readAvailable: Bool
        if let status {
            if let novelCap = status.capabilities?.novel {
                readAvailable = novelCap
            } else if !togetherModes.isEmpty {
                readAvailable = togetherModes.contains("novel") || togetherModes.contains("read")
            } else {
                // 未下发 novel 能力位时默认保留一起读（陪伴核心功能）
                readAvailable = true
            }
        } else {
            readAvailable = true
        }

        let cardCount = effectiveCatalog.map { CEPExtensionHubPolicy.buildCards(from: $0).count } ?? 0

        return CEPEcosystemAvailability(
            hasProbed: (status != nil) || (catalog != nil),
            mapAvailable: mapAvailable,
            gamesAvailable: gamesAvailable,
            videoWatchResolverAvailable: hasMediaResolver,
            pcCompanionAvailable: pcAvailable,
            touchCompanionAvailable: touchAvailable,
            singingCompanionAvailable: singingAvailable,
            watchTogetherAvailable: watchAvailable,
            readTogetherAvailable: readAvailable,
            activeExtensionCount: cardCount
        )
    }

    /// 收到 `/events/ws` 的 `presence_update` 时实时刷新地图可用态。
    public func updating(mapAvailable nextMap: Bool) -> CEPEcosystemAvailability {
        CEPEcosystemAvailability(
            hasProbed: true,
            mapAvailable: nextMap,
            gamesAvailable: gamesAvailable,
            videoWatchResolverAvailable: videoWatchResolverAvailable,
            pcCompanionAvailable: pcCompanionAvailable,
            touchCompanionAvailable: touchCompanionAvailable,
            singingCompanionAvailable: singingCompanionAvailable,
            watchTogetherAvailable: watchTogetherAvailable,
            readTogetherAvailable: readTogetherAvailable,
            activeExtensionCount: activeExtensionCount
        )
    }

    /// 按当前已安装插件过滤设置内搜索结果：未安装游戏/地图/一起看插件时直接隐藏对应结果，做到用户无感。
    public func allowsSettingsSearchHit(_ hit: SettingsSearchHit) -> Bool {
        if hit.entry.section == .miniGame {
            return gamesAvailable
        }
        let targetID = hit.entry.destination.targetIdentifier ?? ""
        let id = hit.entry.id.lowercased()
        let title = hit.entry.title
        if targetID.hasPrefix("game:") || targetID == "games" || id.contains("game") || title.contains("游戏") {
            return gamesAvailable
        }
        if targetID == "map" || id.contains("map") || title.contains("陪伴地图") {
            return mapAvailable
        }
        if targetID == "watch" || id.contains("watch") || title.contains("一起看") {
            return canShowWatchTogether
        }
        return true
    }
}
