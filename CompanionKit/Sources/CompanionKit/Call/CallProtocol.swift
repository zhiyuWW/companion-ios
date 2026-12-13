import Foundation

/// 通话链路常量（全部有上游出处，见 docs/04 §4/§5）。
public enum CallTiming {
    /// 业务心跳间隔：Android `TogetherSocketClient.kt` 的 25s 业务 ping（docs/04 §4）。
    public static let heartbeatInterval: TimeInterval = 25
    /// `ready` 握手超时：Android `openAndAwaitReady(timeoutMs = 10_000)`（TogetherSocketClient.kt:226）。
    public static let handshakeTimeout: TimeInterval = 10
    /// 断线重连首次退避（2s 起、×2 至 30s、±25%）。
    public static let reconnectInitialDelay: TimeInterval = 2
    public static let reconnectMaxDelay: TimeInterval = 30
    public static let reconnectJitterRatio: Double = 0.25
    /// 发送队列上限（01-architecture §4 背压：超限丢最旧音频帧）。
    public static let maxSendQueue = 32
    /// 握手头：Android `HEADER_NATIVE_CLIENT = "X-Together-Native-Client"`（TogetherSocketClient.kt:1098）。
    public static let nativeClientHeader = "X-Together-Native-Client"
    /// iOS 客户端标识（Android 对应 `android-v1`；iOS 用 `ios-v1`）。
    public static let nativeClientValue = "ios-v1"
}

/// 房间 WS 地址推导：从 `/room/create` 返回的 roomUrl 推 `ws(s)://host:port/ws?ticket=|?resume=`。
///
/// 逐条对齐 Android `TogetherSocketClient.deriveTogetherWebSocketUrl`（TogetherSocketClient.kt:898-943）：
/// - scheme：https/wss → wss，其它 → ws；
/// - 路径：已以 `/ws` 结尾保留；含 `/room/` `/native/` `/join/` → `/ws`；否则 `<path>/ws`；
/// - query：resume 存在时**替换**掉 ticket/resume 并追加 `resume=`；否则沿用原 query，
///   若既无 ticket 也无 resume 则从 `/join/<ticket>` 提取 ticket 追加 `ticket=`。
public struct CallSocketURL: Equatable, Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// 推导失败（URL 非法 / 缺 host）返回 nil；调用方按「房间地址无效」处理。
    public static func derive(roomURL: String, resumeToken: String? = nil) -> CallSocketURL? {
        guard var components = URLComponents(string: roomURL),
              let host = components.host, !host.isEmpty else { return nil }
        let scheme = (components.scheme ?? "").lowercased()
        let wsScheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        let path = components.path

        var effectiveResume: String?
        if let cleaned = resumeToken?.trimmingCharacters(in: .whitespacesAndNewlines), !cleaned.isEmpty {
            effectiveResume = cleaned
        }

        let wsPath: String
        if path.hasSuffix("/ws") {
            wsPath = path
        } else if path.contains("/room/") || path.contains("/native/") || path.contains("/join/") {
            wsPath = "/ws"
        } else {
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            wsPath = trimmed + "/ws"
        }

        var queryParts: [String] = []
        var hasTicket = false
        var hasResume = false
        let extractedTicket = extractTicket(fromPath: path)
        if let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty {
            for part in rawQuery.split(separator: "&") where !part.isEmpty {
                let key = part.split(separator: "=", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
                if effectiveResume != nil, key == "ticket" || key == "resume" { continue }
                if key == "ticket" { hasTicket = true }
                if key == "resume" { hasResume = true }
                queryParts.append(String(part))
            }
        }
        if let effectiveResume {
            queryParts.append("resume=" + percentEncode(effectiveResume))
        } else if !hasResume, !hasTicket, let extractedTicket {
            queryParts.append("ticket=" + percentEncode(extractedTicket))
        }

        components.scheme = wsScheme
        components.path = wsPath
        components.percentEncodedQuery = queryParts.isEmpty ? nil : queryParts.joined(separator: "&")
        guard let url = components.url else { return nil }
        return CallSocketURL(url: url)
    }

    /// 从 `/join/<ticket>` 抽 ticket（Android `extractJoinTicket`，TogetherSocketClient.kt:1080-1088）。
    public static func extractTicket(fromPath path: String) -> String? {
        guard let range = path.range(of: "/join/") else { return nil }
        let tail = path[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !tail.isEmpty else { return nil }
        return tail.split(separator: "/").first.map(String.init)
    }

    /// Origin 头：WS 的 http(s) origin（Android TogetherSocketClient.kt:203-205）。
    public var origin: String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else { return nil }
        let scheme = url.scheme == "wss" ? "https" : "http"
        let port = components.port.map { ":\($0)" } ?? ""
        return scheme + "://" + host + port
    }

    private static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// 服务端 `ready` 首帧（vendor `together/server.py:662`；Android 解析 TogetherSocketClient.kt:608-655）。
public struct CallReadyFrame: Decodable, Equatable, Sendable {
    public let resumeToken: String?
    public let roomID: String?
    public let mode: String?
    public let resumed: Bool
    public let memberRole: String?
    public let companionName: String?
    public let callIdleSeconds: Int
    public let callTTSEnabled: Bool
    /// 服务端生效的 TTS 语言（`ready.call.effective_tts_language`）；本地兜底语言的回落值。
    public let effectiveTTSLanguage: String?

    private struct Room: Decodable {
        let id: String?
        let roomID: String?
        let mode: String?
        let botName: String?
        let roleName: String?
        let call: Call?
        enum CodingKeys: String, CodingKey {
            case id, mode, call
            case roomID = "room_id"
            case botName = "bot_name"
            case roleName = "role_name"
        }
    }

    private struct Call: Decodable {
        let idleSeconds: Int?
        let ttsEnabled: Bool?
        let effectiveTTSLanguage: String?
        enum CodingKeys: String, CodingKey {
            case idleSeconds = "idle_seconds"
            case ttsEnabled = "tts_enabled"
            case effectiveTTSLanguage = "effective_tts_language"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case room, mode, resumed
        case resumeToken = "resume_token"
        case roomID = "room_id"
        case memberRole = "member_role"
        case companionName = "bot_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.resumeToken = try? c.decodeIfPresent(String.self, forKey: .resumeToken)
        self.resumed = (try? c.decodeIfPresent(Bool.self, forKey: .resumed)) ?? false
        self.memberRole = try? c.decodeIfPresent(String.self, forKey: .memberRole)
        let room = try? c.decodeIfPresent(Room.self, forKey: .room)
        self.roomID = room?.id ?? room?.roomID ?? (try? c.decodeIfPresent(String.self, forKey: .roomID))
        self.mode = room?.mode ?? (try? c.decodeIfPresent(String.self, forKey: .mode))
        self.companionName = room?.botName ?? room?.roleName ?? (try? c.decodeIfPresent(String.self, forKey: .companionName))
        self.callIdleSeconds = min(600, max(30, room?.call?.idleSeconds ?? 120))
        self.callTTSEnabled = room?.call?.ttsEnabled ?? true
        self.effectiveTTSLanguage = room?.call?.effectiveTTSLanguage
    }
}

/// 服务端下行事件（只列通话链需要者；未知 type 一律 `.unknown` 由上层静默忽略，R6）。
public enum CallServerEvent: Equatable, Sendable {
    case ready(CallReadyFrame)
    case audio(InboundAudioFrame)
    case ttsFallback(text: String, displayText: String?, source: String?, language: String?)
    case stopAudio(interrupted: Bool)
    case status(state: String, text: String?)
    case speaking(Bool)
    case transcript(text: String, fromCompanion: Bool)
    case botText(text: String, isDelta: Bool)
    case serverError(message: String, code: String?)
    case hangup
    case callTTSEnabled(Bool)
    /// 「与你」模式（mode=work）：服务端推送的电脑端屏幕协作上下文。
    case workContext(summary: String?, appName: String?, scene: String?)
    /// 同房间切换至「一起看」时的媒体解析与同步下行事件。
    case mediaReady(WatchMediaReady)
    case mediaResolving(message: String)
    case playbackSync(WatchMediaState)
    case modeChanged(String)
    case watchTTSEnabled(Bool)
    case unknown(type: String)

    /// 解析失败（非 JSON / 非对象 / 无 type）返回 nil；未知 type 返回 `.unknown`。
    public static func decode(_ data: Data) -> CallServerEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else { return nil }
        let type = ((root["type"] as? String) ?? (root["event"] as? String) ?? "").lowercased()
        guard !type.isEmpty else { return nil }
        let payload = (root["data"] as? [String: Any]) ?? root
        switch type {
        case "ready":
            guard let frame = try? JSONDecoder().decode(CallReadyFrame.self, from: data) else {
                return .unknown(type: type)
            }
            return .ready(frame)
        case "audio", "audio_chunk", "tts_audio", "companion_audio":
            guard let frame = try? JSONDecoder().decode(InboundAudioFrame.self, from: data) else {
                return .unknown(type: type)
            }
            return .audio(frame)
        case "tts_fallback":
            let text = (payload["text"] as? String) ?? (root["text"] as? String) ?? ""
            let display = (payload["display_text"] as? String) ?? (root["display_text"] as? String)
            let source = payload["source"] as? String
            // 帧内 language（Android FullDuplexAudioEngine.kt:868-871 用它选本地 TTS 语言）。
            let language = (payload["language"] as? String) ?? (root["language"] as? String)
            return .ttsFallback(text: text, displayText: display, source: source, language: language)
        case "stop_audio":
            let interrupted = (root["interrupted"] as? Bool) ?? false
            return .stopAudio(interrupted: interrupted)
        case "status":
            let state = (payload["state"] as? String) ?? ""
            let text = payload["text"] as? String
            return .status(state: state, text: text)
        case "speaking", "companion_speaking", "tts_state":
            let speaking = (payload["speaking"] as? Bool) ?? (root["speaking"] as? Bool) ?? false
            return .speaking(speaking)
        case "user_text", "user_transcript":
            let text = (payload["text"] as? String) ?? (root["text"] as? String) ?? ""
            return .transcript(text: text, fromCompanion: false)
        case "transcript", "asr":
            let text = (payload["text"] as? String) ?? (root["text"] as? String) ?? ""
            let role = ((payload["role"] as? String) ?? (root["role"] as? String) ?? "").lowercased()
            return .transcript(text: text, fromCompanion: role != "user")
        case "bot_text", "assistant_text", "companion_text":
            let text = (payload["text"] as? String) ?? (root["text"] as? String) ?? ""
            return .botText(text: text, isDelta: false)
        case "bot_delta", "assistant_delta":
            let text = (payload["text"] as? String) ?? (root["text"] as? String) ?? ""
            return .botText(text: text, isDelta: true)
        case "error", "notice":
            let message = (payload["message"] as? String) ?? (root["message"] as? String) ?? ""
            let code = (payload["code"] as? String) ?? (root["code"] as? String)
            return .serverError(message: message, code: code)
        case "hangup", "call_hangup", "model_hangup", "room_closed":
            return .hangup
        case "call_tts":
            let enabled = (payload["enabled"] as? Bool) ?? true
            return .callTTSEnabled(enabled)
        case "watch_tts":
            let enabled = (payload["enabled"] as? Bool) ?? true
            return .watchTTSEnabled(enabled)
        case "mode":
            let mode = (payload["mode"] as? String) ?? (root["mode"] as? String) ?? ""
            return mode.isEmpty ? .unknown(type: type) : .modeChanged(mode)
        case "media_resolving":
            let message = (payload["message"] as? String) ?? (root["message"] as? String) ?? "正在解析视频链接…"
            return .mediaResolving(message: message)
        case "media_ready":
            return .mediaReady(WatchMediaReady.parse(payload))
        case "playback_sync", "sync", "watch_sync":
            guard let state = WatchMediaState.parse(payload) else { return .unknown(type: type) }
            return .playbackSync(state)
        case "work_context":
            let ctx = (root["context"] as? [String: Any]) ?? (payload["context"] as? [String: Any]) ?? payload
            let current = ctx["current"] as? [String: Any]
            let observation = ctx["observation"] as? [String: Any]
            let appName = (current?["app_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let scene = ((observation?["scene"] as? String) ?? (current?["scene"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = (observation?["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .workContext(
                summary: summary?.isEmpty == true ? nil : summary,
                appName: appName?.isEmpty == true ? nil : appName,
                scene: scene?.isEmpty == true ? nil : scene
            )
        default:
            return .unknown(type: type)
        }
    }
}

/// 客户端上行帧（逐条对齐 Android TogetherSocketClient.kt:291-350、511、957-1000）。
public enum CallClientFrame: Equatable, Sendable {
    case callState(active: Bool)
    case callActivity
    case callIdle
    case audio(AudioUtterance)
    case videoFrame(jpeg: Data)
    case callFrameActive(Bool)
    case ping
    case interrupt
    /// 「与你」房间内发送文字消息（可附带相册照片或视频关键帧 JPEG，走同一条 WS 的 user_text 协议）。
    case userText(text: String, frameJPEG: Data? = nil)
    /// 「与你」模式下主动请求服务端刷新一次电脑端屏幕协作上下文。
    case refreshWorkContext
    /// 同房间动态切换模式（如 work <-> watch）。
    case setMode(String)
    /// 一起看：发送 B站/抖音/直链交由服务端 CEP 解析。
    case resolveMedia(url: String)
    /// 一起看：上报播放器状态。
    case playerState(WatchMediaState, event: String)
    /// 一起看：发送当前画面帧供伙伴自然评论。
    case watchFrame(jpeg: Data, trigger: String, state: WatchMediaState?)
    /// 一起看：开关伙伴观影语音评论。
    case setWatchTTS(enabled: Bool)

    /// 编码成 WS 文本帧；无法编码返回 nil（调用方当作发送失败，不重试）。
    public func encode() -> Data? {
        switch self {
        case .callState(let active):
            return Self.json(["type": "call_state", "active": active])
        case .callActivity:
            return Self.json(["type": "call_activity"])
        case .callIdle:
            return Self.json([
                "type": "call_idle",
                "client_local_time": AudioUtterance.iso8601Now(),
                "client_timezone": TimeZone.current.identifier,
            ])
        case .audio(let utterance):
            guard let payload = Self.jsonObject(utterance) else { return nil }
            var object = payload
            object["type"] = "audio_utterance"
            return Self.json(object)
        case .videoFrame(let jpeg):
            guard !jpeg.isEmpty else { return nil }
            return Self.json([
                "type": "call_frame",
                "active": true,
                "image": "data:image/jpeg;base64," + jpeg.base64EncodedString(),
            ])
        case .callFrameActive(let active):
            return Self.json(["type": "call_frame", "active": active])
        case .ping:
            return Self.json(["type": "ping"])
        case .interrupt:
            return Self.json(["type": "interrupt"])
        case .userText(let text, let frameJPEG):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            var body: [String: Any] = [
                "type": "user_text",
                "text": trimmed,
                "source": "ios_native",
                "client_local_time": AudioUtterance.iso8601Now(),
                "client_timezone": TimeZone.current.identifier,
            ]
            if let frameJPEG, !frameJPEG.isEmpty {
                body["frame"] = "data:image/jpeg;base64," + frameJPEG.base64EncodedString()
            }
            return Self.json(body)
        case .refreshWorkContext:
            return Self.json(["type": "refresh_work_context"])
        case .setMode(let mode):
            let trimmed = mode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return Self.json(["type": "set_mode", "mode": trimmed])
        case .resolveMedia(let url):
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return Self.json(["type": "resolve_media", "url": trimmed])
        case .playerState(let state, let event):
            let normalizedEvent = event.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "play" : event
            return Self.json([
                "type": "player_state",
                "event": normalizedEvent,
                "state": [
                    "title": state.title,
                    "source": state.source,
                    "current_time": state.currentTimeSeconds,
                    "duration": state.durationSeconds,
                    "paused": state.paused,
                    "playback_rate": state.playbackRate,
                ],
            ])
        case .watchFrame(let jpeg, let trigger, let state):
            guard !jpeg.isEmpty else { return nil }
            var body: [String: Any] = [
                "type": "watch_frame",
                "trigger": trigger,
                "manual": trigger == "manual",
                "image": "data:image/jpeg;base64," + jpeg.base64EncodedString(),
            ]
            if let state {
                body["captured_at"] = state.currentTimeSeconds
                body["state"] = [
                    "title": state.title,
                    "source": state.source,
                    "current_time": state.currentTimeSeconds,
                    "duration": state.durationSeconds,
                    "paused": state.paused,
                    "playback_rate": state.playbackRate,
                ]
            }
            return Self.json(body)
        case .setWatchTTS(let enabled):
            return Self.json(["type": "set_watch_tts", "enabled": enabled])
        }
    }

    private static func jsonObject<T: Encodable>(_ value: T) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    private static func json(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
