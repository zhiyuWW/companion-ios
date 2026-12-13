import Foundation

/// 地图聚合包纯逻辑（M39 U5）：DTO / 解码 / 请求决策。
///
/// 上游取证：`GatewayApiClient.kt:1125-1163`（路径 :1146-1148、ETag :1151、304 零解析 :1163）、
/// `decodeMobileBundle` :1639、旧后端并发降级 :1226,1248、`extractBundleRevisionEtag` :1707。
/// 服务端响应形态：`{snapshot, weather, indoor_summary, recent_memories_pins, revision}`
/// 和/或嵌套 `{scene, state, bootstrap}`；无聚合哨兵键 = 旧后端（调用方降级三条老端点）。
public struct MapSpaceSummary: Codable, Equatable, Sendable {
    public var id: String? = nil
    public var name: String? = nil
    public var backdropImageURL: String? = nil

    public init(id: String? = nil, name: String? = nil, backdropImageURL: String? = nil) {
        self.id = id
        self.name = name
        self.backdropImageURL = backdropImageURL
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case backdropImageURL = "backdrop_image_url"
    }
}

/// 统一地图场景快照（聚合包与三条老端点共用同一装载类型）。
/// 字段名逐字 snake_case（R6）；未在本快照出现的服务端新键安全忽略。
public struct MapSceneSnapshot: Codable, Equatable, Sendable {
    public var worldName: String? = nil
    public var placeName: String? = nil
    public var roomName: String? = nil
    public var characterMood: String? = nil
    public var weatherLabel: String? = nil
    public var timeLabel: String? = nil
    public var narrative: String? = nil
    public var actions: [String]? = nil
    public var activeSpaceId: String? = nil
    public var worldMode: String? = nil
    public var indoorSpaces: [MapSpaceSummary]? = nil
    public var virtualNodes: [String]? = nil
    public var virtualRoutes: [String]? = nil
    public var backdropImageURL: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case actions, narrative
        case worldName = "world_name"
        case placeName = "place_name"
        case roomName = "room_name"
        case characterMood = "character_mood"
        case weatherLabel = "weather_label"
        case timeLabel = "time_label"
        case activeSpaceId = "active_space_id"
        case worldMode = "world_mode"
        case indoorSpaces = "indoor_spaces"
        case virtualNodes = "virtual_nodes"
        case virtualRoutes = "virtual_routes"
        case backdropImageURL = "backdrop_image_url"
    }
}

public extension MapSceneSnapshot {
    /// 合并 scene / state / bootstrap 三源（上游 `mergeMapSceneStates` 的字段优先级）。
    /// 空间几何优先 bootstrap → state → scene；虚拟节点/路线优先 state → bootstrap → scene。
    static func merged(
        scene: MapSceneSnapshot?,
        state: MapSceneSnapshot?,
        bootstrap: MapSceneSnapshot?
    ) -> MapSceneSnapshot? {
        let sources = [scene, state, bootstrap].compactMap { $0 }
        guard !sources.isEmpty else { return nil }

        func pick(_ keyPath: KeyPath<MapSceneSnapshot, String?>) -> String? {
            sources.lazy
                .compactMap { $0[keyPath: keyPath] }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        func pickArray(_ keyPath: KeyPath<MapSceneSnapshot, [String]?>) -> [String]? {
            sources.lazy.compactMap { $0[keyPath: keyPath] }.first { !$0.isEmpty }
        }
        func pickSpaces(from ordered: [MapSceneSnapshot?]) -> [MapSpaceSummary]? {
            ordered.compactMap { $0?.indoorSpaces }.first { !$0.isEmpty }
        }

        var result = MapSceneSnapshot()
        result.worldName = pick(\.worldName)
        result.placeName = pick(\.placeName)
        result.roomName = pick(\.roomName)
        result.characterMood = pick(\.characterMood)
        result.weatherLabel = pick(\.weatherLabel)
        result.timeLabel = pick(\.timeLabel)
        result.narrative = pick(\.narrative)
        result.activeSpaceId = pick(\.activeSpaceId)
        result.backdropImageURL = pick(\.backdropImageURL)
        result.actions = pickArray(\.actions)
        result.indoorSpaces = pickSpaces(from: [bootstrap, state, scene])
        result.virtualNodes = pickArray(\.virtualNodes)
        result.virtualRoutes = pickArray(\.virtualRoutes)
        let explicitMode = [scene, state, bootstrap]
            .compactMap { $0?.worldMode?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0.lowercased() != "real_earth" && $0.lowercased() != "real" }
        result.worldMode = explicitMode ?? pick(\.worldMode) ?? "real_earth"
        return result
    }
}

/// 一次聚合包请求的路径与头（上游 :1143-1153 的纯决策）。
public struct MapBundleRequestPlan: Equatable, Sendable {
    public let path: String
    public let headers: [String: String]

    public init(path: String, headers: [String: String]) {
        self.path = path
        self.headers = headers
    }

    /// 有缓存且已含 bootstrap → `include_bootstrap=0`；否则首次/缺几何取 1；lite 恒 `?lite=1`。
    public static func plan(lite: Bool, cached: MapBundleCacheEntry?) -> MapBundleRequestPlan {
        let path: String
        if lite {
            path = "/map/api/mobile-bundle?lite=1"
        } else if cached?.hasBootstrap == true {
            path = "/map/api/mobile-bundle?include_bootstrap=0"
        } else {
            path = "/map/api/mobile-bundle?include_bootstrap=1"
        }
        var headers: [String: String] = [:]
        if let etag = cached?.etag, !etag.isEmpty {
            headers["If-None-Match"] = etag
        }
        return MapBundleRequestPlan(path: path, headers: headers)
    }
}

/// ETag 缓存条目：304 命中直接返回 scene（零解析），不重建 DTO。
public struct MapBundleCacheEntry: Equatable, Sendable {
    public let etag: String?
    public let scene: MapSceneSnapshot
    public let hasBootstrap: Bool

    public init(etag: String?, scene: MapSceneSnapshot, hasBootstrap: Bool) {
        self.etag = etag
        self.scene = scene
        self.hasBootstrap = hasBootstrap
    }
}

public enum MapBundleDecodeOutcome: Equatable, Sendable {
    /// 200 聚合包解码成功（附带解析出的 ETag/revision）。
    case decoded(MapSceneSnapshot, etag: String?)
    /// 2xx 但没有聚合哨兵键：旧后端，调用方必须并发降级三条老端点。
    case unsupported
}

/// 聚合包解码：哨兵键判定 + scene/state/bootstrap 合并 + ETag 归一。
public enum MapBundleCodec {
    /// 上游 `MOBILE_BUNDLE_SENTINEL_KEYS` 的可移植子集。
    public static let sentinelKeys: Set<String> = [
        "snapshot", "weather", "indoor_summary", "recent_memories_pins",
        "revision", "scene", "state", "bootstrap",
    ]

    /// 上游 :1707：rev 未带引号时补成强 ETag；已带 `"..."` / `W/"..."` 原样返回。
    public static func normalizeETag(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.hasPrefix("\"") || text.hasPrefix("W/\"") { return text }
        return "\"" + text + "\""
    }

    public static func decodeBundle(
        data: Data,
        responseETag: String?,
        previous: MapSceneSnapshot?
    ) throws -> MapBundleDecodeOutcome {
        guard let rootObject = try? JSONSerialization.jsonObject(with: data),
              let root = rootObject as? [String: Any] else {
            throw GatewayError.decoding(
                DecodingFailure(type: "MapBundle", path: "decodeBundle", underlying: "root is not a JSON object")
            )
        }
        let dataObject = (root["data"] as? [String: Any]) ?? root
        let hasSentinel = sentinelKeys.contains { dataObject[$0] != nil }
        guard hasSentinel else { return .unsupported }

        guard let payload = try? JSONDecoder().decode(MapBundlePayload.self, from: data) else {
            throw GatewayError.decoding(
                DecodingFailure(type: "MapBundlePayload", path: "decodeBundle", underlying: "bundle decode failed")
            )
        }
        let topLevel = decodeSnapshot(fromObject: dataObject)
        let merged = MapSceneSnapshot.merged(
            scene: payload.data?.scene ?? payload.data?.snapshot ?? topLevel,
            state: payload.data?.state ?? topLevel,
            bootstrap: payload.data?.bootstrap ?? previous
        )
        guard let scene = merged else {
            throw GatewayError.decoding(
                DecodingFailure(type: "MapSceneSnapshot", path: "decodeBundle", underlying: "bundle scene empty")
            )
        }
        let etag = normalizeETag(responseETag)
            ?? normalizeETag(payload.data?.etag)
            ?? normalizeETag(payload.data?.revision)
            ?? normalizeETag(payload.revision)
        return .decoded(scene, etag: etag)
    }

    /// 旧端点（/map/api/scene|state|bootstrap）解码：兼容 `{ok,data:{...}}` 与裸对象。
    public static func decodeScene(data: Data) -> MapSceneSnapshot? {
        guard let rootObject = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let root = rootObject as? [String: Any] {
            if let enclosed = root["data"] as? [String: Any] {
                return decodeSnapshot(fromObject: enclosed)
            }
            return decodeSnapshot(fromObject: root)
        }
        return nil
    }

    static func decodeSnapshot(fromObject object: [String: Any]) -> MapSceneSnapshot? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(MapSceneSnapshot.self, from: data)
    }
}

/// 聚合包外壳（`data` 可缺省：顶层直接给 scene 字段时仍按快照解码）。
private struct MapBundlePayload: Decodable {
    var data: MapBundleData?
    var revision: String?

    enum CodingKeys: String, CodingKey { case data, revision }
}

private struct MapBundleData: Decodable {
    var scene: MapSceneSnapshot?
    var state: MapSceneSnapshot?
    var bootstrap: MapSceneSnapshot?
    var snapshot: MapSceneSnapshot?
    var etag: String?
    var revision: String?

    enum CodingKeys: String, CodingKey { case scene, state, bootstrap, snapshot, etag, revision }
}
