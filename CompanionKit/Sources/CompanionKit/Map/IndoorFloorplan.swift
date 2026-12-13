import Foundation

// MARK: - 室内 2D 平面图模型（M12c）
//
// 上游：/tmp/companion_android/.../feature/map/IndoorFloorplanCanvas.kt（1,151 行）与
// core/model/GatewayModels.kt:1186-1416（IndoorRoomLayout / IndoorFloorLayout / IndoorSpaceLayout）。
// 本文件只做纯数据 + 纯几何，不 import 任何 UI 框架（R4）。
// 坐标语义：房间 x/y/width/height 均为 0..1 归一化（PC 下发 viewbox 比例坐标），
// 绘制时乘画布宽高（IndoorFloorplanCanvas.kt:474-477）。
// M12c 真实数据源（2026-12-08）：bootstrap/state 的 indoor_spaces 由 Map/IndoorSpaceModels.swift
// 解析并归一化成 IndoorSpace；本文件不直接碰 JSON。换算口径见 IndoorViewbox.normalizedRect。

/// 室内家具（上游 GatewayModels.kt:991-1009；0..1 归一化坐标 + 角度制 rotation）。
public struct IndoorFurnitureItem: Equatable, Sendable {
    public var type: String
    public var label: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var rotation: Int

    public init(type: String = "", label: String = "", x: Double = 0, y: Double = 0,
                width: Double = 0, height: Double = 0, rotation: Int = 0) {
        self.type = type; self.label = label; self.x = x; self.y = y
        self.width = width; self.height = height; self.rotation = rotation
    }
}

/// 门洞（上游 GatewayModels.kt:1105-1110；orientation 取 right/left/top/bottom，radiusNorm 默认 0.045）。
public struct IndoorDoorwaySpec: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var orientation: String
    public var radiusNorm: Double

    public init(x: Double = 0, y: Double = 0, orientation: String = "right", radiusNorm: Double = 0.045) {
        self.x = x; self.y = y; self.orientation = orientation; self.radiusNorm = radiusNorm
    }
}

/// 窗（上游 GatewayModels.kt:1146-1151；lengthNorm 默认 0.14，side 取 top/bottom/left/right）。
public struct IndoorWindowSpec: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var lengthNorm: Double
    public var side: String

    public init(x: Double = 0, y: Double = 0, lengthNorm: Double = 0.14, side: String = "top") {
        self.x = x; self.y = y; self.lengthNorm = lengthNorm; self.side = side
    }
}

/// 房间（上游 GatewayModels.kt:1186-1209 中 2D 画布实际消费的字段子集）。
public struct IndoorRoom: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var kind: String
    public var flooring: String
    public var description: String
    public var furniture: [String]
    public var furnitureItems: [IndoorFurnitureItem]
    public var doorways: [IndoorDoorwaySpec]
    public var windows: [IndoorWindowSpec]

    public init(id: String, name: String, x: Double, y: Double, width: Double, height: Double,
                kind: String = "room", flooring: String = "oak_plank", description: String = "",
                furniture: [String] = [], furnitureItems: [IndoorFurnitureItem] = [],
                doorways: [IndoorDoorwaySpec] = [], windows: [IndoorWindowSpec] = []) {
        self.id = id; self.name = name; self.x = x; self.y = y
        self.width = width; self.height = height
        self.kind = kind; self.flooring = flooring; self.description = description
        self.furniture = furniture; self.furnitureItems = furnitureItems
        self.doorways = doorways; self.windows = windows
    }
}

/// 楼层（上游 GatewayModels.kt:1337-1342）。
public struct IndoorFloor: Equatable, Sendable {
    public var floorId: String
    public var label: String
    public var level: Int
    public var rooms: [IndoorRoom]

    public init(floorId: String = "F1", label: String = "1层", level: Int = 1, rooms: [IndoorRoom] = []) {
        self.floorId = floorId; self.label = label; self.level = level; self.rooms = rooms
    }
}

/// 室内空间（上游 GatewayModels.kt:1381-1416）。
public struct IndoorSpace: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var exteriorLabel: String
    public var backdropMode: String
    public var viewboxAspectRatio: Double
    public var isMobileBase: Bool
    public var mobileBaseKind: String
    public var mobileBaseLabel: String
    public var rooms: [IndoorRoom]
    public var floors: [IndoorFloor]
    /// 原始字段（2D 画布不消费，保留以免信息丢失）。
    public var renderModeValue: String? = nil
    public var layoutRevValue: Int? = nil

    public init(id: String = "default_home", name: String = "温馨公寓", subtitle: String = "",
                exteriorLabel: String = "", backdropMode: String = "vector",
                viewboxAspectRatio: Double = 640.0 / 440.0, isMobileBase: Bool = false,
                mobileBaseKind: String = "", mobileBaseLabel: String = "",
                rooms: [IndoorRoom] = [], floors: [IndoorFloor] = []) {
        self.id = id; self.name = name; self.subtitle = subtitle
        self.exteriorLabel = exteriorLabel; self.backdropMode = backdropMode
        self.viewboxAspectRatio = viewboxAspectRatio; self.isMobileBase = isMobileBase
        self.mobileBaseKind = mobileBaseKind; self.mobileBaseLabel = mobileBaseLabel
        self.rooms = rooms; self.floors = floors
    }

    /// 上游 GatewayModels.kt:1402-1409：无 floors 时用 rooms 合成单层。
    public var effectiveFloors: [IndoorFloor] {
        if !floors.isEmpty { return floors }
        if !rooms.isEmpty { return [IndoorFloor(floorId: "F1", label: "1层", level: 1, rooms: rooms)] }
        return []
    }

    /// 上游 GatewayModels.kt:1411-1412：只有 2d/3d/voxel 合法，默认 3d。
    public var effectiveRenderMode: String {
        let mode = (renderModeValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["2d", "3d", "voxel"].contains(mode) ? mode : "3d"
    }

    /// 上游 GatewayModels.kt:1414-1415：layout_rev 至少为 1。
    public var effectiveLayoutRev: Int { max(layoutRevValue ?? 1, 1) }
}

/// 归一化点。
public struct IndoorPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// 矩形（归一化或像素，由调用方约定）。
public struct IndoorRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var center: IndoorPoint { IndoorPoint(x: x + width / 2, y: y + height / 2) }
}

// MARK: - 纯几何/布局计算

/// 上游 IndoorFloorplanModels（IndoorFloorplanCanvas.kt:83-228）的纯函数移植。
public enum IndoorFloorplanGeometry {
    /// 画布宽高比夹取区间（IndoorFloorplanCanvas.kt:438）。
    public static let aspectRatioRange: ClosedRange<Double> = 1.15...1.62

    /// IndoorFloorplanCanvas.kt:438：viewbox 宽高比夹到 [1.15, 1.62]。
    public static func aspectRatio(for space: IndoorSpace) -> Double {
        min(max(space.viewboxAspectRatio, aspectRatioRange.lowerBound), aspectRatioRange.upperBound)
    }

    /// IndoorFloorplanCanvas.kt:176-197：activeSpaceId → 当前房间 id → 当前房间名 → 首个。
    public static func resolveActiveSpace(_ spaces: [IndoorSpace], activeSpaceId: String,
                                          currentRoomId: String, currentRoomName: String) -> IndoorSpace? {
        guard !spaces.isEmpty else { return nil }
        if !activeSpaceId.isEmpty,
           let hit = spaces.first(where: { $0.id.compare(activeSpaceId, options: .caseInsensitive) == .orderedSame }) {
            return hit
        }
        if !currentRoomId.isEmpty,
           let hit = spaces.first(where: { space in
               space.effectiveFloors.contains { floor in
                   floor.rooms.contains { $0.id.compare(currentRoomId, options: .caseInsensitive) == .orderedSame }
               }
           }) {
            return hit
        }
        if !currentRoomName.isEmpty,
           let hit = spaces.first(where: { space in
               space.effectiveFloors.contains { floor in
                   floor.rooms.contains { $0.name.compare(currentRoomName, options: .caseInsensitive) == .orderedSame }
               }
           }) {
            return hit
        }
        return spaces.first
    }

    /// IndoorFloorplanCanvas.kt:199-219：floorId → 房间 id → 房间名 → 首层。
    public static func resolveActiveFloor(_ space: IndoorSpace, currentFloorId: String,
                                          currentRoomId: String, currentRoomName: String) -> IndoorFloor {
        let floors = space.effectiveFloors
        guard !floors.isEmpty else {
            // 空空间给空楼层：真实数据源（Map/IndoorSpaceModels.swift）拿不到房间时必须由 App 层显示空态，
            // 不得回落到脱敏 fixture 冒充真实房间（fixture 仅供单测/调试）。
            return IndoorFloor(rooms: [])
        }
        if !currentFloorId.isEmpty,
           let hit = floors.first(where: { $0.floorId.compare(currentFloorId, options: .caseInsensitive) == .orderedSame }) {
            return hit
        }
        if !currentRoomId.isEmpty,
           let hit = floors.first(where: { f in
               f.rooms.contains { $0.id.compare(currentRoomId, options: .caseInsensitive) == .orderedSame }
           }) {
            return hit
        }
        if !currentRoomName.isEmpty,
           let hit = floors.first(where: { f in
               f.rooms.contains { $0.name.compare(currentRoomName, options: .caseInsensitive) == .orderedSame }
           }) {
            return hit
        }
        return floors[0]
    }

    /// IndoorFloorplanCanvas.kt:156-174：id 精确 → 名称精确 → 名称互相包含 → 首个。
    public static func resolveCompanionRoom(_ rooms: [IndoorRoom], currentRoomName: String,
                                            currentRoomId: String = "") -> IndoorRoom? {
        guard !rooms.isEmpty else { return nil }
        if !currentRoomId.isEmpty,
           let hit = rooms.first(where: { $0.id.compare(currentRoomId, options: .caseInsensitive) == .orderedSame }) {
            return hit
        }
        if !currentRoomName.isEmpty {
            if let hit = rooms.first(where: { $0.name.compare(currentRoomName, options: .caseInsensitive) == .orderedSame }) {
                return hit
            }
            if let hit = rooms.first(where: {
                $0.name.range(of: currentRoomName, options: [.caseInsensitive]) != nil
                    || currentRoomName.range(of: $0.name, options: [.caseInsensitive]) != nil
            }) {
                return hit
            }
        }
        return rooms[0]
    }

    /// IndoorFloorplanCanvas.kt:221-227：命中测试，边界含端点。
    public static func hitTestRoom(_ rooms: [IndoorRoom], normX: Double, normY: Double) -> IndoorRoom? {
        rooms.first { room in
            normX >= room.x && normX <= room.x + room.width
                && normY >= room.y && normY <= room.y + room.height
        }
    }

    /// IndoorFloorplanCanvas.kt:292-302：伙伴是否在本楼层（单空间兜底、activeSpace 为空、或本空间匹配）。
    public static func isCompanionOnFloor(isUsingLiveSpaces: Bool, activeSpaceId: String,
                                          activeSpaceMatches: Bool, rooms: [IndoorRoom],
                                          currentRoomId: String, currentRoomName: String) -> Bool {
        if !isUsingLiveSpaces { return true }
        if activeSpaceId.isEmpty { return true }
        if activeSpaceMatches { return true }
        return rooms.contains { room in
            (!currentRoomId.isEmpty && room.id.compare(currentRoomId, options: .caseInsensitive) == .orderedSame)
                || (!currentRoomName.isEmpty && room.name.compare(currentRoomName, options: .caseInsensitive) == .orderedSame)
        }
    }

    /// 房间在画布上的像素矩形（IndoorFloorplanCanvas.kt:474-477）。
    public static func roomRect(_ room: IndoorRoom, canvasWidth: Double, canvasHeight: Double) -> IndoorRect {
        IndoorRect(x: room.x * canvasWidth, y: room.y * canvasHeight,
                   width: room.width * canvasWidth, height: room.height * canvasHeight)
    }

    /// 归一化点 → 画布点（IndoorFloorplanCanvas.kt:451-452）。
    public static func screenPoint(normX: Double, normY: Double,
                                   canvasWidth: Double, canvasHeight: Double) -> IndoorPoint {
        IndoorPoint(x: normX * canvasWidth, y: normY * canvasHeight)
    }

    /// 伙伴头像锚点：房间横向中心、纵向 56%（IndoorFloorplanCanvas.kt:310-313）。
    public static func companionAnchor(for room: IndoorRoom) -> IndoorPoint {
        IndoorPoint(x: room.x + room.width * 0.5, y: room.y + room.height * 0.56)
    }

    /// 头像左上角像素偏移（IndoorFloorplanCanvas.kt:643-645：减去半个头像尺寸）。
    public static func avatarOrigin(normCenter: IndoorPoint, canvasWidth: Double,
                                    canvasHeight: Double, avatarSize: Double) -> IndoorPoint {
        IndoorPoint(x: normCenter.x * canvasWidth - avatarSize / 2,
                    y: normCenter.y * canvasHeight - avatarSize / 2)
    }

    /// 门洞半径：min(画布宽,高) × radiusNorm，夹在 [minPx, maxPx]（IndoorFloorplanCanvas.kt:920）。
    public static func doorwayRadius(_ door: IndoorDoorwaySpec, canvasWidth: Double,
                                     canvasHeight: Double, minPx: Double = 8, maxPx: Double = 24) -> Double {
        let raw = door.radiusNorm * min(canvasWidth, canvasHeight)
        return min(max(raw, minPx), maxPx)
    }

    /// 地板纹理色（IndoorFloorplanCanvas.kt:782-802）的 RGB（0xRRGGBB）。
    public static func flooringColorRGB(flooring: String, kind: String, isDark: Bool) -> UInt32 {
        let f = flooring.lowercased()
        let k = kind.lowercased()
        if isDark {
            if f == "herringbone" || k == "music" { return 0x3A2C20 }
            if f == "slate_tile" || k == "balcony" { return 0x212D28 }
            if f == "terrazzo" || k == "kitchen" { return 0x262A26 }
            if f == "tatami" || k == "tea" { return 0x2B3124 }
            return 0x28241E
        }
        if f == "herringbone" || k == "music" { return 0x9C7248 }
        if f == "slate_tile" || k == "balcony" { return 0xF3EFE4 }
        if f == "terrazzo" || k == "kitchen" { return 0xF6F3EB }
        if f == "tatami" || k == "tea" { return 0xEDEBD9 }
        return 0xF5ECE0
    }
}

// MARK: - 合成 fixture（Android 内置兜底布局，非真实数据）

/// 脱敏 fixture：复刻 Android IndoorFloorplanModels.defaultCozyApartment()
/// （IndoorFloorplanCanvas.kt:83-154）——Android 在 PC 地图插件离线/未安装时自带的兜底布局。
/// 不含任何真实用户坐标、房间 ID、ticket 或内网地址。
///
/// 用途仅限单测与调试画布：M12c 真实数据源已接入（bootstrap/state 的 indoor_spaces，
/// 解析见 Map/IndoorSpaceModels.swift）；生产视图拿不到数据时显示空态，**不得**用本 fixture 冒充。
public enum IndoorFloorplanFixture {
    public static func defaultCozyApartment() -> IndoorSpace {
        let rooms = [
            IndoorRoom(id: "living", name: "客厅", x: 0.04, y: 0.06, width: 0.50, height: 0.50,
                       kind: "living", flooring: "oak_plank",
                       description: "柔软沙发、原木茶几与窗边落地灯",
                       furniture: ["沙发", "茶几", "落地灯", "绿植"]),
            IndoorRoom(id: "study", name: "书房", x: 0.56, y: 0.06, width: 0.40, height: 0.44,
                       kind: "study", flooring: "herringbone",
                       description: "静谧木质书桌、满墙书架与暖光台灯",
                       furniture: ["书桌", "书架", "台灯"]),
            IndoorRoom(id: "balcony", name: "观景阳台", x: 0.04, y: 0.58, width: 0.30, height: 0.36,
                       kind: "balcony", flooring: "slate_tile",
                       description: "藤椅、小花架与柔和的自然天光",
                       furniture: ["藤椅", "花架"]),
            IndoorRoom(id: "kitchen", name: "餐厨与玄关", x: 0.36, y: 0.58, width: 0.24, height: 0.36,
                       kind: "kitchen", flooring: "terrazzo",
                       description: "温热餐桌、手冲茶台与入户玄关",
                       furniture: ["餐桌", "茶台"]),
            IndoorRoom(id: "bedroom", name: "卧室", x: 0.62, y: 0.52, width: 0.34, height: 0.42,
                       kind: "bedroom", flooring: "oak_plank",
                       description: "松软被褥、暖黄床头灯与浅色纱帘",
                       furniture: ["双人床", "床头灯", "衣柜"]),
        ]
        return IndoorSpace(
            id: "cozy_apartment", name: "温馨公寓", rooms: rooms,
            floors: [IndoorFloor(floorId: "F1", label: "1层", level: 1, rooms: rooms)]
        )
    }
}
