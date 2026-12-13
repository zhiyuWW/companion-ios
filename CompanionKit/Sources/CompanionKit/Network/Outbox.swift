import Foundation

/// Outbox 条目状态。`.unsupported` 与 `.failed` 都是终态，不再重试（静默降级/放弃）。
public enum OutboxItemState: String, Codable, Equatable, Sendable {
    /// 等待发送（或等待下次重试）。
    case pending
    /// 服务端返回 ok=true, uncertain=true：**不得当成功**，保留条目待人工/下次同步核对（01 §5）。
    case needsReview = "needs_review"
    /// 服务端不认识该端点（404/405）：标记后丢弃，不无限重试（04-protocol §3.2 铁律）。
    case unsupported
    /// 不可恢复失败（鉴权失败 / 非可重试 4xx / 超过重试上限）。
    case failed
}

/// 一条待发送的写操作。**幂等键在入队时生成一次，重试全程复用**（04-protocol §6）。
///
/// M14a 起 `Codable`：整条队列可原样落盘（`OutboxFileStore`），App 被杀后重启可重放。
public struct OutboxItem: Identifiable, Codable, Equatable, Sendable {
    /// 本地队列 id（与幂等键无关；删改队列用）。
    public let id: String
    /// 幂等键：`request_id` / `event_id` / `idempotency_key`，入队后永不变。
    public let idempotencyKey: String
    public let path: String
    public let method: String
    public let body: Data?
    public let requiresAuth: Bool
    public var attempts: Int
    public var nextAttemptAt: Date
    public var state: OutboxItemState
    /// 最近一次失败分类（不含令牌/正文，R7）。
    public var lastError: String?

    public init(
        id: String = UUID().uuidString,
        idempotencyKey: String = UUID().uuidString,
        path: String,
        method: String = "POST",
        body: Data? = nil,
        requiresAuth: Bool = true,
        attempts: Int = 0,
        nextAttemptAt: Date,
        state: OutboxItemState = .pending,
        lastError: String? = nil
    ) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.path = path
        self.method = method
        self.body = body
        self.requiresAuth = requiresAuth
        self.attempts = attempts
        self.nextAttemptAt = nextAttemptAt
        self.state = state
        self.lastError = lastError
    }
}

/// Outbox 落盘协议（文件抽象）：纯逻辑只依赖本协议，目录由 App 层注入。
public protocol OutboxStorage: Sendable {
    func load() async -> [OutboxItem]
    func upsert(_ item: OutboxItem) async
    func remove(id: String) async
    func clear() async
}

/// 内存实现（P1 与测试）。actor 保证读写串行。
public actor InMemoryOutboxStorage: OutboxStorage {
    private var items: [OutboxItem] = []

    public init(_ items: [OutboxItem] = []) {
        self.items = items
    }

    public func load() async -> [OutboxItem] { items }

    public func upsert(_ item: OutboxItem) async {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
    }

    public func remove(id: String) async {
        items.removeAll { $0.id == id }
    }

    public func clear() async { items = [] }
}

/// Outbox 的发送依赖（`GatewayClient` 已通过 extension 适配）。
public protocol OutboxSending: Sendable {
    /// idempotencyKey 必须原样进请求体的协议字段（request_id/event_id/idempotency_key），重试不变。
    func send(path: String, method: String, body: Data?, requiresAuth: Bool, idempotencyKey: String) async throws
}

/// 写操作「先试一次、失败后是否入队」的判定（M16b）。
public enum OutboxEnqueueDecision: Equatable, Sendable {
    /// 离线/可重试失败：入队，由 `Outbox` 用**同一幂等键**指数退避重放。
    case enqueue
    /// 不可重试：**不得入队**，错误原样交回调用方/UI（否则会造成无意义的重复提交）。
    case drop(reason: String)
}

/// 入队前的失败分类：与 Android `TravelCompanionCoordinator.dispatchOrQueueTravelEvent` 一致。
///
/// 上游依据（只读参考 `/tmp/companion_android`）：
/// - `core/travel/TravelCompanionCoordinator.kt:487-521`：先在线试一次；失败时
///   **永久性 4xx（401/408/429 除外）不入队**，其余落 `pending_travel_events`；
/// - `core/sync/OfflineOutboxSyncWorker.kt:205-208, :232`：`isPermanentClientFailure` /
///   `RETRYABLE_CLIENT_CODES = {401, 408, 429}`，永久失败在 drain 时直接丢弃。
///
/// iOS 补充两条（比 Android 更严，均来自本仓既有铁律）：
/// - `.endpointUnavailable`（V2-only 端点 404/405）→ 不入队、不重试（docs/04 §3.2 静默降级）；
/// - `.configurationMismatch`（V1 换旧前缀仍 404/405 = baseURL 配错）→ 不入队，必须冒泡到 UI/诊断（docs/01 §5）。
public enum OutboxEnqueuePolicy {
    public static func decide(for error: Error) -> OutboxEnqueueDecision {
        // 非 GatewayError（URLSession 断网/超时等）：按离线可重试入队。
        guard let gatewayError = error as? GatewayError else { return .enqueue }
        if case .configurationMismatch = gatewayError { return .drop(reason: "configurationMismatch") }
        if gatewayError.isEndpointUnavailable { return .drop(reason: "endpointUnavailable") }
        if let status = gatewayError.httpStatus,
           (400..<500).contains(status),
           ![401, 408, 429].contains(status) {
            return .drop(reason: "httpStatus(\(status))")
        }
        return .enqueue
    }
}

/// 一次 drain 的结果（无副作用统计，供诊断/测试）。
public struct OutboxDrainReport: Equatable, Sendable {
    public var sent: Int = 0
    public var retried: Int = 0
    public var unsupported: Int = 0
    public var failed: Int = 0
    public var needsReview: Int = 0
    public var skipped: Int = 0
    /// 已有 drain 在跑（重入保护），本轮未处理任何条目。
    public var busy: Bool = false

    public init() {}
}

/// 离线写队列：指数退避 + 抖动、幂等键稳定、404/405 静默降级、401 刷新后重试一次。
///
/// 调度纪律：`drain()` 只处理「`nextAttemptAt <= now`」的条目，**自身不 sleep**；
/// 时钟与抖动都注入（测试推进虚拟时钟即可，不真等待）。
/// 重试上限 12 次、基础退避 30s（01-architecture §3.3/§4）。
///
/// M14a 持久化：存储实现可换成 `OutboxFileStore`（App 注入目录）。入队即落盘、
/// 成功出队即删除；启动时用 `replayPending()` 按入队顺序重放未完成项；
/// 队列上限默认 200 条，超出按 FIFO 裁剪（最旧先丢）并回调 `log`。
public actor Outbox {
    public static let defaultBaseDelay: TimeInterval = 30
    public static let defaultMaxDelay: TimeInterval = 3600
    public static let defaultMaxAttempts: Int = 12
    /// 队列上限：超过按 FIFO 裁剪，防止离线无限堆积撑爆磁盘/Task。
    public static let defaultMaxItems: Int = 200

    private let storage: any OutboxStorage
    private let sender: any OutboxSending
    private let clock: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private let baseDelay: TimeInterval
    private let maxDelay: TimeInterval
    private let maxAttempts: Int
    private let maxItems: Int
    private let log: (@Sendable (String) -> Void)?
    private let refreshAuth: (@Sendable () async throws -> Void)?
    /// drain 重入保护：前台 + BGTask 并发调用不会重复发送同一条。
    private var draining = false

    /// - Parameters:
    ///   - clock: 可注入时钟（默认 `Date()`）。
    ///   - jitter: 返回 0..<1 的随机数（默认系统随机）；±25% 抖动由它决定，测试传常量。
    ///   - maxItems: 队列上限（默认 200），0 表示不限制；超限按 FIFO 从最旧开始裁剪。
    ///   - log: 诊断日志回调（裁剪/去重等事件；不含令牌/正文，R7）；默认 nil。
    ///   - refreshAuth: 401 时触发协调器刷新；nil 表示无法刷新（401 直接置 failed）。
    public init(
        storage: any OutboxStorage = InMemoryOutboxStorage(),
        sender: any OutboxSending,
        clock: @escaping @Sendable () -> Date = { Date() },
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        baseDelay: TimeInterval = Outbox.defaultBaseDelay,
        maxDelay: TimeInterval = Outbox.defaultMaxDelay,
        maxAttempts: Int = Outbox.defaultMaxAttempts,
        maxItems: Int = Outbox.defaultMaxItems,
        log: (@Sendable (String) -> Void)? = nil,
        refreshAuth: (@Sendable () async throws -> Void)? = nil
    ) {
        self.storage = storage
        self.sender = sender
        self.clock = clock
        self.jitter = jitter
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.maxAttempts = maxAttempts
        self.maxItems = maxItems
        self.log = log
        self.refreshAuth = refreshAuth
    }

    /// 入队：幂等键只在此处生成一次（调用方可传确定性键），`nextAttemptAt = now`。
    ///
    /// 幂等去重：同一 `idempotencyKey` 已在队列（含重启前落盘）时**不再追加**，直接返回已有条目并记日志。
    /// 入队即落盘（存储在 upsert 时原子写文件）。
    @discardableResult
    public func enqueue(
        path: String,
        method: String = "POST",
        body: Data? = nil,
        idempotencyKey: String = UUID().uuidString,
        requiresAuth: Bool = true
    ) async -> OutboxItem {
        if let duplicate = await storage.load().first(where: { $0.idempotencyKey == idempotencyKey }) {
            log?("outbox.deduped key=\(idempotencyKey)")
            return duplicate
        }
        let item = OutboxItem(
            idempotencyKey: idempotencyKey,
            path: path,
            method: method,
            body: body,
            requiresAuth: requiresAuth,
            attempts: 0,
            nextAttemptAt: clock()
        )
        await storage.upsert(item)
        await trimOverflowIfNeeded()
        return item
    }

    public func items() async -> [OutboxItem] {
        await storage.load()
    }

    /// 启动时重放：从存储读回未完成项（顺序 = 入队顺序），再跑一轮 `drain()`。
    ///
    /// 已到期的 pending 条目按队列顺序发送；未到期的保持退避计时（`skipped`）。
    @discardableResult
    public func replayPending() async -> OutboxDrainReport {
        await trimOverflowIfNeeded()
        return await drain()
    }

    /// 清掉终态条目（`.unsupported`/`.failed`），等价「丢弃」。
    public func removeFinished() async {
        for item in await storage.load() where item.state != .pending {
            await storage.remove(id: item.id)
        }
    }

    /// 丢弃指定路径的**未发送**（`.pending`）条目，返回丢弃条数。
    ///
    /// 用途：健康数据投递开关关闭时清空已入队的健康快照——关掉后不得再把旧快照发出去
    /// （docs/12 §2.1「默认开关」；docs/13）。只删 `.pending`，不动终态条目。
    @discardableResult
    public func discardPending(path: String) async -> Int {
        let targets = await storage.load().filter { $0.path == path && $0.state == .pending }
        for item in targets {
            await storage.remove(id: item.id)
        }
        return targets.count
    }

    /// 处理一轮到期条目。顺序执行（单队列），不 sleep；返回本轮统计。
    /// 重入保护：已有 drain 在跑时立即返回 busy 报告（前台 + BGTask 并发不会重复发送）。
    @discardableResult
    public func drain() async -> OutboxDrainReport {
        guard !draining else {
            var busy = OutboxDrainReport()
            busy.busy = true
            return busy
        }
        draining = true
        defer { draining = false }
        await trimOverflowIfNeeded()
        let now = clock()
        var report = OutboxDrainReport()
        for var item in await storage.load() {
            guard item.state == .pending else { continue }
            guard item.nextAttemptAt <= now else {
                report.skipped += 1
                continue
            }
            item.attempts += 1
            switch await sendWithOutcome(item) {
            case .sent:
                await storage.remove(id: item.id)
                report.sent += 1
            case .unsupported:
                item.state = .unsupported
                item.lastError = "endpointUnavailable"
                await storage.upsert(item)
                report.unsupported += 1
            case .needsReview(let code):
                item.state = .needsReview
                item.lastError = "uncertain(\(code ?? "nil"))"
                await storage.upsert(item)
                report.needsReview += 1
            case .configurationMismatch(let path):
                item.state = .failed
                item.lastError = "configurationMismatch(\(path))"
                await storage.upsert(item)
                report.failed += 1
            case .retryable:
                await scheduleRetryOrFail(&item, now: now, report: &report)
            case .failed(let reason):
                item.state = .failed
                item.lastError = reason
                await storage.upsert(item)
                report.failed += 1
            }
        }
        return report
    }

    /// 超过上限时按 FIFO 删最旧条目（数组顺序即入队顺序）。
    private func trimOverflowIfNeeded() async {
        guard maxItems > 0 else { return }
        let all = await storage.load()
        guard all.count > maxItems else { return }
        let overflow = all.count - maxItems
        for victim in all.prefix(overflow) {
            await storage.remove(id: victim.id)
        }
        log?("outbox.trimmed overflow=\(overflow) cap=\(maxItems)")
    }

    private enum SendResult {
        case success
        case endpointUnavailable
        case uncertain(String?)
        case configurationMismatch(String)
        case retryable
        case unauthorized
        case failed(String)
    }

    private enum SendOutcome {
        case sent
        case unsupported
        case needsReview(String?)
        case configurationMismatch(String)
        case retryable
        case failed(String)
    }

    /// 一次发送 + 分类；401 时先单飞刷新，再用**同一幂等键**重试一次（04-protocol §2.2/§6）。
    private func sendWithOutcome(_ item: OutboxItem) async -> SendOutcome {
        switch await performOnce(item) {
        case .success: return .sent
        case .endpointUnavailable: return .unsupported
        // 真实 uncertain（ok:false + 409）必须原样重试同一 request_id，不是「待核对」终态（docs/12 §6）。
        case .uncertain: return .retryable
        case .configurationMismatch(let path): return .configurationMismatch(path)
        case .retryable: return .retryable
        case .failed(let reason): return .failed(reason)
        case .unauthorized:
            guard let refreshAuth else { return .failed("unauthorized") }
            do { try await refreshAuth() } catch { return .failed("unauthorized") }
            switch await performOnce(item) {
            case .success: return .sent
            case .endpointUnavailable: return .unsupported
            case .uncertain: return .retryable
            case .configurationMismatch(let path): return .configurationMismatch(path)
            case .retryable: return .retryable
            case .unauthorized, .failed: return .failed("unauthorized")
            }
        }
    }

    private func performOnce(_ item: OutboxItem) async -> SendResult {
        do {
            try await sender.send(
                path: item.path,
                method: item.method,
                body: item.body,
                requiresAuth: item.requiresAuth,
                idempotencyKey: item.idempotencyKey
            )
            return .success
        } catch let error as GatewayError {
            if case .configurationMismatch(let path) = error { return .configurationMismatch(path) }
            if error.isEndpointUnavailable { return .endpointUnavailable }
            if case .uncertain(let failure) = error { return .uncertain(failure.code) }
            if error.httpStatus == 401 { return .unauthorized }
            if error.isRetryable { return .retryable }
            return .failed("httpStatus(\(error.httpStatus ?? 0))")
        } catch {
            // 非 GatewayError：按网络类可重试处理，保留同一条目与幂等键。
            return .retryable
        }
    }

    private func scheduleRetryOrFail(_ item: inout OutboxItem, now: Date, report: inout OutboxDrainReport) async {
        if item.attempts >= maxAttempts {
            item.state = .failed
            item.lastError = "maxAttempts(\(maxAttempts))"
            await storage.upsert(item)
            report.failed += 1
            return
        }
        item.nextAttemptAt = now.addingTimeInterval(backoffDelay(attempts: item.attempts))
        item.lastError = "retryable"
        await storage.upsert(item)
        report.retried += 1
    }

    /// 指数退避 + ±25% 抖动：30s × 2^(attempts-1)，上限 `maxDelay`。
    private func backoffDelay(attempts: Int) -> TimeInterval {
        let exponent = max(0, attempts - 1)
        let raw = min(maxDelay, baseDelay * pow(2, Double(exponent)))
        let factor = 1.0 + (jitter() * 2.0 - 1.0) * 0.25
        return max(0, raw * factor)
    }
}
