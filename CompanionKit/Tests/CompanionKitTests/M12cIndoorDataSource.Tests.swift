import Foundation
import Testing
@testable import CompanionKit

// M12c 室内 2D 平面图：真实数据源（bootstrap / state 的 indoor_spaces）测试。
// 全部样例为**脱敏假值**：无真实网关地址、无真实 token/设备标识、无本机用户名路径。

private func approx(_ a: Double, _ b: Double, tolerance: Double = 1e-9) -> Bool {
    abs(a - b) <= tolerance
}

private func decodePayload(_ json: String) -> IndoorSpacesPayload {
    let data = Data(json.utf8)
    return (try? JSONDecoder().decode(IndoorSpacesPayload.self, from: data)) ?? IndoorSpacesPayload()
}

@Suite("M12c viewbox 解析与坐标换算")
struct M12cIndoorViewboxTests {
    @Test func parsesFourNumberViewbox() {
        let box = IndoorViewbox.parse("0 0 640 440")
        #expect(box == IndoorViewbox(minX: 0, minY: 0, width: 640, height: 440))
        #expect(box?.isLegacy640x440 == true)
        #expect(approx(box?.aspectRatio ?? 0, 640.0 / 440.0))
    }

    @Test func parsesTwoNumberViewbox() {
        // 只有两数 = width height，原点 (0,0)。
        let box = IndoorViewbox.parse("1280 880")
        #expect(box == IndoorViewbox(minX: 0, minY: 0, width: 1280, height: 880))
        #expect(box?.isLegacy640x440 == false)
    }

    @Test func parsesMinOriginViewbox() {
        // 四数 = minX minY width height（上游默认 0 0 640 440 的形式）。
        let box = IndoorViewbox.parse("10, 20, 1280 880")
        #expect(box == IndoorViewbox(minX: 10, minY: 20, width: 1280, height: 880))
        #expect(box?.isLegacy640x440 == false)
    }

    @Test func rejectsMalformedStrings() {
        for raw in ["", "   ", "abc", "0 0 0 440", "0 0 640 -1", "1 2 3", "0 0 640 440 9", "0\t0\tnan\t440"] {
            #expect(IndoorViewbox.parse(raw) == nil, "非法 viewbox 必须回落而不是猜：\(raw)")
        }
        #expect(IndoorViewbox.parse(nil) == nil)
    }

    @Test func normalizesAndDenormalizesRoundTrip() {
        let box = IndoorViewbox(minX: 10, minY: 20, width: 1280, height: 880)
        let norm = box.normalizedPoint(viewX: 650, viewY: 460)
        #expect(approx(norm.x, 0.5))
        #expect(approx(norm.y, 0.5))
        let view = box.viewportPoint(normX: norm.x, normY: norm.y)
        #expect(approx(view.x, 650))
        #expect(approx(view.y, 460))
    }

    @Test func normalizedRectMatchesViewboxUnits() {
        let box = IndoorViewbox.legacyDefault
        // RoomSpec.x/y/w/h 是 viewbox 单位（640x440 下等价于乘回像素）。
        let rect = box.normalizedRect(x: 64, y: 44, width: 320, height: 220)
        #expect(approx(rect.x, 0.1))
        #expect(approx(rect.y, 0.1))
        #expect(approx(rect.width, 0.5))
        #expect(approx(rect.height, 0.5))
        let back = box.viewportRect(rect)
        #expect(approx(back.x, 64))
        #expect(approx(back.width, 320))
    }
}

@Suite("M12c indoor_spaces DTO 容错解码")
struct M12cIndoorSpaceDTODecodingTests {
    /// 脱敏假值样例：完整形态（bootstrap 外壳 {ok,data}）。
    private static let fullBootstrapJSON = #"""
    {"ok":true,"data":{"indoor_spaces":[
      {"space_id":"home-a","name":"示例居所","viewbox":"0 0 1280 880",
       "backdrop_mode":"vector","render_mode":"2d","layout_rev":3,
       "rooms":[
         {"id":"living","name":"客厅","x":64,"y":44,"w":640,"h":440,
          "kind":"living","flooring":"oak_plank","description":"样例描述",
          "furniture":["沙发",{"type":"lamp","label":"落地灯","x":10,"y":20,"w":8,"h":8,"rotation":370}],
          "doorways":[{"x":0.5,"y":0,"orientation":"top","radius":0.05}],
          "windows":[{"x":0.2,"y":0,"length":0.2,"side":"top"}],
          "anchor":{"x":0.1,"y":0.1}}
       ]}
    ]}}
    """#

    @Test func decodesBootstrapEnvelopeSample() throws {
        let payload = IndoorFloorplanData.decodePayload(data: Data(Self.fullBootstrapJSON.utf8))
        let spaces = try #require(payload?.indoorSpaces)
        #expect(spaces.count == 1)
        let space = try #require(spaces.first)
        #expect(space.spaceID == "home-a")
        #expect(space.name == "示例居所")
        #expect(space.viewboxText == "0 0 1280 880")
        #expect(space.viewbox == IndoorViewbox(minX: 0, minY: 0, width: 1280, height: 880))
        #expect(space.renderMode == "2d")
        #expect(space.layoutRev == 3)
        let room = try #require(space.rooms.first)
        #expect(room.roomID == "living")
        #expect(room.w == 640)
        #expect(room.furnitureNames == ["沙发"])
        #expect(room.furnitureItems.first?.label == "落地灯")
        #expect(room.furnitureItems.first?.rotation == 10) // 370 -> 10
        #expect(room.doorways.first?.orientation == "top")
        #expect(room.windows.first?.lengthNorm == 0.2)
        #expect(room.anchor == IndoorPoint(x: 0.1, y: 0.1))
    }

    @Test func decodesBareObjectWithoutEnvelope() {
        let json = #"{"indoor_spaces":[{"space_id":"s1","name":"裸对象"}]}"#
        let payload = IndoorFloorplanData.decodePayload(data: Data(json.utf8))
        #expect(payload?.indoorSpaces.first?.spaceID == "s1")
        #expect(payload?.indoorSpaces.first?.name == "裸对象")
    }

    @Test func toleratesMissingFields() {
        let json = #"{"indoor_spaces":[{"space_id":"s1"}]}"#
        let payload = IndoorFloorplanData.decodePayload(data: Data(json.utf8))
        let space = payload?.indoorSpaces.first
        #expect(space != nil)
        #expect(space?.viewboxText == "")
        #expect(space?.viewbox == .legacyDefault) // 缺失 viewbox 回落 640x440
        #expect(space?.backdropMode == "vector")
        #expect(space?.renderMode == "3d")
        #expect(space?.layoutRev == 1)
        #expect(space?.rooms.isEmpty == true)
        // 没有任何可渲染房间/楼层 → nil（交 App 层空态，不伪造）。
        #expect(space?.toModel() == nil)
    }

    @Test func toleratesWrongTypes() {
        let json = #"""
        {"indoor_spaces":[
          {"space_id":123,"viewbox":640,"rooms":"nope","floors":null,"layout_rev":"3"},
          {"space_id":"s2","viewbox":"0 0 640 440","rooms":[
            {"id":"r","x":"32","y":22,"w":320,"h":"220","furniture":["沙发"]}
          ]}
        ]}
        """#
        let payload = IndoorFloorplanData.decodePayload(data: Data(json.utf8))
        #expect(payload?.indoorSpaces.count == 2)
        #expect(payload?.indoorSpaces.first?.spaceID == "123")
        #expect(payload?.indoorSpaces.first?.viewbox == .legacyDefault)
        #expect(payload?.indoorSpaces.first?.layoutRev == 3)
        #expect(payload?.indoorSpaces.first?.rooms.isEmpty == true)
        // room 的数值字符串容错（"32" -> 32）。
        let room = payload?.indoorSpaces.last?.rooms.first
        #expect(room?.x == 32)
        #expect(room?.w == 320)
    }

    @Test func ignoresUnknownKeys() {
        let json = #"{"indoor_spaces":[{"space_id":"s1","unknown_key":{"a":1},"future_field":[1,2]}]}"#
        let payload = IndoorFloorplanData.decodePayload(data: Data(json.utf8))
        #expect(payload?.indoorSpaces.count == 1)
        #expect(payload?.indoorSpaces.first?.spaceID == "s1")
    }

    @Test func emptyIndoorSpacesDecodeToEmpty() {
        let payload = decodePayload(#"{"indoor_spaces":[]}"#)
        #expect(payload.indoorSpaces.isEmpty)
        #expect(IndoorFloorplanData.spaces(from: payload.indoorSpaces).isEmpty)
    }

    @Test func invalidJSONYieldsNil() {
        #expect(IndoorFloorplanData.decodePayload(data: Data("not json".utf8)) == nil)
        #expect(IndoorFloorplanData.decodePayload(data: Data("[1,2]".utf8)) == nil)
        #expect(IndoorFloorplanData.spaces(fromJSON: Data("not json".utf8)).isEmpty)
    }

    @Test func bootstrapPriorityOverState() {
        let bootstrap = decodePayload(#"{"indoor_spaces":[{"space_id":"from_bootstrap"}]}"#)
        let state = decodePayload(#"{"indoor_spaces":[{"space_id":"from_state"}]}"#)
        #expect(IndoorFloorplanData.merge(
            bootstrap: bootstrap.indoorSpaces, state: state.indoorSpaces
        ).first?.spaceID == "from_bootstrap")
        #expect(IndoorFloorplanData.merge(bootstrap: [], state: state.indoorSpaces).first?.spaceID == "from_state")
        #expect(IndoorFloorplanData.merge(bootstrap: [], state: []).isEmpty)
    }
}

@Suite("M12c 房间归一化与 anchor 口径")
struct M12cIndoorRoomNormalizationTests {
    private func model(from json: String) -> IndoorSpace? {
        IndoorFloorplanData.spaces(fromJSON: Data(json.utf8)).first
    }

    @Test func legacyViewboxAnchorMatchesNormalized() throws {
        // viewbox 恰为 640x440 时，anchor 直接当百分比 = x/y ÷ viewbox，两者一致。
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 640 440","rooms":[
          {"id":"r","name":"客厅","x":32,"y":22,"w":320,"h":220,"anchor":{"x":0.05,"y":0.05}}
        ]}]}
        """#
        let space = try #require(model(from: json))
        let room = try #require(space.rooms.first)
        #expect(approx(room.x, 0.05))
        #expect(approx(room.y, 0.05))
        #expect(approx(room.width, 0.5))
        #expect(approx(room.height, 0.5))
        let dto = try #require(IndoorFloorplanData.decodePayload(data: Data(json.utf8))?.indoorSpaces.first?.rooms.first)
        let anchor = try #require(dto.legacyAnchorNormalized)
        #expect(approx(anchor.x, room.x))
        #expect(approx(anchor.y, room.y))
    }

    @Test func nonLegacyViewboxAnchorIsNotPercentage() throws {
        // ★ 上游 anchor 固定按 640x440 归一化：viewbox 1280x880 时 anchor=0.1 但真实归一化=0.05。
        // 这里同时断言「用 anchor 当百分比会错」与「用 x/y ÷ viewbox 才对」。
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 1280 880","rooms":[
          {"id":"r","name":"客厅","x":64,"y":44,"w":640,"h":440,"anchor":{"x":0.1,"y":0.1}}
        ]}]}
        """#
        let space = try #require(model(from: json))
        let room = try #require(space.rooms.first)
        let dto = try #require(IndoorFloorplanData.decodePayload(data: Data(json.utf8))?.indoorSpaces.first?.rooms.first)
        let anchor = try #require(dto.legacyAnchorNormalized)
        #expect(approx(room.x, 0.05))
        #expect(approx(room.y, 0.05))
        #expect(!approx(anchor.x, room.x)) // 直接把 anchor 当百分比会错一倍
        #expect(approx(anchor.x, 0.1))
        #expect(dto.anchor == IndoorPoint(x: 0.1, y: 0.1))
    }

    @Test func minOriginSubtractsOffset() throws {
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"10 20 1280 880","rooms":[
          {"id":"r","x":74,"y":64,"w":640,"h":440}
        ]}]}
        """#
        let room = try #require(model(from: json)?.rooms.first)
        #expect(approx(room.x, 0.05)) // (74-10)/1280
        #expect(approx(room.y, 0.05)) // (64-20)/880
    }

    @Test func floorsMapWithFallbacks() throws {
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 640 440","floors":[
          {"rooms":[{"id":"r3","name":"书房","x":0,"y":0,"w":320,"h":220}]},
          {"floor_id":"F2","label":"2层","level":2,"rooms":[{"id":"r2","name":"卧室","x":0,"y":0,"w":640,"h":440}]}
        ]}]}
        """#
        let space = try #require(model(from: json))
        #expect(space.floors.count == 2)
        // 缺失 floor_id/label/level 的第一层按数组下标回填 F1 / 1层 / 1。
        #expect(space.floors[0].floorId == "F1")
        #expect(space.floors[0].label == "1层")
        #expect(space.floors[0].rooms.first?.name == "书房")
        #expect(space.floors[1].floorId == "F2")
        #expect(space.floors[1].label == "2层")
        #expect(space.floors[1].rooms.first?.name == "卧室")
        #expect(space.effectiveFloors.count == 2)
    }

    @Test func renderModeAndLayoutRevReachModel() throws {
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 640 440","render_mode":"bogus","layout_rev":0,
          "rooms":[{"id":"r","x":0,"y":0,"w":640,"h":440}]}]}
        """#
        let space = try #require(model(from: json))
        #expect(space.effectiveRenderMode == "3d") // 非法值回落 3d
        #expect(space.effectiveLayoutRev == 1)     // layout_rev 下限 1
        let json2 = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 640 440","render_mode":"2D","layout_rev":5,
          "rooms":[{"id":"r","x":0,"y":0,"w":640,"h":440}]}]}
        """#
        let space2 = try #require(model(from: json2))
        #expect(space2.effectiveRenderMode == "2d")
        #expect(space2.effectiveLayoutRev == 5)
    }

    @Test func furnitureObjectAndStringBothKept() throws {
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 640 440","rooms":[
          {"id":"r","x":0,"y":0,"w":640,"h":440,
           "furniture":["沙发",{"type":"lamp","label":"落地灯","rotation":-30}]}
        ]}]}
        """#
        let room = try #require(model(from: json)?.rooms.first)
        #expect(room.furniture == ["沙发"])
        #expect(room.furnitureItems.first?.type == "lamp")
        #expect(room.furnitureItems.first?.rotation == 330) // -30 归一化到 0..<360
    }

    @Test func doorwaysAndWindowsDefaults() throws {
        let json = #"""
        {"indoor_spaces":[{"space_id":"s","viewbox":"0 0 640 440","rooms":[
          {"id":"r","x":0,"y":0,"w":640,"h":440,
           "doorways":[{"x":0.5,"y":0}],"windows":[{"x":0.2,"y":0}]}
        ]}]}
        """#
        let room = try #require(model(from: json)?.rooms.first)
        #expect(room.doorways.first?.orientation == "right")
        #expect(room.doorways.first?.radiusNorm == 0.045)
        #expect(room.windows.first?.side == "top")
        #expect(room.windows.first?.lengthNorm == 0.14)
    }
}

@Suite("M12c 平面图数据入口与真实回包")
struct M12cIndoorFloorplanDataTests {
    private static let liveJSON = #"""
    {"ok":true,"data":{"indoor_spaces":[
      {"space_id":"home-a","name":"示例居所","viewbox":"0 0 640 440","rooms":[
        {"id":"living","name":"客厅","x":32,"y":22,"w":320,"h":220,"kind":"living"},
        {"id":"study","name":"书房","x":384,"y":22,"w":224,"h":176,"kind":"study"}
      ]}
    ]}}
    """#

    @Test func emptyStateTextLiteral() {
        #expect(IndoorFloorplanData.emptyStateText == "暂无室内平面图数据")
    }

    @Test func fixtureRetainedForTests() {
        // 既有 11 条几何单测依赖的 fixture 必须继续可用（本批不删除）。
        let fixture = IndoorFloorplanFixture.defaultCozyApartment()
        #expect(fixture.id == "cozy_apartment")
        #expect(fixture.effectiveFloors.count == 1)
        #expect(fixture.effectiveFloors[0].rooms.count == 5)
    }

    @Test func emptySpaceResolveFloorDoesNotFabricate() {
        // 无 floors/rooms 的空间不得回落 fixture 房间（R8：拿不到数据就是空态）。
        let floor = IndoorFloorplanGeometry.resolveActiveFloor(
            IndoorSpace(), currentFloorId: "", currentRoomId: "", currentRoomName: "")
        #expect(floor.rooms.isEmpty)
    }

    @Test func jsonSpacesBecomeRenderableModels() {
        let spaces = IndoorFloorplanData.spaces(fromJSON: Data(Self.liveJSON.utf8))
        #expect(spaces.count == 1)
        let space = spaces[0]
        #expect(space.id == "home-a")
        #expect(space.name == "示例居所")
        #expect(space.rooms.count == 2)
        #expect(space.effectiveFloors.count == 1) // 无 floors 时由 rooms 合成单层
        #expect(space.effectiveFloors[0].rooms.count == 2)
    }

    @Test func liveSpacesFlowThroughGeometry() {
        let spaces = IndoorFloorplanData.spaces(fromJSON: Data(Self.liveJSON.utf8))
        let space = IndoorFloorplanGeometry.resolveActiveSpace(
            spaces, activeSpaceId: "", currentRoomId: "", currentRoomName: "书房")
        #expect(space?.id == "home-a")
        let rooms = space?.effectiveFloors.first?.rooms ?? []
        // 客厅 [0.05,0.55]x[0.05,0.55]，书房 [0.6,0.95]x[0.05,0.45]。
        #expect(IndoorFloorplanGeometry.hitTestRoom(rooms, normX: 0.1, normY: 0.1)?.id == "living")
        #expect(IndoorFloorplanGeometry.hitTestRoom(rooms, normX: 0.7, normY: 0.1)?.id == "study")
        #expect(IndoorFloorplanGeometry.resolveCompanionRoom(rooms, currentRoomName: "客厅")?.id == "living")
    }

    // M49：地图「室内空间」子面板的可用性必须跟真实 indoor_spaces 挂钩，不再声称 fixture 驱动。
    @Test func indoorPanelAvailabilityFollowsRealSpaces() {
        let ready = MapPanelAvailability.state(
            for: .indoorStage,
            inventory: MapPanelSourceInventory(indoorSpaceCount: 1))
        #expect(ready == .ready)
        guard case .noData(let reason) = MapPanelAvailability.state(
            for: .indoorStage,
            inventory: MapPanelSourceInventory()) else {
            Issue.record("无 indoor_spaces 时应给中文空态")
            return
        }
        #expect(reason.contains("indoor_spaces"))
        #expect(!reason.contains("fixture 驱动"))
    }
}
