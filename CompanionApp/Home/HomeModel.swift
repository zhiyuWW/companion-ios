import Foundation
import Observation
import CompanionKit

/// 首页状态机：GET /status（附加 /health 版本位）驱动连接状态、能力位、网关游戏与已配对设备面板。
///
/// 404/405 走降级分支（端点未启用），不显示成红色网络错误（docs/04 §3 铁律）。
/// 代际判定只看 connections.execution_path / reality.managed_by_v2，**不看 api_version**
/// （7.5.7 返回 "1.0" 却是 v2_native；docs/12 §2.1、StatusModels 的 isV2Native）。
@MainActor
@Observable
public final class HomeModel {
    /// 网关游戏清单的一行（App 层投影：CompanionKit 的 GameDescriptor 未标 Sendable，不直接进快照）。
    public struct GameRow: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String?
        public let enabled: Bool
        public let mode: String?
    }

    /// 已配对设备的一行（connections.devices 的投影）。
    public struct DeviceRow: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let online: Bool?
    }

    /// 能力位面板的一行（capabilities 12 键）。
    public struct CapabilityRow: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let enabled: Bool?
    }

    /// 一次 /status 的展示快照。
    public struct Snapshot: Equatable, Sendable {
        public let apiVersion: String
        public let generationLabel: String
        public let executionPath: String?
        public let gatewayVersion: String?
        public let localDeviceName: String
        public let reportedDeviceName: String?
        public let paired: Bool?
        public let latencyMilliseconds: Int
        public let games: [GameRow]
        public let gamesReady: Bool?
        public let gamesReason: String?
        public let devices: [DeviceRow]
        public let activeSessions: Int?
        public let capabilities: [CapabilityRow]
        /// V2-only 能力明确不支持时的降级提示行（M36）；能力位可用时为空，不伪造成功态。
        public let degradationRows: [ServerCapabilityDegradationRow]
        public let realitySummary: String?
    }

    /// 页面阶段。
    public enum Phase: Equatable {
        case idle
        case loading
        case loaded(Snapshot)
        case degraded(String)
        case failure(GatewayErrorPresentation)
    }

    public private(set) var phase: Phase = .idle

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let client: GatewayClient
    /// M36：App 层共享能力位装配层（默认 `AppCapabilities.coordinator`，全 App 一份）。
    private let capabilities: ServerCapabilityCoordinator
    /// 离线写队列（M16b）：落盘目录由 App 决定（`Application Support/CompanionOutbox`），
    /// 发送器就是下面这个生产 `GatewayClient`（`OutboxSending` 适配在 GatewayClient.swift:526）。
    private let outbox: Outbox
    /// 本机常用地点仓储（App 层装配）；nil = 本地库打不开 ⇒ 小组件 `place_name` 保留旧值、不写 null。
    private let savedPlacesRepository: (any SavedPlaceRepository)?
    /// 本机纪念日仓储（App 层装配）；nil = 本地库打不开 ⇒ 小组件纪念日字段保留旧值、不写 null。
    private let anniversaryRepository: (any AnniversaryRepository)?
    /// 鉴权过期终态的 App 层上报通道（RootView → AppRouter 顶部横幅）。
    /// 判定与文案全部来自 Kit（`AuthExpiryPresentation`），本层只转发，不自行推断。
    private let onAuthExpired: (@MainActor (AuthExpiryPresentation) -> Void)?
    /// 最近一次重放统计（诊断用：sent/retried/failed/unsupported）。
    public private(set) var lastOutboxDrainReport: OutboxDrainReport?
    /// 首页氛围条用的「下一次最近的纪念日」（本机 `anniversaries` 表投影；零网络）。
    ///
    /// nil 三义：库未装配 / 读库失败（保留上一状态，不清空）/ 库中确无有效日期 ⇒ UI 走既有中性文案。
    public private(set) var nearestAnniversary: AnniversaryCountdown?

    public init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        capabilityCoordinator: ServerCapabilityCoordinator? = nil,
        savedPlacesRepository: (any SavedPlaceRepository)? = nil,
        anniversaryRepository: (any AnniversaryRepository)? = nil,
        onAuthExpired: (@MainActor (AuthExpiryPresentation) -> Void)? = nil
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.savedPlacesRepository = savedPlacesRepository
        self.anniversaryRepository = anniversaryRepository
        self.onAuthExpired = onAuthExpired
        let coordinator = capabilityCoordinator ?? AppCapabilities.coordinator
        self.capabilities = coordinator
        let store = tokenStore
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: coordinator.cache,
            tokenProvider: { await store.read().accessToken }
        )
        self.client = client
        self.outbox = AppOutbox.makeOutbox(sender: client)
    }

    public var isLoading: Bool { phase == .loading }

    public var baseURLText: String { config.baseURL.absoluteString }

    public func refresh() async {
        guard phase != .loading else { return }
        phase = .loading
        // 氛围条与小组件都吃本机数据（本机 SQLite），先读一次：/status 失败也照样有纪念日文案。
        await publishNextAnniversary()
        // M36：先激活目标 serverURL 的能力位桶——切服务器不继承旧降级标记，
        // 且让 V2-only 端点读到的是「这台服务器」的探测结果。
        let serverKey = config.baseURL.absoluteString
        await capabilities.activate(serverKey)
        // /health 只用来补网关版本位；失败不影响 /status 主数据源。
        let health = try? await client.health()
        // 只在 /health 成功后喂能力位（失败不写，避免把网络故障记成「不支持」）。
        if let health {
            await capabilities.ingest(health: health, for: serverKey)
        }
        let started = Date()
        do {
            let status = try await client.status()
            // /status 的五个 V2 键只在成功后喂入（缺口保留旧值、api_version=1.x 且无 V2 位则置 false）。
            await capabilities.ingest(status: status, for: serverKey)
            CEPEcosystemStore.shared.ingest(status: status, config: config)
            let cfgRef = config
            let tokenRef = tokenStore
            Task { await CEPEcosystemStore.shared.refresh(config: cfgRef, tokenStore: tokenRef) }
            let capSnapshot = await capabilities.snapshot(for: serverKey)
            let latency = Int(Date().timeIntervalSince(started) * 1000)
            // ADR-0005：/status 成功后发布小组件共享快照（App Group 不可用时静默跳过）。
            if let paired = status.paired {
                WidgetSharedStore.publishPairedState(paired: paired, deviceName: status.device?.deviceName)
            }
            // ADR-0005（2026-12-10 修订）：/status 成功是首页既有刷新路径，顺带把本机
            // 「最近更新的常用地点名」写进 place_name；只读本机 SQLite，零网络零定位。
            await publishRecentPlaceName()
            phase = .loaded(
                Self.snapshot(
                    status: status,
                    health: health,
                    config: config,
                    latencyMilliseconds: latency,
                    degradationRows: ServerCapabilityText.degradationRows(for: capSnapshot)
                )
            )
        } catch let error as GatewayError where error.isEndpointUnavailable {
            let httpStatus = error.httpStatus ?? 404
            phase = .degraded("该端点未在服务端启用（HTTP \(httpStatus)）。首页保留本地配对状态，不做重试。")
        } catch {
            if let expiry = AuthExpiryPresentation.resolve(for: error) {
                // AUTH_EXPIRED 终态（Kit 判定）：上报全 App 横幅（中文文案 + 重新配对入口），
                // 状态卡同步用 Kit 的 userMessage 作标题 —— 不另写一套文案，也不叠加通用 401 文案。
                onAuthExpired?(expiry)
                phase = .failure(GatewayErrorPresentation(kind: .unauthorized, title: expiry.message))
            } else {
                phase = .failure(GatewayErrorText.presentation(for: error, context: .status))
            }
        }

        // M16b：网关可达 + 鉴权有效时才重放离线写队列（与 Android WorkManager 的
        // NetworkType.CONNECTED 约束同义，见 core/sync/OfflineOutboxSyncWorker.kt:274-286、
        // :288-296）；iOS 没有 Application.onCreate 常驻钩子（写域也不含 App 启动文件 RootView），
        // 首页 /status 成功是运行期唯一稳定触发点。失败时不动队列，等下次刷新。
        if case .loaded = phase {
            lastOutboxDrainReport = await outbox.replayPending()
        }
    }

    /// 把本机「最近更新的一条常用地点名称」写进小组件快照（只写 name，不写坐标）。
    ///
    /// 库未装配或读失败时**保留旧值**：不能把「读不到」当成「没有地点」写成 null。
    private func publishRecentPlaceName() async {
        guard let repository = savedPlacesRepository,
              let places = try? await repository.all() else { return }
        WidgetSharedStore.publishPlaceName(WidgetPlaceSelector.mostRecentPlaceName(from: places))
    }

    /// 只读本机纪念日并刷新两处展示：首页氛围条文案 + 小组件快照（零网络、不写库）。
    ///
    /// 用于纪念日面板编辑后立即回读，避免为一条本机数据触发整轮 /status。
    public func refreshLocalSignals() async {
        await publishNextAnniversary()
    }

    /// 把本机「下一次最近的纪念日」投影成首页倒数 + 小组件（标题 + "YYYY-MM-DD"）。
    ///
    /// 库未装配或读失败时**保留上一状态**（不把「读不到」当成「没有」）；
    /// 库可用但确实没有有效纪念日时两处都回落中性文案（首页既有降级顺序 / 小组件空态）。
    private func publishNextAnniversary() async {
        guard let repository = anniversaryRepository,
              let items = try? await repository.all() else { return }
        // 「取最近一条 + 算倒数」复用 Kit 纯逻辑（PresencePulse.swift:105-112），不重复造算法。
        nearestAnniversary = AnniversaryCountdownMath.resolveNearest(items: items.map(Self.countdownItem(from:)))
        let selection = WidgetAnniversarySelector.nextSelection(from: items)
        WidgetSharedStore.publishAnniversary(title: selection?.title, dateISO: selection?.targetDateISO)
    }

    /// 本机库模型 → Kit 倒数输入的纯投影（id 只用于「并列取小」的稳定排序）。
    private static func countdownItem(from anniversary: Anniversary) -> AnniversaryItem {
        AnniversaryItem(
            id: String(anniversary.id),
            title: anniversary.title,
            emoji: anniversary.emoji,
            targetDateISO: anniversary.targetDateISO
        )
    }

    // MARK: - Snapshot 投影

    private static func snapshot(
        status: StatusData,
        health: HealthResponse?,
        config: GatewayConfig,
        latencyMilliseconds: Int,
        degradationRows: [ServerCapabilityDegradationRow]
    ) -> Snapshot {
        let executionPath = status.connections?.executionPath ?? status.reality?.executionPath
        return Snapshot(
            apiVersion: status.apiVersion ?? "未报告",
            generationLabel: status.isV2Native ? "V2 原生" : "V1 兼容",
            executionPath: executionPath,
            gatewayVersion: health?.gatewayVersion,
            localDeviceName: config.deviceName,
            reportedDeviceName: status.device?.deviceName,
            paired: status.paired,
            latencyMilliseconds: latencyMilliseconds,
            games: gameRows(status.games),
            gamesReady: status.games?.ready,
            gamesReason: blockersText(status.games?.blockers),
            devices: deviceRows(status.connections?.devices),
            activeSessions: status.connections?.activeSessions ?? status.reality?.mobile?.activeSessions,
            capabilities: capabilityRows(status.capabilities),
            degradationRows: degradationRows,
            realitySummary: realitySummary(status.reality)
        )
    }

    private static func gameRows(_ games: GamesStatus?) -> [GameRow] {
        (games?.games ?? []).map { descriptor in
            let type = descriptor.gameType ?? "unknown"
            return GameRow(
                id: type,
                title: descriptor.label ?? type,
                detail: descriptor.description,
                enabled: descriptor.enabled ?? false,
                mode: descriptor.mode
            )
        }
    }

    private static func deviceRows(_ devices: [ConnectedDevice]?) -> [DeviceRow] {
        (devices ?? []).enumerated().map { index, device in
            let name = device.deviceName ?? "未命名设备"
            return DeviceRow(id: name + "#" + String(index), name: name, online: device.online)
        }
    }

    /// capabilities 12 键（顺序与 docs/12 §2.1 的服务端键一致）。
    private static func capabilityRows(_ caps: CapabilitySet?) -> [CapabilityRow] {
        guard let caps else { return [] }
        return [
            CapabilityRow(id: "room", title: "房间", enabled: caps.room),
            CapabilityRow(id: "call", title: "通话", enabled: caps.call),
            CapabilityRow(id: "watch", title: "一起看", enabled: caps.watch),
            CapabilityRow(id: "novel", title: "小说", enabled: caps.novel),
            CapabilityRow(id: "work", title: "工作", enabled: caps.work),
            CapabilityRow(id: "invite", title: "邀请", enabled: caps.invite),
            CapabilityRow(id: "join", title: "加入", enabled: caps.join),
            CapabilityRow(id: "location", title: "位置", enabled: caps.location),
            CapabilityRow(id: "telemetry", title: "遥测", enabled: caps.telemetry),
            CapabilityRow(id: "activity", title: "前台活动", enabled: caps.activity),
            CapabilityRow(id: "screen_upload", title: "屏幕上传", enabled: caps.screenUpload),
            CapabilityRow(id: "games", title: "游戏", enabled: caps.games)
        ]
    }

    private static func realitySummary(_ reality: StatusReality?) -> String? {
        guard let reality else { return nil }
        var parts: [String] = []
        if let users = reality.users { parts.append("注册用户 " + String(users)) }
        if let mobile = reality.mobile {
            if let hours = mobile.sessionTTLHours { parts.append("会话 TTL " + number(hours) + "h") }
            var flags: [String] = []
            if mobile.telemetryEnabled == true { flags.append("遥测") }
            if mobile.activityEnabled == true { flags.append("活动") }
            if mobile.screenUploadEnabled == true { flags.append("屏幕") }
            if !flags.isEmpty { parts.append("已开 " + flags.joined(separator: "/")) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func blockersText(_ blockers: [String]?) -> String? {
        guard let blockers, !blockers.isEmpty else { return nil }
        return blockers.joined(separator: "；")
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}
