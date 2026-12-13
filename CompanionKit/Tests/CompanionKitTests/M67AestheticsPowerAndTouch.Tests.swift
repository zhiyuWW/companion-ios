import Foundation
import Testing
@testable import CompanionKit

@Suite("M67 陪伴通知降噪、纯浅深色省电动效联动与牵手互动 CEP v2 契约")
struct M67AestheticsPowerAndTouchTests {

    @Test("网关上下线属于底层噪音，companionshipDirective 必须静默拦截，仅保留陪伴关键提醒")
    func notificationFiltersGatewayNoise() {
        #expect(CompanionNotificationEventMapper.isGatewayNoise(.gatewayConnected) == true)
        #expect(CompanionNotificationEventMapper.isGatewayNoise(.gatewayDisconnected) == true)
        #expect(CompanionNotificationEventMapper.companionshipDirective(for: .gatewayConnected) == nil)
        #expect(CompanionNotificationEventMapper.companionshipDirective(for: .gatewayDisconnected) == nil)

        let greeting = CompanionNotificationEventMapper.companionshipDirective(
            for: .companionGreeting(companionName: "小雨", message: "外面起风了，记得加件外套。")
        )
        if case .deliver(let content, _)? = greeting {
            #expect(content.title == "小雨")
            #expect(content.body.contains("外套"))
            #expect(content.target == .call)
        } else {
            Issue.record("expected companionGreeting to deliver")
        }

        let touchReply = CompanionNotificationEventMapper.companionshipDirective(
            for: .touchInteractionReply(companionName: "小雨", bodyPart: "手背", reply: "掌心好暖呀")
        )
        if case .deliver(let content, _)? = touchReply {
            #expect(content.title == "小雨")
            #expect(content.body == "掌心好暖呀")
        } else {
            Issue.record("expected touchInteractionReply to deliver")
        }
    }

    @Test("省电与动效联动：系统低电量模式或手动省电时收敛环境动效并拉长轮询节拍")
    func powerMotionPolicyResolution() {
        let normal = AppMotionStyleState.resolve(profile: .automatic, systemLowPowerMode: false, reduceMotionEnabled: false)
        #expect(normal.isPowerSavingActive == false)
        #expect(normal.shouldAnimateAmbient == true)
        #expect(normal.useRichGlassSpecularity == true)
        #expect(normal.atmospherePollSeconds == 60)
        #expect(normal.statusBadgeText == nil)

        let autoLow = AppMotionStyleState.resolve(profile: .automatic, systemLowPowerMode: true, reduceMotionEnabled: false)
        #expect(autoLow.isPowerSavingActive == true)
        #expect(autoLow.shouldAnimateAmbient == false)
        #expect(autoLow.useRichGlassSpecularity == false)
        #expect(autoLow.atmospherePollSeconds == 180)
        #expect(autoLow.statusBadgeText == "低电量联动省电")

        let manualSave = AppMotionStyleState.resolve(profile: .powerSaving, systemLowPowerMode: false, reduceMotionEnabled: false)
        #expect(manualSave.isPowerSavingActive == true)
        #expect(manualSave.statusBadgeText == "省电模式")

        let light = IOSApplePalette.current(isDark: false)
        let dark = IOSApplePalette.current(isDark: true)
        #expect(light.isDark == false)
        #expect(dark.isDark == true)
        #expect(light.canvasTop != dark.canvasTop)
        #expect(light.accentPrimary.hex == 0x007AFF)
        #expect(dark.accentPrimary.hex == 0x0A84FF)
    }

    @Test("「我会牵起你的手」CEP v2 严格按 /extensions 发现；未安装时返回 false，已安装时正确构造坐标与省电画质载荷")
    func touchCompanionDiscoveryAndPayloads() {
        let emptyCatalog = CEPExtensionCatalog(
            cepVersion: "2.0",
            gatewayExtensions: [],
            actions: [:],
            mediaResolvers: [],
            gameProviders: []
        )
        #expect(TouchCompanionDiscovery.isInstalled(catalog: emptyCatalog) == false)

        let installedCatalog = CEPExtensionCatalog(
            cepVersion: "2.0",
            gatewayExtensions: [],
            actions: [
                "touch_companion": [
                    CEPMobileActionItem(action: "touch", description: "触摸互动"),
                    CEPMobileActionItem(action: "portrait", description: "获取形象"),
                ],
            ],
            mediaResolvers: [],
            gameProviders: []
        )
        #expect(TouchCompanionDiscovery.isInstalled(catalog: installedCatalog) == true)

        let payload = TouchCompanionDiscovery.makeTouchPayload(
            x: 1.4,
            y: -0.2,
            gesture: .holdHand,
            userNote: "牵起你的手"
        )
        #expect(payload["x"] == .double(1.0))
        #expect(payload["y"] == .double(0.0))
        #expect(payload["gesture"] == .string("hold_hand"))
        #expect(payload["user_note"] == .string("牵起你的手"))

        let normalFetch = TouchCompanionDiscovery.makePortraitFetchPayload(imageID: "tp_1", isPowerSaving: false)
        let lowFetch = TouchCompanionDiscovery.makePortraitFetchPayload(imageID: "tp_1", isPowerSaving: true)
        #expect(normalFetch["max_edge"] == .int(1152))
        #expect(lowFetch["max_edge"] == .int(768))
        #expect(TouchHapticPattern.from(raw: "shy_flutter") == .shyFlutter)
        #expect(TouchHapticPattern.from(raw: "unknown") == .gentlePresence)

        let live = CompanionLiveActivitySnapshot.forWithYou(
            companionName: "小雨",
            isVoiceActive: false,
            watchTitle: nil,
            isCUAActive: false,
            cuaAppName: nil,
            cuaAction: nil,
            isTouchInteractive: true,
            touchMoodHint: "害羞开心",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(live.mode == .touchCompanion)
        #expect(live.headline == "牵手互动中")
        #expect(live.detail == "害羞开心")
    }
}
