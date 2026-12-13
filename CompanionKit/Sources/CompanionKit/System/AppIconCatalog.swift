import Foundation

/// M13b-⑥ App 图标目录（纯逻辑，无 UI / 无系统框架）。
///
/// 上游证据：Android core/icon/AppIconManager.kt:43 的 AppIconPreset，9 个预设分别声明于
/// :56 DEFAULT / :68 WARM_PAPER / :80 STARLIGHT / :92 BLOSSOM / :104 TERRACOTTA /
/// :116 MINIMAL / :128 STARLIGHT_GLOW / :140 CLASSIC_COMPANION / :153 KAZUSA_COMPANION；
/// 字段 title/subtitle/bgColorHex/haloColorHex/leafColorHex/starColorHex/notificationAccentHex
/// 逐字照搬（Android 客户端 MIT，仅取名称与色值）。
///
/// iOS 侧通过 UIApplication.shared.setAlternateIconName(_:) 切换：
/// - 主图标（DEFAULT）→ nil；
/// - 其余 8 套 → CFBundleAlternateIcons 的键（见 alternateInfoPlistKey）。
/// 因此 iOS 共 9 套图标资源 = 1 个主图标 AppIcon + 8 个备用图标 AppIcon-*；
/// 任务书写“9 个 alternate”与上游差 1，按 D8 不发明第 10 套（回报已说明）。
///
/// 不实现：core/icon/InstalledAppIconCache.kt（PackageManager 读取已装应用图标，iOS 沙箱无等价，
/// docs/02-code-map.md §1.10 已判删除）。
public enum CompanionAppIcon: String, CaseIterable, Codable, Sendable, Identifiable {
    case botanical = "default"
    case warmPaper = "warm_paper"
    case starlight = "starlight"
    case blossom = "blossom"
    case terracotta = "terracotta"
    case minimal = "minimal"
    case starlightGlow = "starlight_glow"
    case classicCompanion = "classic_companion"
    case kazusaCompanion = "kazusa_companion"

    public var id: String { rawValue }

    /// Android AppIconPreset.title（中文名逐字照搬，未改写）。
    public var title: String {
        switch self {
        case .botanical: return "苔原绿叶"
        case .warmPaper: return "晨光暖纸"
        case .starlight: return "星夜蓝图"
        case .blossom: return "樱雾柔粉"
        case .terracotta: return "琥珀手账"
        case .minimal: return "极简纯白"
        case .starlightGlow: return "星韵微光"
        case .classicCompanion: return "经典星缘"
        case .kazusaCompanion: return "冬马和纱"
        }
    }

    /// Android AppIconPreset.subtitle。
    public var subtitle: String {
        switch self {
        case .botanical: return "默认"
        case .warmPaper: return "暖纸金"
        case .starlight: return "静谧夜"
        case .blossom: return "柔和粉"
        case .terracotta: return "暖陶棕"
        case .minimal: return "简约风"
        case .starlightGlow: return "暖夜星辉"
        case .classicCompanion: return "经典图标"
        case .kazusaCompanion: return "伙伴头像"
        }
    }

    /// setAlternateIconName 的参数；nil 表示切回系统主图标。
    public var alternateIconName: String? {
        switch self {
        case .botanical: return nil
        case .warmPaper: return "AppIcon-WarmPaper"
        case .starlight: return "AppIcon-Starlight"
        case .blossom: return "AppIcon-Blossom"
        case .terracotta: return "AppIcon-Terracotta"
        case .minimal: return "AppIcon-Minimal"
        case .starlightGlow: return "AppIcon-StarlightGlow"
        case .classicCompanion: return "AppIcon-ClassicCompanion"
        case .kazusaCompanion: return "AppIcon-KazusaCompanion"
        }
    }

    /// Info.plist → CFBundleIcons.CFBundleAlternateIcons 的键；主图标无键。
    public var alternateInfoPlistKey: String? {
        guard let name = alternateIconName else { return nil }
        return String(name.dropFirst("AppIcon-".count))
    }

    /// Android bgColorHex。
    public var backgroundColorHex: UInt32 {
        switch self {
        case .botanical: return 0x0F241E
        case .warmPaper: return 0xF6F2E9
        case .starlight: return 0x101B2E
        case .blossom: return 0xFDF0F2
        case .terracotta: return 0x38231B
        case .minimal: return 0xFFFFFF
        case .starlightGlow: return 0x1E2044
        case .classicCompanion: return 0x0B1316
        case .kazusaCompanion: return 0x142544
        }
    }

    /// Android haloColorHex。
    public var haloColorHex: UInt32 {
        switch self {
        case .botanical: return 0x1A3A30
        case .warmPaper: return 0xEBE3D3
        case .starlight: return 0x1B2E4B
        case .blossom: return 0xF7DCE1
        case .terracotta: return 0x4E3125
        case .minimal: return 0xEEF2EF
        case .starlightGlow: return 0x6E4266
        case .classicCompanion: return 0x1F3B30
        case .kazusaCompanion: return 0x2E3C66
        }
    }

    /// Android leafColorHex。
    public var leafColorHex: UInt32 {
        switch self {
        case .botanical: return 0x88C9A1
        case .warmPaper: return 0x2D6A4F
        case .starlight: return 0x8AB8F0
        case .blossom: return 0xC85F78
        case .terracotta: return 0xE5AF76
        case .minimal: return 0x1E2A24
        case .starlightGlow: return 0x96DFB9
        case .classicCompanion: return 0x88C9A1
        case .kazusaCompanion: return 0xE5A9B8
        }
    }

    /// Android starColorHex。
    public var starColorHex: UInt32 {
        switch self {
        case .botanical: return 0xD9B675
        case .warmPaper: return 0xC98B3E
        case .starlight: return 0xF0CF7E
        case .blossom: return 0xD6985C
        case .terracotta: return 0xF7DFBA
        case .minimal: return 0x2D6A4F
        case .starlightGlow: return 0xF7D387
        case .classicCompanion: return 0xE8C87A
        case .kazusaCompanion: return 0xF7E0B5
        }
    }

    /// Android notificationAccentHex（图标切换联动通知强调色，AppIconManager.kt:255）。
    public var notificationAccentHex: UInt32 {
        switch self {
        case .botanical: return 0x2D6A4F
        case .warmPaper: return 0xC98B3E
        case .starlight: return 0x4A78B8
        case .blossom: return 0xC85F78
        case .terracotta: return 0xC47A4B
        case .minimal: return 0x2D6A4F
        case .starlightGlow: return 0x6E4266
        case .classicCompanion: return 0x2D6A4F
        case .kazusaCompanion: return 0x3E5682
        }
    }

    /// 存储值 → 预设；未知值回落 DEFAULT（与 Android AppIconPreset.fromId 一致）。
    public static func resolve(storedID: String?) -> CompanionAppIcon {
        guard let storedID, let icon = CompanionAppIcon(rawValue: storedID) else { return .botanical }
        return icon
    }
}

/// 一次图标切换的判定结果（纯逻辑；App 层只负责把结果转成系统调用）。
public enum AppIconSwitchOutcome: Equatable, Sendable {
    /// 当前已是目标图标，不需要系统调用。
    case unchanged(CompanionAppIcon)
    /// 需要调用 setAlternateIconName(target.alternateIconName)（nil = 主图标）。
    case apply(CompanionAppIcon)
    /// 系统不支持备用图标；携带可直接展示的中文回退文案。
    case unsupported(String)
}

/// 图标切换纯逻辑：名称校验 / 当前值解析 / 不可用回退 / 中文文案。
///
/// 对齐 Android AppIconManager.kt:223-232 getCurrentPreset（先问系统真实状态，再读持久化，
/// 未知值回落 DEFAULT）与 :238-253 switchPreset（切换失败给 Result 错误分支）；
/// iOS 的「不支持备用图标」回退文案是 Android 无对应分支（Android 恒可用 activity-alias），
/// 属平台差异，按 D7 只做 iOS 必需的安全回退，不发明新行为。
public struct AppIconSwitchCoordinator: Sendable {
    /// Android AppIconPreset.fromId 的「未知回落 DEFAULT」等价回退。
    public static let unsupportedMessage = "当前系统不支持切换 App 图标，已保留默认图标。"
    public static let emptyFailureMessage = "图标切换失败，请稍后重试。"

    public init() {}

    /// 系统回传的 alternateIconName → 预设；nil 或未知名称返回 nil（需要回退）。
    public func icon(forAlternateName name: String?) -> CompanionAppIcon? {
        guard let name else { return nil }
        return CompanionAppIcon.allCases.first { $0.alternateIconName == name }
    }

    /// 当前图标解析顺序（与 Android getCurrentPreset 同序）：
    /// 1. 系统真实值（UIApplication.alternateIconName）；2. 持久化选择；3. 默认。
    public func resolveCurrent(alternateIconName: String?, stored: AppIconSelection?) -> CompanionAppIcon {
        if let icon = icon(forAlternateName: alternateIconName) { return icon }
        return stored?.icon ?? .botanical
    }

    /// 切换前置判定 + 目标动作。系统不支持备用图标时返回 .unsupported，不尝试系统调用。
    public func outcome(
        current: CompanionAppIcon,
        target: CompanionAppIcon,
        supportsAlternateIcons: Bool
    ) -> AppIconSwitchOutcome {
        guard supportsAlternateIcons else { return .unsupported(Self.unsupportedMessage) }
        return current == target ? .unchanged(current) : .apply(target)
    }

    /// 切换成功提示（iOS 系统必弹「你已更改图标」，无法静默，文案如实说明）。
    public static func changedMessage(for icon: CompanionAppIcon) -> String {
        "已切换为「\(icon.title)」。系统会弹一次「你已更改图标」提示。"
    }

    /// 切换失败提示（错误描述为空时给固定兜底文案）。
    public static func failureMessage(forDescription description: String) -> String {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? emptyFailureMessage : "图标切换失败：\(trimmed)"
    }
}

/// 已选图标的可持久化值（只放 UserDefaults 非敏感偏好，R7：不含令牌）。
public struct AppIconSelection: Codable, Equatable, Sendable {
    public var icon: CompanionAppIcon

    public init(icon: CompanionAppIcon = .botanical) {
        self.icon = icon
    }

    /// 固定键名，改名即破坏已安装用户的偏好。
    public static let storageKey = "companion.appIcon.selected"

    /// 显式 CodingKeys（R6：不依赖自动策略；值用稳定字符串）。
    private enum CodingKeys: String, CodingKey {
        case icon = "icon_id"
    }
}

/// 图标切换动作（纯逻辑，便于单测；App 层只负责把动作转成系统调用）。
public enum AppIconSwitchAction: Equatable, Sendable {
    case unchanged
    case setAlternate(String)
    case resetToPrimary
}

/// 由「当前图标 → 目标图标」推导系统调用计划。
public struct AppIconSwitchPlanner: Sendable {
    public init() {}

    public func action(current: CompanionAppIcon, target: CompanionAppIcon) -> AppIconSwitchAction {
        guard current != target else { return .unchanged }
        if let name = target.alternateIconName {
            return .setAlternate(name)
        }
        return .resetToPrimary
    }
}
