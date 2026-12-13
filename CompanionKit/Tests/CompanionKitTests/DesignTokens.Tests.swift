import Foundation
import Testing
@testable import CompanionKit

// M21 设计 token 全量复刻 —— 纯逻辑单测（无 UI / 无系统框架）。
// 每个断言都打真实生产类型：SemanticPalette / SRGBAColor / AccentSwatchSpec /
// CornerRadiusToken / TypographyToken / CompanionDesignTokens。

@Suite("M21 设计 token · 计数")
struct DesignTokenCountTests {
    @Test func semanticColorTokenCountIs29() {
        #expect(CompanionDesignTokens.semanticColorCount == 29)
        #expect(SemanticColorToken.allCases.count == 29)
    }

    @Test func cornerRadiusTokenCountIs5() {
        #expect(CompanionDesignTokens.cornerRadiusCount == 5)
    }

    @Test func typographyTokenCountIs12() {
        #expect(CompanionDesignTokens.typographyCount == 12)
    }

    @Test func paletteCoversAll29SlotsForEveryThemeAndMode() {
        for theme in CompanionTheme.allCases {
            for isDark in [false, true] {
                let palette = SemanticPalette.palette(for: theme, isDark: isDark)
                #expect(palette.tokens.count == 29)
                #expect(Set(palette.tokens.map(\.0)) == Set(SemanticColorToken.allCases))
            }
        }
    }
}

@Suite("M21 设计 token · 色值")
struct DesignTokenColorTests {
    private func argb(_ token: SemanticColorToken, isDark: Bool) -> UInt32 {
        SemanticPalette.base(isDark: isDark)[token].argb
    }

    @Test func lightSlotValuesMatchUpstreamBotanicalPalette() {
        #expect(argb(.background, isDark: false) == 0xFFF6F8F5)
        #expect(argb(.surface, isDark: false) == 0xFFEEF3EE)       // 反 M3 惯例，docs/03 §11-4
        #expect(argb(.textPrimary, isDark: false) == 0xFF1B2821)
        #expect(argb(.accentPrimary, isDark: false) == 0xFF2D6A4F)
        #expect(argb(.success, isDark: false) == 0xFF246A4C)
        #expect(argb(.switchThumb, isDark: false) == 0xFFFFFFFF)
    }

    @Test func darkSlotValuesMatchUpstreamBotanicalPalette() {
        #expect(argb(.background, isDark: true) == 0xFF0C1613)
        #expect(argb(.frostedCardStrong, isDark: true) == 0xFF193028)
        #expect(argb(.textPrimary, isDark: true) == 0xFFF5F7F2)
        #expect(argb(.accentPrimary, isDark: true) == 0xFF7FD1A5)
        #expect(argb(.coralAlert, isDark: true) == 0xFFEB8B80)
        #expect(argb(.navIndicator, isDark: true) == 0xFF213F35)
    }

    @Test func navIslandBackgroundPreservesAlphaSlot() {
        let light = SemanticPalette.base(isDark: false)[.navIslandBackground]
        let dark = SemanticPalette.base(isDark: true)[.navIslandBackground]
        #expect(light.argb == 0xFAFFFFFF)          // :116 = 98.0%
        #expect(dark.argb == 0xF513241F)           // :85  = 96.1%
        #expect(abs(light.alpha - 250.0 / 255.0) < 1e-9)
        #expect(abs(dark.alpha - 245.0 / 255.0) < 1e-9)
    }

    @Test func alphaColorRoundTripsThroughARGB() {
        let c = SRGBAColor(argb: 0xFAFFFFFF)
        #expect(c.argb == 0xFAFFFFFF)
        #expect(c.opaqueColor.hex == 0xFFFFFF)
        #expect(SRGBAColor(c.opaqueColor).alpha == 1)
    }

    @Test func translucentIslandCompositesOverPageBackground() {
        let palette = SemanticPalette.base(isDark: true)
        let island = palette[.navIslandBackground]
        let bg = palette[.background].opaqueColor
        let resolved = palette.resolvedColor(.navIslandBackground)
        // source-over：out = src*a + dst*(1-a)，与 Compose Color.compositeOver 同口径。
        let expected = SRGBColor(
            red: island.red * island.alpha + bg.red * (1 - island.alpha),
            green: island.green * island.alpha + bg.green * (1 - island.alpha),
            blue: island.blue * island.alpha + bg.blue * (1 - island.alpha)
        )
        #expect(abs(resolved.red - expected.red) < 1e-12)
        #expect(abs(resolved.green - expected.green) < 1e-12)
        #expect(abs(resolved.blue - expected.blue) < 1e-12)
        #expect(resolved.hex != bg.hex) // 96% 不是全透明，也不是纯色
    }

    @Test func hexStringParsingAcceptsBothFormsAndRejectsGarbage() {
        #expect(SRGBAColor(hexString: "#2D6A4F")?.argb == 0xFF2D6A4F)
        #expect(SRGBAColor(hexString: "2d6a4f")?.argb == 0xFF2D6A4F)
        #expect(SRGBAColor(hexString: "#F513241F")?.argb == 0xF513241F)
        #expect(SRGBAColor(hexString: "#12345") == nil)
        #expect(SRGBAColor(hexString: "#GGGGGG") == nil)
        #expect(SRGBAColor(hexString: "") == nil)
    }

    @Test func unknownTokenNameFallsBack() {
        #expect(CompanionDesignTokens.resolveToken(named: "not_a_token") == .background)
        #expect(CompanionDesignTokens.resolveToken(named: "navIslandBackground") == .navIslandBackground)
        #expect(CompanionDesignTokens.resolveToken(named: "nope", fallback: .coralAlert) == .coralAlert)
        let palette = SemanticPalette.base(isDark: false)
        #expect(palette.color(named: "nope") == palette[.background])
    }

    @Test func overridesIgnoreUnknownKeysAndInvalidValues() {
        let base = SemanticPalette.base(isDark: false)
        let patched = CompanionDesignTokens.applyOverrides(
            ["background": "#000000", "unknownSlot": "#FFFFFF", "textPrimary": "not-a-hex"],
            to: base
        )
        #expect(patched[.background].argb == 0xFF000000)
        #expect(patched[.textPrimary] == base[.textPrimary]) // 非法值回退原值
        #expect(patched.tokens.count == 29)                  // 未知键不增槽
    }

    @Test func allTokensRoundTripThroughOKLCH() {
        let tolerance = 2.0 / 255.0
        for isDark in [false, true] {
            for (token, color) in SemanticPalette.base(isDark: isDark).tokens {
                let roundTripped = CompanionColorScience.oklchToSRGB(
                    CompanionColorScience.sRGBToOKLCH(color.opaqueColor)
                )
                let delta = max(
                    abs(roundTripped.red - color.red),
                    abs(roundTripped.green - color.green),
                    abs(roundTripped.blue - color.blue)
                )
                #expect(delta <= tolerance, "\(token.rawValue) OKLCH 往返超差 \(delta)")
            }
        }
    }

    @Test func textContrastMeetsDocumentedFloors() {
        for isDark in [false, true] {
            let p = SemanticPalette.base(isDark: isDark)
            let bg = p[.background].opaqueColor
            let card = p[.frostedCard].opaqueColor
            for surface in [bg, card] {
                let primary = CompanionColorScience.contrastRatio(p[.textPrimary].opaqueColor, surface)
                let secondary = CompanionColorScience.contrastRatio(p[.textSecondary].opaqueColor, surface)
                let tertiary = CompanionColorScience.contrastRatio(p[.textTertiary].opaqueColor, surface)
                #expect(primary >= 11.0 - 0.01, "主文字对比度 \(primary)")
                #expect(secondary >= 6.2 - 0.01, "次文字对比度 \(secondary)")
                #expect(tertiary >= 4.5 - 0.01, "三级文字对比度 \(tertiary)")
            }
        }
    }
}

@Suite("M21 设计 token · 主题与 AccentSwatchSpec")
struct DesignTokenThemeTests {
    @Test func defaultPaletteAccentMatchesThemeEngineJade() {
        for isDark in [false, true] {
            let base = SemanticPalette.base(isDark: isDark)
            let engine = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: isDark)
            // accentPrimary / accentSoft 走同一份 upstream 静态值；accentOnPrimary / accentBorder
            // 由 M19 引擎按 OKLCH 推导（与 BotanicalPalette.kt:74-77 的硬编码值不等），
            // 本层以 upstream 硬编码为准，故只对 primary/soft 做同源校验。
            #expect(base[.accentPrimary].opaqueColor == engine.accentPrimary)
            #expect(base[.accentSoft].opaqueColor == engine.accentSoft)
            #expect(base[.accentOnPrimary].opaqueColor.hex == (isDark ? 0x092016 : 0xFFFFFF))
            #expect(base[.accentBorder].opaqueColor.hex == (isDark ? 0x2D5947 : 0xCBE0D3))
        }
    }

    @Test func creatingPaletteOnlySwapsAccentFourSlots() {
        let base = SemanticPalette.base(isDark: false)
        for theme in CompanionTheme.allCases where !theme.isDynamic {
            let themed = SemanticPalette.palette(for: theme, isDark: false)
            for token in SemanticColorToken.allCases
            where ![.accentPrimary, .accentOnPrimary, .accentSoft, .accentBorder].contains(token) {
                #expect(themed[token] == base[token], "\(theme.rawValue) 不应改 \(token.rawValue)")
            }
        }
    }

    @Test func sevenStaticPresetsHaveDistinctLightAccents() {
        let accents = CompanionTheme.allCases
            .filter { !$0.isDynamic }
            .map { SemanticPalette.palette(for: $0, isDark: false)[.accentPrimary].argb }
        #expect(accents.count == 7)
        #expect(Set(accents).count == 7)
    }

    @Test func accentSwatchSpecHasEightSlotsAndMatchesPalette() {
        let spec = AccentSwatchSpec.swatch(for: .deepSeaBlue)
        let light = SemanticPalette.palette(for: .deepSeaBlue, isDark: false)
        let dark = SemanticPalette.palette(for: .deepSeaBlue, isDark: true)
        #expect(spec.lightPrimary == light[.accentPrimary].opaqueColor)
        #expect(spec.lightOnPrimary == light[.accentOnPrimary].opaqueColor)
        #expect(spec.lightSoft == light[.accentSoft].opaqueColor)
        #expect(spec.lightBorder == light[.accentBorder].opaqueColor)
        #expect(spec.darkPrimary == dark[.accentPrimary].opaqueColor)
        #expect(spec.darkOnPrimary == dark[.accentOnPrimary].opaqueColor)
        #expect(spec.darkSoft == dark[.accentSoft].opaqueColor)
        #expect(spec.darkBorder == dark[.accentBorder].opaqueColor)
        #expect(spec.lightPrimary.hex == 0x1F5B8C) // BotanicalPalette.kt:202
        #expect(spec.darkPrimary.hex == 0x82C4F8)  // :206
    }

    @Test func accentSwatchSpecCoversAllPresetsIncludingDynamicFallback() {
        for theme in CompanionTheme.allCases {
            let spec = AccentSwatchSpec.swatch(for: theme)
            #expect(spec.lightPrimary != spec.darkPrimary)
        }
        let seeded = AccentSwatchSpec.swatch(for: .avatarDynamic, seed: SRGBColor(hex: 0x3A7BD5))
        #expect(seeded.lightPrimary != seeded.darkPrimary)
        #expect(seeded.darkPrimary.hex != 0x7FD1A5) // 不是默认 jade 兜底
    }
}

@Suite("M21 设计 token · 圆角与字号")
struct DesignTokenShapeTypographyTests {
    @Test func cornerRadiusTokensMatchUpstreamShapes() {
        // M40：对齐上游 beta.3 BotanicalRadius.kt 的谐波 8/12/16/20/24（原 8/12/18/24/30）。
        #expect(CornerRadiusToken.allCases.map(\.points) == [8, 12, 16, 20, 24])
        #expect(CornerRadiusToken.extraLarge.points == 24)
    }

    @Test func businessRadiiMatchComponentCallSites() {
        #expect(BusinessRadius.card == 22)
        #expect(BusinessRadius.bottomSheet == 28)
        #expect(BusinessRadius.pill == 999)
        #expect(BusinessRadius.tabCapsule == 22)
        #expect(BusinessRadius.navIsland == 30)
    }

    @Test func typographySizesMatchUpstreamScale() {
        #expect(TypographyToken.displaySmall.fontSize == 28)
        #expect(TypographyToken.headlineMedium.fontSize == 24)
        #expect(TypographyToken.headlineSmall.fontSize == 20)
        #expect(TypographyToken.titleLarge.fontSize == 18)
        #expect(TypographyToken.titleMedium.fontSize == 16)
        #expect(TypographyToken.titleSmall.fontSize == 14)
        #expect(TypographyToken.bodyLarge.fontSize == 15)
        #expect(TypographyToken.bodyMedium.fontSize == 14)
        #expect(TypographyToken.bodySmall.fontSize == 13)
        #expect(TypographyToken.labelLarge.fontSize == 14)
        #expect(TypographyToken.labelMedium.fontSize == 12)
        #expect(TypographyToken.labelSmall.fontSize == 12)
    }

    @Test func typographyWeightsAndTrackingMatchUpstream() {
        #expect(TypographyToken.displaySmall.weight == .semiBold)
        #expect(TypographyToken.titleSmall.weight == .medium)
        #expect(TypographyToken.bodyMedium.weight == .regular)
        #expect(abs(TypographyToken.displaySmall.tracking - (-0.3)) < 1e-9)
        #expect(abs(TypographyToken.headlineMedium.tracking - (-0.2)) < 1e-9)
        let negative = TypographyToken.allCases.filter { $0.tracking < 0 }
        #expect(negative.count == 2) // 只有 28/24 两档负字距
    }

    @Test func typographyRespectsMinimumFloorAndLineHeight() {
        #expect(TypographyToken.allCases.allSatisfy { $0.fontSize >= 12 })
        #expect(TypographyToken.allCases.allSatisfy { $0.lineHeight > $0.fontSize })
        #expect(TypographyToken.allCases.allSatisfy { $0.lineHeight / $0.fontSize >= 1.25 })
    }
}