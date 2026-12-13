import Foundation
import Testing
@testable import CompanionKit

@Suite("M68 CEP 生态插件无感自动显隐门控")
struct M68CEPEcosystemGatingTests {

    @Test("未安装任何外部 CEP 插件时：地图、游戏、电脑同屏、牵手互动、扩展中心全部自动隐藏")
    func hidesAllOptionalPluginsWhenUninstalled() throws {
        let json = """
        {
          "api_version": "2.0",
          "paired": true,
          "together": { "available": true, "ready": true, "modes": ["work", "call", "novel"] },
          "games": { "available": false, "ready": false, "games": [] },
          "map": { "available": false },
          "capabilities": { "room": true, "call": true, "watch": false, "novel": true, "games": false, "map": false }
        }
        """
        let status = try JSONDecoder().decode(StatusData.self, from: Data(json.utf8))
        let emptyCatalog = CEPExtensionCatalog()

        let eco = CEPEcosystemAvailability.resolve(status: status, catalog: emptyCatalog)
        #expect(eco.hasProbed == true)
        #expect(eco.mapAvailable == false)
        #expect(eco.gamesAvailable == false)
        #expect(eco.videoWatchResolverAvailable == false)
        #expect(eco.pcCompanionAvailable == false)
        #expect(eco.touchCompanionAvailable == false)
        #expect(eco.canShowWatchTogether == false)
        #expect(eco.readTogetherAvailable == true)
        #expect(eco.shouldShowExtensionsHub == false)

        // 设置内搜索同步屏蔽未装插件的小游戏/游戏大厅/陪伴地图入口，做到用户无感
        let gameHits = SettingsSearchBuckets.search("五子棋")
        #expect(gameHits.contains { $0.entry.section == .miniGame })
        let allowedGameHits = gameHits.filter { eco.allowsSettingsSearchHit($0) }
        #expect(!allowedGameHits.contains { $0.entry.section == .miniGame })
        #expect(!allowedGameHits.contains { $0.entry.title.contains("五子棋") || $0.entry.title.contains("游戏") })

        let mapHits = SettingsSearchBuckets.search("陪伴地图")
        let allowedMapHits = mapHits.filter { eco.allowsSettingsSearchHit($0) }
        #expect(!allowedMapHits.contains { $0.entry.title.contains("陪伴地图") })
    }

    @Test("按需安装部分插件时：只展示已安装插件对应的入口，其余保持静默隐藏")
    func revealsOnlyInstalledPlugins() throws {
        let catalog = CEPExtensionCatalog(
            cepVersion: "2.0",
            gatewayExtensions: [
                CEPGatewayExtensionItem(namespace: "map", prefix: "/map", hasWS: true),
            ],
            actions: [
                "touch_companion": [
                    CEPMobileActionItem(action: "state", description: "状态"),
                    CEPMobileActionItem(action: "touch", description: "触摸"),
                ],
            ],
            mediaResolvers: [],
            gameProviders: []
        )

        let eco = CEPEcosystemAvailability.resolve(status: nil, catalog: catalog)
        #expect(eco.mapAvailable == true)
        #expect(eco.touchCompanionAvailable == true)
        #expect(eco.gamesAvailable == false)
        #expect(eco.pcCompanionAvailable == false)
        #expect(eco.videoWatchResolverAvailable == false)
        #expect(eco.shouldShowExtensionsHub == true)
        #expect(eco.activeExtensionCount == 2)

        // presence_update 实时下线地图时即时收敛
        let mapOff = eco.updating(mapAvailable: false)
        #expect(mapOff.mapAvailable == false)
        #expect(mapOff.touchCompanionAvailable == true)
    }

    @Test("全套生态插件挂载时全部解锁，且 touch_companion 在生态中心有完整中文展示")
    func fullEcosystemUnlockedAndFriendlyMetadata() {
        let catalog = CEPExtensionCatalog(
            cepVersion: "2.0",
            gatewayExtensions: [
                CEPGatewayExtensionItem(namespace: "map", prefix: "/map", hasWS: true),
            ],
            actions: [
                "pc_companion": [CEPMobileActionItem(action: "viewer_lease", description: "租约")],
                "touch_companion": [CEPMobileActionItem(action: "touch", description: "互动")],
                "video_watch": [CEPMobileActionItem(action: "resolve_preview", description: "解析")],
            ],
            mediaResolvers: [
                CEPMediaResolverItem(providerID: "video_watch.resolver", namespace: "video_watch", priority: 10),
            ],
            gameProviders: [
                CEPGameProviderItem(providerID: "game:astrbot", namespace: "game_companion"),
            ]
        )

        let eco = CEPEcosystemAvailability.resolve(status: nil, catalog: catalog)
        #expect(eco.mapAvailable == true)
        #expect(eco.gamesAvailable == true)
        #expect(eco.videoWatchResolverAvailable == true)
        #expect(eco.canShowWatchTogether == true)
        #expect(eco.pcCompanionAvailable == true)
        #expect(eco.touchCompanionAvailable == true)
        #expect(eco.activeExtensionCount == 5)

        let cards = CEPExtensionHubPolicy.buildCards(from: catalog)
        let touchCard = cards.first { $0.namespace == "touch_companion" }
        #expect(touchCard?.displayName == "我会牵起你的手")
        #expect(touchCard?.symbolName == "hand.raised.fingers.spread.fill")
    }

    @Test("用户手动配置独立地图地址时仍展示地图入口")
    func standaloneMapConfigKeepsMapVisible() {
        let eco = CEPEcosystemAvailability.resolve(
            status: nil,
            catalog: CEPExtensionCatalog(),
            hasStandaloneMapConfig: true
        )
        #expect(eco.mapAvailable == true)
        #expect(eco.gamesAvailable == false)
    }
}
