import Foundation
import Testing
@testable import CompanionKit

@Suite("M53 真机反馈修复（动态能力位设置与 iOS 后台刷新策略）")
struct M53RealDeviceFeedbackTests {
    @Test("V2 网关能力位为 true 时，日常问候 / 出行 / 健康作息 / 已配对设备动态切换为 actionable")
    func resolvedItemsReflectLiveV2Capabilities() {
        let caps = ServerCapabilities(
            serverURL: "https://companion.example.test",
            mapAvailable: true,
            lifeSignalsSupported: true,
            travelEventsSupported: true,
            travelPlanSupported: true,
            momentSupported: true,
            qrPairingSupported: true,
            presenceSupported: true,
            healthSnapshotSupported: true,
            statusProbed: true
        )
        let life = SettingsCatalog.resolvedItems(in: .lifeHealth, capabilities: caps, isV2Gateway: true)
        #expect(life.first { $0.id == "life.routine" }?.availability == .actionable)
        #expect(life.first { $0.id == "life.greeting" }?.availability == .actionable)
        #expect(life.first { $0.id == "life.travel" }?.availability == .actionable)
        #expect(life.first { $0.id == "life.music" }?.availability == .platformUnavailable)

        let privacy = SettingsCatalog.resolvedItems(in: .privacyAbout, capabilities: caps, isV2Gateway: true)
        #expect(privacy.first { $0.id == "privacy.devices" }?.availability == .actionable)
        #expect(privacy.first { $0.id == "privacy.background" }?.availability == .actionable)
    }

    @Test("旧网关未开通 V2 能力时仍如实标 serverMissing")
    func resolvedItemsStayServerMissingOnLegacyGateway() {
        let caps = ServerCapabilities(
            serverURL: "http://192.0.2.10:6322",
            lifeSignalsSupported: false,
            travelEventsSupported: false,
            travelPlanSupported: false,
            healthSnapshotSupported: false,
            statusProbed: true
        )
        let life = SettingsCatalog.resolvedItems(in: .lifeHealth, capabilities: caps, isV2Gateway: false)
        #expect(life.first { $0.id == "life.greeting" }?.availability == .serverMissing)
        #expect(life.first { $0.id == "life.travel" }?.availability == .serverMissing)
    }

    @Test("BackgroundRefreshPolicy 检查清单正确反映系统开关、低电量与定位状态")
    func backgroundRefreshChecklistReflectsSystemState() {
        #expect(BackgroundRefreshPolicy.refreshTaskIdentifier == "com.companion.space.refresh")
        let allGood = BackgroundRefreshPolicy.checklist(
            systemStatus: .available,
            lowPowerModeEnabled: false,
            hasAlwaysLocation: true
        )
        #expect(allGood.count == 3)
        #expect(allGood.allSatisfy { $0.passed })

        let restricted = BackgroundRefreshPolicy.checklist(
            systemStatus: .denied,
            lowPowerModeEnabled: true,
            hasAlwaysLocation: false
        )
        #expect(restricted.allSatisfy { !$0.passed })
        #expect(restricted.first { $0.id == "bg.refresh" }?.actionHint.contains("后台 App 刷新") == true)
    }
}