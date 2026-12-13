import Foundation

/// 44 字节 RIFF/WAVE 头封装：上行音频是 16-bit signed LE PCM，客户端手写头（不是 WebRTC）。
///
/// 对齐 Android `TogetherSocketClient.kt:1112-1139` 的 `wrapPcm16AsWav`：
/// 服务端 `together/speech_methods.py` 按 `audio/wav` 直接吃字节，不需要 FFmpeg。
public enum WAVCodec {
    public static let headerByteCount = 44

    /// 给裸 PCM 套 44 字节 WAV 头。sampleRate 默认 16000，channels 默认 1，位深固定 16。
    public static func wrapPCM16(_ pcm: Data, sampleRate: Int = 16000, channels: Int = 1) -> Data {
        let bitsPerSample = 16
        let blockAlign = channels * bitsPerSample / 8
        let byteRate = sampleRate * blockAlign
        var data = Data(capacity: headerByteCount + pcm.count)
        func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        ascii("RIFF")
        le32(UInt32(36 + pcm.count))
        ascii("WAVE")
        ascii("fmt ")
        le32(16)
        le16(1)
        le16(UInt16(channels))
        le32(UInt32(sampleRate))
        le32(UInt32(byteRate))
        le16(UInt16(blockAlign))
        le16(UInt16(bitsPerSample))
        ascii("data")
        le32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    /// 从 WAV 字节里取出裸 PCM；不足 44 字节或非 RIFF 返回 nil。
    public static func pcm(fromWAV wav: Data) -> Data? {
        guard wav.count >= headerByteCount, wav.prefix(4) == Data("RIFF".utf8) else { return nil }
        return wav.subdata(in: headerByteCount..<wav.count)
    }
}

/// 上行音频帧 payload（**实测口径**，非 spec 快照）：
/// Android `TogetherSocketClient.kt:957-985` 发出的键是
/// `data`（base64 WAV）、`mime`、`utterance_id`、`client_local_time`、`client_timezone`，可选 `frame`（JPEG data URL）。
/// 服务端只读 `data`/`mime`/`utterance_id`/`frame`（vendor `rooms_methods.py:781-807`）。
/// 解码同时兼容早期 spec 的 `audio`/`mime_type`/`sample_rate` 形态（R6 缺失字段容忍）。
public struct AudioUtterance: Codable, Equatable, Sendable {
    /// base64 音频（WAV 或压缩音频）；协议字段名是 `data`。
    public let audio: String
    /// MIME 类型；协议字段名是 `mime`。
    public let mimeType: String
    /// 客户端生成的 utterance_id（服务端用于打断/去重）。
    public let utteranceID: String
    /// 客户端本地时间（ISO8601 带时区）。
    public let clientLocalTime: String
    /// 客户端时区标识。
    public let clientTimezone: String
    /// 可选的伴随 JPEG 画面（data:image/jpeg;base64,...，服务端只做多模态理解）。
    public let frameDataURL: String?
    /// 上行采样率；协议不回传，本地记录（默认 16000）。
    public let sampleRate: Int

    private enum CodingKeys: String, CodingKey {
        case audio = "data"
        case mimeType = "mime"
        case utteranceID = "utterance_id"
        case clientLocalTime = "client_local_time"
        case clientTimezone = "client_timezone"
        case frameDataURL = "frame"
        case sampleRate = "sample_rate"
        case legacyAudio = "audio"
        case legacyMimeType = "mime_type"
    }

    /// 由裸 PCM（16kHz/mono/Int16）构造：套 44 字节 WAV 头后 base64。
    public init(
        pcm16: Data,
        sampleRate: Int = 16000,
        utteranceID: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
        clientLocalTime: String = AudioUtterance.iso8601Now(),
        clientTimezone: String = TimeZone.current.identifier,
        frameJPEG: Data? = nil
    ) {
        self.audio = WAVCodec.wrapPCM16(pcm16, sampleRate: sampleRate).base64EncodedString()
        self.mimeType = "audio/wav"
        self.utteranceID = utteranceID
        self.clientLocalTime = clientLocalTime
        self.clientTimezone = clientTimezone
        self.frameDataURL = frameJPEG.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
        self.sampleRate = sampleRate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let primary = try? c.decodeIfPresent(String.self, forKey: .audio)
        let legacy = try? c.decodeIfPresent(String.self, forKey: .legacyAudio)
        self.audio = primary ?? legacy ?? ""
        let mime = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        let legacyMime = try? c.decodeIfPresent(String.self, forKey: .legacyMimeType)
        self.mimeType = mime ?? legacyMime ?? "audio/wav"
        self.utteranceID = (try? c.decodeIfPresent(String.self, forKey: .utteranceID)) ?? ""
        self.clientLocalTime = (try? c.decodeIfPresent(String.self, forKey: .clientLocalTime)) ?? ""
        self.clientTimezone = (try? c.decodeIfPresent(String.self, forKey: .clientTimezone)) ?? ""
        self.frameDataURL = try? c.decodeIfPresent(String.self, forKey: .frameDataURL)
        self.sampleRate = (try? c.decodeIfPresent(Int.self, forKey: .sampleRate)) ?? 16000
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(audio, forKey: .audio)
        try c.encode(mimeType, forKey: .mimeType)
        if !utteranceID.isEmpty { try c.encode(utteranceID, forKey: .utteranceID) }
        if !clientLocalTime.isEmpty { try c.encode(clientLocalTime, forKey: .clientLocalTime) }
        if !clientTimezone.isEmpty { try c.encode(clientTimezone, forKey: .clientTimezone) }
        if let frameDataURL { try c.encode(frameDataURL, forKey: .frameDataURL) }
    }

    public static func iso8601Now(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public var wavData: Data? { Data(base64Encoded: audio) }
    public var pcmData: Data? { guard let wavData else { return nil }; return WAVCodec.pcm(fromWAV: wavData) }
    /// 原始 PCM 字节数 = 样本数 * 2（40ms @16kHz = 640 样本 = 1280 字节）。
    public var pcmByteCount: Int { pcmData?.count ?? 0 }
    public var frameJPEG: Data? {
        guard let frameDataURL else { return nil }
        let base64 = frameDataURL.components(separatedBy: "base64,").last ?? frameDataURL
        return Data(base64Encoded: base64)
    }
}

/// 下行音频帧 payload（**实测口径**）：服务端 `activity_methods.py:1082` 发
/// `{"type":"audio","mime":..,"data":base64,"text":..,"display_text":..,"source":..}`；
/// 兼容旧 spec 的 `audio`/`sample_rate` 字段。
public struct InboundAudioFrame: Decodable, Equatable, Sendable {
    /// base64 音频字节；协议字段名是 `data`。
    public let audio: String
    public let sampleRate: Int
    /// 真实 MIME（可能是 wav/mp3/opus，决定 AVAudioPlayer 路径）。
    public let mimeType: String
    /// 服务端附带的口播文本 / 展示文本 / 来源。
    public let displayText: String?
    public let source: String?

    private enum CodingKeys: String, CodingKey {
        case audio = "data"
        case sampleRate = "sample_rate"
        case mimeType = "mime"
        case legacyMimeType = "mime_type"
        case legacyAudio = "audio"
        case displayText = "display_text"
        case source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let primary = try? c.decodeIfPresent(String.self, forKey: .audio)
        let legacy = try? c.decodeIfPresent(String.self, forKey: .legacyAudio)
        self.audio = primary ?? legacy ?? ""
        let mime = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        let legacyMime = try? c.decodeIfPresent(String.self, forKey: .legacyMimeType)
        self.mimeType = mime ?? legacyMime ?? "audio/wav"
        self.sampleRate = (try? c.decodeIfPresent(Int.self, forKey: .sampleRate)) ?? 24000
        self.displayText = try? c.decodeIfPresent(String.self, forKey: .displayText)
        self.source = try? c.decodeIfPresent(String.self, forKey: .source)
    }

    public var decodedAudio: Data? { Data(base64Encoded: audio) }
    public var isPCM: Bool { mimeType.lowercased().contains("pcm") }
}

/// call_frame 视频帧：单张 JPEG 缩略帧（不是连续视频流），active 表示通话画面开关。
/// 编码按实测协议写 `image`（data URL，Android `TogetherSocketClient.kt:978-985`）；
/// 解码兼容早期 spec 的 `frame`（裸 base64，见 docs/fixtures/captures/call-frame.json）。
public struct CallFrame: Codable, Equatable, Sendable {
    public let active: Bool
    /// 裸 base64 JPEG（不含 data URL 前缀）。
    public let frame: String?

    private enum CodingKeys: String, CodingKey {
        case active, frame, image, type
    }

    public init(active: Bool, jpegData: Data? = nil) {
        self.active = active
        self.frame = jpegData?.base64EncodedString()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.active = (try? c.decodeIfPresent(Bool.self, forKey: .active)) ?? false
        if let legacy = try? c.decodeIfPresent(String.self, forKey: .frame) {
            self.frame = legacy
        } else if let image = try? c.decodeIfPresent(String.self, forKey: .image) {
            let base64 = image.components(separatedBy: "base64,").last ?? image
            self.frame = Data(base64Encoded: base64) != nil ? base64 : nil
        } else {
            self.frame = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("call_frame", forKey: .type)
        try c.encode(active, forKey: .active)
        if let frame {
            try c.encode("data:image/jpeg;base64," + frame, forKey: .image)
        }
    }

    public var jpegData: Data? { guard let frame else { return nil }; return Data(base64Encoded: frame) }
}
