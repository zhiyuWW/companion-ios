import Foundation

/// 健康数据投递开关的纯判定（App 内开关，默认**开**；口径向安卓看齐 = 保留上报）。
///
/// 口径真源：docs/12 §2.1「默认开关」、docs/13、ADR-0004 §4 第 4 条。
/// 只在 `AppSettings.healthUploadEnabled` 与 `HealthUploadService`/`HealthUploadCoordinator` 之间做判定，
/// 不持有状态、不碰网络（R4/D4）。
public enum HealthUploadPolicy {
    /// 默认值：**开**。用户 2026-12-10 裁定「健康数据口径向安卓端看齐」，不得默认关。
    public static let defaultEnabled = true

    /// 本次同步是否应执行：关闭 = 不读 HealthKit、不探测端点、不入队。
    public static func shouldSync(isEnabled: Bool) -> Bool { isEnabled }

    /// 关闭投递后是否应清空已留存/已入队的待发健康快照（丢弃，不留悬空状态）。
    public static func shouldDiscardPending(isEnabled: Bool) -> Bool { !isEnabled }
}

/// 端点在服务端缺失/暂不可达时，本地留存的待发快照（不落「已上报」假状态）。
public struct HealthPendingSnapshot: Codable, Sendable, Equatable {
    public let requestID: String
    public let body: Data
    public let createdAt: Date

    public init(requestID: String, body: Data, createdAt: Date) {
        self.requestID = requestID
        self.body = body
        self.createdAt = createdAt
    }
}

/// 待发快照存储注入点（生产可换成文件实现，与 `OutboxFileStore` 同思路；本轮先内存实现）。
public protocol HealthSnapshotStoring: Sendable {
    func save(_ snapshot: HealthPendingSnapshot) async
    func load() async -> [HealthPendingSnapshot]
    func removeAll() async
}

/// 内存待发存储：同一 `requestID` 只留一份（重放不会重复）。
public actor InMemoryHealthSnapshotStore: HealthSnapshotStoring {
    private var items: [HealthPendingSnapshot] = []

    public init() {}

    public func save(_ snapshot: HealthPendingSnapshot) async {
        guard !items.contains(where: { $0.requestID == snapshot.requestID }) else { return }
        items.append(snapshot)
    }

    public func load() async -> [HealthPendingSnapshot] { items }

    public func removeAll() async { items.removeAll() }
}

/// 入队注入点：生产实现是 `Outbox` 的扩展，测试用记录替身。
public protocol HealthSnapshotEnqueuing: Sendable {
    func enqueueHealthSnapshot(body: Data, requestID: String) async
}

extension Outbox: HealthSnapshotEnqueuing {
    /// 入队一条健康快照：既入列又落盘（Outbox 语义），重放复用同一 `request_id`。
    public func enqueueHealthSnapshot(body: Data, requestID: String) async {
        await enqueue(path: Endpoints.healthSnapshot.path, body: body, idempotencyKey: requestID)
    }
}

/// 一次上报的结论。`.enqueued` 才代表「已交给 Outbox 等待发送」，**不是**「服务端已收到」。
public enum HealthUploadOutcome: String, Sendable, Equatable {
    /// 端点可用 → 已入 Outbox（随后由 drain 发送）。
    case enqueued
    /// 服务端没有该端点（7.5.7）→ 只在本机留存，静默降级。
    case heldLocallyOnly
    /// 网络暂不可达 → 本机留存，下次再探。
    case retryLater
    /// 没有可上传的指标（空数据）。
    case nothingToUpload
    /// App 内开关已关闭：不读数据、不探测端点、不入队，只在本机读取展示。
    case disabled
}

/// 健康上报编排：探测端点 → 可用才入 Outbox；不可用只本地留存；不谎报。
public actor HealthUploadCoordinator {
    private let probe: any HealthEndpointProbing
    private let enqueuer: any HealthSnapshotEnqueuing
    private let store: any HealthSnapshotStoring

    public init(
        probe: any HealthEndpointProbing,
        enqueuer: any HealthSnapshotEnqueuing,
        store: any HealthSnapshotStoring
    ) {
        self.probe = probe
        self.enqueuer = enqueuer
        self.store = store
    }

    /// 聚合结果 → 请求体 → 按端点可用性分流。`requestID` 由调用方传入时可在重启后复用。
    @discardableResult
    public func upload(
        _ days: [HealthDay],
        isEnabled: Bool = HealthUploadPolicy.defaultEnabled,
        requestID: String = UUID().uuidString,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) async -> HealthUploadOutcome {
        // 开关关闭：连聚合请求体与端点探测都不做，直接如实返回 .disabled。
        guard HealthUploadPolicy.shouldSync(isEnabled: isEnabled) else { return .disabled }
        let request = HealthSnapshotBuilder.build(days: days, requestID: requestID, now: now, timeZone: timeZone)
        guard !request.days.isEmpty else { return .nothingToUpload }
        guard let body = try? JSONEncoder().encode(request) else { return .retryLater }
        switch await probe.probeHealthSnapshotEndpoint() {
        case .available:
            await enqueuer.enqueueHealthSnapshot(body: body, requestID: request.requestID)
            return .enqueued
        case .unsupportedEndpoint:
            await store.save(HealthPendingSnapshot(requestID: request.requestID, body: body, createdAt: now))
            return .heldLocallyOnly
        case .unreachable:
            await store.save(HealthPendingSnapshot(requestID: request.requestID, body: body, createdAt: now))
            return .retryLater
        }
    }

    /// 启动/回到前台时重放：重新探测；端点仍缺失则不发送、保留本地留存（不清空）。
    @discardableResult
    public func flushPendingSnapshots(isEnabled: Bool = HealthUploadPolicy.defaultEnabled) async -> Int {
        // 开关关闭时不得探测端点、不得入队（已入队的健康条目由 App 层清空）。
        guard HealthUploadPolicy.shouldSync(isEnabled: isEnabled) else { return 0 }
        let pending = await store.load()
        guard !pending.isEmpty else { return 0 }
        guard await probe.probeHealthSnapshotEndpoint() == .available else { return 0 }
        for snapshot in pending {
            await enqueuer.enqueueHealthSnapshot(body: snapshot.body, requestID: snapshot.requestID)
        }
        await store.removeAll()
        return pending.count
    }

    /// 关闭投递时清空本机留存的待发快照（丢弃，不保留悬空状态）。
    /// Outbox 内**已入队未发送**的健康条目由 App 层调 `Outbox.discardPending(path:)` 一并清空。
    @discardableResult
    public func discardPendingSnapshots() async -> Int {
        let pending = await store.load()
        await store.removeAll()
        return pending.count
    }
}
