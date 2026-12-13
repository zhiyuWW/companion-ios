import Foundation

/// 触觉情绪与档位（纯逻辑，R4：无 UIKit / CoreHaptics）。
///
/// 上游证据（/tmp/companion_android，只读，逐行核对）：
/// - `core/model/CoreContracts.kt:8-16`：`HapticEmotion` 七个事件
///   （COMPANION_REPLY / HOME_ARRIVAL / TAB_TICK / CALL_CONNECT / CALL_END / MOMENT_SENT / GENTLE_ALERT）。
/// - `core/model/CoreContracts.kt:18-20`：`interface HapticFeedbackEngine { fun perform(emotion) }`。
/// - `core/haptics/HapticEmotionEngine.kt:26-29`：实现类构造函数注入 `PrivacySettingsStore`；
///   `di/CoreBindingsModule.kt:29`：绑定 `HapticFeedbackEngine` → `HapticEmotionEngine`（`@Singleton`）。
/// - `core/haptics/HapticEmotionEngine.kt:54-69,89-133`：OFF 直接返回；SUBTLE 倍率 0.45、STANDARD 0.85；
///   原语强度 = clamp(base × scale, 0.1...1.0)；延迟按事件表。
/// - `core/haptics/HapticEmotionEngine.kt:136-166`：无原语支持的波形兜底（时长 + 振幅，振幅 = clamp(base × scale, 20...255)）。
/// - `feature/games/GamesViewModel.kt:118`：`hapticEngine: HapticFeedbackEngine` 注入；
///   `:243-248` `selectCategory` 换分类时发 `TAB_TICK`。
///
/// iOS 设置层只有布尔开关 `AppSettings.hapticsEnabled`（M9，CompanionKit/Settings/SettingsModels.swift:81），
/// 没有上游三档 `HapticIntensity` UI；本类型保留三档与倍率（引擎可复用），App 侧当前只映射
/// 开 → `.standard`、关 → `.off`。若将来设置页加档位，只改映射不改引擎。
public enum HapticEmotion: String, CaseIterable, Sendable, Equatable {
    case companionReply
    case homeArrival
    case tabTick
    case callConnect
    case callEnd
    case momentSent
    case gentleAlert
}

/// 上游 `HapticIntensity`（OFF / SUBTLE / STANDARD）。
public enum HapticIntensity: String, CaseIterable, Sendable, Equatable {
    case off
    case subtle
    case standard

    /// 上游 HapticEmotionEngine.kt:61-65：OFF 不触发；SUBTLE 0.45；STANDARD 0.85。
    public var scale: Double? {
        switch self {
        case .off: return nil
        case .subtle: return 0.45
        case .standard: return 0.85
        }
    }

    /// iOS 设置只有开关：开 → STANDARD，关 → OFF（不臆造 SUBTLE 入口）。
    public static func from(hapticsEnabled: Bool) -> HapticIntensity {
        hapticsEnabled ? .standard : .off
    }
}

/// 一条原语振动（对应 Android `VibrationEffect.Composition` addPrimitive）。
public struct HapticPrimitive: Equatable, Sendable {
    /// Android R+ 原语名（HapticEmotionEngine.kt:90-117）。
    public enum Primitive: String, Sendable, Equatable {
        case tick
        case quickRise
        case slowRise
        case click
        case thud
    }

    public let primitive: Primitive
    /// 已乘档位倍率并夹到 0.1...1.0 的强度。
    public let intensity: Double
    /// 该原语相对组合起点的延迟毫秒。
    public let delayMs: Int

    public init(primitive: Primitive, intensity: Double, delayMs: Int) {
        self.primitive = primitive
        self.intensity = intensity
        self.delayMs = delayMs
    }
}

/// 波形兜底的一步：时长毫秒 + 振幅 0...255（0 = 静默间隔）。
public struct HapticWaveStep: Equatable, Sendable {
    public let durationMs: Int
    public let amplitude: Int

    public init(durationMs: Int, amplitude: Int) {
        self.durationMs = durationMs
        self.amplitude = amplitude
    }
}

/// 上游 `buildPrimitiveComposition` / `buildWaveformFallback` 的纯数据表。
public enum HapticPatternTable {
    public static let minIntensity = 0.1
    public static let maxIntensity = 1.0
    public static let minWaveAmplitude = 20
    public static let maxWaveAmplitude = 255

    /// 上游 :89-118 的原语组合表；OFF 返回空数组（不触发）。
    public static func primitives(for emotion: HapticEmotion, intensity: HapticIntensity) -> [HapticPrimitive] {
        guard let scale = intensity.scale else { return [] }
        func p(_ primitive: HapticPrimitive.Primitive, _ base: Double, _ delay: Int) -> HapticPrimitive {
            let scaled = min(max(base * scale, minIntensity), maxIntensity)
            return HapticPrimitive(primitive: primitive, intensity: scaled, delayMs: delay)
        }
        switch emotion {
        case .tabTick:
            return [p(.tick, 0.55, 0)]
        case .companionReply:
            return [p(.quickRise, 0.7, 0), p(.tick, 0.5, 45)]
        case .homeArrival:
            return [p(.slowRise, 0.75, 0), p(.click, 0.8, 90)]
        case .callConnect:
            return [p(.click, 0.85, 0), p(.quickRise, 0.75, 60)]
        case .callEnd:
            return [p(.thud, 0.65, 0)]
        case .momentSent:
            return [p(.click, 0.75, 0), p(.tick, 0.6, 55)]
        case .gentleAlert:
            return [p(.tick, 0.6, 0), p(.tick, 0.75, 80)]
        }
    }

    /// 上游 :136-166 的波形兜底表；OFF 返回空数组。振幅取整方式与 Kotlin
    /// `(base * scale).toInt().coerceIn(20, 255)` 一致（截断而非四舍五入）。
    public static func waveform(for emotion: HapticEmotion, intensity: HapticIntensity) -> [HapticWaveStep] {
        guard let scale = intensity.scale else { return [] }
        func amp(_ base: Int) -> Int {
            min(max(Int(Double(base) * scale), minWaveAmplitude), maxWaveAmplitude)
        }
        switch emotion {
        case .tabTick:
            return [HapticWaveStep(durationMs: 12, amplitude: amp(90))]
        case .companionReply:
            return [
                HapticWaveStep(durationMs: 0, amplitude: 0),
                HapticWaveStep(durationMs: 18, amplitude: amp(130)),
                HapticWaveStep(durationMs: 40, amplitude: 0),
                HapticWaveStep(durationMs: 14, amplitude: amp(100)),
            ]
        case .homeArrival:
            return [
                HapticWaveStep(durationMs: 0, amplitude: 0),
                HapticWaveStep(durationMs: 28, amplitude: amp(140)),
                HapticWaveStep(durationMs: 65, amplitude: 0),
                HapticWaveStep(durationMs: 22, amplitude: amp(175)),
            ]
        case .callConnect:
            return [
                HapticWaveStep(durationMs: 0, amplitude: 0),
                HapticWaveStep(durationMs: 20, amplitude: amp(170)),
                HapticWaveStep(durationMs: 50, amplitude: 0),
                HapticWaveStep(durationMs: 24, amplitude: amp(190)),
            ]
        case .callEnd:
            return [HapticWaveStep(durationMs: 32, amplitude: amp(130))]
        case .momentSent:
            return [
                HapticWaveStep(durationMs: 0, amplitude: 0),
                HapticWaveStep(durationMs: 16, amplitude: amp(155)),
                HapticWaveStep(durationMs: 45, amplitude: 0),
                HapticWaveStep(durationMs: 16, amplitude: amp(120)),
            ]
        case .gentleAlert:
            return [
                HapticWaveStep(durationMs: 0, amplitude: 0),
                HapticWaveStep(durationMs: 18, amplitude: amp(120)),
                HapticWaveStep(durationMs: 70, amplitude: 0),
                HapticWaveStep(durationMs: 20, amplitude: amp(155)),
            ]
        }
    }
}
