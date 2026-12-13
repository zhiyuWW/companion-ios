import Foundation

// 一起读「阅读体验」设置（纯逻辑，R4：无 SwiftUI/UIKit/AppKit）。
//
// 上游真源（/tmp/companion_android，只读；行号即当前 checkout）：
// - 取值域/默认值：core/model/PrivacySettings.kt:285-290（readerFontSizeSp 17f、readerLineSpacing
//   COMFORTABLE、readerFontChoice SYSTEM、readerPaperTheme XUAN_PAPER、readerEyeCareFilter false、
//   readerAutoScroll false）；enum 定义 :85-101。
// - 持久化：core/datastore/PrivacySettingsStore.kt:451-457 七个独立键；字数码率在 :227 / :375 夹取 14…24。
// - 字号步进：feature/together/ReadTogetherViewModel.kt:794-800（±1.5sp 后 coerceIn(14f, 24f)）。
// - 行距倍率：PrivacySettings.kt:85-89（COMPACT 1.4 / COMFORTABLE 1.7 / SPACIOUS 2.0）。
// - 纸纹配色：feature/together/ReadTogetherScreen.kt:121-158（4 套 × 5 色，纯色无纹理资源）。
// - 护眼暖光滤镜：ReadTogetherScreen.kt:604-611（整屏 0x22FFAC41 半透明覆盖，非色温滑杆）。
// - 自动滚屏：ReadTogetherScreen.kt:239-246（每 45ms scrollBy(2.2f)）；正文行高 :524-526
//   （lineHeight = fontSizeSp × lineSpacing.multiplier）。
// - iOS 无等价能力的项：音量键翻页（上游 PrivacySettings.kt:291 readerVolumeKeyPageTurn）——
//   系统不向 App 暴露音量键事件，如实不实现，不伪造开关。

// MARK: - 字号

/// 正文字号取值域（上游 14…24sp、步进 1.5、默认 17）。
public enum ReaderFontSize {
    public static let minimum: Double = 14
    public static let maximum: Double = 24
    public static let step: Double = 1.5
    public static let defaultValue: Double = 17

    /// 夹取到 14…24；非有限值回落默认值（上游 coerceIn(14f, 24f)）。
    public static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        return min(max(value, minimum), maximum)
    }

    /// 当前值上叠加步进后夹取（上游 adjustFontSize(±1.5)）。
    public static func adjusted(_ value: Double, by delta: Double) -> Double {
        let safeDelta = delta.isFinite ? delta : 0
        return clamp(clamp(value) + safeDelta)
    }
}

// MARK: - 行距

/// 行距三档（上游 ReaderLineSpacing，倍率乘字号得到**总行高**）。
public enum ReaderLineSpacing: String, Codable, CaseIterable, Sendable {
    case compact
    case comfortable
    case spacious

    public static let defaultValue: ReaderLineSpacing = .comfortable

    public var title: String {
        switch self {
        case .compact: return "紧凑"
        case .comfortable: return "舒适"
        case .spacious: return "宽松"
        }
    }

    public var multiplier: Double {
        switch self {
        case .compact: return 1.4
        case .comfortable: return 1.7
        case .spacious: return 2.0
        }
    }
}

// MARK: - 字体样式

/// 字体样式三档（上游 ReaderFontChoice：SYSTEM/SERIF/SANS）。
///
/// 上游把 SERIF 映射到 FontFamily.Serif，SYSTEM(Default) 与 SANS(SansSerif) 在
/// Android 上落到同一无衬线族（ReadTogetherScreen.kt:445-449）；iOS 用系统字体栈
/// （SF Pro + PingFang SC）对应 DEFAULT/SANS、.serif 对应宋体族，不内嵌字体。
public enum ReaderFontChoice: String, Codable, CaseIterable, Sendable {
    case system
    case serif
    case sans

    public static let defaultValue: ReaderFontChoice = .system

    public var title: String {
        switch self {
        case .system: return "系统"
        case .serif: return "宋体"
        case .sans: return "黑体"
        }
    }

    /// 是否使用衬线族（App 层据此选 SwiftUI Font.Design；纯逻辑不引 SwiftUI）。
    public var isSerif: Bool { self == .serif }
}

// MARK: - 纸纹主题

/// 一套护眼纸纹配色（上游 ReaderPaperColors，5 色；「纸纹」是纯色建模，无纹理资源）。
public struct ReaderPaperPalette: Equatable, Sendable {
    public let background: SRGBAColor
    public let surface: SRGBAColor
    public let textPrimary: SRGBAColor
    public let textSecondary: SRGBAColor
    public let border: SRGBAColor

    public init(
        background: SRGBAColor,
        surface: SRGBAColor,
        textPrimary: SRGBAColor,
        textSecondary: SRGBAColor,
        border: SRGBAColor
    ) {
        self.background = background
        self.surface = surface
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.border = border
    }
}

/// 护眼纸纹主题四档（上游 ReaderPaperTheme：宣纸/暖杏/松绿/夜墨）。
public enum ReaderPaperTheme: String, Codable, CaseIterable, Sendable {
    case xuanPaper
    case warmApricot
    case pineGreen
    case nightInk

    public static let defaultValue: ReaderPaperTheme = .xuanPaper

    public var title: String {
        switch self {
        case .xuanPaper: return "宣纸"
        case .warmApricot: return "暖杏"
        case .pineGreen: return "松绿"
        case .nightInk: return "夜墨"
        }
    }

    /// 深色纸纹（夜墨）需要深色导航栏配色，其余按浅色渲染。
    public var isDark: Bool { self == .nightInk }

    /// 逐字对齐上游 ReadTogetherScreen.kt:121-158 的 5 色（0xRRGGBB）。
    public var palette: ReaderPaperPalette {
        switch self {
        case .xuanPaper:
            return ReaderPaperPalette(
                background: SRGBAColor(hex: 0xF8F4EA),
                surface: SRGBAColor(hex: 0xFDFBF5),
                textPrimary: SRGBAColor(hex: 0x24211C),
                textSecondary: SRGBAColor(hex: 0x5D564B),
                border: SRGBAColor(hex: 0xE5DEC9)
            )
        case .warmApricot:
            return ReaderPaperPalette(
                background: SRGBAColor(hex: 0xF5E9D3),
                surface: SRGBAColor(hex: 0xFAF2E3),
                textPrimary: SRGBAColor(hex: 0x2E2419),
                textSecondary: SRGBAColor(hex: 0x675442),
                border: SRGBAColor(hex: 0xE1CFAF)
            )
        case .pineGreen:
            return ReaderPaperPalette(
                background: SRGBAColor(hex: 0xE7F0E6),
                surface: SRGBAColor(hex: 0xF2F7F1),
                textPrimary: SRGBAColor(hex: 0x1C2B22),
                textSecondary: SRGBAColor(hex: 0x476052),
                border: SRGBAColor(hex: 0xC8DEC9)
            )
        case .nightInk:
            return ReaderPaperPalette(
                background: SRGBAColor(hex: 0x121715),
                surface: SRGBAColor(hex: 0x19221E),
                textPrimary: SRGBAColor(hex: 0xDFE7E2),
                textSecondary: SRGBAColor(hex: 0x9EB0A6),
                border: SRGBAColor(hex: 0x283730)
            )
        }
    }
}

// MARK: - 自动滚屏节奏

/// 自动滚屏的节奏常量与「按段落线性推进」的时长估算。
///
/// 上游是 Compose LazyListState.scrollBy(2.2f) 每 45ms 一次（ReadTogetherScreen.kt:241-244），
/// 即 2.2 × (1000/45) ≈ 48.9 pt/s 的像素级连续滚动。SwiftUI 侧要同时保住
/// ScrollPosition.viewID 驱动的段落进度上报（进度同步 / 远端跟随），因此不做像素偏移，
/// 而是按「一段线性动画 = 一段的高度 ÷ 速度」推进，观感速度与上游同口径。
public enum ReaderAutoScroll {
    /// 上游 tick 间隔（毫秒）。
    public static let tickMilliseconds: Int = 45
    /// 上游每 tick 前进的像素。
    public static let pointsPerTick: Double = 2.2
    /// 上游等效速度：2.2 × 1000 / 45 ≈ 48.9 pt/s。
    public static var pointsPerSecond: Double {
        pointsPerTick * 1000 / Double(tickMilliseconds)
    }

    /// 单次推进动画的最短/最长时长（秒）：太短会突跳，太长会让人以为卡死。
    public static let minimumDwellSeconds: Double = 0.6
    public static let maximumDwellSeconds: Double = 30

    /// 段落之外的行距（iOS LazyVStack 的段间距，见 ReadTogetherView 的 spacing 16）。
    public static let paragraphSpacingPoints: Double = 16

    /// 全角（CJK/全宽标点）按 1 个字号宽、其余按 0.5 个字号宽估算行宽占用。
    public static func characterWidth(_ character: Character) -> Double {
        guard let scalar = character.unicodeScalars.first else { return 0.5 }
        let value = scalar.value
        let isFullWidth =
            (0x1100...0x115F).contains(value) ||   // Hangul Jamo
            (0x2E80...0xA4CF).contains(value) ||   // CJK Radicals … Yi
            (0xAC00...0xD7A3).contains(value) ||   // Hangul Syllables
            (0xF900...0xFAFF).contains(value) ||   // CJK Compatibility Ideographs
            (0xFE30...0xFE4F).contains(value) ||   // CJK Compatibility Forms
            (0xFF00...0xFF60).contains(value) ||   // Fullwidth Forms
            (0xFFE0...0xFFE6).contains(value)      // Fullwidth Signs
        return isFullWidth ? 1.0 : 0.5
    }

    /// 估算行数：总占宽 ÷ 可视行宽，向上取整，至少 1 行。
    public static func estimatedLineCount(text: String, fontSize: Double, lineWidthPoints: Double) -> Int {
        guard fontSize > 0, lineWidthPoints > 0 else { return 1 }
        let totalWidth = text.reduce(0.0) { $0 + characterWidth($1) * fontSize }
        return max(1, Int((totalWidth / lineWidthPoints).rounded(.up)))
    }

    /// 估算一段的高度（行数 × 字号 × 行距倍率）。
    public static func estimatedHeight(
        text: String,
        fontSize: Double,
        lineSpacing: ReaderLineSpacing,
        lineWidthPoints: Double
    ) -> Double {
        let lines = Double(estimatedLineCount(text: text, fontSize: fontSize, lineWidthPoints: lineWidthPoints))
        return lines * fontSize * lineSpacing.multiplier
    }

    /// 一段的推进时长（秒）= (段高 + 段间距) ÷ 速度，夹在 0.6…30s。
    public static func dwellSeconds(
        text: String,
        fontSize: Double,
        lineSpacing: ReaderLineSpacing,
        lineWidthPoints: Double
    ) -> Double {
        let height = estimatedHeight(
            text: text,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            lineWidthPoints: lineWidthPoints
        ) + paragraphSpacingPoints
        let raw = height / pointsPerSecond
        return min(max(raw, minimumDwellSeconds), maximumDwellSeconds)
    }
}

// MARK: - 设置快照

/// 一起读阅读设置快照（非敏感偏好，UserDefaults 持久化；不含令牌，R7）。
public struct ReaderSettings: Codable, Equatable, Sendable {
    /// 正文字号 14…24（默认 17）。
    public var fontSize: Double
    public var lineSpacing: ReaderLineSpacing
    public var fontChoice: ReaderFontChoice
    public var paperTheme: ReaderPaperTheme
    /// 护眼暖光滤镜（上游 readerEyeCareFilter，默认关）。
    public var eyeCareFilter: Bool
    /// 自动滚屏（上游 readerAutoScroll，默认关）。
    public var autoScroll: Bool

    public init(
        fontSize: Double = ReaderFontSize.defaultValue,
        lineSpacing: ReaderLineSpacing = .defaultValue,
        fontChoice: ReaderFontChoice = .defaultValue,
        paperTheme: ReaderPaperTheme = .defaultValue,
        eyeCareFilter: Bool = false,
        autoScroll: Bool = false
    ) {
        self.fontSize = ReaderFontSize.clamp(fontSize)
        self.lineSpacing = lineSpacing
        self.fontChoice = fontChoice
        self.paperTheme = paperTheme
        self.eyeCareFilter = eyeCareFilter
        self.autoScroll = autoScroll
    }

    /// 缺字段/旧数据按默认值补齐（逐字段容错：单个键坏掉不丢整份设置）。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawFontSize = (try? c.decode(Double.self, forKey: .fontSize)) ?? ReaderFontSize.defaultValue
        fontSize = ReaderFontSize.clamp(rawFontSize)
        lineSpacing = c.decodeRawEnum(ReaderLineSpacing.self, forKey: .lineSpacing) ?? .defaultValue
        fontChoice = c.decodeRawEnum(ReaderFontChoice.self, forKey: .fontChoice) ?? .defaultValue
        paperTheme = c.decodeRawEnum(ReaderPaperTheme.self, forKey: .paperTheme) ?? .defaultValue
        eyeCareFilter = (try? c.decode(Bool.self, forKey: .eyeCareFilter)) ?? false
        autoScroll = (try? c.decode(Bool.self, forKey: .autoScroll)) ?? false
    }

    /// 规范化副本（字号夹取；枚举已是强类型，无非法值可进）。
    public func sanitized() -> ReaderSettings {
        var copy = self
        copy.fontSize = ReaderFontSize.clamp(copy.fontSize)
        return copy
    }

    /// 当前档位的总行高（上游 fontSizeSp × multiplier，ReadTogetherScreen.kt:524-526）。
    public var lineHeight: Double { fontSize * lineSpacing.multiplier }

    /// SwiftUI .lineSpacing 的额外行距：系统字体单行行高约 1.2 × 字号，
    /// 故额外量 = 字号 × (倍率 − 1.2)，下限 0（紧凑档 1.4 仍有 0.2 倍富余）。
    public var lineSpacingExtra: Double {
        max(0, fontSize * (lineSpacing.multiplier - ReaderSettings.systemLineHeightFactor))
    }

    /// 系统字体单行行高相对字号的系数（SF Pro/PingFang 实测约 1.19…1.25，取 1.2）。
    public static let systemLineHeightFactor: Double = 1.2

    /// 护眼暖光滤镜覆盖色（上游 Color(0x22FFAC41)：alpha 0x22≈13.3%，暖橙）。
    public static let eyeCareOverlay = SRGBAColor(argb: 0x22FFAC41)

    /// 当前纸纹配色。
    public var palette: ReaderPaperPalette { paperTheme.palette }

    /// 叠加字号步进（夹取 14…24，其余字段不动）。
    public func adjustingFontSize(by delta: Double) -> ReaderSettings {
        var copy = self
        copy.fontSize = ReaderFontSize.adjusted(copy.fontSize, by: delta)
        return copy
    }
}

private extension KeyedDecodingContainer {
    /// 按 rawValue 容错解码：未知值/类型不符一律回落 nil（调用方给默认值），
    /// 不因单个枚举键坏掉丢掉整份设置。
    func decodeRawEnum<T: RawRepresentable & Decodable>(
        _ type: T.Type,
        forKey key: Key
    ) -> T? where T.RawValue == String {
        guard let raw = try? decodeIfPresent(String.self, forKey: key) else { return nil }
        return T(rawValue: raw)
    }
}

// MARK: - 持久化

/// ReaderSettings 的 UserDefaults 仓储（非敏感偏好；键 companion.reader.settings.v1）。
public final class ReaderSettingsStore {
    public static let dataKey = "companion.reader.settings.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ReaderSettings {
        guard let data = defaults.data(forKey: Self.dataKey) else { return ReaderSettings() }
        return Self.decode(data)
    }

    public func save(_ settings: ReaderSettings) {
        let sanitized = settings.sanitized()
        guard let data = try? JSONEncoder().encode(sanitized) else { return }
        defaults.set(data, forKey: Self.dataKey)
    }

    /// 损坏数据回落默认值（不抛错、不清库）。
    public static func decode(_ data: Data) -> ReaderSettings {
        (try? JSONDecoder().decode(ReaderSettings.self, from: data)) ?? ReaderSettings()
    }
}
