import Foundation
import Observation
import OSLog
import CompanionKit

/// 游戏大厅状态机（M3 首条主链）：GET /status 的游戏清单 → POST /game/room/create 建房 →
/// 房间码与邀请链接 → 用房间码恢复房间。
///
/// 调用序列与 Android 上游一致（D8：不引入上游没有的机制）：
/// - 进大厅只读清单：`GET /status`（游戏列表来自 status.games）；**不**投机建房。
/// - 点击「创建房间」才发一次 `POST /game/room/create`，请求体 `request_id` + `game_type`
///   （Android `GamesViewModel.kt:334-365` → `TogetherRepositoryImpl.kt:164-190` →
///   `GatewayApiClient.kt:950-963`，body 见 `GatewayModels.kt:746-748`）。
/// - 90s 级长请求（`GatewayClient.longRequestTimeout`）；失败可手动重试，重试沿用同一 `request_id`
///   （Android `TogetherRepositoryImpl.kt:337-356` handleRequestIdLifecycle：传输错误/5xx/uncertain 保留）。
/// - 网关不可达时由 `TransportRetry` 用同一 request_id 恰好再试一次（M5，上游同样只换端点重试一次）。
///
/// 服务端事实（vendor 7.5.7，证据见 docs/12）：
/// - 建房：`mobile_gateway.py:1761-1817`；request_id 必填（`mobile_together.py:52、260-263`）。
/// - 冷启动可能返回 HTTP 503 + code=game_starting（`mobile_gateway.py:1749-1752`）或
///   game_start_failed（`:1753`）；60s 硬超时返回 HTTP 504 + code=mobile_game_timeout + uncertain=true
///   （`:1770-1775`）。客户端不得自行缩短 90s 长请求超时。
/// - 返回的 `data.url` 已改写为网关自身 origin（`mobile_gateway.py:1957-1972、1816`）。
/// - 对局推进走同源 HTTP（`game/server.py:97-98、189-201`），不是 WebSocket。
@MainActor
@Observable
public final class GameLobbyModel {
    /// 大厅里的一行游戏（/status games.games 的 App 层投影）。
    public struct GameItem: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let detail: String?
        public let enabled: Bool
        public let mode: String?
        /// M40：服务端目录元数据（/status games.games 的 category/tags/engine/icon 直读）。
        public var categoryRaw: String? = nil
        public var tags: [String] = []
        public var engine: String? = nil
        public var icon: String? = nil

        /// 分类：服务端目录优先（M40），缺字段回落内置目录；未知回落 PARTY（GamesViewModel.kt:221）。
        public var category: GameCategory {
            GameCatalog.category(fromServer: categoryRaw) ?? GameLobbyCatalog.category(forGameType: id)
        }
        /// 分类标签（跟随最终分类，未知回落「派对」）。
        public var categoryTag: String { category.categoryTag }
    }

    /// 已创建/已恢复的房间（服务端回执 + 本地生命周期时间）。
    public struct RoomInfo: Equatable, Sendable {
        /// M41：服务端房间号（网关 rematch 需要；用房间码加入时为空）。
        public let roomID: String?
        public let gameType: String
        public let title: String
        public let urlString: String
        public let code: String?
        public let routeLabel: String
        public let requestId: String
        public let createdAt: Date
        public let link: GameRoomLink?
    }

    /// 大厅清单阶段。
    public enum Phase: Equatable {
        case idle
        case loading
        case loaded(games: [GameItem], ready: Bool?, blocker: String?)
        case degraded(GatewayErrorPresentation)
        case failure(GatewayErrorPresentation)
    }

    /// 建房阶段（加载态 / 失败提示，与上游一致；无预热、无进度打点）。
    public enum CreateState: Equatable {
        case idle
        case creating
        case failure(GatewayErrorPresentation)
    }

    /// 再来一局阶段（M41）：网关 rematch 一次尝试；失败保留中文文案，不静默。
    public enum RematchState: Equatable {
        case idle
        case creating
        case failure(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var createState: CreateState = .idle
    public private(set) var room: RoomInfo?
    public private(set) var joinFailure: String?
    /// 当前分类筛选（上游 GamesUiState.selectedCategory，GamesViewModel.kt:74）。
    public private(set) var selectedCategory: GameCategory = .all
    /// M41：大厅秒搜输入（纯本地过滤，不发请求）。
    public private(set) var searchQuery: String = ""
    /// M41：最近一次建房/加入的房间记忆（对局页按 room_id 判「再来一局」可用性）。
    public private(set) var roomMemory: GameRoomMemory?
    /// M41：再来一局阶段。
    public private(set) var rematchState: RematchState = .idle
    /// 缓存过滤+搜索后的游戏清单：仅在 phase / selectedCategory / searchQuery 变更时重算，
    /// 避免 62 款游戏网格滚动时每次视图求值都重复做分类与拼音转换。
    public private(set) var cachedSearchedGames: [GameItem] = []

    private let config: GatewayConfig
    private let pinyinProvider = GameLobbySearch.defaultPinyin()
    private let tokenStore: any TokenStore
    private let logger = Logger(subsystem: "com.companion.space.CompanionApp", category: "GameLobby")
    /// 未成功的建房 request_id：与上游一致，传输错误/5xx/uncertain 后沿用同一 id 重试（幂等）。
    private var pendingRequestId: String?
    private var pendingRequestGameType: String?
    private var lastCreateGame: GameItem?

    public init(config: GatewayConfig, tokenStore: any TokenStore) {
        self.config = config
        self.tokenStore = tokenStore
        self.roomMemory = GameRoomMemoryStore.load()
    }

    /// 每次请求都从**当前** config.baseURL 现建 client：不在大厅页构造时把地址快照进 client。
    private func makeClient() -> GatewayClient {
        GatewayClient(
            baseURL: config.baseURL,
            tokenProvider: { [tokenStore] in await tokenStore.read().accessToken }
        )
    }

    public var baseURLText: String { config.baseURL.absoluteString }
    public var isLoading: Bool { phase == .loading }
    public var isCreating: Bool { createState == .creating }
    public var canRetryCreate: Bool { lastCreateGame != nil && createState != .creating }

    // MARK: - 大厅

    /// 拉取 /status 的游戏清单。只读，不触发任何建房请求。
    public func loadGames() async {
        guard config.hasConfiguredBaseURL else {
            phase = .failure(Self.notConfiguredPresentation(action: "读取游戏清单"))
            return
        }
        phase = .loading
        do {
            let status = try await makeClient().status()
            let games = (status.games?.games ?? []).map { descriptor in
                let type = descriptor.gameType ?? "unknown"
                return GameItem(
                    id: type,
                    title: descriptor.label ?? type,
                    detail: descriptor.description,
                    enabled: descriptor.enabled ?? false,
                    mode: descriptor.mode,
                    categoryRaw: descriptor.category,
                    tags: descriptor.tags ?? [],
                    engine: descriptor.engine,
                    icon: descriptor.icon
                )
            }
            let capabilities = await AppCapabilities.cache.capabilities(for: config.baseURL.absoluteString)
            let decision = GameFeatureGate.decision(
                mode: .auto, capabilities: capabilities, serverReportedGames: !games.isEmpty)
            guard decision.isVisible else {
                // AUTO 且服务端没有游戏：大厅隐藏，且不展示任何「可用」条目（不给假入口）。
                phase = .loaded(games: [], ready: status.games?.ready, blocker: decision.hiddenReason)
                rebuildSearchedGames()
                logger.info("room.lobby hidden by game entry gate")
                return
            }
            phase = .loaded(games: games, ready: status.games?.ready, blocker: Self.blockersText(status.games?.blockers))
            rebuildSearchedGames()
            logger.info("room.lobby loaded games=\(games.count, privacy: .public)")
        } catch let error as GatewayError where error.isEndpointUnavailable {
            phase = .degraded(GatewayErrorText.presentation(for: error, context: .status))
            rebuildSearchedGames()
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            phase = .failure(GatewayErrorText.presentation(for: error, context: .status))
            rebuildSearchedGames()
        }
    }

    // MARK: - 建房

    /// 创建游戏房间：只发一次 `POST /game/room/create`（网关不可达时 `TransportRetry` 用同一
    /// request_id 再试一次）。失败保留 request_id 供手动重试；成功即清空。
    /// 分类筛选（上游 GamesViewModel.kt:243-248）：同值直接返回（不播触觉），换值先发 TAB_TICK。
    public func selectCategory(_ category: GameCategory) {
        guard selectedCategory != category else { return }
        HapticEngine.shared.perform(.tabTick)
        selectedCategory = category
        rebuildSearchedGames()
    }

    /// 上游 GamesUiState.filteredGames（GamesViewModel.kt:90-95）：ALL 原样、其余按分类过滤且保持顺序。
    public var filteredGames: [GameItem] {
        guard case .loaded(let games, _, _) = phase else { return [] }
        return GameLobbyCatalog.filtered(games, category: selectedCategory, gameType: { $0.id })
    }

    /// M41：秒搜后的清单（直接返回缓存，滚动期间零重复计算）。
    public var searchedGames: [GameItem] { cachedSearchedGames }

    /// 更新搜索词（本地即时过滤；不触发任何网络请求）。
    public func updateSearch(_ text: String) {
        guard searchQuery != text else { return }
        searchQuery = text
        rebuildSearchedGames()
    }

    private func rebuildSearchedGames() {
        guard case .loaded(let games, _, _) = phase else {
            cachedSearchedGames = []
            return
        }
        let byCategory: [GameItem]
        if selectedCategory == .all {
            byCategory = games
        } else {
            byCategory = games.filter { $0.category == selectedCategory }
        }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cachedSearchedGames = byCategory
            return
        }
        cachedSearchedGames = GameLobbySearch.filter(
            byCategory,
            query: trimmed,
            title: { $0.title },
            id: { $0.id },
            subtitle: { $0.detail },
            tags: { $0.tags },
            pinyin: pinyinProvider
        )
    }

    public func createRoom(for game: GameItem) async {
        guard createState != .creating else { return }
        lastCreateGame = game
        guard config.hasConfiguredBaseURL else {
            createState = .failure(Self.notConfiguredPresentation(action: "建房"))
            return
        }
        createState = .creating
        let client = makeClient()
        let requestId = requestId(for: game.id)
        do {
            let response = try await TransportRetry.run {
                try await client.gameRoomCreate(GameRoomCreateRequest(requestId: requestId, gameType: game.id))
            }
            try apply(response: response, game: game, requestId: requestId)
            // M16a 未接（如实标注，不伪造事件）：Android 无「建房成功」通知触发源——
            // `LiveUpdateNotificationManager` 全仓只有 3 个业务调用点（`CallViewModel.kt:147`、
            // `WatchTogetherViewModel.kt:258`、`TravelCompanionCoordinator.kt:758`），games 模块无 notify 调用；
            // 且本模型不承载对局轮次（对局推进在同源 HTTP 网页/原生对局模型内），无「轮到你」事件可接。
            // D7 不追加 Android 没有的通知，故此处不投递。
            clearPendingRequestId()
            createState = .idle
            logger.info("room.create success game=\(game.id, privacy: .public)")
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            if !Self.shouldKeepRequestId(after: error) {
                clearPendingRequestId()
            }
            createState = .failure(Self.createFailurePresentation(for: error))
            logger.error("room.create failed game=\(game.id, privacy: .public) code=\(Self.errorCode(error), privacy: .public)")
        }
    }

    /// 失败后重试建房：沿用上一次的 request_id（上游同语义，幂等键不变）。
    public func retryCreate() async {
        guard let game = lastCreateGame else { return }
        await createRoom(for: game)
    }

    // MARK: - 邀请 / 加入

    /// 用房间码（或完整房间链接）恢复房间。服务端房间页只认 URL 里的 access token
    /// （game/server.py:147-169、:189-201），没有会话身份校验。
    public func join(code rawCode: String) {
        joinFailure = nil
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            joinFailure = "请输入房间码或房间链接。"
            return
        }
        guard config.hasConfiguredBaseURL || GameRoomLink(urlString: trimmed) != nil else {
            joinFailure = Self.notConfiguredPresentation(action: "用房间码加入").detail ?? "网关地址尚未就绪。"
            return
        }
        if let link = GameRoomLink(urlString: trimmed) {
            apply(link: link, requestId: "")
            return
        }
        guard let link = GameRoomLink(code: trimmed, baseURL: config.baseURL) else {
            joinFailure = "房间码无效：应为 24–80 位字母/数字/下划线/连字符，或完整的房间链接。"
            return
        }
        apply(link: link, requestId: "")
    }

    /// 关闭/离开本地房间视图（不调用服务端）。
    public func closeRoom() {
        room = nil
        createState = .idle
        joinFailure = nil
    }

    // MARK: - 再来一局（M41）

    /// 对局页「再来一局」按钮可用性：只看本机房间记忆里的 room_id，不看对局页自身状态。
    public var rematchDecision: GameRematchLaunch.Decision {
        GameRematchLaunch.decision(
            memory: roomMemory,
            requestID: "peek",
            fallbackGameType: room?.gameType ?? roomMemory?.gameType ?? "gomoku"
        )
    }

    public var canRematchByRoom: Bool { rematchDecision.isEnabled }

    public var rematchDisabledReason: String? {
        if case .disabled(let reason) = rematchDecision { return reason }
        return nil
    }

    /// 点击顺序：`POST /game/room/{room_id}/rematch`；404/405（旧后端无该端点）按
    /// `GameRematchPolicy` 回落 `POST /game/room/create`（复用建房回执处理）；其余失败给中文文案。
    @discardableResult
    public func rematchRoom() async -> Bool {
        guard rematchState != .creating else { return false }
        let gameType = room?.gameType ?? roomMemory?.gameType ?? "gomoku"
        let decision = GameRematchLaunch.decision(
            memory: roomMemory,
            requestID: "ios-rematch-" + UUID().uuidString.lowercased(),
            fallbackGameType: gameType
        )
        let prepared: GameRematchLaunch.Prepared
        switch decision {
        case .enabled(let value):
            prepared = value
        case .disabled(let reason):
            rematchState = .failure(reason)
            return false
        }
        guard config.hasConfiguredBaseURL else {
            rematchState = .failure(Self.notConfiguredPresentation(action: "再来一局").detail ?? "网关地址尚未就绪。")
            return false
        }
        rematchState = .creating
        let client = makeClient()
        do {
            let response = try await client.gameRoomRematch(roomID: prepared.roomID, request: prepared.request)
            try apply(rematchResponse: response, fallbackGameType: gameType)
            clearPendingRequestId()
            rematchState = .idle
            logger.info("room.rematch success")
            return true
        } catch {
            switch GameRematchLaunch.failureHandling(
                for: error, gameType: gameType, requestID: prepared.request.requestId) {
            case .fallbackCreate(let createRequest):
                do {
                    let response = try await TransportRetry.run {
                        try await client.gameRoomCreate(createRequest)
                    }
                    let meta = GameLobbyCatalog.meta(forGameType: gameType)
                    try apply(response: response, gameType: gameType,
                              title: meta?.title ?? gameType, requestId: createRequest.requestId)
                    clearPendingRequestId()
                    rematchState = .idle
                    logger.info("room.rematch fallback create success")
                    return true
                } catch {
                    AppRouter.current?.reportIfAuthExpired(error)
                    rematchState = .failure(Self.rematchFailureText(for: error))
                    return false
                }
            case .surfaced:
                AppRouter.current?.reportIfAuthExpired(error)
                rematchState = .failure(Self.rematchFailureText(for: error))
                logger.error("room.rematch failed")
                return false
            }
        }
    }

    private static func rematchFailureText(for error: Error) -> String {
        if let gateway = error as? GatewayError, gateway.isEndpointUnavailable {
            return "当前网关版本不支持「再来一局」。请更新网关后重试，或回大厅手动新建房间。"
        }
        return Self.createFailurePresentation(for: error).detail ?? "再来一局失败，请稍后重试。"
    }

    // MARK: - request_id 生命周期

    private func requestId(for gameType: String) -> String {
        if let pendingRequestId, pendingRequestGameType == gameType { return pendingRequestId }
        let id = "ios-game-" + UUID().uuidString.lowercased()
        pendingRequestId = id
        pendingRequestGameType = gameType
        return id
    }

    private func clearPendingRequestId() {
        pendingRequestId = nil
        pendingRequestGameType = nil
    }

    /// 上游 handleRequestIdLifecycle（TogetherRepositoryImpl.kt:337-356）：成功清空；
    /// 传输错误 / 5xx / uncertain 保留同一 request_id 供幂等重试；request_conflict 与 4xx 清空。
    private static func shouldKeepRequestId(after error: Error) -> Bool {
        guard let gateway = error as? GatewayError else { return false }
        if gateway.gameCreateCode?.lowercased().contains("request_conflict") == true { return false }
        if gateway.isUncertain { return true }
        switch gateway {
        case .transport:
            return true
        case .httpFailure(let status, _):
            return status >= 500
        case .httpStatus(let status, _):
            return status >= 500
        default:
            return false
        }
    }

    // MARK: - 内部

    private func apply(response: GameRoomCreateResponse, game: GameItem, requestId: String) throws {
        try apply(response: response, gameType: game.id, title: game.title, requestId: requestId)
    }

    private func apply(response: GameRoomCreateResponse, gameType: String, title: String,
                       requestId: String) throws {
        guard let raw = response.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let link = GameRoomLink(urlString: raw) else {
            throw GatewayError.decoding(
                DecodingFailure(
                    type: "GameRoomCreateResponse",
                    path: "/game/room/create",
                    underlying: "data.url 缺失或不是合法房间链接（mobile_gateway.py:1813-1817）"
                )
            )
        }
        let roomID = response.payload["room_id"]?.stringValue
        room = RoomInfo(
            roomID: roomID,
            gameType: gameType,
            title: title,
            urlString: raw,
            code: link.code,
            routeLabel: link.route.rawValue,
            requestId: requestId,
            createdAt: Date(),
            link: link
        )
        if let memory = GameRoomMemory.fromCreatedRoom(
            roomID: roomID, roomCode: link.code, gameType: gameType, roomURL: raw, savedAt: Date()) {
            roomMemory = memory
            GameRoomMemoryStore.save(memory)
        }
        joinFailure = nil
    }

    /// M41：网关 rematch 回包（`RoomCreateResponse`）与建房回包同形——同样落房间、同样写记忆。
    private func apply(rematchResponse response: RoomCreateResponse, fallbackGameType: String) throws {
        guard let raw = response.resolvedUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let link = GameRoomLink(urlString: raw) else {
            throw GatewayError.decoding(
                DecodingFailure(
                    type: "RoomCreateResponse",
                    path: "/game/room/{room_id}/rematch",
                    underlying: "room 链接缺失（M40 GameRematchPolicy 回包契约）"
                )
            )
        }
        let gameType = response.gameType ?? fallbackGameType
        let meta = GameLobbyCatalog.meta(forGameType: gameType)
        room = RoomInfo(
            roomID: response.roomID,
            gameType: gameType,
            title: meta?.title ?? gameType,
            urlString: raw,
            code: link.code,
            routeLabel: link.route.rawValue,
            requestId: response.requestId ?? "",
            createdAt: Date(),
            link: link
        )
        if let memory = GameRoomMemory.fromRematchResponse(
            response, gameType: gameType, savedAt: Date()) {
            roomMemory = memory
            GameRoomMemoryStore.save(memory)
        }
        createState = .idle
        joinFailure = nil
    }

    private func apply(link: GameRoomLink, requestId: String) {
        room = RoomInfo(
            roomID: nil,
            gameType: link.route == .native ? "native_v2" : "legacy_web",
            title: "房间码加入",
            urlString: link.url.absoluteString,
            code: link.code,
            routeLabel: link.route.rawValue,
            requestId: requestId,
            createdAt: Date(),
            link: link
        )
        if let memory = GameRoomMemory.fromJoinedCode(
            link.code, gameType: nil, roomURL: link.url.absoluteString, savedAt: Date()) {
            roomMemory = memory
            GameRoomMemoryStore.save(memory)
        }
        createState = .idle
    }

    private static func notConfiguredPresentation(action: String) -> GatewayErrorPresentation {
        GatewayErrorPresentation(
            kind: .invalidBaseURL,
            title: "网关地址尚未就绪，暂不能" + action,
            detail: "本机还没有保存有效的网关地址（当前是占位 127.0.0.1）。请回首页确认状态卡能刷新出数据；若仍失败，请退出配对后重新配对，再回游戏大厅。"
        )
    }

    /// 建房失败的可操作文案：按信封 code 分类（game_starting / game_start_failed / 60s 超时）,
    /// 不再把服务端业务失败说成网络错误；传输类失败保留三条自查项。
    private static func createFailurePresentation(for error: Error) -> GatewayErrorPresentation {
        if let gateway = error as? GatewayError {
            if gateway.isGameModuleStartFailed {
                return GatewayErrorPresentation(
                    kind: .serverRejected,
                    title: "服务端游戏模块启动失败",
                    detail: "网关返回 game_start_failed，说明游戏模块这次没能启动成功。请稍后重试；若持续失败，请检查网关上的游戏模块配置。"
                )
            }
            if gateway.isGameCreateTimedOut {
                return GatewayErrorPresentation(
                    kind: .uncertain,
                    title: "服务端游戏模块超时（60 秒）",
                    detail: "网关明确返回 uncertain=true：服务端不确定房间是否已经创建。请点「重试建房」——会沿用同一 request_id，服务端会把它当同一次调用处理，不会重复建房。"
                )
            }
            if gateway.isUncertain {
                return GatewayErrorPresentation(
                    kind: .uncertain,
                    title: "服务端结果不确定（uncertain）",
                    detail: "服务端无法确认这次建房是否成功。点「重试建房」会用同一 request_id 原样重试，不会重复建房。"
                )
            }
            if gateway.isGameModuleStarting {
                return GatewayErrorPresentation(
                    kind: .serverRejected,
                    title: "游戏模块仍在启动",
                    detail: "网关返回 game_starting。请稍等几秒再点「重试建房」（同一 request_id）。"
                )
            }
        }
        let base = GatewayErrorText.presentation(for: error, context: .status)
        guard base.kind == .unreachable else { return base }
        return GatewayErrorPresentation(
            kind: .unreachable,
            title: base.title,
            detail: "已用同一 request_id 自动重试 1 次仍失败。请依次确认：① 网关地址与配对时一致；② 手机与网关在同一网络；③ 网关服务已启动。若刚打开 App，先回首页刷新状态再建房。"
        )
    }

    private static func blockersText(_ blockers: [String]?) -> String? {
        let values = (blockers ?? []).filter { !$0.isEmpty }
        return values.isEmpty ? nil : values.joined(separator: "；")
    }

    nonisolated private static func errorCode(_ error: Error) -> String {
        guard let gateway = error as? GatewayError else {
            return String(describing: type(of: error))
        }
        return gateway.gameCreateCode ?? gateway.httpStatus.map { "http_" + String($0) } ?? "gateway"
    }
}

// MARK: - 建房错误分类（vendor mobile_gateway.py 的业务 code，保持 CompanionKit 错误类型不改）

private extension GatewayError {
    /// 游戏建房失败信封里的业务 code（game_starting / game_start_failed / mobile_game_timeout）；
    /// 非信封错误（传输/解码）为 nil。
    var gameCreateCode: String? { failure?.code }

    /// 服务端游戏模块冷启动中：HTTP 503 + code=game_starting（mobile_gateway.py:1749-1752）。
    var isGameModuleStarting: Bool { gameCreateCode == "game_starting" }

    /// 服务端游戏模块启动失败：code=game_start_failed（mobile_gateway.py:1753）。
    var isGameModuleStartFailed: Bool { gameCreateCode == "game_start_failed" }

    /// 服务端 60s 硬超时：HTTP 504 + code=mobile_game_timeout + uncertain=true（mobile_gateway.py:1770-1775）。
    var isGameCreateTimedOut: Bool {
        if gameCreateCode == "mobile_game_timeout" { return true }
        return httpStatus == 504 && (failure?.uncertain ?? false)
    }
}


/// App 层房间记忆持久化（M41）。
///
/// 只存房间元数据（room_id / game_type / 房间链接 / 保存时间），**不存令牌**（R7：令牌只在 Keychain）。
/// 键名：`companion.game.lastRoomMemory.v1`（UserDefaults，JSON/iso8601）。
enum GameRoomMemoryStore {
    static let defaultsKey = "companion.game.lastRoomMemory.v1"

    static func load(defaults: UserDefaults = .standard) -> GameRoomMemory? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return GameRoomMemory.decode(data)
    }

    static func save(_ memory: GameRoomMemory, defaults: UserDefaults = .standard) {
        guard let data = try? memory.encoded() else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}
