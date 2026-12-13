import Foundation

/// 手记与瞬间（Android `NotebookScreen` + `NoteEditor` + `MomentSnapSheet`）纯逻辑层（R4）。
public enum NotebookPolicy {
    public struct MoodOption: Identifiable, Equatable, Sendable {
        public let id: String
        public let emoji: String
        public let label: String
    }

    public static let moodOptions: [MoodOption] = [
        MoodOption(id: "calm", emoji: "🌿", label: "平静"),
        MoodOption(id: "happy", emoji: "☀️", label: "开心"),
        MoodOption(id: "spark", emoji: "✨", label: "心动"),
        MoodOption(id: "coffee", emoji: "☕️", label: "小憩"),
        MoodOption(id: "rain", emoji: "🌧", label: "低落"),
        MoodOption(id: "night", emoji: "🌙", label: "晚安"),
        MoodOption(id: "play", emoji: "🎮", label: "玩乐"),
    ]

    public enum Filter: String, CaseIterable, Sendable {
        case all
        case synced
        case localOnly

        public var title: String {
            switch self {
            case .all: return "全部"
            case .synced: return "已同步"
            case .localOnly: return "仅本机"
            }
        }
    }

    /// 过滤并排序手记列表：置顶优先，其余按更新时间/创建时间倒序。
    public static func filterAndSort(_ entries: [DiaryEntry], filter: Filter, query: String = "") -> [DiaryEntry] {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = entries.filter { entry in
            switch filter {
            case .all: break
            case .synced: if entry.syncedAt == nil { return false }
            case .localOnly: if entry.syncedAt != nil { return false }
            }
            guard !cleanQuery.isEmpty else { return true }
            return entry.title.lowercased().contains(cleanQuery)
                || entry.content.lowercased().contains(cleanQuery)
                || entry.tagsCSV.lowercased().contains(cleanQuery)
                || (entry.locationLabel?.lowercased().contains(cleanQuery) ?? false)
        }
        return filtered.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            let lt = max(lhs.updatedAt, lhs.createdAt)
            let rt = max(rhs.updatedAt, rhs.createdAt)
            if lt != rt { return lt > rt }
            return lhs.id > rhs.id
        }
    }

    /// 把一条手记/瞬间（文字 / 照片 / CEP v2 语音）构造成 `POST /moment` 请求体。
    public static func makeMomentRequest(
        entry: DiaryEntry,
        photoJPEG: Data?,
        voiceAudioM4A: Data? = nil,
        voiceDurationSec: Double? = nil,
        pinToMap: Bool,
        deliverToChat: Bool = true,
        location: MomentLocationPayload? = nil
    ) -> MomentUploadRequest {
        let heading = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let mood = (entry.moodEmoji ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let combined: String
        if !heading.isEmpty && !body.isEmpty && heading != body {
            combined = (mood.isEmpty ? "" : mood + " ") + "【\(heading)】\n\(body)"
        } else {
            let core = body.isEmpty ? heading : body
            combined = (mood.isEmpty ? "" : mood + " ") + core
        }
        let captured = entry.updatedAt.timeIntervalSince1970 > 0
            ? entry.updatedAt.timeIntervalSince1970
            : entry.createdAt.timeIntervalSince1970

        if let voiceAudioM4A, !voiceAudioM4A.isEmpty {
            let sec = max(0.5, voiceDurationSec ?? 1.0)
            return MomentUploadRequest(
                kind: "voice",
                caption: combined,
                mediaBase64: nil,
                mimeType: "audio/m4a",
                durationMs: Int((sec * 1000.0).rounded()),
                capturedAt: captured,
                location: location,
                weatherHint: entry.weatherLabel ?? "",
                pinToMap: pinToMap,
                mediaType: "audio",
                audioBase64: voiceAudioM4A.base64EncodedString(),
                audioDurationSec: (sec * 10.0).rounded() / 10.0,
                deliverToChat: deliverToChat
            )
        }

        let hasPhoto = (photoJPEG?.isEmpty == false)
        return MomentUploadRequest(
            kind: hasPhoto ? "photo" : "note",
            caption: combined,
            mediaBase64: hasPhoto ? photoJPEG?.base64EncodedString() : nil,
            mimeType: hasPhoto ? "image/jpeg" : nil,
            durationMs: 0,
            capturedAt: captured,
            location: location,
            weatherHint: entry.weatherLabel ?? "",
            pinToMap: pinToMap,
            deliverToChat: deliverToChat
        )
    }

    /// 服务端返回后更新手记的同步态：只有 `!result.isSavedLocalOnly` 才写入 `syncedAt`，严格不造假。
    public static func applyingSyncResult(
        _ result: MomentUploadResult,
        to entry: DiaryEntry,
        syncedAt: Date = Date()
    ) -> DiaryEntry {
        var updated = entry
        if !result.isSavedLocalOnly {
            updated.isDraft = false
            updated.syncedAt = syncedAt
            if let mid = result.momentID, !mid.isEmpty {
                updated.syncMomentID = mid
            }
        }
        return updated
    }
}
