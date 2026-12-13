import AVFoundation
import Foundation
import Observation

/// 语音手记/语音瞬间轻量录制与试听器（AAC .m4a，16kHz/32kbps，单段最长 60 秒，约 200KB 以内）。
///
/// 录制的音频经 CEP v2 POST /moment（kind="voice", mime_type="audio/m4a", audio_base64）发送给伴侣，
/// 服务端自动调用 STT 转写并同步至聊天上下文（deliver_to_chat=true）及地图钉点。
@MainActor
@Observable
final class MomentVoiceRecorder {
    private(set) var isRecording = false
    private(set) var isPlaying = false
    private(set) var elapsedSeconds: Double = 0
    private(set) var recordedData: Data?
    private(set) var recordedDurationSec: Double = 0
    private(set) var errorMessage: String?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var tempFileURL: URL?
    private var timerTask: Task<Void, Never>?
    private let playbackProxy = PlaybackFinishedProxy()
    private let maxDurationSeconds: Double = 60.0

    func toggleRecording() async {
        if isRecording {
            stopRecording()
            return
        }
        await startRecording()
    }

    private func startRecording() async {
        stopPlayback()
        errorMessage = nil
        let granted = await CallAudioEngine.ensureMicrophonePermission()
        guard granted else {
            errorMessage = "请在系统设置中允许麦克风权限以录制语音瞬间"
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moment-voice-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
            let rec = try AVAudioRecorder(url: fileURL, settings: settings)
            rec.prepareToRecord()
            guard rec.record() else {
                errorMessage = "麦克风启动失败，请重试"
                return
            }
            cleanupTempFile()
            tempFileURL = fileURL
            recorder = rec
            recordedData = nil
            recordedDurationSec = 0
            elapsedSeconds = 0
            isRecording = true
            HapticEngine.shared.playSignature(.gentlePresence)
            startTimer()
        } catch {
            errorMessage = "录音准备失败：\(error.localizedDescription)"
        }
    }

    func stopRecording() {
        timerTask?.cancel()
        timerTask = nil
        guard isRecording else { return }
        let dur = max(0.5, recorder?.currentTime ?? elapsedSeconds)
        recorder?.stop()
        recorder = nil
        isRecording = false
        if let url = tempFileURL, let data = try? Data(contentsOf: url), !data.isEmpty {
            recordedData = data
            recordedDurationSec = dur
            HapticEngine.shared.playSignature(.warmHeartbeat)
        } else {
            errorMessage = "未录到有效语音，请重试"
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func togglePlayback() {
        if isPlaying {
            stopPlayback()
            return
        }
        guard let data = recordedData else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let p = try AVAudioPlayer(data: data)
            playbackProxy.onFinish = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.isPlaying = false
                    self?.player = nil
                }
            }
            p.delegate = playbackProxy
            p.prepareToPlay()
            if p.play() {
                player = p
                isPlaying = true
            }
        } catch {
            errorMessage = "语音试听失败"
        }
    }

    func stopPlayback() {
        player?.delegate = nil
        player?.stop()
        player = nil
        isPlaying = false
    }

    func clear() {
        stopRecording()
        stopPlayback()
        recordedData = nil
        recordedDurationSec = 0
        elapsedSeconds = 0
        errorMessage = nil
        cleanupTempFile()
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self, self.isRecording else { return }
                let current = self.recorder?.currentTime ?? (self.elapsedSeconds + 0.2)
                self.elapsedSeconds = current
                if current >= self.maxDurationSeconds {
                    self.stopRecording()
                    return
                }
            }
        }
    }

    private func cleanupTempFile() {
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            tempFileURL = nil
        }
    }
}

private final class PlaybackFinishedProxy: NSObject, AVAudioPlayerDelegate {
    var onFinish: (() -> Void)?
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?()
    }
}
