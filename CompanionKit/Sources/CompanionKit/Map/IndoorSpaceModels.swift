import Foundation

// MARK: - M12c 室内空间真实数据源（bootstrap / state 的 indoor_spaces）
//
// 数据来源与字段口径（上游 core 仓已由 Lead 取证，本文件直接采信）：
// - 只走 `GET /map/api/bootstrap` 与 `GET /map/api/state` 两个端点；字段名是复数 `indoor_spaces`
//   （core/services/state_snapshot.py:646 与 :764），单数 `indoor_space` 不存在。
// - mobile-bundle 的 `indoor_summary` 恒为 null（core/handlers_core.py:461 读不到单数键），
//   所以室内平面图的唯一数据源是这两个端点的 `indoor_spaces`，不得用 mobile-bundle 冒充。
// - `indoor_spaces[i]` = `IndoorSpace.to_dict()`（core/world_models.py:857-889）：
//   space_id / viewbox / backdrop_mode / render_mode / layout_rev / floors / rooms。
// - `rooms[i]` = `RoomSpec.to_dict()`（core/world_models.py:577-615）：
//   x / y / w / h / bounds / door / doorways / windows / furniture / role_anchor / user_anchor / anchor。
//   其中 id/name/kind/flooring/description 是否随 to_dict 下发**未在本仓取证**，故读取时按
//   「主键 + 别名」容错并全部给默认值：缺字段/类型不符都不得让整个 indoor_spaces 解码失败。
// - 坐标口径：RoomSpec 的 x/y/w/h 是 **viewbox 单位**；`anchor` 则是按固定 640x440 归一化的
//   （core/world_models.py:580-581；DEFAULT_VIEWBOX = 640x440 在 :135-136），
//   写入侧 world_editing.py:103-118 按 space.viewbox 反算出 anchor。
//   ★ 因此 viewbox 不是 640x440 时**不得把 anchor 直接当百分比/归一化坐标**；
//     归一化坐标必须用房间 x/y/w/h 除以 viewbox 宽高自行换算（见 `IndoorRoomDTO.toModel`）。
//   `IndoorViewbox.isLegacy640x440` 与 `IndoorRoomDTO.legacyAnchorNormalized` 只用于断言两者差异，
//   真实渲染路径一律走 x/y/w/h ÷ viewbox。

/// 室内空间的 viewbox（视口矩形）。
///
/// 来源键：`indoor_spaces[i].viewbox`（上游 core/world_models.py:857-889 的 `to_dict`）。
/// 服务端给的是**字符串**，两种合法写法：
/// - `"minX minY width height"`（例如 `"0 0 640 440"`）；
/// - 只有两个数（例如 `"640 440"`）：视为 width height，原点取 (0, 0)。
/// 空白与英文逗号都当分隔符；数字个数不符、非数字、宽或高 <= 0 都返回 nil（调用方回落默认 viewbox）。
public struct IndoorViewbox: Equatable, Sendable {
    /// 视口左上角 x（viewbox 单位）。
    public var minX: Double
    /// 视口左上角 y（viewbox 单位）。
    public var minY: Double
    /// 视口宽（viewbox 单位），必须 > 0。
    public var width: Double
    /// 视口高（viewbox 单位），必须 > 0。
    public var height: Double

    /// 上游 DEFAULT_VIEWBOX（core/world_models.py:135-136）：640x440。
    public static let legacyDefault = IndoorViewbox(minX: 0, minY: 0, width: 640, height: 440)

    public init(minX: Double = 0, minY: Double = 0, width: Double = 640, height: Double = 440) {
        self.minX = minX
        self.minY = minY
        self.width = width
        self.height = height
    }

    /// 宽高比（宽/高）；退化时返回 640/440。
    public var aspectRatio: Double {
        guard width > 0, height > 0 else { return 640.0 / 440.0 }
        return width / height
    }

    /// 是否为上游默认 640x440。★ 只有 true 时，`anchor`（按 640x440 归一化）才恰好等于
    /// 按本 viewbox 换算出的归一化坐标；false 时两者不同，必须以房间 x/y/w/h 换算为准。
    public var isLegacy640x440: Bool {
        minX == 0 && minY == 0 && width == 640 && height == 440
    }

    /// 解析 viewbox 字符串。非法输入返回 nil，由调用方回落 `legacyDefault`。
    public static func parse(_ raw: String?) -> IndoorViewbox? {
        guard let raw else { return nil }
        let tokens = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        guard tokens.count == 2 || tokens.count == 4 else { return nil }
        let numbers = tokens.compactMap { Double($0) }
        guard numbers.count == tokens.count, numbers.allSatisfy({ $0.isFinite }) else { return nil }
        let box: IndoorViewbox
        if numbers.count == 4 {
            box = IndoorViewbox(minX: numbers[0], minY: numbers[1], width: numbers[2], height: numbers[3])
        } else {
            box = IndoorViewbox(minX: 0, minY: 0, width: numbers[0], height: numbers[1])
        }
        guard box.width > 0, box.height > 0 else { return nil }
        return box
    }

    // MARK: 归一化坐标 ↔ 视口坐标（纯函数）

    /// 视口坐标 → 归一化点（0..1，相对 viewbox 左上角与宽高）。
    /// 真实数据路径用它把 RoomSpec.x/y 换算成 IndoorRoom 的 0..1 坐标。
    public func normalizedPoint(viewX: Double, viewY: Double) -> IndoorPoint {
        IndoorPoint(x: (viewX - minX) / width, y: (viewY - minY) / height)
    }

    /// 归一化点 → 视口坐标（归一化点 × viewbox 宽高 + 原点）。
    public func viewportPoint(normX: Double, normY: Double) -> IndoorPoint {
        IndoorPoint(x: minX + normX * width, y: minY + normY * height)
    }

    /// 视口矩形 → 归一化矩形（x/y/w/h 分别按 viewbox 宽高换算）。
    public func normalizedRect(x: Double, y: Double, width w: Double, height h: Double) -> IndoorRect {
        let origin = normalizedPoint(viewX: x, viewY: y)
        return IndoorRect(x: origin.x, y: origin.y, width: w / width, height: h / height)
    }

    /// 归一化矩形 → 视口矩形。
    public func viewportRect(_ rect: IndoorRect) -> IndoorRect {
        IndoorRect(x: minX + rect.x * width, y: minY + rect.y * height,
                   width: rect.width * width, height: rect.height * height)
    }
}

// MARK: - 容错解码工具

/// 缺字段/类型不符时回落默认值，绝不让单个字段把整条 indoor_spaces 解码打挂。
enum TolerantDecode {
    static func string<K: CodingKey>(_ container: KeyedDecodingContainer<K>?, _ key: K,
                                     default fallback: String = "") -> String {
        guard let container else { return fallback }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return String(value) }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return String(value) }
        return fallback
    }

    static func double<K: CodingKey>(_ container: KeyedDecodingContainer<K>?, _ key: K,
                                     default fallback: Double = 0) -> Double {
        guard let container else { return fallback }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        if let text = try? container.decodeIfPresent(String.self, forKey: key),
           let value = Double(text) { return value }
        return fallback
    }

    static func int<K: CodingKey>(_ container: KeyedDecodingContainer<K>?, _ key: K,
                                  default fallback: Int = 0) -> Int {
        guard let container else { return fallback }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return Int(value)
        }
        if let text = try? container.decodeIfPresent(String.self, forKey: key),
           let value = Int(text) { return value }
        return fallback
    }

    static func strings<K: CodingKey>(_ container: KeyedDecodingContainer<K>?, _ key: K) -> [String] {
        guard let container,
              let values = try? container.decodeIfPresent([TolerantString].self, forKey: key) else { return [] }
        return values.compactMap(\.value)
    }

    static func decodables<K: CodingKey, T: Decodable>(_ container: KeyedDecodingContainer<K>?,
                                                        _ key: K) -> [T] {
        guard let container,
              let values = try? container.decodeIfPresent([T].self, forKey: key) else { return [] }
        return values
    }

    static func keys<K: CodingKey>(_ decoder: Decoder, _ type: K.Type) -> KeyedDecodingContainer<K>? {
        try? decoder.container(keyedBy: type)
    }
}

/// 把字符串/数字/对象统一成可选字符串（furniture 既可能是 `["沙发"]`，也可能是对象数组）。
private struct TolerantString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if let text = try? single.decode(String.self) { value = text; return }
            if let number = try? single.decode(Int.self) { value = String(number); return }
            if let number = try? single.decode(Double.self) { value = String(number); return }
        }
        value = nil
    }
}

/// `anchor` / `role_anchor` / `user_anchor` 的两种可能形态：`{x, y}` 或 `[x, y]`。
private struct AnchorPointValue: Decodable {
    let point: IndoorPoint?

    enum XYKeys: String, CodingKey { case x, y }

    init(from decoder: Decoder) throws {
        if var array = try? decoder.unkeyedContainer(),
           let x = try? array.decode(Double.self),
           let y = try? array.decode(Double.self) {
            point = IndoorPoint(x: x, y: y)
            return
        }
        if let container = try? decoder.container(keyedBy: XYKeys.self),
           let x = try? container.decode(Double.self, forKey: .x),
           let y = try? container.decode(Double.self, forKey: .y) {
            point = IndoorPoint(x: x, y: y)
            return
        }
        point = nil
    }
}

// MARK: - DTO（bootstrap / state 的 indoor_spaces）

/// `indoor_spaces` 数组的容器 DTO。
/// 直接对准端点回包的 data 对象（`{"indoor_spaces":[...], ...}`）；也兼容裸数组所在对象。
public struct IndoorSpacesPayload: Decodable, Equatable, Sendable {
    /// 来源键：`indoor_spaces`（复数；core/services/state_snapshot.py:646/:764）。
    public var indoorSpaces: [IndoorSpaceDTO]

    public init(indoorSpaces: [IndoorSpaceDTO] = []) {
        self.indoorSpaces = indoorSpaces
    }

    enum CodingKeys: String, CodingKey {
        case indoorSpaces = "indoor_spaces"
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        indoorSpaces = TolerantDecode.decodables(container, .indoorSpaces)
    }
}

/// 单个室内空间。来源：`indoor_spaces[i]` = IndoorSpace.to_dict()（core/world_models.py:857-889）。
public struct IndoorSpaceDTO: Decodable, Equatable, Sendable {
    /// 来源键：`space_id`（别名 `id`）。缺失给空串，构建模型时回填默认 id。
    public var spaceID: String = ""
    /// 来源键：`name`（别名 `space_name`）。上游 to_dict 是否下发未取证，缺失给空串。
    public var name: String = ""
    /// 来源键：`viewbox`（字符串，见 IndoorViewbox）。缺失/异常由构建时回落 640x440。
    public var viewboxText: String = ""
    /// 来源键：`backdrop_mode`。默认 "vector"（与 IndoorSpace 默认一致）。
    public var backdropMode: String = "vector"
    /// 来源键：`render_mode`。默认 "3d"（上游只认 2d/3d/voxel）。
    public var renderMode: String = "3d"
    /// 来源键：`layout_rev`。默认 1（上游下限 1）。
    public var layoutRev: Int = 1
    /// 来源键：`floors`（数组；元素见 IndoorFloorDTO）。
    public var floors: [IndoorFloorDTO] = []
    /// 来源键：`rooms`（数组；元素见 IndoorRoomDTO）。
    public var rooms: [IndoorRoomDTO] = []

    public init(spaceID: String = "", name: String = "", viewboxText: String = "",
                backdropMode: String = "vector", renderMode: String = "3d", layoutRev: Int = 1,
                floors: [IndoorFloorDTO] = [], rooms: [IndoorRoomDTO] = []) {
        self.spaceID = spaceID
        self.name = name
        self.viewboxText = viewboxText
        self.backdropMode = backdropMode
        self.renderMode = renderMode
        self.layoutRev = layoutRev
        self.floors = floors
        self.rooms = rooms
    }

    enum CodingKeys: String, CodingKey {
        case spaceID = "space_id"
        case id
        case name
        case spaceName = "space_name"
        case viewbox
        case backdropMode = "backdrop_mode"
        case renderMode = "render_mode"
        case layoutRev = "layout_rev"
        case floors
        case rooms
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        spaceID = TolerantDecode.string(container, .spaceID,
                                        default: TolerantDecode.string(container, .id))
        name = TolerantDecode.string(container, .name,
                                     default: TolerantDecode.string(container, .spaceName))
        viewboxText = TolerantDecode.string(container, .viewbox)
        backdropMode = TolerantDecode.string(container, .backdropMode, default: "vector")
        renderMode = TolerantDecode.string(container, .renderMode, default: "3d")
        layoutRev = TolerantDecode.int(container, .layoutRev, default: 1)
        floors = TolerantDecode.decodables(container, .floors)
        rooms = TolerantDecode.decodables(container, .rooms)
    }

    /// 解析出的 viewbox；字符串缺失/非法时回落 640x440（上游 DEFAULT_VIEWBOX）。
    public var viewbox: IndoorViewbox {
        IndoorViewbox.parse(viewboxText) ?? .legacyDefault
    }

    /// 转内部渲染模型。rooms 与 floors 都为空时返回 nil（没有可渲染内容，交 App 层给空态，
    /// 不得用脱敏 fixture 冒充真实房间）。
    public func toModel() -> IndoorSpace? {
        let box = viewbox
        let modelRooms = rooms.enumerated().map { index, room in
            room.toModel(viewbox: box, fallbackID: "room_\(index + 1)")
        }
        let modelFloors = floors.enumerated().map { index, floor in
            floor.toModel(viewbox: box, fallbackID: "F\(index + 1)", fallbackLevel: index + 1)
        }
        guard !modelRooms.isEmpty || !modelFloors.isEmpty else { return nil }
        var model = IndoorSpace(
            id: spaceID.isEmpty ? "default_home" : spaceID,
            name: name.isEmpty ? "室内空间" : name,
            backdropMode: backdropMode,
            viewboxAspectRatio: box.aspectRatio,
            rooms: modelRooms,
            floors: modelFloors
        )
        model.renderModeValue = renderMode
        model.layoutRevValue = layoutRev
        return model
    }
}

/// 楼层。来源：`floors[i]`；上游 IndoorFloor.to_dict() 的键按 Android 侧 IndoorFloorLayout 对齐
/// （floor_id / label / level / rooms），未取证键统一容错。
public struct IndoorFloorDTO: Decodable, Equatable, Sendable {
    /// 来源键：`floor_id`（别名 `id`）。缺失为空串，构建时回填 F1/F2…
    public var floorID: String = ""
    /// 来源键：`label`（别名 `name`）。缺失为空串，构建时回填「N层」。
    public var label: String = ""
    /// 来源键：`level`。缺失按数组下标 +1。
    public var level: Int = 0
    /// 来源键：`rooms`。
    public var rooms: [IndoorRoomDTO] = []

    public init(floorID: String = "", label: String = "", level: Int = 0, rooms: [IndoorRoomDTO] = []) {
        self.floorID = floorID
        self.label = label
        self.level = level
        self.rooms = rooms
    }

    enum CodingKeys: String, CodingKey {
        case floorID = "floor_id"
        case id
        case label
        case name
        case level
        case rooms
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        floorID = TolerantDecode.string(container, .floorID, default: TolerantDecode.string(container, .id))
        label = TolerantDecode.string(container, .label, default: TolerantDecode.string(container, .name))
        level = TolerantDecode.int(container, .level, default: 0)
        rooms = TolerantDecode.decodables(container, .rooms)
    }

    public func toModel(viewbox: IndoorViewbox, fallbackID: String, fallbackLevel: Int) -> IndoorFloor {
        let modelRooms = rooms.enumerated().map { index, room in
            room.toModel(viewbox: viewbox, fallbackID: "\(fallbackID)_room_\(index + 1)")
        }
        let resolvedLevel = level > 0 ? level : fallbackLevel
        return IndoorFloor(
            floorId: floorID.isEmpty ? fallbackID : floorID,
            label: label.isEmpty ? "\(resolvedLevel)层" : label,
            level: resolvedLevel,
            rooms: modelRooms
        )
    }
}

/// 房间。来源：`rooms[i]` = RoomSpec.to_dict()（core/world_models.py:577-615）。
/// x/y/w/h 为 viewbox 单位（不是 0..1）；toModel 时除以 viewbox 宽高换算成内部模型的 0..1。
public struct IndoorRoomDTO: Decodable, Equatable, Sendable {
    /// 来源键：`id`（别名 `room_id`）。缺失为空串，构建时回填 room_N。
    public var roomID: String = ""
    /// 来源键：`name`（别名 `room_name`）。上游 to_dict 是否下发未取证，缺失给空串。
    public var name: String = ""
    /// 来源键：`x`（viewbox 单位）。
    public var x: Double = 0
    /// 来源键：`y`（viewbox 单位）。
    public var y: Double = 0
    /// 来源键：`w`（别名 `width`；viewbox 单位）。
    public var w: Double = 0
    /// 来源键：`h`（别名 `height`；viewbox 单位）。
    public var h: Double = 0
    /// 来源键：`kind`（别名 `role`）。只影响地板色板与兜底家具；缺失回落 "room"。
    public var kind: String = "room"
    /// 来源键：`flooring`。只影响地板色板；缺失回落 "oak_plank"。
    public var flooring: String = "oak_plank"
    /// 来源键：`description`（别名 `desc`）。
    public var description: String = ""
    /// 来源键：`furniture`。字符串项进 IndoorRoom.furniture，对象项进 IndoorRoom.furnitureItems。
    public var furnitureNames: [String] = []
    public var furnitureItems: [IndoorFurnitureDTO] = []
    /// 来源键：`doorways`。
    public var doorways: [IndoorDoorwayDTO] = []
    /// 来源键：`windows`。
    public var windows: [IndoorWindowDTO] = []
    /// 来源键：`anchor`。★ 按固定 640x440 归一化（world_models.py:580-581），
    /// **只作诊断/断言用，渲染不消费**：真实归一化坐标一律由 x/y/w/h ÷ viewbox 得出。
    public var anchor: IndoorPoint?
    /// 来源键：`role_anchor`（同上口径，未消费）。
    public var roleAnchor: IndoorPoint?
    /// 来源键：`user_anchor`（同上口径，未消费）。
    public var userAnchor: IndoorPoint?

    public init(roomID: String = "", name: String = "", x: Double = 0, y: Double = 0,
                w: Double = 0, h: Double = 0, kind: String = "room", flooring: String = "oak_plank",
                description: String = "", furnitureNames: [String] = [],
                furnitureItems: [IndoorFurnitureDTO] = [], doorways: [IndoorDoorwayDTO] = [],
                windows: [IndoorWindowDTO] = [], anchor: IndoorPoint? = nil,
                roleAnchor: IndoorPoint? = nil, userAnchor: IndoorPoint? = nil) {
        self.roomID = roomID
        self.name = name
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.kind = kind
        self.flooring = flooring
        self.description = description
        self.furnitureNames = furnitureNames
        self.furnitureItems = furnitureItems
        self.doorways = doorways
        self.windows = windows
        self.anchor = anchor
        self.roleAnchor = roleAnchor
        self.userAnchor = userAnchor
    }

    enum CodingKeys: String, CodingKey {
        case roomID = "id"
        case roomIDAlias = "room_id"
        case name
        case roomName = "room_name"
        case x, y, w
        case width
        case h
        case height
        case kind
        case role
        case flooring
        case description
        case desc
        case furniture
        case doorways
        case windows
        case anchor
        case roleAnchor = "role_anchor"
        case userAnchor = "user_anchor"
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        roomID = TolerantDecode.string(container, .roomID,
                                       default: TolerantDecode.string(container, .roomIDAlias))
        name = TolerantDecode.string(container, .name,
                                     default: TolerantDecode.string(container, .roomName))
        x = TolerantDecode.double(container, .x)
        y = TolerantDecode.double(container, .y)
        w = TolerantDecode.double(container, .w, default: TolerantDecode.double(container, .width))
        h = TolerantDecode.double(container, .h, default: TolerantDecode.double(container, .height))
        kind = TolerantDecode.string(container, .kind, default: TolerantDecode.string(container, .role))
        if kind.isEmpty { kind = "room" }
        flooring = TolerantDecode.string(container, .flooring, default: "oak_plank")
        description = TolerantDecode.string(container, .description,
                                            default: TolerantDecode.string(container, .desc))
        let furnitureValues = TolerantDecode.decodables(container, .furniture) as [FurnitureEntry]
        furnitureNames = furnitureValues.compactMap { $0.name }
        furnitureItems = furnitureValues.compactMap { $0.item }
        doorways = TolerantDecode.decodables(container, .doorways)
        windows = TolerantDecode.decodables(container, .windows)
        anchor = Self.point(container, .anchor)
        roleAnchor = Self.point(container, .roleAnchor)
        userAnchor = Self.point(container, .userAnchor)
    }

    /// 兼容 `{x,y}` 与 `[x,y]` 两种 anchor 形态；其它形态给 nil。
    private static func point(_ container: KeyedDecodingContainer<CodingKeys>?,
                              _ key: CodingKeys) -> IndoorPoint? {
        guard let container,
              let value = try? container.decodeIfPresent(AnchorPointValue.self, forKey: key) else { return nil }
        return value.point
    }

    /// ★ 把 `anchor` 当百分比直接用的结果（按固定 640x440 归一化）。
    /// 仅当 `viewbox.isLegacy640x440` 时才等于真实归一化坐标；其它 viewbox 必须用 x/y/w/h 换算。
    /// 本属性只用于测试与诊断，渲染路径不得使用。
    public var legacyAnchorNormalized: IndoorPoint? { anchor }

    /// 转内部房间模型：x/y/w/h 按 viewbox 宽高归一化成 0..1（IndoorFloorplanGeometry 的坐标约定）。
    public func toModel(viewbox: IndoorViewbox, fallbackID: String) -> IndoorRoom {
        let rect = viewbox.normalizedRect(x: x, y: y, width: w, height: h)
        return IndoorRoom(
            id: roomID.isEmpty ? fallbackID : roomID,
            name: name.isEmpty ? "房间" : name,
            x: rect.x, y: rect.y, width: rect.width, height: rect.height,
            kind: kind.isEmpty ? "room" : kind,
            flooring: flooring.isEmpty ? "oak_plank" : flooring,
            description: description,
            furniture: furnitureNames,
            furnitureItems: furnitureItems.map(\.toModel),
            doorways: doorways.map(\.toModel),
            windows: windows.map(\.toModel)
        )
    }
}

/// 家具项（RoomSpec.furniture 的对象形态）。上游坐标口径未取证，按原值搬运、不做归一化。
public struct IndoorFurnitureDTO: Decodable, Equatable, Sendable {
    /// 来源键：`type`。
    public var type: String = ""
    /// 来源键：`label`（别名 `name`）。
    public var label: String = ""
    /// 来源键：`x` / `y`。原值搬运（未取证是 viewbox 单位还是 0..1）。
    public var x: Double = 0
    public var y: Double = 0
    /// 来源键：`w` / `h`（别名 `width` / `height`）。
    public var width: Double = 0
    public var height: Double = 0
    /// 来源键：`rotation`（角度制，归一化到 0..<360）。
    public var rotation: Int = 0

    public init(type: String = "", label: String = "", x: Double = 0, y: Double = 0,
                width: Double = 0, height: Double = 0, rotation: Int = 0) {
        self.type = type
        self.label = label
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.rotation = rotation
    }

    enum CodingKeys: String, CodingKey {
        case type
        case label
        case name
        case x, y
        case w
        case width
        case h
        case height
        case rotation
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        type = TolerantDecode.string(container, .type)
        label = TolerantDecode.string(container, .label,
                                      default: TolerantDecode.string(container, .name))
        x = TolerantDecode.double(container, .x)
        y = TolerantDecode.double(container, .y)
        width = TolerantDecode.double(container, .w, default: TolerantDecode.double(container, .width))
        height = TolerantDecode.double(container, .h, default: TolerantDecode.double(container, .height))
        let rawRotation = TolerantDecode.int(container, .rotation)
        rotation = ((rawRotation % 360) + 360) % 360
    }

    public var toModel: IndoorFurnitureItem {
        IndoorFurnitureItem(type: type, label: label, x: x, y: y,
                            width: width, height: height, rotation: rotation)
    }
}

/// 门洞。来源键：`doorways[i].{x,y,orientation,radius|radius_norm}`。
public struct IndoorDoorwayDTO: Decodable, Equatable, Sendable {
    public var x: Double = 0
    public var y: Double = 0
    /// 来源键：`orientation`；上游取 right/left/top/bottom，默认 "right"。
    public var orientation: String = "right"
    /// 来源键：`radius`（别名 `radius_norm`）；默认 0.045（与 IndoorDoorwaySpec 一致）。
    public var radiusNorm: Double = 0.045

    public init(x: Double = 0, y: Double = 0, orientation: String = "right", radiusNorm: Double = 0.045) {
        self.x = x
        self.y = y
        self.orientation = orientation
        self.radiusNorm = radiusNorm
    }

    enum CodingKeys: String, CodingKey {
        case x, y, orientation
        case radius
        case radiusNorm = "radius_norm"
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        x = TolerantDecode.double(container, .x)
        y = TolerantDecode.double(container, .y)
        orientation = TolerantDecode.string(container, .orientation, default: "right")
        radiusNorm = TolerantDecode.double(container, .radius,
                                           default: TolerantDecode.double(container, .radiusNorm, default: 0.045))
    }

    public var toModel: IndoorDoorwaySpec {
        IndoorDoorwaySpec(x: x, y: y, orientation: orientation, radiusNorm: radiusNorm)
    }
}

/// 窗。来源键：`windows[i].{x,y,length|length_norm,side}`。
public struct IndoorWindowDTO: Decodable, Equatable, Sendable {
    public var x: Double = 0
    public var y: Double = 0
    /// 来源键：`length`（别名 `length_norm`）；默认 0.14（与 IndoorWindowSpec 一致）。
    public var lengthNorm: Double = 0.14
    /// 来源键：`side`；上游取 top/bottom/left/right，默认 "top"。
    public var side: String = "top"

    public init(x: Double = 0, y: Double = 0, lengthNorm: Double = 0.14, side: String = "top") {
        self.x = x
        self.y = y
        self.lengthNorm = lengthNorm
        self.side = side
    }

    enum CodingKeys: String, CodingKey {
        case x, y
        case length
        case lengthNorm = "length_norm"
        case side
    }

    public init(from decoder: Decoder) throws {
        let container = TolerantDecode.keys(decoder, CodingKeys.self)
        x = TolerantDecode.double(container, .x)
        y = TolerantDecode.double(container, .y)
        lengthNorm = TolerantDecode.double(container, .length,
                                           default: TolerantDecode.double(container, .lengthNorm, default: 0.14))
        side = TolerantDecode.string(container, .side, default: "top")
    }

    public var toModel: IndoorWindowSpec {
        IndoorWindowSpec(x: x, y: y, lengthNorm: lengthNorm, side: side)
    }
}

/// furniture 数组元素：字符串或对象都接受（上游形态未取证）。
private struct FurnitureEntry: Decodable {
    let name: String?
    let item: IndoorFurnitureDTO?

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let text = try? single.decode(String.self) {
            name = text
            item = nil
            return
        }
        name = nil
        item = try? IndoorFurnitureDTO(from: decoder)
    }
}

// MARK: - 数据源入口（bootstrap / state → 平面图内部模型）

/// App 层数据入口：把 bootstrap / state 两个端点的 indoor_spaces 变成平面图可渲染的 IndoorSpace。
///
/// 复用既有网络层（GatewayClient + Endpoints.mapBootstrap/mapState），不新造端点；
/// 拿不到数据就返回空数组，由 App 层显示中文空态「暂无室内平面图数据」，不得伪造房间。
public enum IndoorFloorplanData {
    /// 空态文案（App 层逐字使用）。
    public static let emptyStateText = "暂无室内平面图数据"

    /// 合并两个端点：空间几何优先 bootstrap，bootstrap 为空才用 state
    /// （与 MapSceneSnapshot.merged 的 indoorSpaces 优先级一致）。
    public static func merge(bootstrap: [IndoorSpaceDTO], state: [IndoorSpaceDTO]) -> [IndoorSpaceDTO] {
        if !bootstrap.isEmpty { return bootstrap }
        return state
    }

    /// DTO → 内部模型；没有任何可渲染房间的空间会被丢弃（返回空数组而不是 fixture）。
    public static func spaces(from dtos: [IndoorSpaceDTO]) -> [IndoorSpace] {
        dtos.compactMap { $0.toModel() }
    }

    /// bootstrap / state 两个 endpoint 的 DTO 列表 → 内部模型。
    public static func spaces(bootstrap: [IndoorSpaceDTO], state: [IndoorSpaceDTO]) -> [IndoorSpace] {
        spaces(from: merge(bootstrap: bootstrap, state: state))
    }

    /// 解析 bootstrap/state 的**原始 JSON 回包**：兼容 `{ok,data:{indoor_spaces:[...]}}`
    /// 与 `{indoor_spaces:[...]}` 两种外壳；非 JSON/根不是对象时返回 nil。
    public static func decodePayload(data: Data) -> IndoorSpacesPayload? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else { return nil }
        let target = (root["data"] as? [String: Any]) ?? root
        guard JSONSerialization.isValidJSONObject(target),
              let payloadData = try? JSONSerialization.data(withJSONObject: target) else { return nil }
        return try? JSONDecoder().decode(IndoorSpacesPayload.self, from: payloadData)
    }

    /// 原始 JSON 回包 → 内部模型（便捷入口，供 App 层直接接线）。
    public static func spaces(fromJSON data: Data) -> [IndoorSpace] {
        guard let payload = decodePayload(data: data) else { return [] }
        return spaces(from: payload.indoorSpaces)
    }
}
