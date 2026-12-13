import SwiftUI
import CompanionKit

/// M21：Android DesignSystem token → SwiftUI 的生产接线。
///
/// 上游证据（/tmp/companion_android，只读）：
/// BotanicalPalette.kt:17-48（29 语义色槽）/ :50-59（AccentSwatchSpec 8 槽）/
/// BotanicalMotion.kt:101-107（5 档圆角）/ BotanicalTheme.kt:102-177（12 档字号）。
/// token 值与换算全在 CompanionKit/DesignSystem/DesignTokens.swift（纯逻辑，R4）；
/// 本文件只把纯值转成 SwiftUI 类型，禁止在此新增 hex 或字号。
enum DesignTokens {
    static func palette(theme: CompanionTheme, isDark: Bool, seed: UInt32?) -> SemanticPalette {
        SemanticPalette.palette(for: theme, isDark: isDark, seed: seed.map(SRGBColor.init(hex:)))
    }

    /// 29 语义色之一（带 alpha 的 navIslandBackground 保留 opacity）。
    static func color(
        _ token: SemanticColorToken,
        theme: CompanionTheme,
        isDark: Bool,
        seed: UInt32? = nil
    ) -> Color {
        let value = palette(theme: theme, isDark: isDark, seed: seed)[token]
        return Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
    }

    /// M48：Kit 的护眼纸纹配色（SRGBAColor）→ SwiftUI Color。纸纹 5 色不在 29 语义槽内
    /// （上游 ReadTogetherScreen.kt:121-158 的读者本地色），但仍集中在此转换，视图层不出现 hex。
    static func color(_ value: SRGBAColor) -> Color {
        Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
    }

    /// M24：全局 tint 的唯一取色口。RootView 与设置页都走这里，
    /// 底层是 CompanionThemeEngine.resolve（上游 BotanicalPalette.kt:327-344 的单一决策点）。
    static func tintColor(theme: CompanionTheme, isDark: Bool, seed: UInt32?) -> Color {
        color(.accentPrimary, theme: theme, isDark: isDark, seed: seed)
    }

    /// 全部 29 槽，供设置页 token 走查按槽序渲染。
    static func allColors(
        theme: CompanionTheme,
        isDark: Bool,
        seed: UInt32? = nil
    ) -> [(SemanticColorToken, Color)] {
        let palette = palette(theme: theme, isDark: isDark, seed: seed)
        return SemanticColorToken.allCases.map { token in
            let value = palette[token]
            return (token, Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.alpha))
        }
    }

    static func cornerRadius(_ token: CornerRadiusToken) -> CGFloat {
        CGFloat(token.points)
    }

    /// 12 档字号 → SwiftUI Font；字距由 tracking(_:) 单独给出（SwiftUI 只能贴在 Text 上）。
    static func font(_ token: TypographyToken) -> Font {
        Font.system(size: CGFloat(token.fontSize), weight: uiWeight(token.weight))
    }

    static func tracking(_ token: TypographyToken) -> CGFloat {
        CGFloat(token.tracking)
    }

    private static func uiWeight(_ token: FontWeightToken) -> Font.Weight {
        switch token {
        case .regular: return .regular
        case .medium: return .medium
        case .semiBold: return .semibold
        }
    }
}

/// 顶层 iOS 美学光学玻璃卡片修饰器：
/// - 严格遵循纯浅色（Glacier Porcelain）/ 纯深色（Deep Obsidian）Apple Liquid Glass 层次；
/// - 自动联动 PowerMotionController：标准模式呈精雕高光折射描边与柔和景深，低电量/省电模式自动降级为轻量化静态表面零额外离屏开销。
struct CompanionGlassCard: ViewModifier {
    var cornerRadius: CGFloat = 24
    var padding: CGFloat = 18
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let rich = PowerMotionController.shared.state.useRichGlassSpecularity
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if rich {
                    shape.fill(.ultraThinMaterial)
                } else {
                    shape.fill(Color(.secondarySystemGroupedBackground))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [Color.white.opacity(rich ? 0.24 : 0.12), Color.white.opacity(0.04)]
                            : [Color.white.opacity(rich ? 0.85 : 0.45), Color.black.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            )
            .shadow(
                color: Color.black.opacity(rich ? (isDark ? 0.28 : 0.07) : 0.03),
                radius: rich ? 16 : 6,
                x: 0,
                y: rich ? 7 : 2
            )
    }
}

/// 灵动弹性按压微交互按钮样式（Apple 物理弹簧手感，低电量/减弱动态自动收敛为平滑微反馈）。
struct CompanionSpringPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let motion = PowerMotionController.shared
        let calm = motion.state.isPowerSavingActive || motion.state.reduceMotionEnabled
        configuration.label
            .scaleEffect(configuration.isPressed ? (calm ? 0.985 : 0.962) : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(motion.snappySpring, value: configuration.isPressed)
    }
}

extension View {
    func companionGlassCard(cornerRadius: CGFloat = 24, padding: CGFloat = 18) -> some View {
        modifier(CompanionGlassCard(cornerRadius: cornerRadius, padding: padding))
    }
}
