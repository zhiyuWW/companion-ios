import Foundation
import Testing
@testable import CompanionKit

// M18 地图三块只读面板接真实数据源（bootstrap/state 的 sync_fields.nodes、presence、
// user_live_context.user_trail / .privacy）的 DTO 容错、抽样、几何与空态。
// 夹具全部为假值；上游出处见 MapPanelLiveData.swift 头注释。

private func payload(_ json: String) -> MapStageSyncPayload? {
    MapStageSyncPayload.decodeJSON(Data(json.utf8))
}

private let nodeJSON = #"""
{"place_id":"p1","name":"家","city":"测试城","kind":"home","x_pct":"0.42","y_pct":0.61,
 "lat":"31.2","lng":121.4,"fog_state":"HOME","discovered":1,"is_home":true,"is_current":false,
 "indoor_space_id":"sp1","summary":"驻留"}
"""#

private let presenceJSON = #"""
{"role_id":"role_x","world_id":"world_x","current_place_id":"p1","state":"staying",
 "mood_label":"平静","activity":"整理房间","current_lat":31.2,"current_lng":121.4}
"""#

@Suite("Map 面板真实数据源（M18）")
struct MapPanelLiveDataTests {
    // MARK: DTO 容错

    @Test func nodeDecodesTolerantScalarTypes() {
        let node = try! JSONDecoder().decode(MapSyncNode.self, from: Data(nodeJSON.utf8))
        #expect(node.placeID == "p1")
        #expect(abs((node.xPct ?? -1) - 0.42) < 0.0001)
        #expect(abs((node.yPct ?? -1) - 0.61) < 0.0001)
        #expect(abs((node.latitude ?? 0) - 31.2) < 0.0001)
        #expect(node.fogState == "home")
        #expect(node.discovered == true)
        #expect(node.isHome == true)
        #expect(node.hasValidCoordinate)
    }

    @Test func nodeMissingOptionalFieldsStaysNil() {
        let node = try! JSONDecoder().decode(MapSyncNode.self, from: Data(#"{"place_id":"p2"}"#.utf8))
        #expect(node.xPct == nil)
        #expect(node.yPct == nil)
        #expect(node.latitude == nil)
        #expect(node.hasValidCoordinate == false)
        #expect(node.fogLabel == "未知")
    }

    @Test func nodesArrayIsLossyPerElement() {
        let json = #"{"nodes":[{"place_id":"a","lat":31,"lng":121},"bad",3,{"place_id":"b","lat":32,"lng":121}]}"#
        let p = payload(json)
        #expect(p?.nodes.count == 2)
        #expect(p?.nodes.map(\.placeID) == ["a", "b"])
        #expect(p?.nodes.first?.hasValidCoordinate == true)
    }

    @Test func payloadDecodesEnvelopeAndAllBlocks() {
        let json = #"""
        {"data":{"nodes":[\#(nodeJSON)],"presence":\#(presenceJSON),
          "user_live_context":{"available":true,"observed_at":1700000000.5,
            "user_trail":[{"lat":31.2,"lng":121.4,"ts":1700000000.0,"coord_system":"wgs84"}],
            "privacy":{"scope":"owner_private_only","strip_in_group":true,"address_precision":"district"},
            "location":{"available":true,"lat":31.2,"lng":121.4,"accuracy_m":"12.5","freshness":"fresh"}}}}
        """#
        let p = payload(json)
        #expect(p?.nodes.count == 1)
        #expect(p?.presence?.hasValidPosition == true)
        #expect(p?.userLiveContext?.trail.count == 1)
        #expect(p?.userLiveContext?.privacy?.scope == "owner_private_only")
        #expect(p?.userLiveContext?.location?.freshness == "fresh")
        #expect(p?.hasAnyPanelData == true)
    }

    @Test func payloadMissingBlocksIsEmptyNotFake() {
        let p = payload("{}")
        #expect(p != nil)
        #expect(p?.nodes.isEmpty == true)
        #expect(p?.presence == nil)
        #expect(p?.userLiveContext == nil)
        #expect(p?.hasAnyPanelData == false)
    }

    @Test func payloadInvalidJSONReturnsNil() {
        #expect(payload("not json") == nil)
        #expect(MapStageSyncPayload.decodeJSON(Data()) == nil)
    }

    @Test func presenceMissingCoordinatesIsNotPositioned() {
        let json = #"{"current_place_id":"p1"}"#
        let p = try! JSONDecoder().decode(MapPresenceSnapshot.self, from: Data(json.utf8))
        #expect(p.hasValidPosition == false)
        #expect(p.currentLatitude == nil)
    }

    @Test func mergedPrefersBootstrapNodesAndStateContext() {
        let bootstrap = payload(#"{"nodes":[{"place_id":"a","lat":31,"lng":121}],"presence":{"current_lat":31,"current_lng":121}}"#)
        let state = payload(#"{"user_live_context":{"available":true,"privacy":{"scope":"owner_private_only","strip_in_group":true,"address_precision":"district"}}}"#)
        let merged = MapStageSyncPayload.merged(bootstrap: bootstrap, state: state)
        #expect(merged.nodes.map(\.placeID) == ["a"])
        #expect(merged.presence?.hasValidPosition == true)
        #expect(merged.userLiveContext?.privacy?.stripInGroup == true)
    }

    // MARK: 雷达

    @Test func radarCenterPrefersPresenceThenLocation() {
        let presence = try! JSONDecoder().decode(MapPresenceSnapshot.self, from: Data(presenceJSON.utf8))
        let context = payload(#"{"user_live_context":{"available":true,"location":{"available":true,"lat":30,"lng":120}}}"#)?.userLiveContext
        let center = MapRadarLiveSource.center(presence: presence, userLiveContext: context)
        #expect(center?.source.contains("presence") == true)
        #expect(abs((center?.latitude ?? 0) - 31.2) < 0.0001)

        let fallback = MapRadarLiveSource.center(presence: nil, userLiveContext: context)
        #expect(fallback?.source.contains("location") == true)
        #expect(abs((fallback?.latitude ?? 0) - 30) < 0.0001)
    }

    @Test func radarCenterNilWithoutAnySource() {
        #expect(MapRadarLiveSource.center(presence: nil, userLiveContext: nil) == nil)
        let invalid = payload(#"{"presence":{"current_lat":"x","current_lng":null},"user_live_context":{"available":true,"location":{"lat":200,"lng":121}}}"#)
        #expect(MapRadarLiveSource.center(presence: invalid?.presence, userLiveContext: invalid?.userLiveContext) == nil)
    }

    @Test func radarPlacesDropInvalidCoordinates() {
        let nodes = payload(#"""
        {"nodes":[
          {"place_id":"ok","lat":31.2,"lng":121.4},
          {"place_id":"nolat","lng":121.4},
          {"place_id":"badlat","lat":200,"lng":121.4},
          {"place_id":"strbad","lat":"abc","lng":121.4}
        ]}
        """#)!.nodes
        let places = MapRadarLiveSource.places(from: nodes)
        #expect(places.map(\.id) == ["ok"])
        #expect(places.first?.radiusMeters == 0)
    }

    @Test func radarSnapshotFeedsExistingGeometry() {
        let nodes = payload(#"""
        {"nodes":[
          {"place_id":"east","name":"东","lat":0,"lng":0.005},
          {"place_id":"far","name":"远","lat":0,"lng":0.02}
        ]}
        """#)!.nodes
        let presence = try! JSONDecoder().decode(MapPresenceSnapshot.self, from: Data(#"{"current_lat":0,"current_lng":0}"#.utf8))
        let oneKm = MapRadarLiveSource.snapshot(nodes: nodes, presence: presence, userLiveContext: nil, range: .oneKilometer)
        #expect(oneKm?.blips.map { $0.place.id } == ["east"])
        #expect(abs((oneKm?.blips.first?.bearingDegrees ?? -1) - 90) < 0.01)
        #expect(oneKm?.scaleMeters == 1_000)
        let unlimited = MapRadarLiveSource.snapshot(nodes: nodes, presence: presence, userLiveContext: nil, range: .unlimited)
        #expect(unlimited?.blips.map { $0.place.id } == ["east", "far"])
        #expect(abs((unlimited?.scaleMeters ?? 0) - 2_224.0) < 10)
        #expect(unlimited?.droppedNodeCount == 0)
    }

    @Test func radarSnapshotNilWhenNoNodesOrNoCenter() {
        let presence = try! JSONDecoder().decode(MapPresenceSnapshot.self, from: Data(presenceJSON.utf8))
        #expect(MapRadarLiveSource.snapshot(nodes: [], presence: presence, userLiveContext: nil) == nil)
        let nodes = payload(#"{"nodes":[{"place_id":"a","lat":31,"lng":121}]}"#)!.nodes
        #expect(MapRadarLiveSource.snapshot(nodes: nodes, presence: nil, userLiveContext: nil) == nil)
    }

    @Test func radarRadiusZeroNeverClaimsInside() {
        let nodes = payload(#"{"nodes":[{"place_id":"a","lat":0,"lng":0.0000001}]}"#)!.nodes
        let presence = try! JSONDecoder().decode(MapPresenceSnapshot.self, from: Data(#"{"current_lat":0,"current_lng":0}"#.utf8))
        let snapshot = MapRadarLiveSource.snapshot(nodes: nodes, presence: presence, userLiveContext: nil)
        #expect(snapshot?.blips.first?.isInside == false)
    }

    @Test func radarFogLabelsMatchUpstream() {
        #expect(MapSyncNode.fogLabelsForTest == ["常住地", "已到访", "听闻", "未发现"])
    }

    // MARK: 足迹

    @Test func trailPointsFilterInvalidAndSortByTime() {
        let json = #"""
        {"user_trail":[
          {"lat":31.3,"lng":121.5,"ts":1700000003.0},
          {"lat":31.1,"lng":121.2,"ts":"1700000001.0"},
          {"lat":200,"lng":121.2,"ts":1700000002.0},
          {"lat":31.2,"lng":121.4},
          {"lat":31.2,"lng":121.4,"ts":0}
        ]}
        """#
        let direct = try! JSONDecoder().decode(MapUserLiveContext.self, from: Data(json.utf8))
        let points = MapTrailLiveSource.points(from: direct)
        #expect(points.count == 2)
        #expect(points.map { $0.recordedAtMillis } == [1_700_000_001_000, 1_700_000_003_000])
        #expect(points.first?.id == 1)
    }

    @Test func trailCapKeepsMostRecent120() {
        let items = (0..<130).map { #"{"lat":31.2,"lng":121.4,"ts":\#(1_700_000_000 + $0)}"# }.joined(separator: ",")
        let json = #"{"available":true,"user_trail":[\#(items)]}"#
        let context = try! JSONDecoder().decode(MapUserLiveContext.self, from: Data(json.utf8))
        let points = MapTrailLiveSource.points(from: context)
        #expect(points.count == 120)
        #expect(points.first?.recordedAtMillis == 1_700_000_010_000)
        #expect(points.last?.recordedAtMillis == 1_700_000_129_000)
        #expect(MapTrailLiveSource.samplingPolicyText.contains("120"))
    }

    @Test func trailTodayFilterUsesDayStart() {
        let items = [1_700_000_000.0, 1_700_086_400.0, 1_700_172_800.0]
            .map { #"{"lat":31.2,"lng":121.4,"ts":\#($0)}"# }.joined(separator: ",")
        let context = try! JSONDecoder().decode(MapUserLiveContext.self, from: Data(#"{"available":true,"user_trail":[\#(items)]}"#.utf8))
        let today = MapTrailLiveSource.todayPoints(from: context, dayStartMillis: 1_700_086_400_000)
        #expect(today.count == 2)
        #expect(today.first?.recordedAtMillis == 1_700_086_400_000)
    }

    @Test func trailEmptyWhenContextOrTrailMissing() {
        #expect(MapTrailLiveSource.points(from: nil).isEmpty)
        #expect(MapTrailLiveSource.points(from: MapUserLiveContext()).isEmpty)
        #expect(MapTrailLiveSource.emptyText.contains("user_trail"))
    }

    @Test func trailPlotNormalizesBoundingBox() {
        let points = [
            MapTrailPoint(latitude: 30, longitude: 120, recordedAtMillis: 1),
            MapTrailPoint(latitude: 31, longitude: 122, recordedAtMillis: 2),
        ]
        let plot = MapTrailPlot.normalized(points)
        #expect(plot.count == 2)
        #expect(abs(plot[0].x - 0) < 1e-9)
        #expect(abs(plot[0].y - 1) < 1e-9)
        #expect(abs(plot[1].x - 1) < 1e-9)
        #expect(abs(plot[1].y - 0) < 1e-9)
    }

    @Test func trailPlotSinglePointAndDegenerateAxis() {
        #expect(MapTrailPlot.normalized([]) == [])
        let single = MapTrailPlot.normalized([MapTrailPoint(latitude: 30, longitude: 120, recordedAtMillis: 1)])
        #expect(single.count == 1)
        #expect(abs(single[0].x - 0.5) < 1e-9 && abs(single[0].y - 0.5) < 1e-9)
        let sameLat = [
            MapTrailPoint(latitude: 30, longitude: 120, recordedAtMillis: 1),
            MapTrailPoint(latitude: 30, longitude: 121, recordedAtMillis: 2),
        ]
        let plot = MapTrailPlot.normalized(sameLat)
        #expect(plot.allSatisfy { abs($0.y - 0.5) < 1e-9 })
        #expect(abs(plot[0].x) < 1e-9 && abs(plot[1].x - 1) < 1e-9)
    }

    // MARK: 隐私（只读）

    @Test func privacyRowsAreReadOnlyTexts() {
        let privacy = try! JSONDecoder().decode(MapUserPrivacy.self, from: Data(
            #"{"scope":"owner_private_only","strip_in_group":1,"address_precision":"district"}"#.utf8))
        let rows = MapPrivacyLiveSource.rows(from: privacy)
        #expect(rows.count == 3)
        #expect(rows.map(\.label) == ["可见范围", "群聊中隐藏", "地址精度"])
        #expect(rows[0].value == "仅自己可见")
        #expect(rows[1].value.contains("是"))
        #expect(rows[2].value == "区/街区级")
        #expect(rows.allSatisfy { $0.state == .live })
        #expect(MapPrivacyLiveSource.readOnlyNote.contains("只读"))
        #expect(MapPrivacyLiveSource.readOnlyNote.contains("写 API"))
    }

    @Test func privacyEmptyWhenMissingOrUnknownPrecision() {
        #expect(MapPrivacyLiveSource.rows(from: nil).isEmpty)
        #expect(MapPrivacyLiveSource.precisionText("") == "未提供")
        #expect(MapPrivacyLiveSource.precisionText("city") == "城市级")
        #expect(MapPrivacyLiveSource.scopeText("group_visible") == "群内可见")
        #expect(MapPrivacyLiveSource.emptyText.contains("privacy"))
    }

    // MARK: 面板三态

    @Test func panelReadyWhenLiveSourcesPresent() {
        let inventory = MapPanelSourceInventory(
            syncNodeCount: 2,
            presenceAvailable: true,
            liveTrailPointCount: 5,
            livePrivacyAvailable: true
        )
        #expect(MapPanelAvailability.state(for: .localRadar, inventory: inventory) == .ready)
        #expect(MapPanelAvailability.state(for: .todayTrail, inventory: inventory) == .ready)
        #expect(MapPanelAvailability.state(for: .privacyPlaces, inventory: inventory) == .ready)
    }

    @Test func panelRadarNodesWithoutPresenceIsNoData() {
        let inventory = MapPanelSourceInventory(syncNodeCount: 3)
        guard case .noData(let reason) = MapPanelAvailability.state(for: .localRadar, inventory: inventory) else {
            Issue.record("有节点无 presence 应为 noData")
            return
        }
        #expect(reason.contains("presence"))
    }

    @Test func panelEmptyLiveDataKeepsHonestFallbacks() {
        let inventory = MapPanelSourceInventory(livePrivacyAvailable: false)
        guard case .noEquivalent(let privacyReason) = MapPanelAvailability.state(for: .privacyPlaces, inventory: inventory) else {
            Issue.record("无隐私数据应为 noEquivalent")
            return
        }
        #expect(privacyReason.contains("user_live_context.privacy"))
        guard case .noEquivalent(let trailReason) = MapPanelAvailability.state(for: .todayTrail, inventory: inventory) else {
            Issue.record("无足迹数据应为 noEquivalent")
            return
        }
        #expect(trailReason.contains("locationTrailDao"))
    }
}

private extension MapSyncNode {
    /// fog_state 四值 → 中文（hidden/heard/visited/home，world_models.py:459）。
    static let fogLabelsForTest: [String] = {
        ["home", "visited", "heard", "hidden"].map { state in
            var node = MapSyncNode()
            node.fogState = state
            return node.fogLabel
        }
    }()
}
