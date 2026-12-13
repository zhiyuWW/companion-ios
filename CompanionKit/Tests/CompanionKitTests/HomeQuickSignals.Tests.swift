import Testing
import Foundation
@testable import CompanionKit

@Suite("首页快捷入口 A6")
struct HomeQuickSignalsTests {

    private let upstreamOrder: [HomeQuickSignal] = [
        .privacyPanel, .savedPlaces, .travelPlan, .healthQuick, .anniversaries,
    ]

    @Test func 顺序与上游HomeScreen路由一致() {
        #expect(HomeQuickRegistry.orderedSignals == upstreamOrder)
        #expect(HomeQuickRegistry.entries().map(\.signal) == upstreamOrder)
    }

    @Test func 五个入口文案逐字取上游注册表() {
        #expect(HomeQuickRegistry.entry(for: .privacyPanel).title == "位置隐私透明预览面板")
        #expect(HomeQuickRegistry.entry(for: .savedPlaces).title == "常用地点与省电围栏")
        #expect(HomeQuickRegistry.entry(for: .travelPlan).title == "旅途与出行计划")
        #expect(HomeQuickRegistry.entry(for: .healthQuick).title == "今日健康与步数速览")
        #expect(HomeQuickRegistry.entry(for: .anniversaries).title == "纪念日与倒数日管理")
    }

    @Test func 点击目标五个sheet互不重复() {
        #expect(Set(HomeQuickRegistry.orderedSignals.map(\.target)).count == 5)
        #expect(HomeQuickSignal.healthQuick.target == .healthQuickSheet)
        #expect(HomeQuickSignal.anniversaries.target == .anniversariesSheet)
    }

    @Test func 五个入口全部接线不再有暂未接入说明页() {
        #expect(HomeQuickRegistry.availability(for: .healthQuick) == .wired(.healthQuickSheet))
        #expect(HomeQuickRegistry.availability(for: .savedPlaces) == .wired(.savedPlacesSheet))
        #expect(HomeQuickRegistry.availability(for: .anniversaries) == .wired(.anniversariesSheet))
        // M49：位置隐私透明预览接本机 M17 运行态，不再弹「暂未接入」说明页。
        #expect(HomeQuickRegistry.availability(for: .privacyPanel) == .wired(.privacyPanelSheet))
        // 切片 D：旅途计划接本机版手动记录面板（UserDefaults，无自动提醒/云同步）。
        #expect(HomeQuickRegistry.availability(for: .travelPlan) == .wired(.travelPlanSheet))
        for signal in HomeQuickRegistry.orderedSignals {
            guard case .wired(let target) = HomeQuickRegistry.availability(for: signal) else {
                Issue.record("五个入口应全部接线: \(signal)")
                continue
            }
            #expect(target == signal.target)
        }
    }

    @Test func 常用地点入口字段与上游注册表逐字一致() {
        // M32 A10 遗留补线：上游 HomeScreen.kt:182 SAVED_PLACES -> showPlacesSheet = true；
        // 注册表条目 SettingSearchRegistry.kt:1168-1175（loc_saved_places）。
        let entry = HomeQuickRegistry.entry(for: .savedPlaces)
        #expect(entry.target == .savedPlacesSheet)
        #expect(entry.subtitle == "管理家、公司、车站等常用地点，进出时更省电准确")
        #expect(entry.keywords == ["常用地点", "地理围栏", "家和公司", "地点管理", "省电围栏"])
        #expect(entry.availability == .wired(.savedPlacesSheet))
    }

    @Test func 常用地点接线后降级由M29面板无数据源说明承担() {
        // 入口不再 notWired，但本机无 saved_places 本地库：说明文案取 M29 面板常量，不伪造保存。
        #expect(SavedPlacesPanel.noDataSourceReason.contains("无法保存或展示常用地点"))
        #expect(HomeQuickRegistry.availability(for: .savedPlaces) != .notWired(reason: SavedPlacesPanel.noDataSourceReason))
        #expect(HomeQuickRegistry.availability(for: .privacyPanel) == .wired(.privacyPanelSheet))
        // 切片 D：旅途计划入口接本机版面板；面板内部常驻声明「仅本机保存，未与服务器同步」，
        // 缺的 /travel/plan、/travel/event 写在面板说明里（入口本身不再弹说明页）。
        #expect(HomeQuickRegistry.availability(for: .travelPlan) == .wired(.travelPlanSheet))
    }

    @Test func 注册表ID与关键字非空() {
        for entry in HomeQuickRegistry.entries() {
            #expect(entry.id == entry.signal.rawValue)
            #expect(!entry.keywords.isEmpty)
            #expect(!entry.subtitle.isEmpty)
        }
    }
}
