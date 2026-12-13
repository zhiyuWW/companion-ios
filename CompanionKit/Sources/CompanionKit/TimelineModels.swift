import Foundation

/// 时光流条目：本地聚合分页（对应 Room v5 diary_entries，spec/01 §5.1）。
///
/// 注意：公开服务端 v7.5.2 没有 timeline 端点（GatewayApiClient 全文无 timeline path），
/// 本 DTO 只服务本地库读取与 UI 分页，不是网关响应。
public struct TimelineEntry: Decodable, Equatable {
    public let id: String
    public let title: String?
    public let content: String?
    public let moodEmoji: String?
    public let authorRole: String?
    public let createdAtMs: Int64?
    public let updatedAtMs: Int64?
    public let tagsCSV: String?
    public let weatherLabel: String?
    public let locationLabel: String?
    public let imageURI: String?
    public let audioURI: String?
    public let isPinned: Bool?
    public let isDraft: Bool?
    public let syncedAtMs: Int64?
    public let syncMomentID: String?

    enum CodingKeys: String, CodingKey {
        case id, title, content
        case moodEmoji = "mood_emoji"
        case authorRole = "author_role"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
        case tagsCSV = "tags_csv"
        case weatherLabel = "weather_label"
        case locationLabel = "location_label"
        case imageURI = "image_uri"
        case audioURI = "audio_uri"
        case isPinned = "is_pinned"
        case isDraft = "is_draft"
        case syncedAtMs = "synced_at_ms"
        case syncMomentID = "sync_moment_id"
    }
}

/// 时光流分页：游标分页（next_cursor 为不透明串），has_more 便于 UI 判断。
public struct TimelinePage: Decodable, Equatable {
    public let items: [TimelineEntry]
    public let nextCursor: String?
    public let hasMore: Bool?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([TimelineEntry].self, forKey: .items)) ?? nil ?? []
        nextCursor = try? c.decodeIfPresent(String.self, forKey: .nextCursor)
        hasMore = try? c.decodeIfPresent(Bool.self, forKey: .hasMore)
    }
}
