import Foundation
import CoreFoundation

/// 一起房间 WS 下行事件；未知 type 一律 .unknown（上层静默忽略，R6）。
/// 帧类型出处（D8）：Android TogetherSocketClient.kt:850-889、NovelProtocolModels.kt:36-120；
/// vendor rooms_methods.py:396-397（mode 帧）。
public enum TogetherServerEvent: Equatable, Sendable {
    case ready(CallReadyFrame)
    case playbackSync(WatchMediaState)
    /// 服务端下发的媒体就绪帧（含 `quality_label`）：`TogetherSocketClient.kt:800-837`、
    /// vendor `together/media_methods.py:261`/`rooms_methods.py:405`。
    case mediaReady(WatchMediaReady)
    /// 房间报告伙伴是否正在说话；仅控制本机播放音量。
    case companionSpeaking(Bool)
    /// 服务端点评音频；原始 PCM 在观影模式只提示降音。
    case commentaryAudio(Data, mime: String, caption: String? = nil)
    /// 不带音频的伙伴点评。
    case watchComment(String)
    case stopAudio
    case ttsFallback(text: String, language: String)
    case novelLibrary([TogetherNovelBook])
    case novelChapter(TogetherNovelChapter)
    case novelState(TogetherNovelProgress)
    case modeChanged(String)
    case notice(TogetherNotice)
    case error(TogetherNotice)
    case pong(Double?)
    case hangup
    case unknown(type: String)

    /// 解析一帧；非 JSON/非对象/无 type 返回 nil。
    public static func decode(_ data: Data) -> TogetherServerEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else { return nil }
        let type = ((root["type"] as? String) ?? (root["event"] as? String) ?? "").lowercased()
        guard !type.isEmpty else { return nil }
        let payload = (root["data"] as? [String: Any]) ?? root
        func caption(_ raw: Any?) -> String? {
            guard let raw = raw as? String else { return nil }
            let text = raw.replacingOccurrences(of: #"(?is)<\s*(?:pc[_-]?tts|tts)\b[^>]*>.*?<\s*/\s*(?:pc[_-]?tts|tts)\s*>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)<\s*/?\s*(?:pc[_-]?tts|tts)\b[^>]*>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !["主动承接占位", "下一条是bot主动发出的内容", "用户还没发来新消息"].contains(where: { text.localizedCaseInsensitiveContains($0) }) else { return nil }
            return text
        }
        switch type {
        case "comment", "companion_comment", "bot_text", "reply", "companion_reply", "assistant_text", "chat":
            if type == "chat", payload["role"] as? String == "user" { return .unknown(type: type) }
            let raw = ["comment", "companion_comment"].contains(type)
                ? (payload["text"] ?? payload["comment"])
                : (payload["display_text"] ?? payload["text"] ?? payload["message"])
            guard let text = caption(raw) else { return .unknown(type: type) }
            return .watchComment(text)
        case "ready":
            guard let frame = try? JSONDecoder().decode(CallReadyFrame.self, from: data) else {
                return .unknown(type: type)
            }
            return .ready(frame)
        case "playback_sync", "sync", "watch_sync":
            guard let state = WatchMediaState.parse(payload) else { return .unknown(type: type) }
            return .playbackSync(state)
        case "speaking", "companion_speaking", "tts_state":
            guard let speaking = (payload["speaking"] ?? payload["is_speaking"]) as? Bool else {
                return .unknown(type: type)
            }
            return .companionSpeaking(speaking)
        case "status":
            switch (payload["state"] as? String)?.lowercased() {
            case "speaking": return .companionSpeaking(true)
            case "listening", "idle": return .companionSpeaking(false)
            default: return .unknown(type: type)
            }
        case "audio", "audio_chunk", "tts_audio", "companion_audio":
            func nonblank(_ value: Any?) -> String? {
                guard let text = value as? String, !text.isEmpty,
                      text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil else { return nil }
                return text
            }
            guard let encoded = nonblank(root["data"]) ?? nonblank(payload["audio_base64"])
                    ?? nonblank(payload["audio"]) ?? nonblank(payload["data_base64"]),
                  encoded.utf8.count <= 4 * 1024 * 1024,
                  let bytes = Data(base64Encoded: encoded), !bytes.isEmpty else { return .unknown(type: type) }
            let mime = nonblank(root["mime"]) ?? nonblank(payload["mime"])
                ?? nonblank(payload["mime_type"]) ?? nonblank(payload["format"]) ?? "audio/wav"
            let display = root["display_text"] ?? payload["display_text"] ?? root["text"] ?? payload["text"]
            return .commentaryAudio(bytes, mime: mime, caption: caption(display))
        case "stop_audio":
            return .stopAudio
        case "tts_fallback":
            func field(_ key: String) -> String {
                ((payload[key] as? String) ?? (root[key] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let spoken = field("text")
            let text = spoken.isEmpty ? field("display_text") : spoken
            guard !text.isEmpty else { return .unknown(type: type) }
            return .ttsFallback(text: text, language: field("language"))

        case "media_ready":
            return .mediaReady(WatchMediaReady.parse(payload))
        case "novel_library":
            return .novelLibrary(parseBooks(payload, root: root))
        case "novel_chapter":
            guard let chapter = parseChapter(payload, root: root) else { return .unknown(type: type) }
            return .novelChapter(chapter)
        case "novel_state":
            let state = (payload["state"] as? [String: Any]) ?? (root["state"] as? [String: Any]) ?? payload
            func index(_ key: String) -> Int? {
                if let text = state[key] as? String { return Int32(text).map(Int.init) }
                guard let number = state[key] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                return Int32(number.stringValue).map(Int.init)
            }
            guard let chapter = index("chapter_index") else { return .unknown(type: type) }
            return .novelState(TogetherNovelProgress(
                bookID: (state["book_id"] as? String) ?? "",
                chapterIndex: max(0, chapter),
                paragraphIndex: max(0, index("paragraph_index") ?? 0)))
        case "mode":
            let mode = (payload["mode"] as? String) ?? (root["mode"] as? String) ?? ""
            return mode.isEmpty ? .unknown(type: type) : .modeChanged(mode)
        case "notice":
            let message = (payload["message"] as? String) ?? (root["message"] as? String)
                ?? (payload["text"] as? String) ?? ""
            guard !message.isEmpty else { return .unknown(type: type) }
            return .notice(TogetherNotice(message: message, code: payload["code"] as? String))
        case "media_error", "error":
            let message = (payload["message"] as? String) ?? (payload["text"] as? String) ?? "房间发生异常"
            return .error(TogetherNotice(message: message, code: payload["code"] as? String))
        case "pong":
            return .pong(root["ts"] as? Double)
        case "hangup", "call_hangup", "model_hangup", "room_closed":
            return .hangup
        default:
            return .unknown(type: type)
        }
    }

    private static func int(_ value: Any?) -> Int? {
        if let v = value as? Int { return v }
        if let v = value as? Double { return Int(v) }
        if let v = value as? String { return Int(v) }
        return nil
    }

    private static func parseBooks(_ payload: [String: Any], root: [String: Any]) -> [TogetherNovelBook] {
        let array = (payload["books"] as? [[String: Any]]) ?? (root["books"] as? [[String: Any]]) ?? []
        return array.compactMap { item in
            guard let id = (item["id"] as? String) ?? (item["book_id"] as? String) else { return nil }
            return TogetherNovelBook(
                id: id,
                title: (item["title"] as? String) ?? (item["name"] as? String) ?? id,
                author: (item["author"] as? String) ?? "",
                chapterCount: int(item["chapter_count"]) ?? int(item["chapters_count"]) ?? 0)
        }
    }

    private static func parseChapter(_ payload: [String: Any], root: [String: Any]) -> TogetherNovelChapter? {
        let book = (payload["book"] as? [String: Any]) ?? (root["book"] as? [String: Any]) ?? [:]
        guard let chapter = (payload["chapter"] as? [String: Any]) ?? (root["chapter"] as? [String: Any]) else {
            return nil
        }
        let state = (payload["state"] as? [String: Any]) ?? (root["state"] as? [String: Any]) ?? [:]
        let chapterIndex = int(chapter["chapter_index"]) ?? int(chapter["index"]) ?? int(state["chapter_index"]) ?? 0
        let paragraphs = ((chapter["paragraphs"] as? [Any]) ?? []).compactMap { item -> String? in
            if let text = item as? String { return text.isEmpty ? nil : text }
            if let object = item as? [String: Any] {
                return (object["text"] as? String) ?? (object["content"] as? String)
            }
            return nil
        }
        let tocArray = (payload["chapters"] as? [Any]) ?? (root["chapters"] as? [Any]) ?? []
        let toc = tocArray.enumerated().compactMap { offset, value -> TogetherNovelTOCItem? in
            if let title = value as? String {
                return TogetherNovelTOCItem(index: offset, title: title)
            }
            guard let item = value as? [String: Any] else { return nil }
            return TogetherNovelTOCItem(
                index: int(item["index"]) ?? int(item["chapter_index"]) ?? offset,
                title: (item["title"] as? String) ?? "第 \(offset + 1) 章")
        }
        return TogetherNovelChapter(
            bookID: (book["id"] as? String) ?? (payload["book_id"] as? String) ?? "",
            bookTitle: (book["title"] as? String) ?? (payload["book_title"] as? String) ?? "共读书目",
            chapterIndex: chapterIndex,
            chapterTitle: (chapter["title"] as? String) ?? "第 \(chapterIndex + 1) 章",
            paragraphs: paragraphs, chapters: toc, chapterCount: int(book["chapter_count"]) ?? 0,
            paragraphIndex: int(state["paragraph_index"]) ?? 0)
    }
}

/// 一起房间 WS 上行帧，编码对齐 Android TogetherSocketClient.kt
/// （player_state:1018-1045、novel_progress:486-501、novel_chapter_request:470-484、ping/interrupt:511+）。
public enum TogetherClientFrame: Equatable, Sendable {
    /// 用户主动发送的观影点评，只携带播放状态，不发送媒体直链或截图。
    case watchComment(String, state: WatchMediaState)
    /// 开关一起看语音回复（together/rooms_methods.py:626 set_watch_tts）。
    case setWatchTTS(enabled: Bool)
    /// 一起看定时/手动画面帧（together/rooms_methods.py:844 watch_frame）。
    case watchFrame(imageDataURL: String, trigger: String, capturedAt: Double, state: WatchMediaState)
    /// 请求服务端解析 B 站等受支持视频链接（vendor together/rooms_methods.py:815 resolve_media）。
    case resolveMedia(url: String)
    case playerState(state: WatchMediaState, event: WatchPlaybackEvent)
    case novelProgress(TogetherNovelProgress, sequence: Int)
    /// 选择在线书；翻章使用 novelChapterRequest。
    case novelOpen(bookID: String, chapterIndex: Int, navigationSequence: Int)
    case novelChapterRequest(bookID: String, chapterIndex: Int, navigationSequence: Int)
    case setMode(TogetherMode)
    /// 请求房间的在线书库列表。
    case novelLibraryRequest
    case ping
    case interrupt

    /// 编码为 WS 文本帧；失败返回 nil。
    public func encode() -> Data? {
        switch self {
        case .watchComment(let raw, let state):
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let clock = ISO8601DateFormatter()
            clock.timeZone = .current
            return Self.json(["type": "user_text", "text": text, "source": "ios_native",
                              "client_local_time": clock.string(from: Date()), "client_timezone": TimeZone.current.identifier,
                              "state": state.jsonObject()])
        case .setWatchTTS(let enabled):
            return Self.json(["type": "set_watch_tts", "enabled": enabled])
        case .watchFrame(let imageDataURL, let trigger, let capturedAt, let state):
            let cleaned = imageDataURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return Self.json([
                "type": "watch_frame",
                "trigger": trigger,
                "image": cleaned,
                "captured_at": capturedAt,
                "state": state.jsonObject(),
            ])
        case .resolveMedia(let raw):
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return Self.json(["type": "resolve_media", "url": cleaned])
        case .playerState(let state, let event):
            return Self.json(["type": "player_state", "event": event.rawValue, "state": state.jsonObject()])
        case .novelProgress(let progress, let sequence):
            var object: [String: Any] = [
                "type": "novel_progress", "book_id": progress.bookID,
                "chapter_index": progress.chapterIndex, "paragraph_index": progress.paragraphIndex,
            ]
            if sequence > 0 { object["progress_sequence"] = sequence }
            return Self.json(object)
        case .novelOpen(let bookID, let chapterIndex, let navigation):
            return Self.novelNavigation("novel_open", bookID, chapterIndex, navigation)
        case .novelChapterRequest(let bookID, let chapterIndex, let navigation):
            return Self.novelNavigation("novel_chapter_request", bookID, chapterIndex, navigation)
        case .setMode(let mode):
            return Self.json(["type": "set_mode", "mode": mode.rawValue])
        case .novelLibraryRequest:
            return Self.json(["type": "novel_library_request"])
        case .ping:
            return Self.json(["type": "ping"])
        case .interrupt:
            return Self.json(["type": "interrupt"])
        }
    }

    private static func novelNavigation(_ type: String, _ bookID: String, _ chapterIndex: Int, _ navigation: Int) -> Data? {
        var object: [String: Any] = [
            "type": type, "book_id": bookID, "chapter_index": max(0, chapterIndex),
        ]
        if navigation > 0 { object["navigation_sequence"] = navigation }
        return Self.json(object)
    }

    private static func json(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
