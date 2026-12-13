import Foundation
import Observation
import CompanionKit

/// 本地通知状态机（M13-②）：权限态 + 用户开关 + 纯逻辑队列 → 调度。
///
/// 上游：Android `LiveUpdateNotificationManager.kt`（`:283 ensureChannels` / `:355` 投递 /
/// `:331 showSegmentedLiveUpdate` / `:65 LiveUpdateProgressPlanner`）；开关对应
/// `PrivacySettings.kt:279 liveUpdatesEnabled`（默认 true）。
/// **不实现**：Android 16 Live Update 提升通知（iOS 等价形态 = Live Activity，D7 押后）、
/// 任何后台常驻/Doze 心跳/零点翻转（D7 裁定删除）。
@MainActor
@Observable
final class NotificationModel {
    /// 用户开关；与 Android `PrivacySettings.kt:279` 一致默认开启。
    /// 默认开启不等于会投递：权限未授予时 `CompanionNotificationPolicy` 会拒绝调度并提示授权。
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey) }
    }

    private(set) var permission: CompanionNotificationPermission = .notDetermined
    private(set) var lastMessage: String?
    private(set) var isRequestingPermission = false

    private let scheduler: any CompanionNotificationScheduling
    private let defaults: UserDefaults
    private let policy: CompanionNotificationPolicy
    private var queue: CompanionNotificationQueue  // 队列只用于去重/容量观察，系统侧同 key 自动替换
    /// 业务事件去重/节流（M16a）：同 key 最小间隔 + 同内容窗口去重，规则在包里可单测。
    private var throttle = CompanionNotificationThrottle.standard

    /// 自检通知 key（对应 Android `feature/settings/LocalNotificationLabSheet.kt` 本地通知调试页的目的）。
    static let selfTestKey = "selftest"
    static let enabledKey = "companion.notifications.enabled"

    private var lastPhase: HomeModel.Phase = .idle

    init(
        scheduler: (any CompanionNotificationScheduling)? = nil,
        defaults: UserDefaults = .standard,
        policy: CompanionNotificationPolicy = .standard
    ) {
        self.scheduler = scheduler ?? UserNotificationCenterScheduler()
        self.defaults = defaults
        self.policy = policy
        self.queue = CompanionNotificationQueue()
        self.enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        // 注册为 App 级业务事件接收方：CallModel 等只发事件，不直接碰通知中心。
        CompanionNotificationHub.sink = self
    }

    /// 读取当前授权态（进入通知分区时调用）。
    func refreshPermission() async {
        permission = await scheduler.currentPermission()
    }

    /// 授权申请：拒绝后 UI 提供「前往系统设置」出口。
    func requestAuthorization() async {
        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        defer { isRequestingPermission = false }
        permission = await scheduler.requestAuthorization()
        lastMessage = permission.allowsScheduling
            ? "通知权限已授予"
            : "未获得通知权限；可前往系统设置手动开启"
    }

    func openSystemSettings() {
        scheduler.openSystemSettings()
    }

    /// 本地通知自检：排一条 5 秒后的通知（不依赖任何业务事件）。
    func scheduleSelfTest() async {
        await schedule(
            content: CompanionNotificationContent(
                key: Self.selfTestKey,
                title: "陪伴空间",
                body: "本地通知自检：看到这条说明通知通道已打通。"
            ),
            delaySeconds: 5
        )
    }

    /// 事件桥：只接当前 App **真实存在**的状态变化——首页 `/status` 连接状态（`HomeModel.Phase`）。
    ///
    /// Android 的业务触发点（通话 `CallViewModel.kt:147`、一起看 `WatchTogetherViewModel.kt:258`、
    /// 旅行 `TravelCompanionCoordinator.kt:758`）位于既有 M10/M11 实现内部，本轮写域不允许修改那些文件，
    /// 因此**未接**（不伪造事件）。这里挂接的是可观察的真实状态机，仅作通知通道的事件演示。
    /// 网关连接态仅在界面内柔和展示，不再触发系统通知（避免网络切换频繁打扰用户）。
    func observeHomePhase(_ phase: HomeModel.Phase) async {
        lastPhase = phase
        cancel(keys: [
            CompanionNotificationEventMapper.gatewayReconnectedKey,
            CompanionNotificationEventMapper.gatewayDisconnectedKey,
        ])
    }

    /// 业务事件入口：经 `companionshipDirective` 自动屏蔽网关上下线噪音，仅投递陪伴体验关键信息。
    func post(_ event: CompanionNotificationEvent) async {
        guard let directive = CompanionNotificationEventMapper.companionshipDirective(for: event) else {
            return
        }
        switch directive {
        case .deliver(let content, let delaySeconds):
            await schedule(content: content, delaySeconds: delaySeconds)
        case .cancel(let keys):
            cancel(keys: keys)
        }
    }

    /// 撤销待投递 + 已投递通知（对齐 Android `cancelLiveUpdate` 从通知栏移除胶囊，
    /// `LiveUpdateNotificationManager.kt:519-524`）。
    func cancel(keys: [String]) {
        guard !keys.isEmpty else { return }
        for key in keys { queue.remove(key: key) }
        scheduler.cancelPending(keys: keys)
        scheduler.removeDelivered(keys: keys)
    }

    private static func isConnected(_ phase: HomeModel.Phase) -> Bool {
        if case .loaded = phase { return true }
        return false
    }

    private func schedule(content: CompanionNotificationContent, delaySeconds: TimeInterval) async {
        if permission == .notDetermined {
            await refreshPermission()
        }
        // UGC 治理（Guideline 1.2）过滤点：本机屏蔽该陪伴对象后抑制其本地通知。
        // 本机只有一个陪伴对象（配对网关），屏蔽名单非空即视作该对象被屏蔽；不是服务端封禁。
        if ModerationStore.shared.isCompanionBlocked {
            lastMessage = "已屏蔽该用户：本机抑制其本地通知"
            return
        }
        let decision = policy.decide(
            enabled: enabled,
            permission: permission,
            content: content,
            delaySeconds: delaySeconds
        )
        switch decision {
        case .schedule(let plan):
            // M16a 去重/节流：先过纯逻辑闸门；被抑制则不入队、不碰系统通知中心。
            let now = Date().timeIntervalSince1970
            let fingerprint = plan.title + "|" + plan.body
            guard throttle.admit(key: plan.key, fingerprint: fingerprint, now: now) else {
                lastMessage = "同类通知已去重（" + plan.key + "）"
                return
            }
            queue.enqueue(plan)
            let added = await scheduler.schedule(plan)
            lastMessage = added
                ? "已排入本地通知（\(Int(plan.delaySeconds)) 秒后）"
                : "通知调度失败（系统拒绝）"
        case .reject(let reason):
            lastMessage = Self.message(for: reason)
        }
    }

    private static func message(for reason: CompanionNotificationRejection) -> String {
        switch reason {
        case .notificationsDisabled:
            return "本地通知开关已关闭"
        case .permissionNotDetermined:
            return "通知权限尚未申请；点「申请通知权限」后才会投递"
        case .permissionDenied:
            return "通知权限已被拒绝；可前往系统设置开启"
        case .emptyKey, .emptyTitle:
            return "通知内容为空，未调度"
        }
    }
}

/// App 级业务事件入口（M16a）。
///
/// 业务模型（`CallModel` 等）只依赖本入口发事件，不直接持有 `NotificationModel`；
/// 由 App 启动时创建的 `NotificationModel`（HomeView 根视图）在 init 中注册为 sink。
/// 没有存活实例时事件静默丢弃（不崩、不弹窗）——与 Android `hasNotificationPermission()`
/// 提前 return 的降级口径一致（`LiveUpdateNotificationManager.kt:350、556-560`）。
@MainActor
enum CompanionNotificationHub {
    static weak var sink: NotificationModel?

    static func post(_ event: CompanionNotificationEvent) {
        guard let sink else { return }
        Task { await sink.post(event) }
    }

    static func cancel(keys: [String]) {
        sink?.cancel(keys: keys)
    }
}
