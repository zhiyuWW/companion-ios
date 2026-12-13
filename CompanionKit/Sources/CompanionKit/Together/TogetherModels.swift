import Foundation

/// 一起房间四种模式（POST /room/create 的 mode；非法值服务端静默降级为 call）。
/// 出处：vendor rooms_methods.py:96；Android TogetherSocketClient.kt 房间模式。
public enum TogetherMode: String, CaseIterable, Equatable, Sendable {
    case call, watch, work, novel

    /// 中文标签，与 vendor rooms_methods.py:96 文案对齐。
    public var label: String {
        switch self {
        case .call: return "一起通话"
        case .watch: return "一起看"
        case .work: return "一起工作"
        case .novel: return "一起读"
        }
    }
}

/// 一起看播放态（上行 player_state.state / 下行 playback_sync）。
/// 字段对齐 Android TogetherSocketClient.kt:1018-1045（上行）与 :880-889（下行，两套形态）。
public struct WatchMediaState: Equatable, Sendable {
    public let paused: Bool
    public let currentTimeSeconds: Double
    public let durationSeconds: Double
    public let title: String
    public let source: String
    public let playbackRate: Double

    public init(paused: Bool, currentTimeSeconds: Double, durationSeconds: Double = 0,
                title: String = "", source: String = "url", playbackRate: Double = 1.0) {
        self.paused = paused
        self.currentTimeSeconds = max(0, currentTimeSeconds)
        self.durationSeconds = max(0, durationSeconds)
        self.title = title
        self.source = source
        self.playbackRate = min(4.0, max(0.25, playbackRate))
    }

    /// 下行帧解析：接受 is_playing+position_ms 或 paused+currentTimeSeconds；缺关键字段返回 nil。
    public static func parse(_ object: [String: Any]) -> WatchMediaState? {
        let isPlaying = object["is_playing"] as? Bool
        let pausedField = object["paused"] as? Bool
        guard let paused = pausedField ?? isPlaying.map({ !$0 }) else { return nil }
        let seconds: Double
        if let ms = object["position_ms"] as? Double { seconds = ms / 1000 }
        else if let ms = object["position_ms"] as? Int { seconds = Double(ms) / 1000 }
        else if let s = object["currentTimeSeconds"] as? Double { seconds = s }
        else if let s = object["current_time_seconds"] as? Double { seconds = s }
        else { seconds = 0 }
        let duration = (object["durationSeconds"] as? Double)
            ?? (object["duration_seconds"] as? Double)
            ?? (object["duration_ms"] as? Double).map { $0 / 1000 } ?? 0
        return WatchMediaState(
            paused: paused,
            currentTimeSeconds: seconds,
            durationSeconds: duration,
            title: (object["title"] as? String) ?? (object["media_title"] as? String) ?? "",
            source: (object["source"] as? String) ?? "url",
            playbackRate: (object["playbackRate"] as? Double) ?? (object["playback_rate"] as? Double) ?? 1.0
        )
    }

    /// 编成上行 state 对象（键与 Android WatchMediaStatePayload.toJsonObject 一致）。
    public func jsonObject() -> [String: Any] {
        ["paused": paused, "currentTimeSeconds": currentTimeSeconds, "durationSeconds": durationSeconds,
         "title": title, "source": source, "playbackRate": playbackRate]
    }
}

/// 一起看上行事件类型（Android buildPlayerStatePayload 归一化后的 event）。
public enum WatchPlaybackEvent: String, Equatable, Sendable {
    case play, pause, seeked, ended, loaded
}

/// 书库条目（novel_library.books[]）。
public struct TogetherNovelBook: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let author: String
    public let chapterCount: Int
    public init(id: String, title: String, author: String = "", chapterCount: Int = 0) {
        self.id = id; self.title = title; self.author = author; self.chapterCount = max(0, chapterCount)
    }
}

/// 章节目录项（novel_chapter.chapters[]）。
public struct TogetherNovelTOCItem: Equatable, Sendable {
    public let index: Int
    public let title: String
    public init(index: Int, title: String) { self.index = index; self.title = title }
}

/// 单章内容（novel_chapter 归一化）。
public struct TogetherNovelChapter: Equatable, Sendable {
    public let bookID: String
    public let bookTitle: String
    public let chapterIndex: Int
    public let chapterTitle: String
    public let paragraphs: [String]
    /// 服务端书目声明的总章数与实际目录长度的较大值。
    public let chapterCount: Int
    public let chapters: [TogetherNovelTOCItem]
    public let paragraphIndex: Int
    public init(bookID: String, bookTitle: String, chapterIndex: Int, chapterTitle: String,
                paragraphs: [String], chapters: [TogetherNovelTOCItem] = [], chapterCount: Int = 0, paragraphIndex: Int = 0) {
        self.bookID = bookID; self.bookTitle = bookTitle
        self.chapterIndex = max(0, chapterIndex); self.chapterTitle = chapterTitle
        self.paragraphs = paragraphs; self.chapters = chapters
        self.chapterCount = max(chapters.count, chapterCount)
        self.paragraphIndex = max(0, paragraphIndex)
    }
}

/// 双端阅读进度（novel_progress / novel_state.state）。
public struct TogetherNovelProgress: Equatable, Sendable {
    public let bookID: String
    public let chapterIndex: Int
    public let paragraphIndex: Int
    public init(bookID: String = "", chapterIndex: Int, paragraphIndex: Int) {
        self.bookID = bookID; self.chapterIndex = max(0, chapterIndex); self.paragraphIndex = max(0, paragraphIndex)
    }
}

/// 服务端下行 `media_ready` 帧：一起看媒体就绪（携带清晰度中文标签）。
///
/// 字段出处（D8）：Android `TogetherSocketClient.kt:800-837`（url/audio_url/title/duration/
/// source/resume_time/quality_label）；服务端实际发送见 vendor `together/media_methods.py:261`
/// 与 `together/rooms_methods.py:405`（两处都带 `quality_label`；标签文案由服务端
/// `together/media.py:138` `BILIBILI_QUALITY_LABELS` 生成，客户端原样展示）。
public struct WatchMediaReady: Equatable, Sendable {
    public let url: String
    public let audioURL: String
    public let playbackMode: String
    public let title: String
    public let durationSeconds: Double
    public let source: String
    public let resumeTimeSeconds: Double
    public let qualityLabel: String

    public init(
        url: String = "",
        audioURL: String = "",
        playbackMode: String = "",
        title: String = "",
        durationSeconds: Double = 0,
        source: String = "",
        resumeTimeSeconds: Double = 0,
        qualityLabel: String = ""
    ) {
        self.url = url
        self.audioURL = audioURL
        self.playbackMode = playbackMode
        self.title = title
        self.durationSeconds = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        self.source = source
        self.resumeTimeSeconds = max(0, resumeTimeSeconds.isFinite ? resumeTimeSeconds : 0)
        self.qualityLabel = qualityLabel
    }

    /// 解析 `media_ready` 负载；缺字段取空/0（Android 同样 `orEmpty()`，不因缺字段丢帧）。
    public static func parse(_ object: [String: Any]) -> WatchMediaReady {
        WatchMediaReady(
            url: (object["url"] as? String) ?? "",
            audioURL: (object["audio_url"] as? String) ?? "",
            playbackMode: (object["playback_mode"] as? String) ?? "",
            title: (object["title"] as? String) ?? "",
            durationSeconds: number(object["duration"]) ?? 0,
            source: (object["source"] as? String) ?? "",
            resumeTimeSeconds: number(object["resume_time"]) ?? 0,
            qualityLabel: (object["quality_label"] as? String) ?? ""
        )
    }

    private static func number(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let string = value as? String { return Double(string) }
        return nil
    }
}

/// 房间提示（notice / error 帧）。
public struct TogetherNotice: Equatable, Sendable {
    public let message: String
    public let code: String?
    public init(message: String, code: String? = nil) { self.message = message; self.code = code }
}
