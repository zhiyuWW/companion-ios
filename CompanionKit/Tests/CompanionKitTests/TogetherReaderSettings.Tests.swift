import Foundation
import Testing
@testable import CompanionKit

// M48 一起读阅读体验：字号/行距/字体/纸纹/护眼/滚屏的取值域、默认值、持久化与节奏估算。
// 上游证据见 CompanionKit/Sources/CompanionKit/Together/ReaderSettings.swift 文件头（逐行 file:line）。

private func makeReaderDefaults() -> UserDefaults {
    let name = "ReaderSettingsTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite("一起读排版设置（上游同口径）")
struct ReaderSettingsValuesTests {
    @Test func defaultsMatchAndroidPrivacySettings() {
        let settings = ReaderSettings()
        #expect(settings.fontSize == 17)
        #expect(settings.lineSpacing == .comfortable)
        #expect(settings.fontChoice == .system)
        #expect(settings.paperTheme == .xuanPaper)
        #expect(settings.eyeCareFilter == false)
        #expect(settings.autoScroll == false)
    }

    @Test func fontSizeClampsToAndroidRange() {
        #expect(ReaderFontSize.clamp(10) == 14)
        #expect(ReaderFontSize.clamp(30) == 24)
        #expect(ReaderFontSize.clamp(17) == 17)
        #expect(ReaderFontSize.clamp(Double.nan) == 17)
        #expect(ReaderFontSize.clamp(Double.infinity) == 17)
    }

    @Test func adjustingFontSizeStepsByOneAndAHalfAndClamps() {
        #expect(ReaderSettings().adjustingFontSize(by: 1.5).fontSize == 18.5)
        #expect(ReaderSettings(fontSize: 23).adjustingFontSize(by: 1.5).fontSize == 24)
        #expect(ReaderSettings(fontSize: 14).adjustingFontSize(by: -1.5).fontSize == 14)
        // 越界入参先被夹回取值域再叠加，不会一次跳到域外。
        #expect(ReaderSettings(fontSize: 99).adjustingFontSize(by: 1.5).fontSize == 24)
    }

    @Test func lineSpacingMatchesAndroidMultipliers() {
        #expect(ReaderLineSpacing.compact.multiplier == 1.4)
        #expect(ReaderLineSpacing.comfortable.multiplier == 1.7)
        #expect(ReaderLineSpacing.spacious.multiplier == 2.0)
        #expect(ReaderLineSpacing.allCases.map(\.title) == ["紧凑", "舒适", "宽松"])
    }

    @Test func fontChoiceTitlesMatchAndroid() {
        #expect(ReaderFontChoice.allCases.map(\.title) == ["系统", "宋体", "黑体"])
        #expect(ReaderFontChoice.system.isSerif == false)
        #expect(ReaderFontChoice.serif.isSerif == true)
        // 上游 SYSTEM(Default) 与 SANS(SansSerif) 同落无衬线族，iOS 同样不区分衬线。
        #expect(ReaderFontChoice.sans.isSerif == false)
    }

    @Test func paperThemeTitlesMatchAndroid() {
        #expect(ReaderPaperTheme.allCases.map(\.title) == ["宣纸", "暖杏", "松绿", "夜墨"])
        #expect(ReaderPaperTheme.xuanPaper.isDark == false)
        #expect(ReaderPaperTheme.warmApricot.isDark == false)
        #expect(ReaderPaperTheme.pineGreen.isDark == false)
        #expect(ReaderPaperTheme.nightInk.isDark == true)
    }

    @Test func lineHeightIsFontSizeTimesMultiplier() {
        // 上游 ReadTogetherScreen.kt:524-526：lineHeight = fontSizeSp × multiplier。
        let settings = ReaderSettings(fontSize: 20, lineSpacing: .comfortable)
        #expect(abs(settings.lineHeight - 34) < 0.0001)
        #expect(abs(ReaderSettings(fontSize: 14, lineSpacing: .compact).lineHeight - 19.6) < 0.0001)
    }

    @Test func lineSpacingExtraKeepsBreathingRoom() {
        // 系统单行行高 ≈ 1.2 × 字号；额外行距 = 字号 × (倍率 − 1.2)，下限 0。
        #expect(abs(ReaderSettings(fontSize: 17, lineSpacing: .comfortable).lineSpacingExtra - 8.5) < 0.0001)
        #expect(abs(ReaderSettings(fontSize: 17, lineSpacing: .compact).lineSpacingExtra - 3.4) < 0.0001)
        #expect(abs(ReaderSettings(fontSize: 14, lineSpacing: .spacious).lineSpacingExtra - 11.2) < 0.0001)
        // 三档倍率都 > 1.2，额外行距恒为正；取值域内任取字号都不得为负。
        for spacing in ReaderLineSpacing.allCases {
            for size in [14.0, 17.0, 20.0, 24.0] {
                #expect(ReaderSettings(fontSize: size, lineSpacing: spacing).lineSpacingExtra >= 0)
            }
        }
    }

    @Test func eyeCareOverlayMatchesAndroidWarmTint() {
        // ReadTogetherScreen.kt:604-611：Color(0x22FFAC41)。
        let overlay = ReaderSettings.eyeCareOverlay
        #expect(overlay.argb == 0x22FFAC41)
        #expect(abs(overlay.alpha - 34.0 / 255.0) < 0.0001)
        #expect(abs(overlay.red - 1.0) < 0.0001)
    }

    @Test func adjustingFontSizeLeavesOtherFieldsUntouched() {
        let original = ReaderSettings(
            fontSize: 18,
            lineSpacing: .spacious,
            fontChoice: .serif,
            paperTheme: .warmApricot,
            eyeCareFilter: true,
            autoScroll: true
        )
        let adjusted = original.adjustingFontSize(by: -1.5)
        #expect(adjusted.fontSize == 16.5)
        #expect(adjusted.lineSpacing == .spacious)
        #expect(adjusted.fontChoice == .serif)
        #expect(adjusted.paperTheme == .warmApricot)
        #expect(adjusted.eyeCareFilter == true)
        #expect(adjusted.autoScroll == true)
    }
}

@Suite("一起读纸纹配色（上游 4 套 × 5 色逐字）")
struct ReaderPaperPaletteTests {
    @Test func xuanPaperMatchesAndroidHex() {
        let p = ReaderPaperTheme.xuanPaper.palette
        #expect(p.background == SRGBAColor(hex: 0xF8F4EA))
        #expect(p.surface == SRGBAColor(hex: 0xFDFBF5))
        #expect(p.textPrimary == SRGBAColor(hex: 0x24211C))
        #expect(p.textSecondary == SRGBAColor(hex: 0x5D564B))
        #expect(p.border == SRGBAColor(hex: 0xE5DEC9))
    }

    @Test func warmApricotMatchesAndroidHex() {
        let p = ReaderPaperTheme.warmApricot.palette
        #expect(p.background == SRGBAColor(hex: 0xF5E9D3))
        #expect(p.surface == SRGBAColor(hex: 0xFAF2E3))
        #expect(p.textPrimary == SRGBAColor(hex: 0x2E2419))
        #expect(p.textSecondary == SRGBAColor(hex: 0x675442))
        #expect(p.border == SRGBAColor(hex: 0xE1CFAF))
    }

    @Test func pineGreenMatchesAndroidHex() {
        let p = ReaderPaperTheme.pineGreen.palette
        #expect(p.background == SRGBAColor(hex: 0xE7F0E6))
        #expect(p.surface == SRGBAColor(hex: 0xF2F7F1))
        #expect(p.textPrimary == SRGBAColor(hex: 0x1C2B22))
        #expect(p.textSecondary == SRGBAColor(hex: 0x476052))
        #expect(p.border == SRGBAColor(hex: 0xC8DEC9))
    }

    @Test func nightInkMatchesAndroidHex() {
        let p = ReaderPaperTheme.nightInk.palette
        #expect(p.background == SRGBAColor(hex: 0x121715))
        #expect(p.surface == SRGBAColor(hex: 0x19221E))
        #expect(p.textPrimary == SRGBAColor(hex: 0xDFE7E2))
        #expect(p.textSecondary == SRGBAColor(hex: 0x9EB0A6))
        #expect(p.border == SRGBAColor(hex: 0x283730))
    }

    @Test func settingsPaletteFollowsSelectedTheme() {
        #expect(ReaderSettings(paperTheme: .pineGreen).palette == ReaderPaperTheme.pineGreen.palette)
        #expect(ReaderSettings().palette == ReaderPaperTheme.xuanPaper.palette)
    }
}

@Suite("一起读自动滚屏节奏（上游 45ms × 2.2px）")
struct ReaderAutoScrollTests {
    @Test func constantsMatchAndroidScrollLoop() {
        // ReadTogetherScreen.kt:239-246：delay(45L) + scrollBy(2.2f)。
        #expect(ReaderAutoScroll.tickMilliseconds == 45)
        #expect(ReaderAutoScroll.pointsPerTick == 2.2)
        #expect(abs(ReaderAutoScroll.pointsPerSecond - 2.2 * 1000.0 / 45.0) < 0.0001)
        #expect(ReaderAutoScroll.pointsPerSecond > 48 && ReaderAutoScroll.pointsPerSecond < 50)
    }

    @Test func characterWidthSeparatesFullWidthAndLatin() {
        #expect(ReaderAutoScroll.characterWidth("中") == 1.0)
        #expect(ReaderAutoScroll.characterWidth("，") == 1.0)
        #expect(ReaderAutoScroll.characterWidth("A") == 0.5)
        #expect(ReaderAutoScroll.characterWidth(" ") == 0.5)
    }

    @Test func estimatedLineCountRoundsUpAndNeverZero() {
        // 一行恰好 10 个全角字：字号 17、行宽 170 → 1 行。
        let tenCJK = String(repeating: "字", count: 10)
        #expect(ReaderAutoScroll.estimatedLineCount(text: tenCJK, fontSize: 17, lineWidthPoints: 170) == 1)
        // 11 个字 → 2 行（向上取整）。
        #expect(ReaderAutoScroll.estimatedLineCount(text: tenCJK + "字", fontSize: 17, lineWidthPoints: 170) == 2)
        // 空段落仍算 1 行，避免时长为 0 造成连滚。
        #expect(ReaderAutoScroll.estimatedLineCount(text: "", fontSize: 17, lineWidthPoints: 170) == 1)
        // 非法行宽（0）不崩，回落 1 行。
        #expect(ReaderAutoScroll.estimatedLineCount(text: tenCJK, fontSize: 17, lineWidthPoints: 0) == 1)
    }

    @Test func dwellSecondsFollowsHeightOverSpeedAndClamps() {
        // 与真实段落高度解耦：用「段高 = 行数 × 字号 × 倍率」验算 dwell = (段高 + 16) / 48.9。
        let text = String(repeating: "字", count: 40)   // 字号 17、行宽 340：40 字 → 2 行
        let lines = ReaderAutoScroll.estimatedLineCount(text: text, fontSize: 17, lineWidthPoints: 340)
        #expect(lines == 2)
        let height = ReaderAutoScroll.estimatedHeight(
            text: text,
            fontSize: 17,
            lineSpacing: .comfortable,
            lineWidthPoints: 340
        )
        #expect(abs(height - 2 * 17 * 1.7) < 0.0001)
        let expected = (height + ReaderAutoScroll.paragraphSpacingPoints) / ReaderAutoScroll.pointsPerSecond
        let dwell = ReaderAutoScroll.dwellSeconds(
            text: text,
            fontSize: 17,
            lineSpacing: .comfortable,
            lineWidthPoints: 340
        )
        #expect(abs(dwell - max(expected, ReaderAutoScroll.minimumDwellSeconds)) < 0.0001)
        #expect(dwell >= ReaderAutoScroll.minimumDwellSeconds)
    }

    @Test func dwellSecondsIsClampedForHugeParagraphs() {
        // 超长段落（10000 字）也不会给到几分钟的动画时长。
        let huge = String(repeating: "字", count: 10_000)
        let dwell = ReaderAutoScroll.dwellSeconds(
            text: huge,
            fontSize: 24,
            lineSpacing: .spacious,
            lineWidthPoints: 320
        )
        #expect(dwell == ReaderAutoScroll.maximumDwellSeconds)
    }
}

@Suite("一起读阅读设置持久化")
struct ReaderSettingsStoreTests {
    @Test func defaultsWhenNothingStored() {
        let store = ReaderSettingsStore(defaults: makeReaderDefaults())
        #expect(store.load() == ReaderSettings())
    }

    @Test func roundTripKeepsEveryField() {
        let store = ReaderSettingsStore(defaults: makeReaderDefaults())
        let value = ReaderSettings(
            fontSize: 22,
            lineSpacing: .spacious,
            fontChoice: .serif,
            paperTheme: .nightInk,
            eyeCareFilter: true,
            autoScroll: true
        )
        store.save(value)
        #expect(store.load() == value)
    }

    @Test func corruptDataFallsBackToDefaults() {
        let defaults = makeReaderDefaults()
        defaults.set(Data("not json".utf8), forKey: ReaderSettingsStore.dataKey)
        let store = ReaderSettingsStore(defaults: defaults)
        #expect(store.load() == ReaderSettings())
    }

    @Test func missingFieldsAreFilledWithDefaults() {
        let partial = Data(#"{"paperTheme":"nightInk"}"#.utf8)
        let decoded = ReaderSettingsStore.decode(partial)
        #expect(decoded.paperTheme == .nightInk)
        #expect(decoded.fontSize == 17)
        #expect(decoded.lineSpacing == .comfortable)
        #expect(decoded.eyeCareFilter == false)
    }

    @Test func unknownEnumRawValueFallsBackPerFieldWithoutLosingOthers() {
        // 单个枚举值损坏只回落该字段，其余字段保留（不整份重置）。
        let data = Data(#"{"fontSize":20,"lineSpacing":"giant","paperTheme":"nightInk","autoScroll":true}"#.utf8)
        let decoded = ReaderSettingsStore.decode(data)
        #expect(decoded.lineSpacing == .comfortable)
        #expect(decoded.fontSize == 20)
        #expect(decoded.paperTheme == .nightInk)
        #expect(decoded.autoScroll == true)
    }

    @Test func malformedScalarKeepsOtherPreferences() {
        for key in ["fontSize", "eyeCareFilter", "autoScroll"] {
            let data = Data(#"{"paperTheme":"nightInk","\#(key)":"bad"}"#.utf8)
            #expect(ReaderSettingsStore.decode(data) == ReaderSettings(paperTheme: .nightInk))
        }
    }

    @Test func outOfRangeFontSizeIsClampedOnDecode() {
        let tooBig = ReaderSettingsStore.decode(Data(#"{"fontSize":99}"#.utf8))
        #expect(tooBig.fontSize == 24)
        let tooSmall = ReaderSettingsStore.decode(Data(#"{"fontSize":3}"#.utf8))
        #expect(tooSmall.fontSize == 14)
    }

    @Test func saveSanitizesBeforeWriting() {
        let defaults = makeReaderDefaults()
        let store = ReaderSettingsStore(defaults: defaults)
        var settings = ReaderSettings()
        settings.fontSize = 500
        store.save(settings)
        #expect(store.load().fontSize == 24)
    }

    @Test func jsonRoundTripUsesStableRawValues() throws {
        let value = ReaderSettings(
            fontSize: 19,
            lineSpacing: .compact,
            fontChoice: .sans,
            paperTheme: .warmApricot,
            eyeCareFilter: true,
            autoScroll: false
        )
        let data = try JSONEncoder().encode(value)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("compact"))
        #expect(text.contains("warmApricot"))
        #expect(text.contains("sans"))
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: data)
        #expect(decoded == value)
    }
}
