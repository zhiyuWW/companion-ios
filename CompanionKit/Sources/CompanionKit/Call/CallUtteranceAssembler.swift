import Foundation

/// 通话语音分句装配器（纯 Foundation，R4）：解决逐 40ms 裸帧直发压垮服务端 STT 的问题。
///
/// 服务端 `together/rooms_methods.py` 每收到一条 `audio_utterance` 都会取消上一条未完成识别任务并调一次 STT；
/// 因此客户端必须在本地先做分句，再把一整句 PCM 封装为一条 WAV `audio_utterance` 发送：
/// - 连续模式：能量 VAD 检测开口 → 持续缓冲 → 静音超过 `silenceEndSeconds`（默认 0.75s）或达上限 `maxUtteranceSeconds`（15s）后整句吐出；
/// - 对讲模式：按住期间持续缓冲，松手时若时长 ≥ `minUtteranceSeconds`（0.24s）整句吐出。
public struct CallUtteranceAssembler: Sendable {
    /// 单次喂入后的动作指令。
    public enum Output: Equatable, Sendable {
        /// 仍在静音或持续说话中，无整句吐出。
        case none
        /// 刚刚检测到用户开口说话（可用于触发 barge-in 打断对端播报）。
        case speechStarted
        /// 已集齐一句完整 16kHz/mono/Int16 裸 PCM，可封装 WAV 后发 `audio_utterance`。
        case utterance(Data)
    }

    public let sampleRate: Int
    public let speechRMSThreshold: Double
    public let silenceEndSeconds: TimeInterval
    public let minUtteranceSeconds: TimeInterval
    public let maxUtteranceSeconds: TimeInterval
    public let preRollMaxBytes: Int

    private var preRoll = Data()
    private var speechBuffer = Data()
    private var inSpeech = false
    private var trailingSilenceBytes = 0
    private var pttBuffer = Data()

    public init(
        sampleRate: Int = 16_000,
        speechRMSThreshold: Double = 220.0,
        silenceEndSeconds: TimeInterval = 0.75,
        minUtteranceSeconds: TimeInterval = 0.24,
        maxUtteranceSeconds: TimeInterval = 15.0,
        preRollSeconds: TimeInterval = 0.20
    ) {
        self.sampleRate = max(8_000, sampleRate)
        self.speechRMSThreshold = max(10.0, speechRMSThreshold)
        self.silenceEndSeconds = max(0.2, silenceEndSeconds)
        self.minUtteranceSeconds = max(0.1, minUtteranceSeconds)
        self.maxUtteranceSeconds = max(2.0, maxUtteranceSeconds)
        self.preRollMaxBytes = Int(Double(self.sampleRate) * 2.0 * max(0.0, preRollSeconds))
    }

    public var isSpeaking: Bool { inSpeech }

    /// 重置全部缓冲（静音、切模式、挂断时调用）。
    public mutating func reset() {
        preRoll.removeAll(keepingCapacity: false)
        speechBuffer.removeAll(keepingCapacity: false)
        inSpeech = false
        trailingSilenceBytes = 0
        pttBuffer.removeAll(keepingCapacity: false)
    }

    /// 连续模式：喂入一帧 16-bit LE PCM。
    public mutating func ingestContinuous(_ pcm16: Data) -> Output {
        guard !pcm16.isEmpty else { return .none }
        let rms = Self.rmsLevel(ofPCM16: pcm16)
        let isVoice = rms >= speechRMSThreshold
        let minBytes = bytes(forSeconds: minUtteranceSeconds)
        let maxBytes = bytes(forSeconds: maxUtteranceSeconds)
        let silenceLimitBytes = bytes(forSeconds: silenceEndSeconds)

        if !inSpeech {
            if isVoice {
                inSpeech = true
                trailingSilenceBytes = 0
                speechBuffer = preRoll
                speechBuffer.append(pcm16)
                preRoll.removeAll(keepingCapacity: true)
                return .speechStarted
            } else {
                appendPreRoll(pcm16)
                return .none
            }
        }

        speechBuffer.append(pcm16)
        if isVoice {
            trailingSilenceBytes = 0
        } else {
            trailingSilenceBytes += pcm16.count
        }

        if speechBuffer.count >= maxBytes || trailingSilenceBytes >= silenceLimitBytes {
            let finalized = finishContinuous(minBytes: minBytes)
            if let finalized { return .utterance(finalized) }
        }
        return .none
    }

    /// 对讲模式：按住期间持续写入。
    public mutating func appendPushToTalk(_ pcm16: Data) {
        guard !pcm16.isEmpty else { return }
        let maxBytes = bytes(forSeconds: maxUtteranceSeconds)
        if pttBuffer.count < maxBytes {
            let remain = maxBytes - pttBuffer.count
            pttBuffer.append(pcm16.prefix(remain))
        }
    }

    /// 对讲模式：松手时冲刷缓冲，达到最小时长即返回完整一句 PCM。
    public mutating func finishPushToTalk() -> Data? {
        let minBytes = bytes(forSeconds: minUtteranceSeconds)
        let data = pttBuffer
        pttBuffer.removeAll(keepingCapacity: false)
        guard data.count >= minBytes else { return nil }
        return data
    }

    /// 计算 16-bit signed LE PCM 帧的均方根能量（RMS，范围 0...32768）。
    public static func rmsLevel(ofPCM16 pcm16: Data) -> Double {
        let sampleCount = pcm16.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSquares: Double = 0
        pcm16.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let sample = Double(Int16(littleEndian: ptr[i]))
                sumSquares += sample * sample
            }
        }
        return (sumSquares / Double(sampleCount)).squareRoot()
    }

    private mutating func appendPreRoll(_ pcm16: Data) {
        guard preRollMaxBytes > 0 else { return }
        preRoll.append(pcm16)
        if preRoll.count > preRollMaxBytes {
            preRoll.removeFirst(preRoll.count - preRollMaxBytes)
        }
    }

    private mutating func finishContinuous(minBytes: Int) -> Data? {
        let data = speechBuffer
        speechBuffer.removeAll(keepingCapacity: false)
        inSpeech = false
        trailingSilenceBytes = 0
        guard data.count >= minBytes else { return nil }
        return data
    }

    private func bytes(forSeconds seconds: TimeInterval) -> Int {
        max(2, Int(Double(sampleRate) * 2.0 * seconds))
    }
}