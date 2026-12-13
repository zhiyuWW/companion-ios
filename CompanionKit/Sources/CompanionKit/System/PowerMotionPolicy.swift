import Foundation

/// 省电与动效联动档位（纯值，可持久化，遵守 R4）。
public enum AppPowerProfile: String, Codable, CaseIterable, Sendable, Identifiable {
    /// 自动联动 iOS 系统「低电量模式」与「减弱动态效果」（推荐默认）。
    case automatic
    /// 始终保持标准灵动动效与高频实时刷新。
    case performance
    /// 始终开启省电模式（收敛光效循环、降低后台与轮询频率、轻量化画面传输）。
    case powerSaving

    public var id: String { rawValue }
    public static let storageKey = "companion.power_motion.profile.v1"

    public var title: String {
        switch self {
        case .automatic: return "跟随系统省电"
        case .performance: return "标准灵动"
        case .powerSaving: return "始终省电"
        }
    }

    public var subtitle: String {
        switch self {
        case .automatic: return "iPhone 开启低电量模式时自动收敛动效与刷新频率"
        case .performance: return "始终开启灵动弹性动效、微光呼吸与标准刷新节拍"
        case .powerSaving: return "主动收敛动效与网络频次，显著降低电量与流量消耗"
        }
    }
}

/// 由系统省电态、减弱动态效果与用户档位计算出的动效与能耗运行态（纯逻辑，可单测）。
public struct AppMotionStyleState: Equatable, Sendable {
    public let profile: AppPowerProfile
    public let systemLowPowerMode: Bool
    public let reduceMotionEnabled: Bool
    /// 当前是否处于实际省电收敛态。
    public let isPowerSavingActive: Bool
    /// 是否启用环境极光/呼吸等持续微动效。
    public let shouldAnimateAmbient: Bool
    /// 是否启用状态脉冲光环动画。
    public let shouldAnimatePulse: Bool
    /// 是否启用高阶液态玻璃高光描边。
    public let useRichGlassSpecularity: Bool
    /// Apple 物理弹簧响应时长（秒）。
    public let springResponse: Double
    /// Apple 物理弹簧阻尼比。
    public let springDamping: Double
    /// 首页氛围与在场轮询间隔（秒）。
    public let atmospherePollSeconds: TimeInterval
    /// 电脑画面 / 实时互动拉帧最小节拍（秒）。
    public let liveStageRefreshSeconds: TimeInterval
    /// 远程互动/桌面画面压缩质量（0.0...1.0）。
    public let remoteImageQuality: Double
    /// 省电状态下是否在首页显示低调微胶囊提示。
    public let statusBadgeText: String?

    public static func resolve(
        profile: AppPowerProfile,
        systemLowPowerMode: Bool,
        reduceMotionEnabled: Bool
    ) -> AppMotionStyleState {
        let powerSaving: Bool
        switch profile {
        case .automatic:
            powerSaving = systemLowPowerMode
        case .performance:
            powerSaving = false
        case .powerSaving:
            powerSaving = true
        }

        let calmMotion = powerSaving || reduceMotionEnabled
        let badge: String?
        if powerSaving {
            badge = systemLowPowerMode && profile == .automatic ? "低电量联动省电" : "省电模式"
        } else {
            badge = nil
        }

        return AppMotionStyleState(
            profile: profile,
            systemLowPowerMode: systemLowPowerMode,
            reduceMotionEnabled: reduceMotionEnabled,
            isPowerSavingActive: powerSaving,
            shouldAnimateAmbient: !calmMotion,
            shouldAnimatePulse: !calmMotion,
            useRichGlassSpecularity: !powerSaving,
            springResponse: calmMotion ? 0.24 : 0.42,
            springDamping: calmMotion ? 0.96 : 0.78,
            atmospherePollSeconds: powerSaving ? 180 : 60,
            liveStageRefreshSeconds: powerSaving ? 2.5 : 1.0,
            remoteImageQuality: powerSaving ? 0.52 : 0.78,
            statusBadgeText: badge
        )
    }
}

/// 纯浅色 / 深色 Apple 设计语言科技感配色 Token（R4 纯 Foundation）。
public struct IOSApplePalette: Equatable, Sendable {
    public let isDark: Bool
    public let accentPrimary: SRGBColor
    public let accentSecondary: SRGBColor
    public let accentCyan: SRGBColor
    public let canvasTop: SRGBColor
    public let canvasBottom: SRGBColor
    public let glassSurface: SRGBColor
    public let glassBorder: SRGBColor
    public let inkPrimary: SRGBColor
    public let inkSecondary: SRGBColor

    public static let light = IOSApplePalette(
        isDark: false,
        accentPrimary: SRGBColor(hex: 0x007AFF),   // Apple System Blue
        accentSecondary: SRGBColor(hex: 0x5856D6), // Apple System Indigo
        accentCyan: SRGBColor(hex: 0x32ADE6),      // Apple System Cyan
        canvasTop: SRGBColor(hex: 0xF5F7FC),       // Glacier Porcelain
        canvasBottom: SRGBColor(hex: 0xEDF2FA),    // Soft Atmospheric Mist
        glassSurface: SRGBColor(hex: 0xFFFFFF),
        glassBorder: SRGBColor(hex: 0xD8E2F2),
        inkPrimary: SRGBColor(hex: 0x0B1020),
        inkSecondary: SRGBColor(hex: 0x52607A)
    )

    public static let dark = IOSApplePalette(
        isDark: true,
        accentPrimary: SRGBColor(hex: 0x0A84FF),   // Apple Dark Electric Blue
        accentSecondary: SRGBColor(hex: 0x5E5CE6), // Apple Dark Indigo
        accentCyan: SRGBColor(hex: 0x64D2FF),      // Apple Dark Cyan Mist
        canvasTop: SRGBColor(hex: 0x090C14),       // Deep Obsidian
        canvasBottom: SRGBColor(hex: 0x111726),    // Midnight Slate
        glassSurface: SRGBColor(hex: 0x171E2E),
        glassBorder: SRGBColor(hex: 0x2A3650),
        inkPrimary: SRGBColor(hex: 0xF5F7FC),
        inkSecondary: SRGBColor(hex: 0x9AA8C2)
    )

    public static func current(isDark: Bool) -> IOSApplePalette {
        isDark ? .dark : .light
    }
}
