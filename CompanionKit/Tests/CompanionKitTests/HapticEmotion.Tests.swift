import Testing
import Foundation
@testable import CompanionKit

/// M26 A17：触觉档位映射（上游 HapticEmotionEngine.kt:54-69,89-133,136-166 + CoreContracts.kt:8-20）。
@Suite("Haptic 触觉档位映射（M26）")
struct HapticEmotionTests {
    @Test("七个情绪事件逐字对齐上游")
    func emotions() {
        #expect(HapticEmotion.allCases.map(\.rawValue) == [
            "companionReply", "homeArrival", "tabTick", "callConnect", "callEnd", "momentSent", "gentleAlert",
        ])
    }

    @Test("档位倍率：SUBTLE 0.45 / STANDARD 0.85 / OFF 不触发")
    func intensityScale() {
        #expect(HapticIntensity.off.scale == nil)
        #expect(HapticIntensity.subtle.scale == 0.45)
        #expect(HapticIntensity.standard.scale == 0.85)
        #expect(HapticIntensity.from(hapticsEnabled: true) == .standard)
        #expect(HapticIntensity.from(hapticsEnabled: false) == .off)
        for emotion in HapticEmotion.allCases {
            #expect(HapticPatternTable.primitives(for: emotion, intensity: .off).isEmpty)
            #expect(HapticPatternTable.waveform(for: emotion, intensity: .off).isEmpty)
        }
    }

    @Test("原语组合逐事件对齐（:90-117）")
    func primitives() {
        let tick = HapticPatternTable.primitives(for: .tabTick, intensity: .standard)
        #expect(tick.map(\.primitive) == [.tick])
        #expect(abs(tick[0].intensity - 0.55 * 0.85) < 1e-9)
        #expect(tick[0].delayMs == 0)

        let reply = HapticPatternTable.primitives(for: .companionReply, intensity: .subtle)
        #expect(reply.map(\.primitive) == [.quickRise, .tick])
        #expect(abs(reply[0].intensity - 0.7 * 0.45) < 1e-9)
        #expect(abs(reply[1].intensity - 0.5 * 0.45) < 1e-9)
        #expect(reply.map(\.delayMs) == [0, 45])

        #expect(HapticPatternTable.primitives(for: .homeArrival, intensity: .standard).map(\.primitive) == [.slowRise, .click])
        #expect(HapticPatternTable.primitives(for: .homeArrival, intensity: .standard).map(\.delayMs) == [0, 90])
        #expect(HapticPatternTable.primitives(for: .callConnect, intensity: .standard).map(\.primitive) == [.click, .quickRise])
        #expect(HapticPatternTable.primitives(for: .callConnect, intensity: .standard).map(\.delayMs) == [0, 60])
        #expect(HapticPatternTable.primitives(for: .callEnd, intensity: .standard).map(\.primitive) == [.thud])
        #expect(abs(HapticPatternTable.primitives(for: .callEnd, intensity: .standard)[0].intensity - 0.65 * 0.85) < 1e-9)
        #expect(HapticPatternTable.primitives(for: .momentSent, intensity: .standard).map(\.delayMs) == [0, 55])
        #expect(HapticPatternTable.primitives(for: .gentleAlert, intensity: .standard).map(\.delayMs) == [0, 80])
    }

    @Test("强度夹到 0.1...1.0（:132）")
    func clamp() {
        for emotion in HapticEmotion.allCases {
            for intensity in HapticIntensity.allCases where intensity != .off {
                for primitive in HapticPatternTable.primitives(for: emotion, intensity: intensity) {
                    #expect(primitive.intensity >= 0.1)
                    #expect(primitive.intensity <= 1.0)
                }
            }
        }
    }

    @Test("波形兜底逐事件对齐（:136-166）")
    func waveform() {
        let tick = HapticPatternTable.waveform(for: .tabTick, intensity: .standard)
        #expect(tick == [HapticWaveStep(durationMs: 12, amplitude: 76)])  // Int(90 * 0.85) = 76

        let reply = HapticPatternTable.waveform(for: .companionReply, intensity: .subtle)
        #expect(reply.map(\.durationMs) == [0, 18, 40, 14])
        #expect(reply.map(\.amplitude) == [0, 58, 0, 45])  // 130*0.45=58.5→58；100*0.45=45

        #expect(HapticPatternTable.waveform(for: .homeArrival, intensity: .standard).map(\.durationMs) == [0, 28, 65, 22])
        #expect(HapticPatternTable.waveform(for: .callConnect, intensity: .standard).map(\.durationMs) == [0, 20, 50, 24])
        #expect(HapticPatternTable.waveform(for: .callEnd, intensity: .standard).map(\.durationMs) == [32])
        #expect(HapticPatternTable.waveform(for: .momentSent, intensity: .standard).map(\.durationMs) == [0, 16, 45, 16])
        #expect(HapticPatternTable.waveform(for: .gentleAlert, intensity: .standard).map(\.durationMs) == [0, 18, 70, 20])
    }

    @Test("波形振幅夹到 20...255（:137）")
    func waveClamp() {
        for emotion in HapticEmotion.allCases {
            for step in HapticPatternTable.waveform(for: emotion, intensity: .subtle) {
                if step.amplitude != 0 {
                    #expect(step.amplitude >= 20)
                    #expect(step.amplitude <= 255)
                }
            }
        }
    }
}
