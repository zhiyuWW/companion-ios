import Foundation

/// A14 头像像素采样 → 主题种子色（M28）。
///
/// 逐条复刻上游 `ui/theme/AvatarDynamicThemeEngine.kt:181-288` 的纯计算部分：
/// - `:188` 采样步长 `stride = max(1, pixels.size / MAX_SAMPLE_PIXELS)`，最多 4096 像素（`:74`）；
/// - `:204-205` alpha < 128 的像素跳过；
/// - `:214-237` 有彩色像素按 36 个色相桶 × 2 个明度带 = 72 槽累计，权重 = 明度吸引度 × 彩度权重；
/// - `:240-243` 无任何不透明像素 → 兜底色；
/// - `:245-272` 每个槽至少占不透明像素 2.5%，得分 = sqrt(占比)·(0.45 + avgC·4.2) + 权重占比·0.35；
///   全部不达标 → 灰度兜底（平均 L 夹在 0.35…0.65、C=0.014、H=232°）；
/// - `:274-287` 命中槽取加权平均 L/C/H 作为种子。
///
/// 像素解码（CoreGraphics/ImageIO）只允许在 App 层（R4）；本文件只吃 ARGB 整数数组，可单测。
/// 常量复用 `CompanionThemeEngine`（:334-336 已落地 0.032 / 232° / 0.022，不再造第二份）。
public struct AvatarSeedExtraction: Equatable, Sendable {
    public let seed: SRGBColor
    public let oklch: OKLCHColor
    public let isAchromatic: Bool
    public let sampledPixels: Int

    public init(seed: SRGBColor, oklch: OKLCHColor, isAchromatic: Bool, sampledPixels: Int) {
        self.seed = seed
        self.oklch = oklch
        self.isAchromatic = isAchromatic
        self.sampledPixels = sampledPixels
    }

    /// App 层写 `ThemePreference.seedHex` 用。
    public var seedHex: UInt32 { seed.hex }
}

public enum AvatarSeedSampler {
    /// 上游 `:72` HUE_BINS。
    public static let hueBins = 36
    /// 上游 `:74` MAX_SAMPLE_PIXELS。
    public static let maxSamplePixels = 4096
    /// 上游 `:75` MAX_DECODE_DIMENSION_PX（App 层降采样上限 96px，见 docs/03 §2.3）。
    public static let maxDecodeDimensionPX = 96
    /// 上游 `:73` ACHROMATIC_CHROMA_THRESHOLD。
    public static let achromaticChromaThreshold = CompanionThemeEngine.achromaticChromaThreshold
    /// 上游 `:78` MONOCHROME_FALLBACK_HUE。
    public static let monochromeFallbackHue = CompanionThemeEngine.monochromeFallbackHue
    /// 上游 `:245` 每槽最小占比 2.5%。
    public static let minimumSlotPopulationRatio = 0.025
    /// 上游 `:264` 灰度兜底彩度。
    public static let monochromeFallbackChroma = 0.014

    /// 无像素时的兜底色：复用已落地的静态玉色板主色（不新造颜色）。
    public static var fallbackSeed: SRGBColor {
        CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: false).accentPrimary
    }

    /// 上游 `:188`：采样步长（测试可断言 4096 上限）。
    public static func sampleStride(pixelCount: Int) -> Int {
        max(1, pixelCount / maxSamplePixels)
    }

    /// 纯计算入口：ARGB（0xAARRGGBB）像素数组 → 种子色。
    public static func extractSeed(argbPixels: [UInt32]) -> AvatarSeedExtraction {
        if argbPixels.isEmpty {
            let fallback = fallbackSeed
            return AvatarSeedExtraction(
                seed: fallback,
                oklch: CompanionColorScience.sRGBToOKLCH(fallback),
                isAchromatic: false,
                sampledPixels: 0
            )
        }

        let stride = sampleStride(pixelCount: argbPixels.count)
        let totalSlots = hueBins * 2
        var binCount = [Int](repeating: 0, count: totalSlots)
        var binWeight = [Double](repeating: 0, count: totalSlots)
        var binSumL = [Double](repeating: 0, count: totalSlots)
        var binSumA = [Double](repeating: 0, count: totalSlots)
        var binSumB = [Double](repeating: 0, count: totalSlots)
        var binSumC = [Double](repeating: 0, count: totalSlots)

        var opaqueCount = 0
        var sumGrayL = 0.0

        var index = 0
        while index < argbPixels.count {
            let argb = argbPixels[index]
            index += stride
            let alpha = Double((argb >> 24) & 0xFF)
            if alpha < 128 { continue }

            let color = SRGBColor(
                red: Double((argb >> 16) & 0xFF) / 255.0,
                green: Double((argb >> 8) & 0xFF) / 255.0,
                blue: Double(argb & 0xFF) / 255.0
            )
            let lch = CompanionColorScience.sRGBToOKLCH(color)
            opaqueCount += 1
            sumGrayL += lch.l

            guard lch.c >= achromaticChromaThreshold else { continue }

            let rawBucket = Int((lch.h / 360.0) * Double(hueBins))
            let hueIndex = min(max(rawBucket, 0), hueBins - 1)
            let band = lch.l >= 0.56 ? 1 : 0
            let slot = hueIndex * 2 + band

            // 上游 `:220-226`：中间调最讨喜，接近纯黑/纯白软降权。
            let lightnessAppeal: Double
            if lch.l < 0.14 {
                lightnessAppeal = 0.20
            } else if lch.l > 0.94 {
                lightnessAppeal = 0.22
            } else if lch.l >= 0.30 && lch.l <= 0.78 {
                lightnessAppeal = 1.0
            } else if lch.l < 0.30 {
                lightnessAppeal = 0.20 + 0.80 * ((lch.l - 0.14) / 0.16)
            } else {
                lightnessAppeal = 0.22 + 0.78 * ((0.94 - lch.l) / 0.16)
            }
            // 上游 `:227`：彩度权重 0.35 + C·5.2，上限 1.8。
            let chromaWeight = 0.35 + min(lch.c * 5.2, 1.8)
            let weight = lightnessAppeal * chromaWeight
            let hueRad = lch.h * Double.pi / 180.0

            binCount[slot] += 1
            binWeight[slot] += weight
            binSumL[slot] += lch.l * weight
            binSumA[slot] += (lch.c * cos(hueRad)) * weight
            binSumB[slot] += (lch.c * sin(hueRad)) * weight
            binSumC[slot] += lch.c * weight
        }

        if opaqueCount == 0 {
            let fallback = fallbackSeed
            return AvatarSeedExtraction(
                seed: fallback,
                oklch: CompanionColorScience.sRGBToOKLCH(fallback),
                isAchromatic: false,
                sampledPixels: 0
            )
        }

        let minChromaticPixels = max(1, Int((Double(opaqueCount) * minimumSlotPopulationRatio).rounded()))
        var bestSlot = -1
        var bestScore = -1.0
        for slot in 0..<totalSlots where binCount[slot] >= minChromaticPixels {
            let avgC = binSumC[slot] / max(binWeight[slot], 1e-6)
            let populationRatio = Double(binCount[slot]) / Double(opaqueCount)
            // 上游 `:254`：人口占比与彩度鲜艳度平衡。
            let score = sqrt(populationRatio) * (0.45 + avgC * 4.2)
                + (binWeight[slot] / Double(opaqueCount)) * 0.35
            if score > bestScore {
                bestScore = score
                bestSlot = slot
            }
        }

        if bestSlot < 0 {
            // 上游 `:261-272`：灰度/墨色头像的克制石墨种子色。
            let averageL = min(max(sumGrayL / Double(opaqueCount), 0.35), 0.65)
            let monochrome = OKLCHColor(l: averageL, c: monochromeFallbackChroma, h: monochromeFallbackHue)
            return AvatarSeedExtraction(
                seed: CompanionColorScience.oklchToSRGB(monochrome),
                oklch: monochrome,
                isAchromatic: true,
                sampledPixels: opaqueCount
            )
        }

        let totalWeight = max(binWeight[bestSlot], 1e-6)
        let meanL = min(max(binSumL[bestSlot] / totalWeight, 0.08), 0.94)
        let meanA = binSumA[bestSlot] / totalWeight
        let meanB = binSumB[bestSlot] / totalWeight
        let meanC = (meanA * meanA + meanB * meanB).squareRoot()
        let meanH = ((atan2(meanB, meanA) * 180.0 / Double.pi) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let seedLCH = OKLCHColor(l: meanL, c: meanC, h: meanH)
        return AvatarSeedExtraction(
            seed: CompanionColorScience.oklchToSRGB(seedLCH),
            oklch: seedLCH,
            isAchromatic: meanC < achromaticChromaThreshold,
            sampledPixels: opaqueCount
        )
    }
}
