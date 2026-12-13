import Foundation
import UserNotifications
import UIKit
import CompanionKit

/// 通知系统适配协议：App 层唯一与 `UNUserNotificationCenter` / `UIApplication` 耦合的点。
///
/// 协议注入的目的：让 `NotificationModel`（开关、权限决策、事件桥）在无系统通知中心时可测；
/// 系统实现是 `UserNotificationCenterScheduler`（普通本地通知，**不是** Live Activity）。
@MainActor
protocol CompanionNotificationScheduling: AnyObject {
    func currentPermission() async -> CompanionNotificationPermission
    func requestAuthorization() async -> CompanionNotificationPermission
    /// 按 `plan.key` 作为系统通知 identifier 投递：同 key 自动替换旧通知
    /// （对齐 Android 固定 id 的 `notify(id, ...)` 覆盖语义，`LiveUpdateNotificationManager.kt:355`）。
    @discardableResult
    func schedule(_ plan: CompanionNotificationPlan) async -> Bool
    func cancelPending(keys: [String])
    /// 撤销**已投递**通知（对齐 Android `cancelLiveUpdate` 把常驻胶囊从通知栏移除）。
    func removeDelivered(keys: [String])
    func openSystemSettings()
}

/// `UNUserNotificationCenter` 适配器：普通本地通知（`UNTimeIntervalNotificationTrigger`）。
///
/// 降级口径（D7）：Android 16 Live Update 提升通知在 iOS 的等价形态是 Live Activity/灵动岛，
/// 属 docs/06 §3 押后项，这里一律不实现；Android 3 条 channel 在 iOS 侧只保留逻辑开关与文案粒度。
@MainActor
final class UserNotificationCenterScheduler: CompanionNotificationScheduling {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func currentPermission() async -> CompanionNotificationPermission {
        let settings = await center.notificationSettings()
        return Self.map(settings.authorizationStatus)
    }

    func requestAuthorization() async -> CompanionNotificationPermission {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await currentPermission()
    }

    @discardableResult
    func schedule(_ plan: CompanionNotificationPlan) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = .default
        // 深链目标写 userInfo：Android 侧同语义的 `live_update_tag` 只写不读
        // （`LiveUpdateNotificationManager.kt:367`），因此这里也只携带、不伪造跳转实现。
        if let target = plan.target {
            content.userInfo[CompanionNotificationTarget.userInfoKey] = target.rawValue
        }
        // UNTimeIntervalNotificationTrigger 要求 timeInterval > 0；纯逻辑层已裁剪，这里再兜一层。
        let interval = max(plan.delaySeconds, 1)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: plan.key, content: content, trigger: trigger)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    func cancelPending(keys: [String]) {
        guard !keys.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: keys)
    }

    func removeDelivered(keys: [String]) {
        guard !keys.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: keys)
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// `UNAuthorizationStatus` → 纯值权限态（`ephemeral` 归入临时授权）。
    static func map(_ status: UNAuthorizationStatus) -> CompanionNotificationPermission {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized:
            return .authorized
        case .provisional, .ephemeral:
            return .provisional
        @unknown default:
            return .notDetermined
        }
    }
}

/// 通知点击路由 delegate（M43）：全 App 唯一实现 `UNUserNotificationCenterDelegate`。
///
/// 发出侧语义不变（M13a 起只写 userInfo）；这里只补读取方：把 `CompanionNotificationTarget`
/// 解析成纯值（`CompanionNotificationTap`）后回主线程交给 `AppRouter`。解析在非隔离上下文完成，
/// 跨线程只传 Sendable 纯值；未识别目标不崩溃，交给路由层给中文提示。
final class CompanionNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CompanionNotificationDelegate()
    /// 主线程回调；RootView 在启动引导后挂接 AppRouter。
    @MainActor var onTap: (@MainActor (CompanionNotificationTap.Outcome) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let outcome = CompanionNotificationTap.parse(
            userInfo: response.notification.request.content.userInfo)
        Task { @MainActor in
            CompanionNotificationDelegate.shared.onTap?(outcome)
        }
        completionHandler()
    }

    /// 前台展示（iOS 14+）：App 在前台时系统默认**不**展示通知，这里显式要求
    /// banner + 通知中心列表 + 声音，让前台也能看到本地通知。
    ///
    /// 既有策略复核：全仓没有「前台不打扰 / 安静时段」开关（`CompanionNotificationPolicy`
    /// 只决定是否调度，不区分前后台），因此这里按用户可见性返回全部展示项，不无条件吞掉。
    /// 不新增权限、不改 Info.plist / entitlements。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}
