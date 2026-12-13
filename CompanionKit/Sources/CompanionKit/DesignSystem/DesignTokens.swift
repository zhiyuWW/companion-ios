import Foundation

// M21 —— Android DesignSystem 设计 token 全量复刻（纯计算层，R4：无 SwiftUI/UIKit/AppKit/AVFoundation）。
//
// 上游只读证据（/tmp/companion_android，禁写；行号即上游当前 checkout 的行号）：
// - 29 个语义色槽：app/src/main/java/com/companion/space/ui/theme/BotanicalPalette.kt:17-48
//   （BotanicalColors data class，逐槽顺序与本文件 SemanticColorToken 一致）。
// - 取值：深色 :63-91、浅色 :94-122；navIslandBackground 深色 :85 = 0xF513241F(96%)、
//   浅色 :116 = 0xFAFFFFFF(98%) —— 带 alpha，是 M19 报告指出的 SRGBColor 表达缺口。
// - 8 槽强调色 spec：BotanicalPalette.kt:50-59（AccentSwatchSpec），7 套静态值 :190-261。
// - 5 档圆角：BotanicalMotion.kt:101-107（BotanicalShapes：8/12/18/24/30dp）。
// - 12 档字号：BotanicalTheme.kt:102-177（BotanicalTypography，displaySmall…labelSmall）。
// - spacing / elevation：上游 ui/theme/ 下无 token 对象（Grep 无 Spacing/Elevation object，
//   间距散落在组件调用点字面量，如 HomeScreen.kt:696 的 20dp）→ 按 D8 不发明 token，未实现。
//
// 上游 AccentSwatchSpec 的 8 槽 = 浅色 4 + 深色 4；本文件复用 CompanionThemeEngine 已有的
// 色板计算（M19 已按 BotanicalPalette.kt:190-261 复刻并单测），避免第二份真源。

// MARK: - 带 alpha 的颜色（M19 缺口正面解法）

/// sRGB + alpha（0...1）。上游 Kotlin 的 `Color(0xAARRGGBB)` 带 alpha 槽；
/// 本类型补上 `SRGBColor` 缺的 alpha，navIslandBackground 的 96%/98% 不再被静默丢弃。
public struct SRGBAColor: Equatable, Codable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.alpha = Self.clamp(alpha)
    }

    /// 0xRRGGBB（不透明），alpha = 1。
    public init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255.0,
                  green: Double((hex >> 8) & 0xFF) / 255.0,
                  blue: Double(hex & 0xFF) / 255.0)
    }

    /// 0xAARRGGBB，与上游 `Color(0xF513241F)` / `Color(0xFAFFFFFF)` 逐字一致。
    public init(argb: UInt32) {
        self.init(red: Double((argb >> 16) & 0xFF) / 255.0,
                  green: Double((argb >> 8) & 0xFF) / 255.0,
                  blue: Double(argb & 0xFF) / 255.0,
                  alpha: Double((argb >> 24) & 0xFF) / 255.0)
    }

    /// 不透明色 + alpha。
    public init(_ color: SRGBColor, alpha: Double = 1) {
        self.init(red: color.red, green: color.green, blue: color.blue, alpha: alpha)
    }

    /// "#RRGGBB" / "#AARRGGBB"（可省略 #）；非法输入返回 nil（未知值回退用）。
    public init?(hexString: String) {
        var s = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        s = s.uppercased()
        guard s.count == 6 || s.count == 8, let value = UInt32(s, radix: 16) else { return nil }
        if s.count == 8 { self.init(argb: value) } else { self.init(hex: value) }
    }

    /// 去掉 alpha 的 sRGB 视图。
    public var opaqueColor: SRGBColor { SRGBColor(red: red, green: green, blue: blue) }

    /// 0xAARRGGBB。
    public var argb: UInt32 {
        (UInt32((alpha * 255).rounded()) << 24)
            | (UInt32((red * 255).rounded()) << 16)
            | (UInt32((green * 255).rounded()) << 8)
            | UInt32((blue * 255).rounded())
    }

    /// 直混（source-over）。上游 Compose `Color.compositeOver` 在编码空间按
    /// out = src*alpha + dst*(1-alpha) 合成，与实现一致，用于 96%/98% 岛的等效实色。
    public func composited(over background: SRGBColor) -> SRGBColor {
        SRGBColor(
            red: red * alpha + background.red * (1 - alpha),
            green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha)
        )
    }

    private static func clamp(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        return min(max(v, 0), 1)
    }
}

// MARK: - 29 个语义色槽

/// 29 个语义色槽，命名与 BotanicalPalette.kt:22-47 的 `BotanicalColors` 字段逐字一致
/// （仅 textPrimary/Secondary/Tertiary 在 SwiftUI 资产层另有 ink* 别名，见 docs/03 §2.5）。
public enum SemanticColorToken: String, CaseIterable, Codable, Sendable, Identifiable {
    case background, backgroundAccent, surface, surfaceElevated
    case frostedCard, frostedCardStrong, hairlineRim, specularRimTop
    case textPrimary, textSecondary, textTertiary
    case accentPrimary, accentOnPrimary, accentSoft, accentBorder
    case warmLamp, warmLampSoft, warmLampBorder
    case coralAlert, coralAlertSoft, coralAlertBorder
    case success
    case navIslandBackground, navIndicator
    case segmentedTrack, segmentedActive
    case switchUncheckedTrack, switchUncheckedBorder, switchThumb

    public var id: String { rawValue }
}

/// 一套 29 槽语义色板（浅色或深色）。accent 四槽按主题替换，其余 25 槽恒定
/// （BotanicalPalette.kt:267-307 只换 accent 四槽）。
public struct SemanticPalette: Equatable, Sendable {
    public let isDark: Bool
    private let storage: [SemanticColorToken: SRGBAColor]

    public subscript(_ token: SemanticColorToken) -> SRGBAColor { storage[token]! }

    /// 具名取色；未知名字回退到调用方给定的 fallback（未知值回退语义，可单测）。
    public func color(named name: String, fallback: SemanticColorToken = .background) -> SRGBAColor {
        color(for: CompanionDesignTokens.resolveToken(named: name, fallback: fallback))
    }

    public func color(for token: SemanticColorToken) -> SRGBAColor { self[token] }

    /// 带 alpha 的 token 在给定底色上的等效实色（例如 96% 岛叠在深色页面底上）。
    public func resolvedColor(_ token: SemanticColorToken, over background: SemanticColorToken = .background) -> SRGBColor {
        self[token].composited(over: self[background].opaqueColor)
    }

    init(isDark: Bool, storage: [SemanticColorToken: SRGBAColor]) {
        self.isDark = isDark
        self.storage = storage
    }

    /// 25 个非 accent 槽的静态取值（浅色 BotanicalPalette.kt:94-122 / 深色 :63-91）。
    private static func staticBase(isDark: Bool) -> [SemanticColorToken: SRGBAColor] {
        if isDark {
            return [
                .background: SRGBAColor(argb: 0xFF0C1613),          // :63
                .backgroundAccent: SRGBAColor(argb: 0xFF10221C),     // :64
                .surface: SRGBAColor(argb: 0xFF13241E),              // :65
                .surfaceElevated: SRGBAColor(argb: 0xFF192E27),      // :66
                .frostedCard: SRGBAColor(argb: 0xFF152822),          // :67
                .frostedCardStrong: SRGBAColor(argb: 0xFF193028),    // :68
                .hairlineRim: SRGBAColor(argb: 0xFF28463B),          // :69
                .specularRimTop: SRGBAColor(argb: 0xFF396152),       // :70
                .textPrimary: SRGBAColor(argb: 0xFFF5F7F2),          // :71
                .textSecondary: SRGBAColor(argb: 0xFFC8D8D2),        // :72
                .textTertiary: SRGBAColor(argb: 0xFF93ABA1),         // :73
                .warmLamp: SRGBAColor(argb: 0xFFE5BD79),             // :78
                .warmLampSoft: SRGBAColor(argb: 0xFF272117),         // :79
                .warmLampBorder: SRGBAColor(argb: 0xFF4C3E28),       // :80
                .coralAlert: SRGBAColor(argb: 0xFFEB8B80),           // :81
                .coralAlertSoft: SRGBAColor(argb: 0xFF2B1A19),       // :82
                .coralAlertBorder: SRGBAColor(argb: 0xFF5A312D),     // :83
                .success: SRGBAColor(argb: 0xFF7FD19E),              // :84
                .navIslandBackground: SRGBAColor(argb: 0xF513241F),  // :85 alpha=0xF5/255=96.1%
                .navIndicator: SRGBAColor(argb: 0xFF213F35),         // :86
                .segmentedTrack: SRGBAColor(argb: 0xFF13251F),       // :87
                .segmentedActive: SRGBAColor(argb: 0xFF213E34),      // :88
                .switchUncheckedTrack: SRGBAColor(argb: 0xFF253B34), // :89
                .switchUncheckedBorder: SRGBAColor(argb: 0xFF3F5B51),// :90
                .switchThumb: SRGBAColor(argb: 0xFFF5F7F2),          // :91
            ]
        }
        return [
            .background: SRGBAColor(argb: 0xFFF6F8F5),           // :94
            .backgroundAccent: SRGBAColor(argb: 0xFFEDF3EE),      // :95
            .surface: SRGBAColor(argb: 0xFFEEF3EE),               // :96
            .surfaceElevated: SRGBAColor(argb: 0xFFF5F8F5),       // :97
            .frostedCard: SRGBAColor(argb: 0xFFFFFFFF),           // :98
            .frostedCardStrong: SRGBAColor(argb: 0xFFFFFFFF),     // :99
            .hairlineRim: SRGBAColor(argb: 0xFFE3EAE4),           // :100
            .specularRimTop: SRGBAColor(argb: 0xFFFFFFFF),        // :101
            .textPrimary: SRGBAColor(argb: 0xFF1B2821),           // :102
            .textSecondary: SRGBAColor(argb: 0xFF42554B),         // :103
            .textTertiary: SRGBAColor(argb: 0xFF5E7166),          // :104
            .warmLamp: SRGBAColor(argb: 0xFFB67B3E),              // :109
            .warmLampSoft: SRGBAColor(argb: 0xFFFCF6EE),          // :110
            .warmLampBorder: SRGBAColor(argb: 0xFFEEDCC3),        // :111
            .coralAlert: SRGBAColor(argb: 0xFFB42318),            // :112
            .coralAlertSoft: SRGBAColor(argb: 0xFFFDF2F2),        // :113
            .coralAlertBorder: SRGBAColor(argb: 0xFFF4CECB),      // :114
            .success: SRGBAColor(argb: 0xFF246A4C),               // :115
            .navIslandBackground: SRGBAColor(argb: 0xFAFFFFFF),   // :116 alpha=0xFA/255=98.0%
            .navIndicator: SRGBAColor(argb: 0xFFEAF2EC),          // :117
            .segmentedTrack: SRGBAColor(argb: 0xFFE9EFEA),        // :118
            .segmentedActive: SRGBAColor(argb: 0xFFFFFFFF),       // :119
            .switchUncheckedTrack: SRGBAColor(argb: 0xFFE2E8E4),  // :120
            .switchUncheckedBorder: SRGBAColor(argb: 0xFFC4CFC7), // :121
            .switchThumb: SRGBAColor(argb: 0xFFFFFFFF),           // :122
        ]
    }

    /// 默认色板（BOTANICAL_JADE 的 accent 四槽，BotanicalPalette.kt:105-108 / :74-77）。
    /// M24：不再自带第二份字面量，accent 四槽取自唯一决策点 CompanionThemeEngine.staticPalette。
    public static func base(isDark: Bool) -> SemanticPalette {
        var map = staticBase(isDark: isDark)
        let accent = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: isDark)
        map[.accentPrimary] = SRGBAColor(accent.accentPrimary)
        map[.accentOnPrimary] = SRGBAColor(accent.accentOnPrimary)
        map[.accentSoft] = SRGBAColor(accent.accentSoft)
        map[.accentBorder] = SRGBAColor(accent.accentBorder)
        return SemanticPalette(isDark: isDark, storage: map)
    }

    /// 指定主题的 29 槽色板。accent 四槽复用 M19 的 CompanionThemeEngine（同源 :190-261）；
    /// avatarDynamic 无种子色时按 D8 回落默认色板，不丢槽。
    public static func palette(for theme: CompanionTheme, isDark: Bool, seed: SRGBColor? = nil) -> SemanticPalette {
        var map = staticBase(isDark: isDark)
        // M24：.avatarDynamic 无种子色的回落由决策点自身负责，调用方不再复制分支。
        let accent = CompanionThemeEngine.palette(for: theme, isDark: isDark, seed: seed)
        map[.accentPrimary] = SRGBAColor(accent.accentPrimary)
        map[.accentOnPrimary] = SRGBAColor(accent.accentOnPrimary)
        map[.accentSoft] = SRGBAColor(accent.accentSoft)
        map[.accentBorder] = SRGBAColor(accent.accentBorder)
        return SemanticPalette(isDark: isDark, storage: map)
    }

    /// 供测试与走查：按槽序返回全部 29 项。
    public var tokens: [(SemanticColorToken, SRGBAColor)] {
        SemanticColorToken.allCases.map { ($0, storage[$0]!) }
    }
}

// MARK: - AccentSwatchSpec 8 槽

/// 对应 BotanicalPalette.kt:50-59 的 `AccentSwatchSpec`：浅色 4 槽 + 深色 4 槽。
public struct AccentSwatchSpec: Equatable, Sendable {
    public let lightPrimary: SRGBColor
    public let lightOnPrimary: SRGBColor
    public let lightSoft: SRGBColor
    public let lightBorder: SRGBColor
    public let darkPrimary: SRGBColor
    public let darkOnPrimary: SRGBColor
    public let darkSoft: SRGBColor
    public let darkBorder: SRGBColor

    public init(light: ThemePalette, dark: ThemePalette) {
        lightPrimary = light.accentPrimary
        lightOnPrimary = light.accentOnPrimary
        lightSoft = light.accentSoft
        lightBorder = light.accentBorder
        darkPrimary = dark.accentPrimary
        darkOnPrimary = dark.accentOnPrimary
        darkSoft = dark.accentSoft
        darkBorder = dark.accentBorder
    }

    /// 7 套静态色板 + avatarDynamic（需 seed）的 8 槽；复用 CompanionThemeEngine 同源计算。
    public static func swatch(for theme: CompanionTheme, seed: SRGBColor? = nil) -> AccentSwatchSpec {
        // M24：回退语义只存在于 CompanionThemeEngine.palette，本层不再重复判断。
        AccentSwatchSpec(
            light: CompanionThemeEngine.palette(for: theme, isDark: false, seed: seed),
            dark: CompanionThemeEngine.palette(for: theme, isDark: true, seed: seed)
        )
    }
}

// MARK: - 5 档圆角

/// 5 档圆角（BotanicalMotion.kt:101-107，dp = pt）。M40 对齐上游 beta.3
/// `BotanicalRadius.kt` 的谐波 8/12/16/20/24（原 8/12/18/24/30 已被上游收紧）。
public enum CornerRadiusToken: String, CaseIterable, Codable, Sendable, Identifiable {
    case extraSmall, small, medium, large, extraLarge
    public var id: String { rawValue }
    public var points: Double {
        switch self {
        case .extraSmall: return 8   // :102
        case .small: return 12       // :103
        case .medium: return 16      // M40：beta.3 起 18 → 16
        case .large: return 20       // M40：beta.3 起 24 → 20
        case .extraLarge: return 24  // M40：beta.3 起 30 → 24
        }
    }
}

/// 业务常用半径（非 Shape token，但上游有明确出处；docs/03 §4）。
public enum BusinessRadius {
    public static let card = 22.0        // GlassCard.kt:31
    public static let bottomSheet = 28.0 // CompanionBottomSheet.kt:39
    public static let pill = 999.0       // CompactActionPill.kt:36 / PrivacyBadge.kt:43
    public static let tabCapsule = 22.0  // FloatingNavIsland.kt:258
    public static let navIsland = 30.0   // FloatingNavIsland.kt:185
}

// MARK: - 12 档字号

/// 字重（只覆盖上游 BotanicalTypography 用到的三档）。
public enum FontWeightToken: String, CaseIterable, Codable, Sendable {
    case regular, medium, semiBold
}

/// 字号/行高/字重/字距四元组（BotanicalTheme.kt:102-177）。
public struct DesignTextStyle: Equatable, Sendable {
    public let fontSize: Double
    public let lineHeight: Double
    public let weight: FontWeightToken
    public let tracking: Double

    public init(fontSize: Double, lineHeight: Double, weight: FontWeightToken, tracking: Double = 0) {
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.weight = weight
        self.tracking = tracking
    }
}

/// 12 档字号，槽名与 Android `Typography` 逐字一致；最小 12pt（BotanicalTheme.kt:100 注释），
/// 负字距仅 displaySmall(-0.3) / headlineMedium(-0.2) 两档（:108、:115）。
public enum TypographyToken: String, CaseIterable, Codable, Sendable, Identifiable {
    case displaySmall, headlineMedium, headlineSmall
    case titleLarge, titleMedium, titleSmall
    case bodyLarge, bodyMedium, bodySmall
    case labelLarge, labelMedium, labelSmall

    public var id: String { rawValue }

    public var style: DesignTextStyle {
        switch self {
        case .displaySmall:    return DesignTextStyle(fontSize: 28, lineHeight: 35, weight: .semiBold, tracking: -0.3) // :103-108
        case .headlineMedium:  return DesignTextStyle(fontSize: 24, lineHeight: 31, weight: .semiBold, tracking: -0.2) // :109-115
        case .headlineSmall:   return DesignTextStyle(fontSize: 20, lineHeight: 27, weight: .semiBold)                 // :116-121
        case .titleLarge:      return DesignTextStyle(fontSize: 18, lineHeight: 25, weight: .semiBold)                 // :122-127
        case .titleMedium:     return DesignTextStyle(fontSize: 16, lineHeight: 22, weight: .semiBold)                 // :128-133
        case .titleSmall:      return DesignTextStyle(fontSize: 14, lineHeight: 20, weight: .medium)                   // :134-139
        case .bodyLarge:       return DesignTextStyle(fontSize: 15, lineHeight: 23, weight: .regular)                  // :140-145
        case .bodyMedium:      return DesignTextStyle(fontSize: 14, lineHeight: 21, weight: .regular)                  // :146-151
        case .bodySmall:       return DesignTextStyle(fontSize: 13, lineHeight: 19, weight: .regular)                  // :152-157
        case .labelLarge:      return DesignTextStyle(fontSize: 14, lineHeight: 20, weight: .medium)                   // :158-163
        case .labelMedium:     return DesignTextStyle(fontSize: 12, lineHeight: 16, weight: .medium)                   // :164-169
        case .labelSmall:      return DesignTextStyle(fontSize: 12, lineHeight: 16, weight: .medium)                   // :171-176
        }
    }

    public var fontSize: Double { style.fontSize }
    public var lineHeight: Double { style.lineHeight }
    public var weight: FontWeightToken { style.weight }
    public var tracking: Double { style.tracking }
}

// MARK: - 命名空间：计数 / 未知值回退

/// token 层入口：29 色槽 / 5 圆角 / 12 字号 / 8 槽 AccentSwatchSpec。
/// 纯逻辑，App 侧只做 SwiftUI 桥（CompanionApp/Shared/DesignTokens.swift）。
public enum CompanionDesignTokens {
    public static var semanticColorCount: Int { SemanticColorToken.allCases.count }       // 期望 29
    public static var cornerRadiusCount: Int { CornerRadiusToken.allCases.count }         // 期望 5
    public static var typographyCount: Int { TypographyToken.allCases.count }             // 期望 12

    /// 未知 token 名回退（不崩溃、不返回 nil 给调用方）。
    public static func resolveToken(named name: String, fallback: SemanticColorToken = .background) -> SemanticColorToken {
        SemanticColorToken(rawValue: name) ?? fallback
    }

    /// 从 `[槽名: "#RRGGBB"]` 覆盖表生成色板时用：未知槽名忽略、非法色值回退到 base 同槽。
    public static func applyOverrides(
        _ overrides: [String: String],
        to palette: SemanticPalette
    ) -> SemanticPalette {
        var map: [SemanticColorToken: SRGBAColor] = [:]
        for token in SemanticColorToken.allCases {
            if let raw = overrides[token.rawValue], let color = SRGBAColor(hexString: raw) {
                map[token] = color
            } else {
                map[token] = palette[token]
            }
        }
        return SemanticPalette(isDark: palette.isDark, storage: map)
    }
}