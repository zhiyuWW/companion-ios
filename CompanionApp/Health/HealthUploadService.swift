import Foundation
import Observation
import UIKit
import CompanionKit

/// 健康上报的 App 层**唯一入口**（M23b/M34 接线）。
///
/// 触发（如实登记，不发明上游没有的 UI 按钮）：
/// - 上游是 WorkManager 30 分钟周期（`HealthTelemetryWorker.kt:43-62`：PeriodicWorkRequestBuilder
///   30 分钟、NetworkType.NOT_REQUIRED、ExistingPeriodicWorkPolicy.KEEP，指数退避 1 分钟），
///   入口在 `HealthTelemetryRepositoryImpl.kt:75-88`（开关变化时排程）与 `BootRecoveryReceiver.kt:54`
///   （开机恢复）；前台还有手动/页面触发（`MainActivity.kt:230`、`HomeViewModel.kt:370/407/620`、
///   `SettingsViewModel.kt:689`）。
/// - iOS **降级**：本批 Info.plist 冻结，无法声明 `BGTaskSchedulerPermittedIdentifiers`，
///   因此不做 30 分钟后台周期；改为「App 前台 + 30 分钟节流」——前台触发本身有上游证据
///   （MainActivity/HomeViewModel），节流周期对齐上游 30 分钟。退后台不联网、不建后台任务。
///
/// 口径（docs/13 §3、§8；**硬性**）：端点 `/health/snapshot` 在 7.5.7 不存在（404/405），
/// 只有探测为 available 才入 Outbox；否则只在文件里留存待发快照，文案只能说
/// 「本机已采集 / 端点未开通」，**不得**说「健康已同步到服务端」。
@MainActor
@Observable
final class HealthUploadService {

    static let shared = HealthUploadService()

    /// 与上游 30 分钟周期对齐的最短间隔（前台节流）。
    static let minimumInterval: TimeInterval = 30 * 60

    enum Status: Equatable {
        case idle
        /// App 内开关已关闭：不读 HealthKit、不探测端点、不入队（docs/12 §2.1）。
        case disabled
        case awaitingPairing
        case nothingToUpload
        case heldLocallyOnly
        case retryLater
        case enqueued
        case delivered(batches: Int)

        var text: String {
            switch self {
            case .idle:
                return "上报：尚未尝试（默认开启，前台按 30 分钟节流尝试投递）"
            case .disabled:
                return "上报：已关闭健康数据投递（只在本机读取并展示，不发送到网关）"
            case .awaitingPairing:
                return "上报：未配对，健康数据仅留在本机"
            case .nothingToUpload:
                return "上报：本机暂无可用健康数据可上报"
            case .heldLocallyOnly:
                return "上报：服务端未开通健康快照端点，数据仅留在本机"
            case .retryLater:
                return "上报：网关暂不可达，数据仅留在本机，稍后重试"
            case .enqueued:
                return "上报：已交给本地发送队列（等待发送，不代表服务端已收到）"
            case .delivered(let batches):
                return "上报：最近一次已送达网关（\(batches) 批，幂等按天归档）"
            }
        }
    }

    private(set) var status: Status = .idle
    private(set) var lastRunAt: Date?
    private(set) var isRunning = false

    private let store: HealthSnapshotFileStore
    private let reader: HealthKitReader
    private let tokenStore: KeychainTokenStore
    private let settingsStore: SettingsStore
    private var activated = false

    init(
        store: HealthSnapshotFileStore = HealthSnapshotFileStore(directoryURL: HealthUploadStorage.directory),
        reader: HealthKitReader = .shared,
        tokenStore: KeychainTokenStore = KeychainTokenStore(),
        settingsStore: SettingsStore = SettingsStore()
    ) {
        self.store = store
        self.reader = reader
        self.tokenStore = tokenStore
        self.settingsStore = settingsStore
    }

    /// App 层装配点调用一次：注册前台通知 + 立即尝试一次。重复调用无副作用。
    func activate() {
        guard !activated else { return }
        activated = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.syncOnForeground()
            }
        }
        Task { await syncOnForeground() }
    }

    /// 前台触发：30 分钟节流 → 读 HealthKit → 探测端点 → 可用才入 Outbox，否则本机留存。
    func syncOnForeground() async {
        guard !isRunning else { return }
        // App 内开关（默认开，口径向安卓看齐）：关闭 = 不读 HealthKit、不探测端点、不入队。
        guard HealthUploadPolicy.shouldSync(isEnabled: settingsStore.load().healthUploadEnabled) else {
            status = .disabled
            return
        }
        let now = Date()
        if let lastAttempt = await store.lastAttemptAt(),
           now.timeIntervalSince(lastAttempt) < Self.minimumInterval {
            return
        }
        guard let baseURL = Self.configuredBaseURL() else {
            status = .awaitingPairing
            return
        }
        let tokens = await tokenStore.read()
        guard !(tokens.accessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            status = .awaitingPairing
            return
        }

        isRunning = true
        defer { isRunning = false }
        await store.recordAttempt(at: now)

        let tokenStore = self.tokenStore
        let client = GatewayClient(baseURL: baseURL, tokenProvider: {
            await tokenStore.read().accessToken
        })
        let outbox = AppOutbox.makeOutbox(sender: client)
        let coordinator = HealthUploadCoordinator(
            // M37：探针接入 App 唯一能力位缓存（按 serverURL 隔离；404 只探一次、不重复打）。
            probe: HealthEndpointProbe(
                client: client,
                serverURL: baseURL.absoluteString,
                capabilityCache: AppCapabilities.cache
            ),
            enqueuer: outbox,
            store: store
        )

        let read = await reader.readSnapshot()
        guard read.availability == .available, !read.days.isEmpty else {
            status = .nothingToUpload
            lastRunAt = now
            return
        }

        let outcome = await coordinator.upload(read.days)
        switch outcome {
        case .enqueued:
            // 端点可用：顺手把之前本地留存的待发快照也交出去（同 request_id 幂等），并立即触发一次 Outbox 排空。
            _ = await coordinator.flushPendingSnapshots()
            let report = await outbox.replayPending()
            if report.sent > 0 {
                status = .delivered(batches: report.sent)
            } else {
                status = .enqueued
            }
        case .heldLocallyOnly:
            status = .heldLocallyOnly
        case .retryLater:
            status = .retryLater
        case .nothingToUpload:
            status = .nothingToUpload
        case .disabled:
            // 理论上到不了这里（入口已按开关拦截）；保留分支保证穷尽，并如实落状态。
            status = .disabled
        }
        lastRunAt = Date()
    }

    /// 设置页开关变更（@MainActor）：关闭时清空两处待发健康数据，不留悬空状态；
    /// 打开时恢复原有路径（下一次前台触发仍按 30 分钟节流 + 端点探测）。
    func setEnabled(_ enabled: Bool) async {
        guard !enabled else {
            status = .idle
            await syncOnForeground()
            return
        }
        status = .disabled
        guard HealthUploadPolicy.shouldDiscardPending(isEnabled: enabled) else { return }
        await store.removeAll()
        // 已入 Outbox 但未发送的健康快照也要丢弃（否则关掉开关后仍可能被 replay 发出去）。
        let outbox = Outbox(
            storage: OutboxFileStore(directoryURL: AppOutbox.storageDirectory),
            sender: HealthDiscardingOutboxSender()
        )
        _ = await outbox.discardPending(path: Endpoints.healthSnapshot.path)
    }

    /// 只用于清空队列条目：`Outbox.discardPending(path:)` 不会调用发送方法。
    /// 单独定义避免为了「清队列」而伪造网关地址/令牌。
    private struct HealthDiscardingOutboxSender: OutboxSending {
        func send(
            path: String,
            method: String,
            body: Data?,
            requiresAuth: Bool,
            idempotencyKey: String
        ) async throws {
            throw HealthDiscardingOutboxSenderError.notConfigured
        }
    }

    private enum HealthDiscardingOutboxSenderError: Error {
        case notConfigured
    }

    private static func configuredBaseURL() -> URL? {
        let prefetched = GatewayConfig.prefetch()
        if prefetched.preferRemoteRoute,
           case .valid(let remote) = RemoteEndpointPolicy.validateRemoteBaseURL(prefetched.remoteBaseURLString) {
            return remote
        }
        if !prefetched.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let lan = GatewayConfig.normalizeBaseURL(prefetched.baseURLString) {
            return lan
        }
        if case .valid(let remote) = RemoteEndpointPolicy.validateRemoteBaseURL(prefetched.remoteBaseURLString) {
            return remote
        }
        return nil
    }
}
