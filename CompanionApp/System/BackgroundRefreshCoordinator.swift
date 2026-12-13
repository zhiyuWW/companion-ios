import BackgroundTasks
import CoreLocation
import Foundation
import Observation
import UIKit
import WidgetKit
import CompanionKit

/// iOS 后台 App 刷新协调器（BGAppRefreshTask，ADR-0004 §10）。
///
/// 等效替代 Android 常驻后台服务：
/// 1. 启动时向系统注册 `com.companion.space.refresh`（须在 `Info.plist` `BGTaskSchedulerPermittedIdentifiers` 声明）；
/// 2. App 进入后台时提交下一次最早 30 分钟后的 `BGAppRefreshTaskRequest`；
/// 3. 被系统唤醒后在短窗口内依次刷新网关 `/status`、排空离线 Outbox、触发健康快照上报与小组件时间线刷新，
///    并妥善响应 `expirationHandler`。
@MainActor
@Observable
final class BackgroundRefreshCoordinator {
    static let shared = BackgroundRefreshCoordinator()
    private static let lastRunKey = "companion.bgRefresh.lastRunAt"
    private static let lastResultKey = "companion.bgRefresh.lastResult"

    private(set) var lastRunAt: Date?
    private(set) var lastResultSummary: String = "尚未由系统触发后台刷新"
    private(set) var systemStatus: BackgroundRefreshPolicy.SystemStatus = .available
    private(set) var lowPowerModeEnabled: Bool = false
    private(set) var hasAlwaysLocation: Bool = false
    private var registered = false

    private init() {
        let ts = UserDefaults.standard.double(forKey: Self.lastRunKey)
        if ts > 0 { lastRunAt = Date(timeIntervalSince1970: ts) }
        if let summary = UserDefaults.standard.string(forKey: Self.lastResultKey), !summary.isEmpty {
            lastResultSummary = summary
        }
        refreshSystemChecklist()
    }

    /// 在 App 启动阶段注册 BGAppRefreshTask（重复调用幂等）。
    func register() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundRefreshPolicy.refreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await BackgroundRefreshCoordinator.shared.handle(task: refreshTask)
            }
        }
    }

    /// 提交下一次系统后台刷新请求（进入后台或用户手动点击「立即排程」时调用）。
    @discardableResult
    func scheduleNextRefresh() -> Bool {
        let request = BGAppRefreshTaskRequest(identifier: BackgroundRefreshPolicy.refreshTaskIdentifier)
        let hour = Calendar.current.component(.hour, from: Date())
        let interval = BackgroundRefreshPolicy.recommendedIntervalSeconds(
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            localHour: hour
        )
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            return false
        }
    }

    /// 刷新页面展示的系统状态（后台 App 刷新开关 / 低电量模式 / 始终定位授权）。
    func refreshSystemChecklist() {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: systemStatus = .available
        case .denied: systemStatus = .denied
        case .restricted: systemStatus = .restricted
        @unknown default: systemStatus = .denied
        }
        lowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        let locStatus = CLLocationManager().authorizationStatus
        hasAlwaysLocation = (locStatus == .authorizedAlways)
    }

    var checklistItems: [BackgroundRefreshPolicy.ChecklistItem] {
        BackgroundRefreshPolicy.checklist(
            systemStatus: systemStatus,
            lowPowerModeEnabled: lowPowerModeEnabled,
            hasAlwaysLocation: hasAlwaysLocation
        )
    }

    private func handle(task: BGAppRefreshTask) async {
        _ = scheduleNextRefresh()
        let work = Task { @MainActor in
            await self.performBackgroundSync()
        }
        task.expirationHandler = {
            work.cancel()
        }
        let ok = await work.value
        task.setTaskCompleted(success: ok)
    }

    private func performBackgroundSync() async -> Bool {
        let tokenStore = KeychainTokenStore()
        let tokens = await tokenStore.read()
        guard let access = tokens.accessToken, !access.isEmpty else {
            recordRun(summary: "未配对，跳过后台同步")
            return true
        }
        let config = GatewayConfig()
        let baseURL = config.baseURL
        let client = GatewayClient(
            baseURL: baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await tokenStore.read().accessToken }
        )
        var notes: [String] = []
        if let status = try? await client.status() {
            await AppCapabilities.coordinator.ingest(status: status, for: baseURL.absoluteString)
            if let paired = status.paired {
                WidgetSharedStore.publishPairedState(paired: paired, deviceName: status.device?.deviceName)
            }
            notes.append("状态已刷新")
        }
        let outbox = AppOutbox.makeOutbox(sender: client)
        let report = await outbox.replayPending()
        if report.sent > 0 {
            notes.append("队列已送达 \(report.sent) 条")
        }
        // 低电量模式下若 25 分钟内刚同步过，跳过重复网络请求以省电。
        let now = Date()
        if !ProcessInfo.processInfo.isLowPowerModeEnabled
            || !BackgroundRefreshPolicy.isSyncFresh(lastSyncedAt: lastRunAt, now: now) {
            await HealthUploadService.shared.syncOnForeground()
            LocationShareController.shared.requestBoundedBackgroundFixIfStale()
            await LifeSignalsController.shared.syncIfNeeded(config: config, tokenStore: tokenStore)
        }
        WidgetCenter.shared.reloadAllTimelines()
        recordRun(summary: notes.isEmpty ? "后台唤醒完成（当前无待发送项）" : notes.joined(separator: " · "))
        return true
    }

    private func recordRun(summary: String) {
        let now = Date()
        lastRunAt = now
        lastResultSummary = summary
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastRunKey)
        UserDefaults.standard.set(summary, forKey: Self.lastResultKey)
    }
}