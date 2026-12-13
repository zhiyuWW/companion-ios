import Foundation

/// iOS 后台 App 刷新（`BGAppRefreshTask`）纯逻辑策略与状态映射（R4：纯 Foundation，零 UIKit/BackgroundTasks 导入）。
///
/// 等效替代 Android 的后台常驻引导（`SettingsScreen.kt:1260 BackgroundKeepAliveCard`）：
/// - 如实说明 iOS 由系统统一调度后台刷新，而非第三方常驻进程；
/// - 给出用户可操作的检查项（后台 App 刷新开关、低电量模式、位置「始终」授权）。
public enum BackgroundRefreshPolicy {
    /// 在 `Info.plist` `BGTaskSchedulerPermittedIdentifiers` 中注册的唯一任务 ID。
    public static let refreshTaskIdentifier = "com.companion.space.refresh"
    /// 推荐最早调度间隔（15 分钟，日间兼顾位置新鲜度与低能耗；系统按电量智能合并）。
    public static let minimumIntervalSeconds: TimeInterval = 15 * 60

    /// 与 `UIBackgroundRefreshStatus` 一一对应的平台无关状态枚举。
    public enum SystemStatus: String, Equatable, Sendable {
        case available
        case denied
        case restricted
    }

    public struct ChecklistItem: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let passed: Bool
        public let summary: String
        public let actionHint: String

        public init(id: String, title: String, passed: Bool, summary: String, actionHint: String) {
            self.id = id
            self.title = title
            self.passed = passed
            self.summary = summary
            self.actionHint = actionHint
        }
    }

    /// 系统「后台 App 刷新」状态的中文摘要。
    public static func statusTitle(for status: SystemStatus) -> String {
        switch status {
        case .available: return "系统后台刷新已开启"
        case .denied: return "系统后台刷新已关闭"
        case .restricted: return "受系统限制（屏幕使用时间或设备管理）"
        }
    }

    /// 根据当前系统态组装 iOS 后台刷新检查清单。
    public static func checklist(
        systemStatus: SystemStatus,
        lowPowerModeEnabled: Bool,
        hasAlwaysLocation: Bool
    ) -> [ChecklistItem] {
        [
            ChecklistItem(
                id: "bg.refresh",
                title: "系统「后台 App 刷新」",
                passed: systemStatus == .available,
                summary: statusTitle(for: systemStatus),
                actionHint: systemStatus == .available
                    ? "系统将按使用习惯在后台唤醒，同步健康快照、重放离线队列并更新小组件。"
                    : "请前往系统「设置 › 通用 › 后台 App 刷新」为「陪伴」开启权限。"
            ),
            ChecklistItem(
                id: "bg.lowpower",
                title: "低电量模式",
                passed: !lowPowerModeEnabled,
                summary: lowPowerModeEnabled ? "当前已开启低电量模式（系统会暂停后台刷新）" : "未开启，后台调度正常",
                actionHint: lowPowerModeEnabled
                    ? "关闭低电量模式后，iOS 会自动恢复后台刷新调度。"
                    : "电量充足时系统会自动按间隔触发后台刷新。"
            ),
            ChecklistItem(
                id: "bg.location",
                title: "后台位置共享权限（可选）",
                passed: hasAlwaysLocation,
                summary: hasAlwaysLocation ? "已授予「始终」定位权限" : "当前未授予「始终」定位权限",
                actionHint: hasAlwaysLocation
                    ? "开启位置共享后，退到后台也可持续更新彼此距离。"
                    : "如需后台位置共享，可在「设置 › 位置与共享」中开启并授予「始终」权限。"
            ),
        ]
    }

    /// 按低电量模式与本地小时数动态计算下一次后台刷新最早间隔（低能耗优先）：
    /// - 低电量模式：120 分钟；
    /// - 夜间（23:00–07:00）：90 分钟；
    /// - 日间常规：30 分钟。
    public static func recommendedIntervalSeconds(
        isLowPowerMode: Bool,
        localHour: Int
    ) -> TimeInterval {
        if isLowPowerMode { return 60 * 60 }
        if localHour >= 23 || localHour < 7 { return 45 * 60 }
        return minimumIntervalSeconds
    }

    /// 判断某类同步项在当前后台窗口内是否仍新鲜，避免无意义唤醒网络。
    public static func isSyncFresh(
        lastSyncedAt: Date?,
        now: Date,
        freshnessWindowSeconds: TimeInterval = 12 * 60
    ) -> Bool {
        guard let lastSyncedAt else { return false }
        return now.timeIntervalSince(lastSyncedAt) < max(60, freshnessWindowSeconds)
    }
}
