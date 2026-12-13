import Foundation
import Testing
@testable import CompanionKit

// M24 双源 tint 统一 —— 断言全部打真实生产类型（CompanionTheme / CompanionThemeEngine /
// ThemePreference / SemanticPalette / AccentSwatchSpec），不在测试里复制计算逻辑。
// 上游证据：7 套静态 8 槽 BotanicalPalette.kt:190-261；默认色板 :74-77（深）/ :105-108（浅）；
// 唯一决策点 :327-344 resolveColors。

@Suite("M24 tint 统一 · 单一决策点")
struct ThemeTintUnificationTests {
    /// 上游 7 套静态色板 8 槽逐字值：
    /// (theme, 浅 primary/onPrimary/soft/border, 深 primary/onPrimary/soft/border)。
    private static let upstream: [
        (CompanionTheme, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)
    ] = [
        (.botanicalJade, 0x2D6A4F, 0xFFFFFF, 0xEAF2EC, 0xCBE0D3, 0x7FD1A5, 0x092016, 0x1B3A2E, 0x2D5947),
        (.deepSeaBlue, 0x1F5B8C, 0xFFFFFF, 0xEAF2FA, 0xC5DBEE, 0x82C4F8, 0x0A1F33, 0x162D42, 0x284D6E),
        (.duskRose, 0x9F3D5E, 0xFFFFFF, 0xFAEDF2, 0xEBCAD6, 0xF2A1BA, 0x330F1B, 0x381E28, 0x5D3143),
        (.sunsetCoral, 0xB34D2E, 0xFFFFFF, 0xFCF0EB, 0xF0D2C5, 0xF5A989, 0x33150A, 0x3A2218, 0x633B2A),
        (.forestTeal, 0x1C6B66, 0xFFFFFF, 0xE8F4F2, 0xC1E0DC, 0x76D6CE, 0x082422, 0x153634, 0x265A56),
        (.mistLilac, 0x654EA3, 0xFFFFFF, 0xF2EEFA, 0xD8CEEE, 0xC4B0F7, 0x20143A, 0x2B2242, 0x49396E),
        (.moonlightSilver, 0x455360, 0xFFFFFF, 0xEDF1F4, 0xCFD8DF, 0xC4D1DC, 0x161D24, 0x222B33, 0x3C4B58),
    ]

    @Test func sevenPresetsMatchUpstreamHexSlotBySlot() {
        for row in Self.upstream {
            let light = CompanionThemeEngine.staticPalette(theme: row.0, isDark: false)
            #expect(light.accentPrimary.hex == row.1)
            #expect(light.accentOnPrimary.hex == row.2)
            #expect(light.accentSoft.hex == row.3)
            #expect(light.accentBorder.hex == row.4)
            let dark = CompanionThemeEngine.staticPalette(theme: row.0, isDark: true)
            #expect(dark.accentPrimary.hex == row.5)
            #expect(dark.accentOnPrimary.hex == row.6)
            #expect(dark.accentSoft.hex == row.7)
            #expect(dark.accentBorder.hex == row.8)
        }
    }

    /// 本任务的原始缺口：jade 的 onPrimary / border 此前是 OKLCH 推导值，不是上游字面量。
    @Test func botanicalJadeOnPrimaryAndBorderAreLiteralUpstreamValues() {
        #expect(CompanionTheme.botanicalJade.lightOnPrimaryHex == 0xFFFFFF) // :106
        #expect(CompanionTheme.botanicalJade.lightBorderHex == 0xCBE0D3)    // :108
        #expect(CompanionTheme.botanicalJade.darkOnPrimaryHex == 0x092016)  // :75
        #expect(CompanionTheme.botanicalJade.darkBorderHex == 0x2D5947)     // :77
        let light = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: false)
        #expect(light.accentPrimary.hex == 0x2D6A4F)
        #expect(light.accentOnPrimary.hex == 0xFFFFFF)
        #expect(light.accentSoft.hex == 0xEAF2EC)
        #expect(light.accentBorder.hex == 0xCBE0D3)
        let dark = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: true)
        #expect(dark.accentPrimary.hex == 0x7FD1A5)
        #expect(dark.accentOnPrimary.hex == 0x092016)
        #expect(dark.accentSoft.hex == 0x1B3A2E)
        #expect(dark.accentBorder.hex == 0x2D5947)
    }

    /// 单一决策点：预设与动态两类输入，ThemePreference 链路与引擎直调必须逐值一致。
    @Test func singleDecisionPointDrivesPresetAndDynamicInputs() {
        for theme in CompanionTheme.allCases where !theme.isDynamic {
            for isDark in [false, true] {
                let preference = ThemePreference(theme: theme)
                let expected = CompanionThemeEngine.staticPalette(theme: theme, isDark: isDark)
                #expect(preference.palette(isDark: isDark) == expected)
                #expect(CompanionThemeEngine.resolve(preference: preference, isDark: isDark) == expected)
                #expect(CompanionThemeEngine.palette(for: theme, isDark: isDark, seed: nil) == expected)
            }
        }
        let seed: UInt32 = 0xE8735A
        for isDark in [false, true] {
            let preference = ThemePreference(theme: .avatarDynamic, seedHex: seed)
            let expected = CompanionThemeEngine.dynamicPalette(seed: SRGBColor(hex: seed), isDark: isDark)
            #expect(preference.palette(isDark: isDark) == expected)
            #expect(CompanionThemeEngine.resolve(preference: preference, isDark: isDark) == expected)
            #expect(CompanionThemeEngine.palette(for: .avatarDynamic, isDark: isDark, seed: SRGBColor(hex: seed)) == expected)
        }
    }

    /// .avatarDynamic 无种子色：决策点、29 槽色板、8 槽 swatch 三层都落到 jade，不各留一份回退。
    @Test func dynamicWithoutSeedFallsBackToJadeThroughEveryLayer() {
        for isDark in [false, true] {
            let jade = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: isDark)
            #expect(ThemePreference(theme: .avatarDynamic).palette(isDark: isDark) == jade)
            #expect(CompanionThemeEngine.palette(for: .avatarDynamic, isDark: isDark, seed: nil) == jade)
            let semantic = SemanticPalette.palette(for: .avatarDynamic, isDark: isDark)
            #expect(semantic[.accentPrimary].opaqueColor == jade.accentPrimary)
            #expect(semantic[.accentOnPrimary].opaqueColor == jade.accentOnPrimary)
            #expect(semantic[.accentSoft].opaqueColor == jade.accentSoft)
            #expect(semantic[.accentBorder].opaqueColor == jade.accentBorder)
        }
        let lightJade = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: false)
        let darkJade = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: true)
        let swatch = AccentSwatchSpec.swatch(for: .avatarDynamic)
        #expect(swatch.lightPrimary == lightJade.accentPrimary)
        #expect(swatch.lightOnPrimary == lightJade.accentOnPrimary)
        #expect(swatch.lightSoft == lightJade.accentSoft)
        #expect(swatch.lightBorder == lightJade.accentBorder)
        #expect(swatch.darkPrimary == darkJade.accentPrimary)
        #expect(swatch.darkOnPrimary == darkJade.accentOnPrimary)
        #expect(swatch.darkSoft == darkJade.accentSoft)
        #expect(swatch.darkBorder == darkJade.accentBorder)
    }

    /// DesignTokens 的 29 槽 accent 四槽只能来自引擎（不允许第二份真源）。
    @Test func semanticPaletteAccentSlotsAreEngineValuesForEveryInput() {
        for theme in CompanionTheme.allCases {
            for isDark in [false, true] {
                for seed in [nil, SRGBColor(hex: 0x5B8DEF)] {
                    let engine = CompanionThemeEngine.palette(for: theme, isDark: isDark, seed: seed)
                    let semantic = SemanticPalette.palette(for: theme, isDark: isDark, seed: seed)
                    #expect(semantic[.accentPrimary].opaqueColor == engine.accentPrimary)
                    #expect(semantic[.accentOnPrimary].opaqueColor == engine.accentOnPrimary)
                    #expect(semantic[.accentSoft].opaqueColor == engine.accentSoft)
                    #expect(semantic[.accentBorder].opaqueColor == engine.accentBorder)
                }
            }
        }
    }

    /// 默认色板 base(isDark:) 也走同一决策点（此前它自带一份 jade 字面量）。
    @Test func basePaletteIsExactlyJadeDecisionPoint() {
        for isDark in [false, true] {
            let base = SemanticPalette.base(isDark: isDark)
            let jade = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: isDark)
            #expect(base[.accentPrimary].opaqueColor == jade.accentPrimary)
            #expect(base[.accentOnPrimary].opaqueColor == jade.accentOnPrimary)
            #expect(base[.accentSoft].opaqueColor == jade.accentSoft)
            #expect(base[.accentBorder].opaqueColor == jade.accentBorder)
        }
    }

    /// 缺失 seed_hex 解码为 nil；未知主题 rawValue 解不出，调用方回落到默认偏好（jade）。
    @Test func missingSeedHexDecodesToNilAndUnknownThemeFallsBackToDefault() throws {
        let json = Data(#"{"theme":"dusk_rose"}"#.utf8)
        let preference = try JSONDecoder().decode(ThemePreference.self, from: json)
        #expect(preference.seedHex == nil)
        #expect(preference.palette(isDark: false) == CompanionThemeEngine.staticPalette(theme: .duskRose, isDark: false))
        #expect(CompanionTheme(rawValue: "not_a_theme") == nil)
        #expect(ThemePreference().theme == .botanicalJade)
        #expect(ThemePreference().palette(isDark: true) == CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: true))
    }
}
