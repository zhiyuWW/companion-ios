import Foundation
import Testing
@testable import CompanionKit

// M28 设置与主题：通知权限引导 / 本地通知实验室 / 配对排障 / 本地头像与壁纸 / 头像像素取种子色。

@Suite("M28 通知权限引导")
struct NotificationOnboardingTests {
    @Test func authorizedDoesNotPresent() {
        let state = NotificationOnboardingState(permission: .authorized)
        #expect(state.shouldPresent == false)
        #expect(state.isReady)
        #expect(state.steps.count == 1)
        #expect(state.steps[0].id == "done")
        #expect(state.statusTitle == "通知权限已就绪")
    }

    @Test func deniedPresentsTwoStepsWithSettingsHint() {
        let state = NotificationOnboardingState(permission: .denied)
        #expect(state.shouldPresent)
        #expect(state.isReady == false)
        #expect(state.steps.count == 2)
        #expect(state.steps[0].actionLabel == "打开系统设置")
        #expect(state.statusDetail.contains("已拒绝"))
    }

    @Test func provisionalCountsAsGranted() {
        let state = NotificationOnboardingState(permission: .provisional)
        #expect(state.permission.isGranted)
        #expect(state.shouldPresent == false)
    }

    @Test func notDeterminedAsksForSettingsNotAndroidRestrictedSteps() {
        let state = NotificationOnboardingState(permission: .notDetermined)
        #expect(state.shouldPresent)
        #expect(state.steps[0].title == "打开系统通知设置")
        // 如实降级：不伪造 Android 13-16 受限设置文案。
        #expect(state.steps[0].detail.contains("iOS 没有 Android"))
    }

    @Test func headerCopyMatchesSheet() {
        #expect(NotificationOnboardingState.headerTitle == "开启通知权限")
        #expect(NotificationOnboardingState.closeTitle == "关闭")
    }
}

@Suite("M28 本地通知实验室")
struct NotificationLabTests {
    @Test func sevenOfflineSamplesInUpstreamOrder() {
        #expect(NotificationLabCatalog.samples.count == 7)
        #expect(NotificationLabCatalog.samples.first?.id == "rail_12306")
        #expect(NotificationLabCatalog.samples.last?.id == "didi_ride")
        #expect(NotificationLabCatalog.samples.allSatisfy { !$0.chipLabel.isEmpty && !$0.title.isEmpty })
    }

    @Test func bufferCapsAtTwentyAndDropsOldest() {
        var buffer = NotificationLabBuffer()
        let sample = NotificationLabCatalog.samples[0]
        for _ in 0..<25 { buffer.record(sample: sample) }
        #expect(buffer.entries.count == NotificationLabBuffer.maxCapacity)
        #expect(buffer.entries.first?.id == 6)
        #expect(buffer.entries.last?.id == 25)
    }

    @Test func clearDropsEverything() {
        var buffer = NotificationLabBuffer()
        buffer.record(sample: NotificationLabCatalog.samples[0])
        buffer.clear()
        #expect(buffer.entries.isEmpty)
        #expect(buffer.schemaOnlyReport().contains("暂无样本"))
    }

    @Test func reportIsSchemaOnlyWithoutRawText() {
        var buffer = NotificationLabBuffer()
        buffer.record(sample: NotificationLabCatalog.samples[2])
        let report = buffer.schemaOnlyReport()
        #expect(report.contains("仅结构脱敏报告"))
        #expect(report.contains("lengths: titleLen="))
        #expect(report.contains("sample=luckin_pickup"))
        // 零原文：样本标题不得出现在报告里。
        #expect(!report.contains("生椰拿铁"))
    }

    @Test func capacityCopyAndButtonsMatchUpstream() {
        #expect(NotificationLabCopy.subtitle(count: 0) == "仅本机内存缓存 0/20 条 · 关闭即清空零落盘")
        #expect(NotificationLabCopy.copyReportButton == "复制脱敏结构报告")
        #expect(NotificationLabCopy.clearButton == "清空")
        #expect(NotificationLabCopy.emptyTitle == "等待真实通知或点击上方模拟卡片")
    }
}

@Suite("M28 配对排障清单")
struct PairingTroubleshootingTests {
    @Test func sixStaticStepsVerbatim() {
        #expect(PairingTroubleshooting.steps.count == 6)
        #expect(PairingTroubleshooting.steps.map(\.index) == [1, 2, 3, 4, 5, 6])
        #expect(PairingTroubleshooting.steps[0].title == "检查电脑端服务是否正在运行")
        #expect(PairingTroubleshooting.steps[5].title.contains("电池"))
    }

    @Test func noErrorTypeRoutingOrActions() {
        // 上游是静态清单：没有分流字段 / 复制动作，类型面里不应出现这些概念。
        #expect(PairingTroubleshooting.entryTitle == "连不上？查看排查清单")
        #expect(PairingTroubleshooting.headerTitle == "连不上？按这 6 步快速排查")
        #expect(PairingTroubleshooting.closeTitle == "关闭")
    }
}

@Suite("M28 本地头像与日夜壁纸")
struct LocalMediaCropTests {
    @Test func threeTargetsMatchUpstream() {
        #expect(LocalMediaCropTarget.allCases.count == 3)
        #expect(LocalMediaCropTarget.allCases.map(\.fileName) == ["custom_avatar.png", "wallpaper_day.jpg", "wallpaper_night.jpg"])
    }

    @Test func avatarIsCircular512() {
        let avatar = LocalMediaCropTarget.avatar
        #expect(avatar.outputWidth == 512)
        #expect(avatar.outputHeight == 512)
        #expect(avatar.isCircular)
        #expect(avatar.title == "自定义伙伴头像")
    }

    @Test func wallpapersAre1080x1920() {
        for target in [LocalMediaCropTarget.dayWallpaper, .nightWallpaper] {
            #expect(target.outputWidth == 1080)
            #expect(target.outputHeight == 1920)
            #expect(target.isCircular == false)
        }
        #expect(LocalMediaCropTarget.dayWallpaper.subtitle.contains("护眼遮罩"))
        #expect(LocalMediaCropTarget.nightWallpaper.subtitle.contains("柔和暗幕"))
    }

    @Test func rowCopySwitchesOnCustomization() {
        #expect(LocalMediaCopy.subtitle(for: .avatar, isCustomized: true) == "已使用本机自选圆形头像")
        #expect(LocalMediaCopy.subtitle(for: .avatar, isCustomized: false) == "已自动同步电脑端伙伴头像")
        #expect(LocalMediaCopy.subtitle(for: .dayWallpaper, isCustomized: false) == "默认温润浅纸渐变背景")
        #expect(LocalMediaCopy.subtitle(for: .nightWallpaper, isCustomized: false) == "默认深翠暗夜渐变背景")
        #expect(LocalMediaCopy.restoreAvatarAction == "恢复自动同步电脑端头像")
    }

    @Test func storageDirectoryAndKeys() {
        #expect(LocalMediaStorage.directoryName == "custom_media")
        #expect(LocalMediaStorage.storageKey(for: .avatar) == "custom_avatar.png")
        #expect(LocalMediaCropTarget.avatar.pixelSizeText == "512×512")
    }
}

@Suite("M28 头像像素取种子色")
struct AvatarSeedSamplingTests {
    @Test func emptyPixelsFallsBackWithoutSampling() {
        let result = AvatarSeedSampler.extractSeed(argbPixels: [])
        #expect(result.sampledPixels == 0)
        #expect(result.seed == AvatarSeedSampler.fallbackSeed)
    }

    @Test func grayscaleFallsBackToGraphiteHue() {
        let gray = [UInt32](repeating: 0xFF80_8080, count: 64)
        let result = AvatarSeedSampler.extractSeed(argbPixels: gray)
        #expect(result.isAchromatic)
        #expect(result.sampledPixels == 64)
        #expect(result.oklch.c > 0.0139 && result.oklch.c < 0.0141)
        #expect(abs(result.oklch.h - AvatarSeedSampler.monochromeFallbackHue) < 0.5)
    }

    @Test func dominantChromaticHueWins() {
        let red = [UInt32](repeating: 0xFFCC_2222, count: 100)
        let result = AvatarSeedSampler.extractSeed(argbPixels: red)
        #expect(result.isAchromatic == false)
        #expect(result.sampledPixels == 100)
        #expect(result.oklch.h > 10 && result.oklch.h < 60)
        #expect(result.seedHex != 0)
    }

    @Test func transparentPixelsAreSkipped() {
        let transparent = [UInt32](repeating: 0x0000_0000, count: 100)
        let result = AvatarSeedSampler.extractSeed(argbPixels: transparent)
        #expect(result.sampledPixels == 0)
        #expect(result.seed == AvatarSeedSampler.fallbackSeed)
    }

    @Test func stridesCapAtMaxSamplePixels() {
        #expect(AvatarSeedSampler.sampleStride(pixelCount: 1000) == 1)
        #expect(AvatarSeedSampler.sampleStride(pixelCount: 1_000_000) == 244)
        #expect(AvatarSeedSampler.maxSamplePixels == 4096)
        #expect(AvatarSeedSampler.maxDecodeDimensionPX == 96)
        #expect(AvatarSeedSampler.achromaticChromaThreshold == CompanionThemeEngine.achromaticChromaThreshold)
        #expect(AvatarSeedSampler.monochromeFallbackHue == CompanionThemeEngine.monochromeFallbackHue)
    }

    @Test func fallbackSeedIsBotanicalJadeAccentNotNewColor() {
        #expect(
            AvatarSeedSampler.fallbackSeed
                == CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: false).accentPrimary
        )
    }

    @Test func seedHexDrivesDynamicPalette() {
        let result = AvatarSeedSampler.extractSeed(argbPixels: [UInt32](repeating: 0xFF3F_8F7A, count: 32))
        let light = CompanionThemeEngine.dynamicPalette(seed: result.seed, isDark: false)
        let dark = CompanionThemeEngine.dynamicPalette(seed: result.seed, isDark: true)
        #expect(light.accentPrimary != dark.accentPrimary)
        #expect(CompanionColorScience.contrastRatio(light.accentOnPrimary, light.accentPrimary) >= CompanionThemeEngine.minAccentButtonContrast)
    }
}
