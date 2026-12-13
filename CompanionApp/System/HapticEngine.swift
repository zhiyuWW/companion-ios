import CoreHaptics
import UIKit
import CompanionKit

/// 全 App 唯一触觉入口（独立 iOS 升级：Apple Core Haptics 线性马达情感触觉曲线 + UIKit 无缝回落）。
///
/// 纯数据表在 CompanionKit `System/HapticEmotion.swift`（R4）；本层用 `CHHapticEngine`
/// 为陪伴互动定制细腻真实的物理触感（柔和双拍心跳、房间接通上扬、羽毛轻触确认），
/// 在不支持 Core Haptics 的设备或省电模式下平滑回退 `UIImpactFeedbackGenerator`。
@MainActor
public final class HapticEngine {
    public static let shared = HapticEngine()

    public enum CompanionTactileSignature {
        /// 进入「与你」接通瞬间：由柔到清的轻盈双拍上扬。
        case roomConnected
        /// 伙伴发来消息或 CUA 弹出电脑画面：极轻羽毛触碰。
        case gentlePresence
        /// 点亮「此刻状态」或牵手互动：温润微振双心跳。
        case warmHeartbeat
        /// 轻触脸颊/耳畔：细腻害羞轻颤三连微脉冲。
        case shyFlutter
        /// 轻按肩膀/相依：绵长柔和的温热承托。
        case softHold
        /// 俏皮拍一拍/轻点：清脆灵动小弹跳。
        case playfulTap
    }

    /// 将「我会牵起你的手」服务端下发的触觉模式映射为 Core Haptics 情感波形。
    public func playTouchPattern(_ pattern: TouchHapticPattern) {
        switch pattern {
        case .warmHeartbeat: playSignature(.warmHeartbeat)
        case .shyFlutter: playSignature(.shyFlutter)
        case .gentlePresence: playSignature(.gentlePresence)
        case .softHold: playSignature(.softHold)
        case .playfulTap: playSignature(.playfulTap)
        }
    }

    public private(set) var intensity: HapticIntensity = .standard
    private var engine: CHHapticEngine?
    private var supportsCoreHaptics: Bool

    private init() {
        supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        if supportsCoreHaptics {
            prepareEngineIfNeeded()
        }
    }

    public func syncSettings(hapticsEnabled: Bool) {
        intensity = HapticIntensity.from(hapticsEnabled: hapticsEnabled)
        if intensity == .off {
            engine?.stop(completionHandler: nil)
        }
    }

    /// 播放 iOS 专属 Core Haptics 陪伴情感曲线。
    public func playSignature(_ signature: CompanionTactileSignature) {
        guard intensity != .off else { return }
        guard supportsCoreHaptics else {
            fallbackImpact(for: signature)
            return
        }
        prepareEngineIfNeeded()
        guard let engine else {
            fallbackImpact(for: signature)
            return
        }
        let scale: Float = (intensity == .subtle) ? 0.6 : 1.0
        let events: [CHHapticEvent]
        switch signature {
        case .roomConnected:
            events = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.35),
                    ],
                    relativeTime: 0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.72 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65),
                    ],
                    relativeTime: 0.085
                ),
            ]
        case .gentlePresence:
            events = [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.34 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.22),
                    ],
                    relativeTime: 0,
                    duration: 0.09
                ),
            ]
        case .warmHeartbeat:
            events = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.62 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.28),
                    ],
                    relativeTime: 0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.46 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.22),
                    ],
                    relativeTime: 0.14
                ),
            ]
        case .shyFlutter:
            events = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.34 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.48),
                    ],
                    relativeTime: 0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.48 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.52),
                    ],
                    relativeTime: 0.065
                ),
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.28 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.26),
                    ],
                    relativeTime: 0.13,
                    duration: 0.11
                ),
            ]
        case .softHold:
            events = [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.46 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.18),
                    ],
                    relativeTime: 0,
                    duration: 0.24
                ),
            ]
        case .playfulTap:
            events = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65 * scale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.78),
                    ],
                    relativeTime: 0
                ),
            ]
        }
        do {
            try engine.start()
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            fallbackImpact(for: signature)
        }
    }

    public func perform(_ emotion: HapticEmotion) {
        guard intensity != .off else { return }
        let steps = HapticPatternTable.primitives(for: emotion, intensity: intensity)
        if supportsCoreHaptics, playCoreHapticsSteps(steps) {
            return
        }
        for step in steps {
            if step.delayMs <= 0 {
                fire(step)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(step.delayMs)) { [weak self] in
                    self?.fire(step)
                }
            }
        }
    }

    public func performMapStyle(_ style: String?) {
        guard intensity != .off else { return }
        let value = (style ?? "").lowercased()
        let feedbackStyle: UIImpactFeedbackGenerator.FeedbackStyle
        switch value {
        case "heavy", "room", "impact":
            feedbackStyle = .heavy
        case "medium", "click", "tap", "place":
            feedbackStyle = .medium
        case "confirm", "success", "landmark", "cobuild":
            feedbackStyle = .light
        default:
            feedbackStyle = .soft
        }
        let generator = UIImpactFeedbackGenerator(style: feedbackStyle)
        generator.prepare()
        generator.impactOccurred()
    }

    private func prepareEngineIfNeeded() {
        guard supportsCoreHaptics, engine == nil else { return }
        do {
            let newEngine = try CHHapticEngine()
            newEngine.playsHapticsOnly = true
            newEngine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    try? self?.engine?.start()
                }
            }
            newEngine.stoppedHandler = { _ in }
            engine = newEngine
        } catch {
            supportsCoreHaptics = false
            engine = nil
        }
    }

    private func playCoreHapticsSteps(_ steps: [HapticPrimitive]) -> Bool {
        guard !steps.isEmpty else { return false }
        prepareEngineIfNeeded()
        guard let engine else { return false }
        let events: [CHHapticEvent] = steps.map { step in
            let sharpness: Float
            switch step.primitive {
            case .tick: sharpness = 0.72
            case .click: sharpness = 0.62
            case .quickRise: sharpness = 0.40
            case .slowRise: sharpness = 0.25
            case .thud: sharpness = 0.20
            }
            return CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: max(0.15, min(1.0, Float(step.intensity)))),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                ],
                relativeTime: TimeInterval(max(0, step.delayMs)) / 1000.0
            )
        }
        do {
            try engine.start()
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            return false
        }
    }

    private func fallbackImpact(for signature: CompanionTactileSignature) {
        let style: UIImpactFeedbackGenerator.FeedbackStyle
        switch signature {
        case .roomConnected: style = .medium
        case .gentlePresence, .softHold: style = .soft
        case .warmHeartbeat, .shyFlutter, .playfulTap: style = .light
        }
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.prepare()
        gen.impactOccurred()
    }

    private func fire(_ step: HapticPrimitive) {
        let style: UIImpactFeedbackGenerator.FeedbackStyle
        switch step.primitive {
        case .tick: style = .light
        case .quickRise, .slowRise: style = .soft
        case .click: style = .medium
        case .thud: style = .heavy
        }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred(intensity: CGFloat(step.intensity))
    }
}
