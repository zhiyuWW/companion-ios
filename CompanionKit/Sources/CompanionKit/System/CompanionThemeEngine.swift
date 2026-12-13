import Foundation

/// M13b-⑦ OKLCH 动态主题引擎（纯计算，无 UI / 无系统框架）。
///
/// 参考公式（D65 白点）：Ottosson, "A perceptual color space for image processing" (2020),
/// https://bottosson.github.io/posts/oklab/ ；WCAG 2.2 contrast:
/// https://www.w3.org/TR/WCAG22/#dfn-relative-luminance 。
/// 系数与上游 Android ui/theme/AvatarDynamicThemeEngine.kt 一致：
/// rgbToOklch(:90)、oklchToColor(:121，chroma 二分 18 次做 gamut clip)、
/// generateAccentSwatch(:357)、generateBotanicalColors(:426)；
/// 常量见 :59-79（ACHROMATIC_CHROMA_THRESHOLD=0.032、MONOCHROME_FALLBACK_HUE=232.0、
/// MONOCHROME_ACCENT_CHROMA=0.022）；7 套静态色板见 BotanicalPalette.kt:190-261。
///
/// 范围：本文件只做纯计算（种子色 → 调色板 + WCAG 地板校准）；头像解码/像素采样属 CoreGraphics，
/// 按 R4 留在 App/Platform 层，故 iOS 本批只接受“已给定种子色”，不做头像采样。

/// 归一化 sRGB（0...1）颜色；包内纯逻辑，不依赖 SwiftUI。
public struct SRGBColor: Equatable, Codable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
    }

    /// 0xRRGGBB。
    public init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    public var hex: UInt32 {
        (UInt32((red * 255).rounded()) << 16)
            | (UInt32((green * 255).rounded()) << 8)
            | UInt32((blue * 255).rounded())
    }

    private static func clamp(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        return min(max(v, 0), 1)
    }
}

/// OKLab（L 0...1，a/b 约 -0.4...0.4）。
public struct OKLabColor: Equatable, Sendable {
    public var l: Double
    public var a: Double
    public var b: Double
    public init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }
}

/// OKLCH（L 0...1，C >= 0，H 归一化到 [0, 360)）。
public struct OKLCHColor: Equatable, Sendable {
    public var l: Double
    public var c: Double
    public var h: Double

    public init(l: Double, c: Double, h: Double) {
        self.l = min(max(l.isFinite ? l : 0, 0), 1)
        self.c = max(c.isFinite ? c : 0, 0)
        self.h = Self.normalizedHue(h)
    }

    public static func normalizedHue(_ h: Double) -> Double {
        guard h.isFinite else { return 0 }
        let wrapped = h.truncatingRemainder(dividingBy: 360)
        return wrapped < 0 ? wrapped + 360 : wrapped
    }
}

/// sRGB ↔ 线性 ↔ OKLab/OKLCH 与 WCAG 对比度（纯数学，可单测）。
public enum CompanionColorScience {
    public static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    public static func linearToSRGB(_ c: Double) -> Double {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055
    }

    /// sRGB → OKLab（Ottosson 2020，与上游 rgbToOklch 系数一致）。
    public static func sRGBToOKLab(_ color: SRGBColor) -> OKLabColor {
        let lr = srgbToLinear(color.red), lg = srgbToLinear(color.green), lb = srgbToLinear(color.blue)
        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb
        let l3 = cbrt(max(l, 0)), m3 = cbrt(max(m, 0)), s3 = cbrt(max(s, 0))
        return OKLabColor(
            l: 0.2104542553 * l3 + 0.7936177850 * m3 - 0.0040720468 * s3,
            a: 1.9779984951 * l3 - 2.4285922050 * m3 + 0.4505937099 * s3,
            b: 0.0259040371 * l3 + 0.7827717662 * m3 - 0.8086757660 * s3
        )
    }

    public static func sRGBToOKLCH(_ color: SRGBColor) -> OKLCHColor {
        let lab = sRGBToOKLab(color)
        let hue = (atan2(lab.b, lab.a) * 180.0 / Double.pi).truncatingRemainder(dividingBy: 360)
        return OKLCHColor(l: lab.l, c: hypot(lab.a, lab.b), h: hue < 0 ? hue + 360 : hue)
    }

    private static func oklchToLinear(_ lch: OKLCHColor) -> (r: Double, g: Double, b: Double) {
        let hRad = lch.h * Double.pi / 180.0
        let a = lch.c * cos(hRad), b = lch.c * sin(hRad)
        let l3 = lch.l + 0.3963377774 * a + 0.2158037573 * b
        let m3 = lch.l - 0.1055613458 * a - 0.0638541728 * b
        let s3 = lch.l - 0.0894841775 * a - 1.2914855480 * b
        let l = l3 * l3 * l3, m = m3 * m3 * m3, s = s3 * s3 * s3
        return (
            +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    /// OKLCH → sRGB；越界时只降 chroma（L/H 不变，二分 18 次），与上游 oklchToColor 同策略。
    public static func oklchToSRGB(_ lch: OKLCHColor) -> SRGBColor {
        let clamped = OKLCHColor(l: lch.l, c: lch.c, h: lch.h)
        let direct = oklchToLinear(clamped)
        if inGamut(direct) || clamped.c <= 1e-6 {
            return linearToSRGB(direct)
        }
        var low = 0.0, high = clamped.c
        var best = oklchToLinear(OKLCHColor(l: clamped.l, c: 0, h: clamped.h))
        for _ in 0..<18 {
            let mid = (low + high) * 0.5
            let candidate = oklchToLinear(OKLCHColor(l: clamped.l, c: mid, h: clamped.h))
            if inGamut(candidate) { best = candidate; low = mid } else { high = mid }
        }
        return linearToSRGB(best)
    }

    private static func inGamut(_ c: (r: Double, g: Double, b: Double)) -> Bool {
        c.r >= -1e-6 && c.r <= 1.000001 && c.g >= -1e-6 && c.g <= 1.000001 && c.b >= -1e-6 && c.b <= 1.000001
    }

    private static func linearToSRGB(_ c: (r: Double, g: Double, b: Double)) -> SRGBColor {
        SRGBColor(
            red: min(max(linearToSRGB(c.r), 0), 1),
            green: min(max(linearToSRGB(c.g), 0), 1),
            blue: min(max(linearToSRGB(c.b), 0), 1)
        )
    }

    /// WCAG 2.2 相对亮度。
    public static func relativeLuminance(_ color: SRGBColor) -> Double {
        0.2126 * srgbToLinear(color.red) + 0.7152 * srgbToLinear(color.green) + 0.0722 * srgbToLinear(color.blue)
    }

    /// WCAG 对比度（1...21）。
    public static func contrastRatio(_ a: SRGBColor, _ b: SRGBColor) -> Double {
        let la = relativeLuminance(a), lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

/// 主题预设。上游 PrivacySettings.kt:16-22 定义 7 套静态色板（护眼配色预设枚举），
/// 另有 1 套由头像种子色动态生成（AvatarDynamicThemeEngine）——共 8 套。
/// 任务书“9 套主题”在上游不存在第 9 套（已查 ui/theme/*.kt、PrivacySettings.kt、
/// AvatarDynamicThemeEngine.kt），按 D8 不发明，记为 7 + 1。
public enum CompanionTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case botanicalJade = "botanical_jade"
    case deepSeaBlue = "deep_sea_blue"
    case duskRose = "dusk_rose"
    case sunsetCoral = "sunset_coral"
    case forestTeal = "forest_teal"
    case mistLilac = "mist_lilac"
    case moonlightSilver = "moonlight_silver"
    case avatarDynamic = "avatar_dynamic"

    public var id: String { rawValue }

    /// 中文名逐字取自 PrivacySettings.kt:16-22 / docs/03-design-system.md §2.2。
    public var title: String {
        switch self {
        case .botanicalJade: return "极光薄荷"
        case .deepSeaBlue: return "深海静蓝"
        case .duskRose: return "暮色玫瑰"
        case .sunsetCoral: return "日落珊瑚"
        case .forestTeal: return "森林青绿"
        case .mistLilac: return "雾紫丁香"
        case .moonlightSilver: return "月光银灰"
        case .avatarDynamic: return "头像动态"
        }
    }

    public var isDynamic: Bool { self == .avatarDynamic }

    // M24：8 槽全部改为上游硬编码值逐字照搬（BotanicalPalette.kt:190-261 的 swatchFor 各分支；
    // 默认色板另有命名常量 :105-108 浅 / :74-77 深）。上游这 8 槽没有任何推导，
    // 因此 iOS 也不再对静态色板做 OKLCH 推导——推导只保留给头像动态色板（:357-424）。

    public var lightAccentHex: UInt32? {
        switch self {
        case .botanicalJade: return 0x2D6A4F   // :192（:105 LightSageAccent）
        case .deepSeaBlue: return 0x1F5B8C     // :202
        case .duskRose: return 0x9F3D5E        // :212
        case .sunsetCoral: return 0xB34D2E     // :222
        case .forestTeal: return 0x1C6B66      // :232
        case .mistLilac: return 0x654EA3       // :242
        case .moonlightSilver: return 0x455360 // :252
        case .avatarDynamic: return nil
        }
    }

    public var lightOnPrimaryHex: UInt32? {
        switch self {
        case .botanicalJade: return 0xFFFFFF   // :193（:106 LightOnSageAccent）
        case .deepSeaBlue: return 0xFFFFFF     // :203
        case .duskRose: return 0xFFFFFF        // :213
        case .sunsetCoral: return 0xFFFFFF     // :223
        case .forestTeal: return 0xFFFFFF      // :233
        case .mistLilac: return 0xFFFFFF       // :243
        case .moonlightSilver: return 0xFFFFFF // :253
        case .avatarDynamic: return nil
        }
    }

    public var lightBorderHex: UInt32? {
        switch self {
        case .botanicalJade: return 0xCBE0D3   // :195（:108 LightSageBorder）
        case .deepSeaBlue: return 0xC5DBEE     // :205
        case .duskRose: return 0xEBCAD6        // :215
        case .sunsetCoral: return 0xF0D2C5     // :225
        case .forestTeal: return 0xC1E0DC      // :235
        case .mistLilac: return 0xD8CEEE       // :245
        case .moonlightSilver: return 0xCFD8DF // :255
        case .avatarDynamic: return nil
        }
    }

    public var lightSoftHex: UInt32? {
        switch self {
        case .botanicalJade: return 0xEAF2EC   // :194（:107 LightSageSoft）
        case .deepSeaBlue: return 0xEAF2FA     // :204
        case .duskRose: return 0xFAEDF2        // :214
        case .sunsetCoral: return 0xFCF0EB     // :224
        case .forestTeal: return 0xE8F4F2      // :234
        case .mistLilac: return 0xF2EEFA       // :244
        case .moonlightSilver: return 0xEDF1F4 // :254
        case .avatarDynamic: return nil
        }
    }

    public var darkAccentHex: UInt32? {
        switch self {
        case .botanicalJade: return 0x7FD1A5   // :196（:74 DarkJadeAccent）
        case .deepSeaBlue: return 0x82C4F8     // :206
        case .duskRose: return 0xF2A1BA        // :216
        case .sunsetCoral: return 0xF5A989     // :226
        case .forestTeal: return 0x76D6CE      // :236
        case .mistLilac: return 0xC4B0F7       // :246
        case .moonlightSilver: return 0xC4D1DC // :256
        case .avatarDynamic: return nil
        }
    }

    public var darkOnPrimaryHex: UInt32? {
        switch self {
        case .botanicalJade: return 0x092016   // :197（:75 DarkOnJadeAccent）
        case .deepSeaBlue: return 0x0A1F33     // :207
        case .duskRose: return 0x330F1B        // :217
        case .sunsetCoral: return 0x33150A     // :227
        case .forestTeal: return 0x082422      // :237
        case .mistLilac: return 0x20143A       // :247
        case .moonlightSilver: return 0x161D24 // :257
        case .avatarDynamic: return nil
        }
    }

    public var darkBorderHex: UInt32? {
        switch self {
        case .botanicalJade: return 0x2D5947   // :199（:77 DarkJadeBorder）
        case .deepSeaBlue: return 0x284D6E     // :209
        case .duskRose: return 0x5D3143        // :219
        case .sunsetCoral: return 0x633B2A     // :229
        case .forestTeal: return 0x265A56      // :239
        case .mistLilac: return 0x49396E       // :249
        case .moonlightSilver: return 0x3C4B58 // :259
        case .avatarDynamic: return nil
        }
    }

    public var darkSoftHex: UInt32? {
        switch self {
        case .botanicalJade: return 0x1B3A2E   // :198（:76 DarkJadeSoft）
        case .deepSeaBlue: return 0x162D42     // :208
        case .duskRose: return 0x381E28        // :218
        case .sunsetCoral: return 0x3A2218     // :228
        case .forestTeal: return 0x153634      // :238
        case .mistLilac: return 0x2B2242       // :248
        case .moonlightSilver: return 0x222B33 // :258
        case .avatarDynamic: return nil
        }
    }
}

/// 一套 accent 四槽（浅/深各一），对应 Android AccentSwatchSpec。
public struct ThemePalette: Codable, Equatable, Sendable {
    public var accentPrimary: SRGBColor
    public var accentOnPrimary: SRGBColor
    public var accentSoft: SRGBColor
    public var accentBorder: SRGBColor

    public init(accentPrimary: SRGBColor, accentOnPrimary: SRGBColor, accentSoft: SRGBColor, accentBorder: SRGBColor) {
        self.accentPrimary = accentPrimary
        self.accentOnPrimary = accentOnPrimary
        self.accentSoft = accentSoft
        self.accentBorder = accentBorder
    }

    /// 显式 CodingKeys（R6）。
    private enum CodingKeys: String, CodingKey {
        case accentPrimary = "accent_primary"
        case accentOnPrimary = "accent_on_primary"
        case accentSoft = "accent_soft"
        case accentBorder = "accent_border"
    }
}

/// 主题引擎：种子色 → accent 四槽，并执行 WCAG 地板校准。
public enum CompanionThemeEngine {
    /// 上游 AvatarDynamicThemeEngine.kt:59-70 的地板与目标值。
    public static let minAccentButtonContrast = 4.5
    public static let minAccentOnCardContrast = 4.5
    public static let targetLightAccentContrast = 5.2
    public static let targetDarkAccentContrast = 5.6

    public static let achromaticChromaThreshold = 0.032
    public static let monochromeFallbackHue = 232.0
    public static let monochromeAccentChroma = 0.022

    /// 浅色卡片 #FFFFFF；深色卡片参考色（上游生成深色卡片 L=0.235，docs/03 §2.1）。
    public static let lightCard = SRGBColor(hex: 0xFFFFFF)
    public static let darkCard = CompanionColorScience.oklchToSRGB(OKLCHColor(l: 0.235, c: 0.016, h: 232))

    /// 单一决策点（M24）：当前有效主题（含 accent 四槽）只由这一条链路决定：
    /// ThemePreference -> resolve(preference:isDark:) -> palette(for:isDark:seed:)。
    /// 上游对应 BotanicalPalette.resolveColors（BotanicalPalette.kt:327-344）：动态种子色非空时
    /// 用动态色板，否则回落所选预设；CompanionSpaceTheme 只在 BotanicalTheme.kt:297-304 调用它一次。
    /// 本函数不做任何 UI/持久化，RootView / ThemeSettingsView / DesignTokens 都从它取色。
    public static func resolve(preference: ThemePreference, isDark: Bool) -> ThemePalette {
        palette(for: preference.theme, isDark: isDark, seed: preference.seedHex.map(SRGBColor.init(hex:)))
    }

    /// 主题 -> 4 槽 accent。theme 与 seed 是唯一输入（上游 forPreset :267-307 / forDynamicSeed :313-321）：
    /// - .avatarDynamic + seed -> 头像动态色板（上游唯一做 OKLCH 推导 + WCAG 校准的路径）；
    /// - 其余（含 .avatarDynamic 无 seed）-> 7 套硬编码静态色板（swatchFor :190-261）。
    public static func palette(for theme: CompanionTheme, isDark: Bool, seed: SRGBColor? = nil) -> ThemePalette {
        if theme.isDynamic, let seed {
            return dynamicPalette(seed: seed, isDark: isDark)
        }
        let preset: CompanionTheme = theme == .avatarDynamic ? .botanicalJade : theme
        return staticPalette(theme: preset, isDark: isDark)
    }

    /// 静态色板：8 槽逐字取上游硬编码值（BotanicalPalette.kt:190-261，默认色板另有 :74-77/:105-108）。
    /// M24 起不再做 OKLCH 推导——上游静态色板没有任何推导，推导能力只保留在 dynamicPalette。
    public static func staticPalette(theme: CompanionTheme, isDark: Bool) -> ThemePalette {
        let primaryHex = isDark ? (theme.darkAccentHex ?? 0x7FD1A5) : (theme.lightAccentHex ?? 0x2D6A4F)
        let onPrimaryHex = isDark ? (theme.darkOnPrimaryHex ?? 0x092016) : (theme.lightOnPrimaryHex ?? 0xFFFFFF)
        let softHex = isDark ? (theme.darkSoftHex ?? 0x1B3A2E) : (theme.lightSoftHex ?? 0xEAF2EC)
        let borderHex = isDark ? (theme.darkBorderHex ?? 0x2D5947) : (theme.lightBorderHex ?? 0xCBE0D3)
        return ThemePalette(
            accentPrimary: SRGBColor(hex: primaryHex),
            accentOnPrimary: SRGBColor(hex: onPrimaryHex),
            accentSoft: SRGBColor(hex: softHex),
            accentBorder: SRGBColor(hex: borderHex)
        )
    }

    /// 动态色板：复刻 generateAccentSwatch(:357-424) 的常量与管线。
    public static func dynamicPalette(seed: SRGBColor, isDark: Bool) -> ThemePalette {
        let raw = CompanionColorScience.sRGBToOKLCH(seed)
        let isMono = raw.c < achromaticChromaThreshold
        let hue = (isMono && raw.c < 0.008) ? monochromeFallbackHue : raw.h
        let lightChroma = isMono ? monochromeAccentChroma : min(max(raw.c, 0.090), 0.155)
        let darkChroma = isMono ? monochromeAccentChroma : min(max(raw.c, 0.085), 0.145)

        let lightSoft = CompanionColorScience.oklchToSRGB(OKLCHColor(l: 0.954, c: min(lightChroma * 0.22, 0.026), h: hue))
        let lightBorder = CompanionColorScience.oklchToSRGB(OKLCHColor(l: 0.872, c: min(lightChroma * 0.36, 0.044), h: hue))
        let darkOnPrimary = CompanionColorScience.oklchToSRGB(OKLCHColor(l: 0.185, c: min(darkChroma * 0.30, 0.032), h: hue))
        let darkSoft = CompanionColorScience.oklchToSRGB(OKLCHColor(l: 0.275, c: min(darkChroma * 0.34, 0.044), h: hue))
        let darkBorder = CompanionColorScience.oklchToSRGB(OKLCHColor(l: 0.395, c: min(darkChroma * 0.44, 0.056), h: hue))

        if isDark {
            let primary = calibrate(hue: hue, chroma: darkChroma, onPrimary: darkOnPrimary, card: darkCard,
                                    target: targetDarkAccentContrast, searchRange: 0.55...0.88, start: 0.78, lightBackground: false)
            return ThemePalette(accentPrimary: primary, accentOnPrimary: darkOnPrimary, accentSoft: darkSoft, accentBorder: darkBorder)
        } else {
            let primary = calibrate(hue: hue, chroma: lightChroma, onPrimary: SRGBColor(hex: 0xFFFFFF), card: lightCard,
                                    target: targetLightAccentContrast, searchRange: 0.30...0.62, start: 0.45, lightBackground: true)
            return ThemePalette(accentPrimary: primary, accentOnPrimary: SRGBColor(hex: 0xFFFFFF), accentSoft: lightSoft, accentBorder: lightBorder)
        }
    }

    /// 对 L 做二分，使 contrast(primary, onPrimary) >= 4.5 且 contrast(primary, card) >= target。
    /// 上游对应 AvatarDynamicThemeEngine.kt:601-714 的校准管线（行为等价，未逐行照抄）。
    public static func calibrate(
        hue: Double, chroma: Double, onPrimary: SRGBColor, card: SRGBColor,
        target: Double, searchRange: ClosedRange<Double>, start: Double, lightBackground: Bool
    ) -> SRGBColor {
        func color(_ l: Double) -> SRGBColor {
            CompanionColorScience.oklchToSRGB(OKLCHColor(l: l, c: chroma, h: hue))
        }
        func satisfies(_ l: Double) -> Bool {
            let c = color(l)
            return CompanionColorScience.contrastRatio(c, onPrimary) >= minAccentButtonContrast
                && CompanionColorScience.contrastRatio(c, card) >= target
        }
        if satisfies(start) { return color(start) }
        var low = searchRange.lowerBound, high = searchRange.upperBound, best = searchRange.lowerBound
        for _ in 0..<24 {
            let mid = (low + high) * 0.5
            if satisfies(mid) {
                best = mid
                if lightBackground { low = mid } else { high = mid }
            } else if lightBackground {
                high = mid
            } else {
                low = mid
            }
        }
        return color(best)
    }
}

/// 用户主题偏好（UserDefaults 非敏感偏好；不含令牌，R7）。
public struct ThemePreference: Codable, Equatable, Sendable {
    public var theme: CompanionTheme
    /// 动态主题种子色（0xRRGGBB）；非动态主题为 nil。
    public var seedHex: UInt32?

    public init(theme: CompanionTheme = .botanicalJade, seedHex: UInt32? = nil) {
        self.theme = theme
        self.seedHex = seedHex
    }

    public static let storageKey = "companion.theme.preference"

    public func palette(isDark: Bool) -> ThemePalette {
        // M24：唯一决策点；调用方不要再复制「动态/静态」分支。
        CompanionThemeEngine.resolve(preference: self, isDark: isDark)
    }

    /// 显式 CodingKeys（R6）。
    private enum CodingKeys: String, CodingKey {
        case theme = "theme"
        case seedHex = "seed_hex"
    }
}
