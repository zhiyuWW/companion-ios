import AVFoundation
import Foundation
import os
import CompanionKit

/// 通话音频引擎（App 层平台能力，不进 CompanionKit / R4）。
///
/// 上行：`AVAudioEngine` inputNode tap → AVAudioConverter 转 16kHz/mono/Int16 →
/// 每 40ms（640 样本 = 1280 字节）回调一次裸 PCM，由 CallModel 套 44 字节 WAV 头后发 `audio_utterance`。
/// 下行：服务端 `{type:"audio", data, mime}`；裸 PCM 转标准 Float32 后走 `AVAudioPlayerNode`，
/// wav/mp3 等压缩音频走 `AVAudioPlayer(data:)`；`stop_audio` 立即截断（barge-in）。
/// 会话：`.playAndRecord` + `.voiceChat`（系统 AEC/AGC），允许蓝牙 HFP，与 docs/04 §5 一致。
@MainActor
final class CallAudioEngine {
    private let log = Logger(subsystem: "com.companion.space", category: "CallAudio")
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var compressedPlayer: AVAudioPlayer?
    private var compressedQueue: [Data] = []
    private let compressedDelegate = CompressedPlayerDelegateProxy()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var playbackFormat: AVAudioFormat?
    private var captureBuffer = Data()
    private var playerAttached = false
    private var tapInstalled = false
    private(set) var isRunning = false
    /// 仅下行播放态（如「书桌相伴」未开麦时）：不申请麦克风权限，照常播放伙伴下发的语音。
    private(set) var isPlaybackReady = false
    private(set) var isMuted = false
    private(set) var isSpeakerEnabled = true

    /// 每 40ms 一帧裸 PCM（16kHz/mono/Int16，1280 字节）；未接通/静音时不上抛。
    var onPCMFrame: ((Data) -> Void)?

    /// 下行 PCM 播放格式：服务端默认 24kHz/mono（AVAudioEngine 内部使用标准 Float32）。
    static let playbackSampleRate: Double = 24000
    static let captureSampleRate: Double = 16000
    /// 40ms 帧：16kHz * 0.04 = 640 样本。
    static let captureFrameSamples: AVAudioFrameCount = 640

    private var lastPCMLevel: Double = 0.0
    private var lastPCMLevelAt: TimeInterval = 0
    private var lastCaptureLevel: Double = 0.0
    private var lastCaptureLevelAt: TimeInterval = 0

    var isPlayingAudio: Bool {
        if compressedPlayer?.isPlaying == true { return true }
        if playerAttached && player.isPlaying {
            let age = Date().timeIntervalSinceReferenceDate - lastPCMLevelAt
            return age < 0.45
        }
        return false
    }

    /// 实时返回当前伴侣语音播放能量（0.0...1.0），经非线性动态增强后驱动「与你」流体点阵真实声波律动。
    func currentPlaybackLevel() -> Double {
        if let cp = compressedPlayer, cp.isPlaying {
            cp.updateMeters()
            let db = Double(cp.averagePower(forChannel: 0))
            let peak = Double(cp.peakPower(forChannel: 0))
            let blended = db * 0.65 + peak * 0.35
            let norm = max(0.0, min(1.0, (blended + 50.0) / 44.0))
            return pow(norm, 0.68)
        }
        if playerAttached && player.isPlaying {
            let age = Date().timeIntervalSinceReferenceDate - lastPCMLevelAt
            if age < 0.45 {
                return pow(max(0.0, min(1.0, lastPCMLevel * 1.45)), 0.72)
            }
        }
        return 0.0
    }

    /// 实时返回当前用户麦克风输入能量（0.0...1.0），仅开麦未静音时有效。
    func currentCaptureLevel() -> Double {
        guard isRunning, !isMuted else { return 0.0 }
        let age = Date().timeIntervalSinceReferenceDate - lastCaptureLevelAt
        guard age < 0.25 else { return 0.0 }
        return pow(max(0.0, min(1.0, lastCaptureLevel * 1.65)), 0.68)
    }

    // MARK: - 生命周期

    /// 检查当前麦克风授权状态，必要时请求系统权限（避免未授权时触碰 inputNode 触发底层异常）。
    static func ensureMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    /// 启动纯下行语音播放会话（不申请麦克风权限、不受静音拨片影响）。
    /// 适用于「书桌相伴」进房未开麦阶段：用户打字或伙伴主动开口时都能立刻听见语音。
    func startPlaybackOnly() {
        guard !isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .spokenAudio,
                options: [.allowBluetoothA2DP]
            )
            try session.setActive(true)
            isPlaybackReady = true
            log.info("call audio playback-only session active")
        } catch {
            log.error("playback-only session failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// 仅下行裸 PCM 播放时按需启动 playerNode（绝不访问 inputNode）。
    private func ensurePlaybackOnlyEngine() {
        guard !engine.isRunning else { return }
        guard let standardPlayback = AVAudioFormat(
            standardFormatWithSampleRate: Self.playbackSampleRate,
            channels: 1
        ) else { return }
        playbackFormat = standardPlayback
        if !playerAttached {
            engine.attach(player)
            playerAttached = true
        }
        engine.connect(player, to: engine.mainMixerNode, format: standardPlayback)
        engine.prepare()
        do {
            try engine.start()
            player.play()
        } catch {
            log.error("playback-only engine start failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// 配置音频会话并启动全双工引擎；失败（无麦克风权限/硬件格式异常等）抛错由上层展示文案，绝不抛未捕获 ObjC 异常。
    func start() throws {
        guard !isRunning else { return }
        if engine.isRunning {
            if playerAttached { player.stop() }
            engine.stop()
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true)
        try? session.overrideOutputAudioPort(isSpeakerEnabled ? .speaker : .none)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw CallAudioEngineError.formatUnavailable
        }
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.captureSampleRate,
            channels: 1,
            interleaved: true
        ) else { throw CallAudioEngineError.formatUnavailable }
        targetFormat = target
        converter = AVAudioConverter(from: inputFormat, to: target)

        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        let format = target
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            let data = Self.convert(buffer, converter: self?.converter, target: format)
            guard let data, !data.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !self.isMuted else { return }
                self.captureBuffer.append(data)
                let frameBytes = Int(Self.captureFrameSamples) * 2
                while self.captureBuffer.count >= frameBytes {
                    let frame = Data(self.captureBuffer.prefix(frameBytes))
                    self.captureBuffer.removeFirst(frameBytes)
                    let sampleCount = frame.count / 2
                    if sampleCount > 0 {
                        let sumSq: Double = frame.withUnsafeBytes { raw in
                            guard let ptr = raw.bindMemory(to: Int16.self).baseAddress else { return 0 }
                            var acc: Double = 0
                            for i in 0..<sampleCount {
                                let v = Double(ptr[i]) / 32768.0
                                acc += v * v
                            }
                            return acc
                        }
                        let rms = sqrt(sumSq / Double(sampleCount))
                        self.lastCaptureLevel = min(1.0, rms * 4.2)
                        self.lastCaptureLevelAt = Date().timeIntervalSinceReferenceDate
                    }
                    self.onPCMFrame?(frame)
                }
            }
        }
        tapInstalled = true

        guard let standardPlayback = AVAudioFormat(
            standardFormatWithSampleRate: Self.playbackSampleRate,
            channels: 1
        ) else { throw CallAudioEngineError.formatUnavailable }
        playbackFormat = standardPlayback

        if !playerAttached {
            engine.attach(player)
            playerAttached = true
        }
        engine.connect(player, to: engine.mainMixerNode, format: standardPlayback)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            throw error
        }
        player.play()
        isRunning = true
        isPlaybackReady = true
        log.info("call audio engine started")
    }

    func stop() {
        isRunning = false
        isPlaybackReady = false
        captureBuffer.removeAll()
        compressedQueue.removeAll()
        compressedPlayer?.delegate = nil
        compressedPlayer?.stop()
        compressedPlayer = nil
        if playerAttached {
            player.stop()
        }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        log.info("call audio engine stopped")
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        if muted { captureBuffer.removeAll() }
    }

    /// 切换扬声器 / 听筒输出路由。
    func setSpeakerEnabled(_ enabled: Bool) {
        isSpeakerEnabled = enabled
        guard isRunning else { return }
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(enabled ? .speaker : .none)
    }

    /// 本地 TTS 朗读期间压低对端音频，避免本地语音与对端语音叠加造成回声。
    func duckForLocalSpeech(_ active: Bool) {
        let volume: Float = active ? 0.2 : 1.0
        if playerAttached {
            player.volume = volume
        }
        compressedPlayer?.volume = volume
    }

    // MARK: - 下行播放

    /// 播放服务端下行帧：PCM 走 playerNode，压缩音频走 AVAudioPlayer。
    /// 即使当前未开麦（isRunning == false），也会自动激活纯下行播放会话，绝不静默丢弃伙伴语音。
    func play(_ frame: InboundAudioFrame) {
        guard let data = frame.decodedAudio, !data.isEmpty else { return }
        if !isRunning && !isPlaybackReady {
            startPlaybackOnly()
        }
        let mime = frame.mimeType.lowercased()
        if mime.contains("pcm") || mime.contains("wave") || mime.contains("wav") {
            if mime.contains("wav"), data.count > 44, data.prefix(4) == Data("RIFF".utf8) {
                playCompressed(data)
            } else {
                if !engine.isRunning {
                    ensurePlaybackOnlyEngine()
                }
                playPCM(data, sampleRate: Double(max(8000, frame.sampleRate)))
            }
        } else {
            playCompressed(data)
        }
    }

    /// barge-in：立即截断正在播放的 TTS。
    /// 未启动或 player 未挂载到 engine 时严禁调用 `player.play()`，防止触发 `AVAE_CheckNodeHasEngine` 崩溃。
    func stopPlayback() {
        compressedQueue.removeAll()
        compressedPlayer?.delegate = nil
        compressedPlayer?.stop()
        compressedPlayer = nil
        guard isRunning, playerAttached, engine.isRunning else { return }
        player.stop()
        player.play()
    }

    private func playPCM(_ data: Data, sampleRate: Double) {
        guard (isRunning || isPlaybackReady), playerAttached, engine.isRunning, let outFormat = playbackFormat else { return }
        guard let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ) else { return }
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0, let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return }
        inBuffer.frameLength = frames
        var sumSq: Double = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, let channel = inBuffer.int16ChannelData?[0] else { return }
            memcpy(channel, base, data.count)
            let count = Int(frames)
            let step = max(1, count / 64)
            var samples = 0
            for i in stride(from: 0, to: count, by: step) {
                let v = Double(channel[i]) / 32768.0
                sumSq += v * v
                samples += 1
            }
            if samples > 0 {
                let rms = sqrt(sumSq / Double(samples))
                lastPCMLevel = min(1.0, max(0.0, rms * 3.4))
                lastPCMLevelAt = Date().timeIntervalSinceReferenceDate
            }
        }
        guard let pcmConverter = AVAudioConverter(from: inFormat, to: outFormat) else { return }
        let ratio = outFormat.sampleRate / inFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(frames) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else { return }
        var convertError: NSError?
        var supplied = false
        pcmConverter.convert(to: outBuffer, error: &convertError) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return inBuffer
        }
        guard convertError == nil, outBuffer.frameLength > 0 else { return }
        player.scheduleBuffer(outBuffer, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    private func playCompressed(_ data: Data) {
        // 流式 TTS 按句下发多个 wav/mp3 分片：若上一句仍在播放，入 FIFO 队列顺次衔接，避免后句截断前句。
        if compressedPlayer?.isPlaying == true {
            if compressedQueue.count >= 24 {
                compressedQueue.removeFirst()
            }
            compressedQueue.append(data)
            return
        }
        startNextCompressed(data)
    }

    private func startNextCompressed(_ data: Data) {
        do {
            let audioPlayer = try AVAudioPlayer(data: data)
            audioPlayer.isMeteringEnabled = true
            audioPlayer.volume = playerAttached ? player.volume : 1.0
            compressedDelegate.onFinish = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.drainCompressedQueue()
                }
            }
            audioPlayer.delegate = compressedDelegate
            compressedPlayer?.delegate = nil
            compressedPlayer?.stop()
            compressedPlayer = audioPlayer
            audioPlayer.prepareToPlay()
            if !audioPlayer.play() {
                drainCompressedQueue()
            }
        } catch {
            log.error("compressed audio playback failed: \(String(describing: error), privacy: .public)")
            drainCompressedQueue()
        }
    }

    private func drainCompressedQueue() {
        guard isRunning || isPlaybackReady else {
            compressedQueue.removeAll()
            compressedPlayer = nil
            return
        }
        guard !compressedQueue.isEmpty else {
            compressedPlayer = nil
            return
        }
        let next = compressedQueue.removeFirst()
        startNextCompressed(next)
    }

    // MARK: - 格式转换

    private nonisolated static func convert(
        _ buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter?,
        target: AVAudioFormat
    ) -> Data? {
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var supplied = false
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0, let channel = output.int16ChannelData?[0] else { return nil }
        return Data(bytes: channel, count: Int(output.frameLength) * 2)
    }
}

/// 音频引擎启动失败原因（文案在 View 层）。
enum CallAudioEngineError: Error, Equatable {
    case formatUnavailable
}


/// AVAudioPlayerDelegate 转发器：压缩音频片段播完后自动续播队列下一句。
private final class CompressedPlayerDelegateProxy: NSObject, AVAudioPlayerDelegate {
    var onFinish: (() -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        onFinish?()
    }
}
