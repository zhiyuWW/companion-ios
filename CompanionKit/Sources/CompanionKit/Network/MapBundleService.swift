import Foundation

/// 地图聚合包传输 + ETag 缓存 + 旧后端并发降级（M39 U5）。
///
/// 语义逐条对齐上游 `fetchMapScene`（`GatewayApiClient.kt:1125-1163`）：
/// - 单 RTT `GET /map/api/mobile-bundle` 取代 `/map/api/scene` + `/map/api/state` + `/map/api/bootstrap`；
/// - 有缓存 ETag 时带 `If-None-Match`，`304` **零解析**直接返回上次 scene（不计解码次数）；
/// - `404/405/501` 或 2xx 无聚合哨兵键 → 标记该主机不支持，之后并发降级三条老端点后合并；
/// - `401` 抛 `GatewayError.httpStatus(401)` 交 `AuthCoordinator` 续签，不在本层吞掉；
/// - `reset()` 清缓存与不支持主机标记（换服务器 / 退出配对）。
public struct MapBundleStats: Equatable, Sendable {
    public var requests = 0
    public var decodes = 0
    public var notModifiedHits = 0
    public var legacyFallbacks = 0
    public init() {}
}

public actor MapBundleService {
    public static let bundlePath = "/map/api/mobile-bundle"
    public static let legacyScenePath = "/map/api/scene"
    public static let legacyStatePath = "/map/api/state"
    public static let legacyBootstrapPath = "/map/api/bootstrap"

    private let baseURL: URL
    private let transport: any HTTPTransport
    private let tokenProvider: @Sendable () async throws -> String?
    private var cache: [String: MapBundleCacheEntry] = [:]
    private var unsupportedHosts: Set<String> = []
    private var statsValue = MapBundleStats()

    public init(
        baseURL: URL,
        transport: any HTTPTransport = URLSessionTransport(),
        tokenProvider: @escaping @Sendable () async throws -> String? = { nil }
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.tokenProvider = tokenProvider
    }

    public func stats() -> MapBundleStats { statsValue }

    /// 换服务器 / 退出配对时清缓存（上游 `clearMapBundleCache` :155-162）。
    public func reset() {
        cache.removeAll()
        unsupportedHosts.removeAll()
    }

    /// 取地图场景：聚合包优先，旧后端自动并发降级。
    public func fetch(lite: Bool = false) async throws -> MapSceneSnapshot {
        let key = hostKey
        if unsupportedHosts.contains(key) {
            statsValue.legacyFallbacks += 1
            return try await legacyFetch(lite: lite)
        }
        let cacheKey = lite ? key + "#lite" : key
        let cached = cache[cacheKey] ?? cache[key]
        let plan = MapBundleRequestPlan.plan(lite: lite, cached: cached)
        let (data, response) = try await send(path: plan.path, headers: plan.headers)
        switch response.statusCode {
        case 304:
            guard let hit = cached else {
                throw GatewayError.decoding(
                    DecodingFailure(type: "MapBundle", path: Self.bundlePath, underlying: "304 without cached entry")
                )
            }
            // 304 命中：不解码、不重建 DTO。
            statsValue.notModifiedHits += 1
            return hit.scene
        case 200..<300:
            let outcome = try MapBundleCodec.decodeBundle(
                data: data,
                responseETag: response.value(forHTTPHeaderField: "ETag"),
                previous: cached?.scene
            )
            switch outcome {
            case .decoded(let scene, let etag):
                statsValue.decodes += 1
                let hasBootstrap = (cached?.hasBootstrap ?? false)
                    || (!lite && plan.path.contains("include_bootstrap=1"))
                    || !(scene.indoorSpaces ?? []).isEmpty
                    || !(scene.virtualNodes ?? []).isEmpty
                let entry = MapBundleCacheEntry(etag: etag ?? cached?.etag, scene: scene, hasBootstrap: hasBootstrap)
                cache[cacheKey] = entry
                if !lite { cache[key] = entry }
                return scene
            case .unsupported:
                unsupportedHosts.insert(key)
                statsValue.legacyFallbacks += 1
                return try await legacyFetch(lite: lite)
            }
        case 401:
            throw GatewayError.httpStatus(code: 401, message: "陪伴地图登录态已过期，正在自动续签")
        case 404, 405, 501:
            unsupportedHosts.insert(key)
            statsValue.legacyFallbacks += 1
            return try await legacyFetch(lite: lite)
        default:
            throw GatewayError.httpStatus(code: response.statusCode, message: "地图聚合包请求失败")
        }
    }

    /// 旧后端并发降级：scene 必填，state / bootstrap（非 lite）尽力而为（上游 :1226,1248）。
    private func legacyFetch(lite: Bool) async throws -> MapSceneSnapshot {
        let probe = LegacyProbe(baseURL: baseURL, transport: transport, tokenProvider: tokenProvider)
        async let scene = probe.fetchScene(path: Self.legacyScenePath)
        async let state = probe.fetchScene(path: Self.legacyStatePath)
        async let bootstrap = probe.fetchSceneIfNeeded(path: Self.legacyBootstrapPath, enabled: !lite)
        let sceneValue = await scene
        let stateValue = await state
        let bootstrapValue = await bootstrap
        guard let merged = MapSceneSnapshot.merged(
            scene: sceneValue,
            state: stateValue,
            bootstrap: bootstrapValue
        ) else {
            throw GatewayError.decoding(
                DecodingFailure(type: "MapSceneSnapshot", path: Self.legacyScenePath, underlying: "legacy scene empty")
            )
        }
        cache[hostKey] = MapBundleCacheEntry(etag: nil, scene: merged, hasBootstrap: bootstrapValue != nil)
        return merged
    }

    private var hostKey: String {
        let base = baseURL.absoluteString
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    private func makeURL(_ pathAndQuery: String) throws -> URL {
        guard let url = URL(string: hostKey + pathAndQuery) else {
            throw GatewayError.decoding(
                DecodingFailure(type: "URL", path: pathAndQuery, underlying: "invalid map bundle url")
            )
        }
        return url
    }

    /// 一次带鉴权的 GET；累计请求数（测试用「请求数 / 解码数」证明 304 命中不重复解析）。
    private func send(path: String, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try makeURL(path))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = URLSessionTransport.defaultRequestTimeout
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let token = try await tokenProvider(), !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: AuthHeaders.authorizationField)
            request.setValue(token, forHTTPHeaderField: AuthHeaders.mobileTokenField)
        }
        statsValue.requests += 1
        return try await transport.send(request)
    }
}

/// 旧端点并发探针：非 actor 结构体，让 `async let` 真正并发（actor 隔离会串行）。
private struct LegacyProbe: Sendable {
    let baseURL: URL
    let transport: any HTTPTransport
    let tokenProvider: @Sendable () async throws -> String?

    func fetchSceneIfNeeded(path: String, enabled: Bool) async -> MapSceneSnapshot? {
        guard enabled else { return nil }
        return await fetchScene(path: path)
    }

    func fetchScene(path: String) async -> MapSceneSnapshot? {
        let host = baseURL.absoluteString.hasSuffix("/")
            ? String(baseURL.absoluteString.dropLast())
            : baseURL.absoluteString
        guard let url = URL(string: host + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = URLSessionTransport.defaultRequestTimeout
        if let token = try? await tokenProvider(), !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: AuthHeaders.authorizationField)
            request.setValue(token, forHTTPHeaderField: AuthHeaders.mobileTokenField)
        }
        guard let (data, response) = try? await transport.send(request),
              (200..<300).contains(response.statusCode) else { return nil }
        return MapBundleCodec.decodeScene(data: data)
    }
}
