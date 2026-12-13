import Foundation
import Testing
@testable import CompanionKit

// M18 地图子面板数据源纯逻辑（雷达几何 / 足迹归一 / 隐私行 / 三态）。
// 全部打生产函数；上游出处见 MapPanelSources.swift 头注释。

@Suite("Map 面板数据源（M18）")
struct MapPanelSourcesTests {
    @Test func radarRangeLabelsAndDefaults() {
        #expect(MapRadarRangeOption.allCases.map { $0.label } == ["不限", "1km", "10km", "50km"])
        #expect(MapRadarRangeOption.defaultOption == .tenKilometers)
        #expect(MapRadarRangeOption.unlimited.maxMeters == nil)
        #expect(MapRadarRangeOption.oneKilometer.maxMeters == 1_000)
        #expect(MapRadarRangeOption.tenKilometers.maxMeters == 10_000)
        #expect(MapRadarRangeOption.fiftyKilometers.maxMeters == 50_000)
    }

    @Test func radarDistanceOneDegreeLatitude() {
        let meters = MapRadarMath.distanceMeters(latitude1: 0, longitude1: 0, latitude2: 0, longitude2: 1)
        #expect(abs(meters - 111_194.93) < 1.0)
        let zero = MapRadarMath.distanceMeters(latitude1: 31.2, longitude1: 121.4, latitude2: 31.2, longitude2: 121.4)
        #expect(zero == 0)
    }

    @Test func radarBearingCardinalDirections() {
        #expect(abs(MapRadarMath.bearingDegrees(latitude1: 0, longitude1: 0, latitude2: 1, longitude2: 0) - 0) < 0.001)
        #expect(abs(MapRadarMath.bearingDegrees(latitude1: 0, longitude1: 0, latitude2: 0, longitude2: 1) - 90) < 0.001)
        #expect(abs(MapRadarMath.bearingDegrees(latitude1: 0, longitude1: 0, latitude2: -1, longitude2: 0) - 180) < 0.001)
        #expect(abs(MapRadarMath.bearingDegrees(latitude1: 0, longitude1: 0, latitude2: 0, longitude2: -1) - 270) < 0.001)
    }

    @Test func radarRangeFilterDropsFarPlaces() {
        let near = MapRadarPlace(id: "near", name: "近", latitude: 0, longitude: 0.005, radiusMeters: 100)
        let far = MapRadarPlace(id: "far", name: "远", latitude: 0, longitude: 0.02, radiusMeters: 100)
        let blips = MapRadarMath.blips(centerLatitude: 0, centerLongitude: 0, places: [far, near], range: .oneKilometer)
        #expect(blips.count == 1)
        #expect(blips.first?.place.id == "near")
        let all = MapRadarMath.blips(centerLatitude: 0, centerLongitude: 0, places: [far, near], range: .fiftyKilometers)
        #expect(all.count == 2)
        #expect(all.map { $0.place.id } == ["near", "far"])
    }

    @Test func radarSortsByDistance() {
        let places = [
            MapRadarPlace(id: "b", name: "B", latitude: 0, longitude: 0.02, radiusMeters: 10),
            MapRadarPlace(id: "a", name: "A", latitude: 0, longitude: 0.005, radiusMeters: 10),
        ]
        let blips = MapRadarMath.blips(centerLatitude: 0, centerLongitude: 0, places: places, range: .unlimited)
        #expect(blips.map { $0.place.id } == ["a", "b"])
    }

    @Test func radarInsideRadiusFlag() {
        let inside = MapRadarPlace(id: "in", name: "内", latitude: 0, longitude: 0.005, radiusMeters: 1_000)
        let outside = MapRadarPlace(id: "out", name: "外", latitude: 0, longitude: 0.05, radiusMeters: 1_000)
        let blips = MapRadarMath.blips(centerLatitude: 0, centerLongitude: 0, places: [inside, outside], range: .tenKilometers)
        #expect(blips.first { $0.place.id == "in" }?.isInside == true)
        #expect(blips.first { $0.place.id == "out" }?.isInside == false)
    }

    @Test func radarScaleMetersUsesRangeOrFarthest() {
        let places = [MapRadarPlace(id: "p", name: "P", latitude: 0, longitude: 0.018, radiusMeters: 10)]
        let blips = MapRadarMath.blips(centerLatitude: 0, centerLongitude: 0, places: places, range: .unlimited)
        let scale = MapRadarMath.scaleMeters(blips: blips, range: .unlimited)
        #expect(abs(scale - 2_001.5) < 5)
        #expect(MapRadarMath.scaleMeters(blips: [], range: .unlimited) == 1_000)
        #expect(MapRadarMath.scaleMeters(blips: blips, range: .tenKilometers) == 10_000)
    }

    @Test func trailNormalizeFiltersInvalidAndSorts() {
        let dayStart: Int64 = 1_700_000_000_000
        let points = [
            MapTrailPoint(id: 1, latitude: 31.3, longitude: 121.5, recordedAtMillis: dayStart + 3_000),
            MapTrailPoint(id: 2, latitude: 31.1, longitude: 121.2, recordedAtMillis: dayStart - 1),
            MapTrailPoint(id: 3, latitude: 200, longitude: 121.2, recordedAtMillis: dayStart + 2_000),
            MapTrailPoint(id: 4, latitude: 31.2, longitude: 121.4, recordedAtMillis: dayStart + 1_000),
        ]
        let normalized = MapTrailNormalizer.normalize(points, dayStartMillis: dayStart)
        #expect(normalized.map { $0.id } == [4, 1])
        #expect(normalized.first?.recordedAtMillis == dayStart + 1_000)
    }

    @Test func trailSummaryCountsLatestAndEarliest() {
        let latest = MapTrailPoint(id: 9, latitude: 30, longitude: 120, recordedAtMillis: 3_000)
        let earliest = MapTrailPoint(id: 8, latitude: 30, longitude: 120, recordedAtMillis: 1_000)
        let summary = MapTrailNormalizer.summary([latest, earliest])
        #expect(summary.pointCount == 2)
        #expect(summary.latest?.id == 9)
        #expect(summary.earliest?.id == 8)
        #expect(MapTrailNormalizer.summary([]).latest == nil)
    }

    @Test func panelRadarWithoutPlacesIsNoData() {
        let state = MapPanelAvailability.state(for: .localRadar, inventory: MapPanelSourceInventory(locationFixAvailable: true))
        guard case .noData(let reason) = state else {
            Issue.record("雷达无地点应为 noData")
            return
        }
        #expect(reason.contains("已保存地点"))
    }

    @Test func panelRadarWithPlacesAndFixIsReady() {
        let inventory = MapPanelSourceInventory(locationFixAvailable: true, savedPlaceCount: 2)
        #expect(MapPanelAvailability.state(for: .localRadar, inventory: inventory) == .ready)
    }

    @Test func panelTrailWithoutStoreIsNoEquivalent() {
        let state = MapPanelAvailability.state(for: .todayTrail, inventory: MapPanelSourceInventory(locationFixAvailable: true))
        guard case .noEquivalent(let reason) = state else {
            Issue.record("足迹无本地库应为 noEquivalent")
            return
        }
        #expect(reason.contains("locationTrailDao"))
    }

    @Test func panelPrivacyFromShareRuntimeIsReady() {
        let inventory = MapPanelSourceInventory(locationFixAvailable: true, privacyPreferencesAvailable: true)
        #expect(MapPanelAvailability.state(for: .privacyPlaces, inventory: inventory) == .ready)
        let none = MapPanelAvailability.state(for: .privacyPlaces, inventory: MapPanelSourceInventory())
        #expect(none.title == "该平台无等价能力")
    }

    @Test func quickChatNeedsV2SceneChatEndpoint() {
        let state = MapQuickChatCapability.state(sceneChatAvailableOnV752: false)
        #expect(state.title == "该平台无等价能力")
        #expect(state.reason?.contains("/map/api/scene/chat") == true)
        #expect(MapQuickChatCapability.state(sceneChatAvailableOnV752: true) == .ready)
    }

    @Test func privacyRowsMarkLiveAndMissing() {
        let rows = MapPrivacyPanel.rows(
            sharingEnabled: true,
            mode: .foreground,
            authorization: .authorizedWhenInUse,
            lastFixAgeSeconds: 120,
            savedPlaceCount: 0,
            trailPointCount: 0
        )
        #expect(rows.count == 7)
        #expect(rows.first { $0.label == "位置共享" }?.value == "已开启")
        #expect(rows.first { $0.label == "共享模式" }?.value == "仅前台")
        #expect(rows.first { $0.label == "最近定位" }?.value == "2 分钟前")
        #expect(rows.first { $0.label == "常用地点" }?.state == .notIntegrated)
        #expect(rows.first { $0.label == "今日足迹" }?.state == .notIntegrated)
        #expect(MapPrivacyPanel.lastFixText(ageSeconds: nil) == "尚无定位")
    }
}
