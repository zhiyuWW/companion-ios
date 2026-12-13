import Foundation

/// 坐标系统（上游 Room saved_places.coord_system，Entities.kt:28 默认 "wgs84"）。
///
/// String 原始值枚举；从库里读到时未知值不 crash，走 storedRaw 初始化回落到 wgs84
/// （上游 toDomain 也是 ifBlank 回落，Entities.kt:39）。
public enum CoordSystem: String, Codable, Sendable, Equatable, CaseIterable {
    case wgs84
    case gcj02
    case bd09

    public static func normalized(_ raw: String) -> CoordSystem? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "wgs84", "wgs-84": return .wgs84
        case "gcj02", "gcj-02": return .gcj02
        case "bd09", "bd-09", "bd09ll": return .bd09
        default: return nil
        }
    }

    /// 未知值回落 wgs84（不 crash、不丢行）。
    public init(storedRaw: String) {
        self = CoordSystem.normalized(storedRaw) ?? .wgs84
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CoordSystem(storedRaw: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public extension Date {
    /// 上游毫秒时间戳 ↔ Date（保存时不经过字符串，避免精度丢失）。
    init(millisecondsSince1970 milliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    var millisecondsSince1970: Int64 {
        Int64((timeIntervalSince1970 * 1_000).rounded())
    }
}

/// 常用地点（本地库模型，对应上游 core/model/LocalModels.kt 的 SavedPlace +
/// core/database/Entities.kt:17-55 的 SavedPlaceEntity）。
///
/// aliases 在库里存 aliases_csv（逗号分隔、最多 8 个，Entities.kt:37/50）；
/// createdAt/updatedAt 是本轮附加的毫秒时间戳列（上游 Room 表没有这两列）。
public struct SavedPlace: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var name: String
    public var kind: String
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double
    public var aliases: [String]
    public var parentName: String
    public var coordSystem: CoordSystem
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: Int64 = 0,
        name: String,
        kind: String = "custom",
        latitude: Double,
        longitude: Double,
        radiusMeters: Double = 150,
        aliases: [String] = [],
        parentName: String = "",
        coordSystem: CoordSystem = .wgs84,
        createdAt: Date = .init(timeIntervalSince1970: 0),
        updatedAt: Date = .init(timeIntervalSince1970: 0)
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.aliases = aliases
        self.parentName = parentName
        self.coordSystem = coordSystem
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 库内 CSV 形式（上游 Entities.kt:37/50：split(",") + trim + 去空 + 最多 8 个）。
    public var aliasesCSV: String {
        Self.encodeAliases(aliases)
    }

    public static func encodeAliases(_ aliases: [String]) -> String {
        let cleaned: [String] = aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let limited: [String] = cleaned.count > 8 ? Array(cleaned[0..<8]) : cleaned
        return limited.joined(separator: ",")
    }

    public static func decodeAliases(_ csv: String) -> [String] {
        let parts: [String] = csv.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let limited: [String] = parts.count > 8 ? Array(parts[0..<8]) : parts
        return limited
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case latitude
        case longitude
        case radiusMeters = "radius_meters"
        case aliases = "aliases"
        case parentName = "parent_name"
        case coordSystem = "coord_system"
        case createdAtMilliseconds = "created_at_ms"
        case updatedAtMilliseconds = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "custom"
        latitude = try container.decode(Double.self, forKey: .latitude)
        longitude = try container.decode(Double.self, forKey: .longitude)
        radiusMeters = try container.decodeIfPresent(Double.self, forKey: .radiusMeters) ?? 150
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        parentName = try container.decodeIfPresent(String.self, forKey: .parentName) ?? ""
        coordSystem = CoordSystem(storedRaw: try container.decodeIfPresent(String.self, forKey: .coordSystem) ?? "wgs84")
        createdAt = Date(millisecondsSince1970: try container.decodeIfPresent(Int64.self, forKey: .createdAtMilliseconds) ?? 0)
        updatedAt = Date(millisecondsSince1970: try container.decodeIfPresent(Int64.self, forKey: .updatedAtMilliseconds) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        try container.encode(latitude, forKey: .latitude)
        try container.encode(longitude, forKey: .longitude)
        try container.encode(radiusMeters, forKey: .radiusMeters)
        try container.encode(aliases, forKey: .aliases)
        try container.encode(parentName, forKey: .parentName)
        try container.encode(coordSystem.rawValue, forKey: .coordSystem)
        try container.encode(createdAt.millisecondsSince1970, forKey: .createdAtMilliseconds)
        try container.encode(updatedAt.millisecondsSince1970, forKey: .updatedAtMilliseconds)
    }
}

/// 纪念日（本地库模型，对应上游 core/database/Entities.kt:208-215 的 AnniversaryEntity
/// 与 core/model/LocalModels.kt 的 AnniversaryItem）。
///
/// 逐列对齐上游 id/title/target_date_iso/emoji/note；created_at_ms/updated_at_ms 是本轮
/// 附加的毫秒时间戳列（与 saved_places 同口径：排序与编辑时间用，不影响上游列对应）。
/// 日期一律 "YYYY-MM-DD"（上游 ISO 串），按每年同月日倒数，**不做农历/复杂重复规则**。
public struct Anniversary: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var title: String
    public var targetDateISO: String
    public var emoji: String
    public var note: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: Int64 = 0,
        title: String,
        targetDateISO: String,
        emoji: String = "✨",
        note: String = "",
        createdAt: Date = .init(timeIntervalSince1970: 0),
        updatedAt: Date = .init(timeIntervalSince1970: 0)
    ) {
        self.id = id
        self.title = title
        self.targetDateISO = targetDateISO
        self.emoji = emoji
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 日期是否是可解析的 "YYYY-MM-DD"（非法日期行照样保留，只影响展示降级）。
    public var hasValidTargetDate: Bool {
        AnniversaryCountdownMath.isValidISODate(targetDateISO)
    }

    // R6：显式 snake_case，禁用 .convertFromSnakeCase。
    enum CodingKeys: String, CodingKey {
        case id
        case title
        case targetDateISO = "target_date_iso"
        case emoji
        case note
        case createdAtMilliseconds = "created_at_ms"
        case updatedAtMilliseconds = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        title = try container.decode(String.self, forKey: .title)
        targetDateISO = try container.decode(String.self, forKey: .targetDateISO)
        emoji = try container.decodeIfPresent(String.self, forKey: .emoji) ?? "✨"
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        createdAt = Date(millisecondsSince1970: try container.decodeIfPresent(Int64.self, forKey: .createdAtMilliseconds) ?? 0)
        updatedAt = Date(millisecondsSince1970: try container.decodeIfPresent(Int64.self, forKey: .updatedAtMilliseconds) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(targetDateISO, forKey: .targetDateISO)
        try container.encode(emoji, forKey: .emoji)
        try container.encode(note, forKey: .note)
        try container.encode(createdAt.millisecondsSince1970, forKey: .createdAtMilliseconds)
        try container.encode(updatedAt.millisecondsSince1970, forKey: .updatedAtMilliseconds)
    }
}

/// 日记 / 手记（本地库模型，对应上游 `core/database/Entities.kt` 的 DiaryEntryEntity 与
/// `app/schemas/.../5.json` 的 `diary_entries`）。
///
/// 16 列、列序、类型与上游 Room v5 一致（R6：显式 snake_case `CodingKeys`）；唯一差异是
/// **可空性**——Android 用 `''`/0 哨兵表示「未设置 / 未同步」，iOS 允许这些列存 NULL：
/// `synced_at_ms = NULL` 表示「从未同步」（不写 0，1970 会被读成假的已同步时间），
/// `mood_emoji` / `weather_label` / `location_label` / `image_uri` / `audio_uri` /
/// `sync_moment_id` 同理用 nil 表示「没有」，不写空串冒充。
/// 游戏手记草稿（`Games/GameDiaryDraft.swift`）是本表当前唯一读写方，列映射见 ADR-0006。
public struct DiaryEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var title: String
    public var content: String
    public var moodEmoji: String?
    public var authorRole: String
    public var createdAt: Date
    public var updatedAt: Date
    public var tagsCSV: String
    public var weatherLabel: String?
    public var locationLabel: String?
    public var imageURI: String?
    public var audioURI: String?
    public var isPinned: Bool
    public var isDraft: Bool
    public var syncedAt: Date?
    public var syncMomentID: String?

    public init(
        id: Int64 = 0,
        title: String,
        content: String,
        moodEmoji: String? = nil,
        authorRole: String = "user",
        createdAt: Date = .init(timeIntervalSince1970: 0),
        updatedAt: Date = .init(timeIntervalSince1970: 0),
        tagsCSV: String = "",
        weatherLabel: String? = nil,
        locationLabel: String? = nil,
        imageURI: String? = nil,
        audioURI: String? = nil,
        isPinned: Bool = false,
        isDraft: Bool = false,
        syncedAt: Date? = nil,
        syncMomentID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.moodEmoji = moodEmoji
        self.authorRole = authorRole
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tagsCSV = tagsCSV
        self.weatherLabel = weatherLabel
        self.locationLabel = locationLabel
        self.imageURI = imageURI
        self.audioURI = audioURI
        self.isPinned = isPinned
        self.isDraft = isDraft
        self.syncedAt = syncedAt
        self.syncMomentID = syncMomentID
    }

    // R6：显式 snake_case，禁用 .convertFromSnakeCase；未知字段忽略、缺失字段 decodeIfPresent。
    enum CodingKeys: String, CodingKey {
        case id
        case title
        case content
        case moodEmoji = "mood_emoji"
        case authorRole = "author_role"
        case createdAtMilliseconds = "created_at_ms"
        case updatedAtMilliseconds = "updated_at_ms"
        case tagsCSV = "tags_csv"
        case weatherLabel = "weather_label"
        case locationLabel = "location_label"
        case imageURI = "image_uri"
        case audioURI = "audio_uri"
        case isPinned = "is_pinned"
        case isDraft = "is_draft"
        case syncedAtMilliseconds = "synced_at_ms"
        case syncMomentID = "sync_moment_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        title = try container.decode(String.self, forKey: .title)
        content = try container.decode(String.self, forKey: .content)
        moodEmoji = try container.decodeIfPresent(String.self, forKey: .moodEmoji)
        authorRole = try container.decodeIfPresent(String.self, forKey: .authorRole) ?? "user"
        createdAt = Date(millisecondsSince1970: try container.decodeIfPresent(Int64.self, forKey: .createdAtMilliseconds) ?? 0)
        updatedAt = Date(millisecondsSince1970: try container.decodeIfPresent(Int64.self, forKey: .updatedAtMilliseconds) ?? 0)
        tagsCSV = try container.decodeIfPresent(String.self, forKey: .tagsCSV) ?? ""
        weatherLabel = try container.decodeIfPresent(String.self, forKey: .weatherLabel)
        locationLabel = try container.decodeIfPresent(String.self, forKey: .locationLabel)
        imageURI = try container.decodeIfPresent(String.self, forKey: .imageURI)
        audioURI = try container.decodeIfPresent(String.self, forKey: .audioURI)
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isDraft = try container.decodeIfPresent(Bool.self, forKey: .isDraft) ?? false
        syncedAt = try container.decodeIfPresent(Int64.self, forKey: .syncedAtMilliseconds)
            .map { Date(millisecondsSince1970: $0) }
        syncMomentID = try container.decodeIfPresent(String.self, forKey: .syncMomentID)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(moodEmoji, forKey: .moodEmoji)
        try container.encode(authorRole, forKey: .authorRole)
        try container.encode(createdAt.millisecondsSince1970, forKey: .createdAtMilliseconds)
        try container.encode(updatedAt.millisecondsSince1970, forKey: .updatedAtMilliseconds)
        try container.encode(tagsCSV, forKey: .tagsCSV)
        try container.encodeIfPresent(weatherLabel, forKey: .weatherLabel)
        try container.encodeIfPresent(locationLabel, forKey: .locationLabel)
        try container.encodeIfPresent(imageURI, forKey: .imageURI)
        try container.encodeIfPresent(audioURI, forKey: .audioURI)
        try container.encode(isPinned, forKey: .isPinned)
        try container.encode(isDraft, forKey: .isDraft)
        try container.encodeIfPresent(syncedAt?.millisecondsSince1970, forKey: .syncedAtMilliseconds)
        try container.encodeIfPresent(syncMomentID, forKey: .syncMomentID)
    }
}


/// 本机游戏战绩统计（v5 `game_stats` 表，对应上游 Room v5 `game_stats`）。
public struct GameStatRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { gameType }
    public var gameType: String
    public var totalPlayed: Int
    public var wins: Int
    public var losses: Int
    public var draws: Int
    public var lastGameID: String
    public var lastPlayedAt: Date

    public init(
        gameType: String,
        totalPlayed: Int = 0,
        wins: Int = 0,
        losses: Int = 0,
        draws: Int = 0,
        lastGameID: String = "",
        lastPlayedAt: Date = .init(timeIntervalSince1970: 0)
    ) {
        self.gameType = gameType
        self.totalPlayed = totalPlayed
        self.wins = wins
        self.losses = losses
        self.draws = draws
        self.lastGameID = lastGameID
        self.lastPlayedAt = lastPlayedAt
    }

    public var winRatePercent: Int {
        guard totalPlayed > 0 else { return 0 }
        return Int((Double(wins) * 100.0 / Double(totalPlayed)).rounded())
    }

    enum CodingKeys: String, CodingKey {
        case gameType = "game_type"
        case totalPlayed = "total_played"
        case wins, losses, draws
        case lastGameID = "last_game_id"
        case lastPlayedAtMs = "last_played_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gameType = try c.decode(String.self, forKey: .gameType)
        totalPlayed = try c.decodeIfPresent(Int.self, forKey: .totalPlayed) ?? 0
        wins = try c.decodeIfPresent(Int.self, forKey: .wins) ?? 0
        losses = try c.decodeIfPresent(Int.self, forKey: .losses) ?? 0
        draws = try c.decodeIfPresent(Int.self, forKey: .draws) ?? 0
        lastGameID = try c.decodeIfPresent(String.self, forKey: .lastGameID) ?? ""
        lastPlayedAt = Date(millisecondsSince1970: try c.decodeIfPresent(Int64.self, forKey: .lastPlayedAtMs) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gameType, forKey: .gameType)
        try c.encode(totalPlayed, forKey: .totalPlayed)
        try c.encode(wins, forKey: .wins)
        try c.encode(losses, forKey: .losses)
        try c.encode(draws, forKey: .draws)
        try c.encode(lastGameID, forKey: .lastGameID)
        try c.encode(lastPlayedAt.millisecondsSince1970, forKey: .lastPlayedAtMs)
    }
}


/// 一起看续播位置记录（v6 `watch_resume` 表）。
public struct WatchResumeRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { mediaKey }
    public var mediaKey: String
    public var url: String
    public var title: String
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var updatedAt: Date

    public init(
        mediaKey: String,
        url: String,
        title: String,
        positionSeconds: Double,
        durationSeconds: Double,
        updatedAt: Date = Date()
    ) {
        self.mediaKey = mediaKey
        self.url = url
        self.title = title
        self.positionSeconds = max(0, positionSeconds)
        self.durationSeconds = max(0, durationSeconds)
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case mediaKey = "media_key"
        case url, title
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mediaKey = try c.decode(String.self, forKey: .mediaKey)
        url = try c.decode(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        positionSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .positionSeconds) ?? 0)
        durationSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0)
        updatedAt = Date(millisecondsSince1970: try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mediaKey, forKey: .mediaKey)
        try c.encode(url, forKey: .url)
        try c.encode(title, forKey: .title)
        try c.encode(positionSeconds, forKey: .positionSeconds)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(updatedAt.millisecondsSince1970, forKey: .updatedAtMs)
    }
}

/// 一起读本地书架条目（v6 `local_books` 表）。
public struct LocalBookRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var author: String
    public var format: String
    /// 存储在 App Support/LocalBooks 下的相对文件名。
    public var fileName: String
    public var chapterIndex: Int
    public var paragraphIndex: Int
    public var chapterCount: Int
    public var updatedAt: Date

    public init(
        id: String,
        title: String,
        author: String = "",
        format: String = "txt",
        fileName: String,
        chapterIndex: Int = 0,
        paragraphIndex: Int = 0,
        chapterCount: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.format = format
        self.fileName = fileName
        self.chapterIndex = max(0, chapterIndex)
        self.paragraphIndex = max(0, paragraphIndex)
        self.chapterCount = max(0, chapterCount)
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, author, format
        case fileName = "file_name"
        case chapterIndex = "chapter_index"
        case paragraphIndex = "paragraph_index"
        case chapterCount = "chapter_count"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? "txt"
        fileName = try c.decode(String.self, forKey: .fileName)
        chapterIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0)
        paragraphIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .paragraphIndex) ?? 0)
        chapterCount = max(0, try c.decodeIfPresent(Int.self, forKey: .chapterCount) ?? 0)
        updatedAt = Date(millisecondsSince1970: try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(author, forKey: .author)
        try c.encode(format, forKey: .format)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(chapterIndex, forKey: .chapterIndex)
        try c.encode(paragraphIndex, forKey: .paragraphIndex)
        try c.encode(chapterCount, forKey: .chapterCount)
        try c.encode(updatedAt.millisecondsSince1970, forKey: .updatedAtMs)
    }
}

/// 位置离线轨迹缓冲点（v6 `location_trail` 表）。
public struct LocationTrailRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    public var placeLabel: String
    public var recordedAt: Date

    public init(
        id: Int64 = 0,
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double,
        placeLabel: String = "",
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.placeLabel = placeLabel
        self.recordedAt = recordedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, latitude, longitude
        case horizontalAccuracy = "horizontal_accuracy"
        case placeLabel = "place_label"
        case recordedAtMs = "recorded_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        horizontalAccuracy = try c.decodeIfPresent(Double.self, forKey: .horizontalAccuracy) ?? 0
        placeLabel = try c.decodeIfPresent(String.self, forKey: .placeLabel) ?? ""
        recordedAt = Date(millisecondsSince1970: try c.decodeIfPresent(Int64.self, forKey: .recordedAtMs) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(latitude, forKey: .latitude)
        try c.encode(longitude, forKey: .longitude)
        try c.encode(horizontalAccuracy, forKey: .horizontalAccuracy)
        try c.encode(placeLabel, forKey: .placeLabel)
        try c.encode(recordedAt.millisecondsSince1970, forKey: .recordedAtMs)
    }
}
