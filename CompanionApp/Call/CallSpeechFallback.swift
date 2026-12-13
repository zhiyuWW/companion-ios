import AVFoundation
import CompanionKit
import Foundation
import os

/// 本地 TTS 兜底（App 层平台能力，不进 CompanionKit / R4）。
///
/// 对应 Android `LocalTtsFallbackPlayer.kt`：仅当服务端下发 `tts_fallback`（服务端 TTS 缺失/失败）
/// 时用 `AVSpeechSynthesizer` 朗读中文（语言串归一在 `CallLocalTTSPolicy.resolveLanguage`）。
/// 不改 `AVAudioSession` 类别，避免打断通话的 `.voiceChat` 会话；播放期间由上层压低对端音频。
@MainActor
final class CallSpeechFallback: NSObject, AVSpeechSynthesizerDelegate {
    private let log = Logger(subsystem: "com.companion.space", category: "CallSpeech")
    private let synthesizer = AVSpeechSynthesizer()
    private(set) var isSpeaking = false

    /// 开始/结束朗读（上层据此压低/恢复对端音频，避免回声叠加）。
    var onSpeakingChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// 朗读一句；`language` 使用 BCP-47（如 `zh-CN`），语音不可用时回落系统默认。
    func speak(_ text: String, language: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stop()
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0
        synthesizer.speak(utterance)
    }

    /// 立即停止（`stop_audio` / 挂断 / 用户关闭兜底）。
    func stop() {
        guard synthesizer.isSpeaking || synthesizer.isPaused else { return }
        synthesizer.stopSpeaking(at: .immediate)
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isSpeaking = true
            self?.onSpeakingChanged?(true)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isSpeaking = false
            self?.onSpeakingChanged?(false)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isSpeaking = false
            self?.onSpeakingChanged?(false)
        }
    }
}
