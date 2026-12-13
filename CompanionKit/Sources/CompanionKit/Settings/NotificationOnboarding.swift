import Foundation

/// A11 通知权限引导（M28）。
///
/// 上游证据：`feature/settings/NotificationAccessOnboardingSheet.kt:92`（三步引导、返回页面自动检测、
/// 已授权亮绿且不再提示）与 `feature/settings/SettingsScreen.kt:2124`（只在用户从设置/诊断入口主动打开时展示）。
/// iOS 平台差异（如实降级，R8/D8）：上游申请的是 Android「通知使用权（Notification Listener）」，
/// iOS 既无通知监听，也没有 Android 13–16「受限设置」；本文件只保留可移植机制——
/// 授权状态横幅、返回前台自动复检、已授权不再提示、跳系统设置按钮。
/// 不伪造 Android 三步受限设置文案。
public enum NotificationOnboardingPermission: String, Sendable, Equatable, CaseIterable {
    case notDetermined
    case denied
    case authorized
    case provisional

    /// 上游「已就绪」判定（NotificationAccessOnboardingSheet.kt:101-118）：授权即视为通过。
    /// 静默投递（provisional）在 iOS 也属于已授权，通知设置开关另由页内 Toggle 控制。
    public var isGranted: Bool { self == .authorized || self == .provisional }
}

/// 引导步骤（对齐上游 OnboardingStepCard：步骤号 + 标题 + 说明 + 动作按钮，NotificationAccessOnboardingSheet.kt:246-329）。
public struct NotificationOnboardingStep: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let detail: String
    public let actionLabel: String

    public init(id: String, title: String, detail: String, actionLabel: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.actionLabel = actionLabel
    }
}

/// 通知引导的纯展示模型。View 只消费，不参与判定。
public struct NotificationOnboardingState: Equatable, Sendable {
    public let permission: NotificationOnboardingPermission

    public init(permission: NotificationOnboardingPermission) {
        self.permission = permission
    }

    /// 已授权不弹（上游 :101-118 的自动亮绿分支）。
    public var shouldPresent: Bool { !permission.isGranted }

    public var isReady: Bool { permission.isGranted }

    /// 状态横幅标题，逐字对齐上游 :174（仅「通知使用权」改为 iOS 的「通知权限」）。
    public var statusTitle: String {
        isReady ? "通知权限已就绪" : "等待授权 · 返回本页将自动检测"
    }

    /// 状态横幅说明（上游 :179-183；平台差异见类型注释）。
    public var statusDetail: String {
        if isReady { return "可以开始接收连接状态与本地自检提醒" }
        if permission == .denied { return "系统里已拒绝：点下方按钮前往「设置 → 通知 → 陪伴空间」手动开启" }
        return "点下方按钮前往系统设置，开启后返回本页会自动检测"
    }

    public static let headerTitle = "开启通知权限"
    public static let headerSubtitle = "连接状态与本地提醒需要系统通知授权"
    public static let closeTitle = "关闭"

    /// 步骤列表：iOS 只有「去系统设置 + 回来复检」两步；已就绪时只保留收尾步骤（对齐上游步骤 3 的已授权分支）。
    public var steps: [NotificationOnboardingStep] {
        if isReady {
            return [NotificationOnboardingStep(id: "done", title: "已完成，关闭引导", detail: "通知权限已就绪，返回设置页即可。", actionLabel: "完成")]
        }
        return [
            NotificationOnboardingStep(
                id: "step1",
                title: "打开系统通知设置",
                detail: "在系统「设置 → 通知 → 陪伴空间」中允许通知；iOS 没有 Android 13–16 的受限设置步骤。",
                actionLabel: "打开系统设置"
            ),
            NotificationOnboardingStep(
                id: "step2",
                title: "返回开启开关并自动亮绿",
                detail: "回到本页后上方状态栏会自动变为绿色「已就绪」，无需手动刷新。",
                actionLabel: "返回开启开关"
            ),
        ]
    }
}
