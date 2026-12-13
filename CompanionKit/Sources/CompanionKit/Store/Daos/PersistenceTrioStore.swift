import Foundation

// MARK: - WatchResumeRepository (v6 watch_resume)

public protocol WatchResumeRepository: Sendable {
    func all(limit: Int) async throws -> [WatchResumeRecord]
    func find(mediaKey: String) async throws -> WatchResumeRecord?
    func upsert(_ record: WatchResumeRecord) async throws
    func delete(mediaKey: String) async throws
}

public final class SQLiteWatchResumeRepository: WatchResumeRepository, @unchecked Sendable {
    private let database: SQLiteDatabase
    public init(database: SQLiteDatabase) { self.database = database }

    public func all(limit: Int = 20) async throws -> [WatchResumeRecord] {
        let cap = max(1, min(limit, 100))
        return try await offload {
            let rows = try self.database.query("SELECT * FROM watch_resume ORDER BY updated_at_ms DESC LIMIT ?", [.integer(Int64(cap))])
            return rows.compactMap(Self.record(from:))
        }
    }

    public func find(mediaKey: String) async throws -> WatchResumeRecord? {
        try await offload {
            let rows = try self.database.query("SELECT * FROM watch_resume WHERE media_key = ? LIMIT 1", [.text(mediaKey)])
            return rows.first.flatMap(Self.record(from:))
        }
    }

    public func upsert(_ record: WatchResumeRecord) async throws {
        _ = try await offload {
            try self.database.execute(
                """
                INSERT INTO watch_resume (media_key, url, title, position_seconds, duration_seconds, updated_at_ms)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(media_key) DO UPDATE SET
                    url = excluded.url,
                    title = excluded.title,
                    position_seconds = excluded.position_seconds,
                    duration_seconds = excluded.duration_seconds,
                    updated_at_ms = excluded.updated_at_ms
                """,
                [
                    .text(record.mediaKey),
                    .text(record.url),
                    .text(record.title),
                    .real(record.positionSeconds),
                    .real(record.durationSeconds),
                    .integer(record.updatedAt.millisecondsSince1970),
                ]
            )
        }
    }

    public func delete(mediaKey: String) async throws {
        _ = try await offload {
            try self.database.execute("DELETE FROM watch_resume WHERE media_key = ?", [.text(mediaKey)])
        }
    }

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private static func record(from row: Row) -> WatchResumeRecord? {
        guard let key = row.string("media_key"), let url = row.string("url") else { return nil }
        return WatchResumeRecord(
            mediaKey: key,
            url: url,
            title: row.string("title") ?? "",
            positionSeconds: row.double("position_seconds") ?? 0,
            durationSeconds: row.double("duration_seconds") ?? 0,
            updatedAt: Date(millisecondsSince1970: row.int64("updated_at_ms") ?? 0)
        )
    }
}

// MARK: - LocalBooksRepository (v6 local_books)

public protocol LocalBooksRepository: Sendable {
    func all() async throws -> [LocalBookRecord]
    func upsert(_ record: LocalBookRecord) async throws
    func updateProgress(id: String, chapterIndex: Int, paragraphIndex: Int, updatedAt: Date) async throws
    func delete(id: String) async throws
}

public final class SQLiteLocalBooksRepository: LocalBooksRepository, @unchecked Sendable {
    private let database: SQLiteDatabase
    public init(database: SQLiteDatabase) { self.database = database }

    public func all() async throws -> [LocalBookRecord] {
        try await offload {
            let rows = try self.database.query("SELECT * FROM local_books ORDER BY updated_at_ms DESC, title ASC")
            return rows.compactMap(Self.record(from:))
        }
    }

    public func upsert(_ record: LocalBookRecord) async throws {
        _ = try await offload {
            try self.database.execute(
                """
                INSERT INTO local_books (id, title, author, format, file_name, chapter_index, paragraph_index, chapter_count, updated_at_ms)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    author = excluded.author,
                    format = excluded.format,
                    file_name = excluded.file_name,
                    chapter_index = excluded.chapter_index,
                    paragraph_index = excluded.paragraph_index,
                    chapter_count = excluded.chapter_count,
                    updated_at_ms = excluded.updated_at_ms
                """,
                [
                    .text(record.id),
                    .text(record.title),
                    .text(record.author),
                    .text(record.format),
                    .text(record.fileName),
                    .integer(Int64(record.chapterIndex)),
                    .integer(Int64(record.paragraphIndex)),
                    .integer(Int64(record.chapterCount)),
                    .integer(record.updatedAt.millisecondsSince1970),
                ]
            )
        }
    }

    public func updateProgress(id: String, chapterIndex: Int, paragraphIndex: Int, updatedAt: Date = Date()) async throws {
        _ = try await offload {
            try self.database.execute(
                "UPDATE local_books SET chapter_index = ?, paragraph_index = ?, updated_at_ms = ? WHERE id = ?",
                [
                    .integer(Int64(max(0, chapterIndex))),
                    .integer(Int64(max(0, paragraphIndex))),
                    .integer(updatedAt.millisecondsSince1970),
                    .text(id),
                ]
            )
        }
    }

    public func delete(id: String) async throws {
        _ = try await offload {
            try self.database.execute("DELETE FROM local_books WHERE id = ?", [.text(id)])
        }
    }

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private static func record(from row: Row) -> LocalBookRecord? {
        guard let id = row.string("id"), let title = row.string("title"), let fileName = row.string("file_name") else {
            return nil
        }
        return LocalBookRecord(
            id: id,
            title: title,
            author: row.string("author") ?? "",
            format: row.string("format") ?? "txt",
            fileName: fileName,
            chapterIndex: Int(row.int64("chapter_index") ?? 0),
            paragraphIndex: Int(row.int64("paragraph_index") ?? 0),
            chapterCount: Int(row.int64("chapter_count") ?? 0),
            updatedAt: Date(millisecondsSince1970: row.int64("updated_at_ms") ?? 0)
        )
    }
}

// MARK: - LocationTrailRepository (v6 location_trail)

public protocol LocationTrailRepository: Sendable {
    func append(_ point: LocationTrailRecord, retentionDays: Int) async throws
    func recent(since: Date, limit: Int) async throws -> [LocationTrailRecord]
    func clearAll() async throws
}

public final class SQLiteLocationTrailRepository: LocationTrailRepository, @unchecked Sendable {
    private let database: SQLiteDatabase
    public init(database: SQLiteDatabase) { self.database = database }

    public func append(_ point: LocationTrailRecord, retentionDays: Int = 7) async throws {
        let cutoffMs = point.recordedAt.addingTimeInterval(-Double(max(1, retentionDays)) * 86_400).millisecondsSince1970
        _ = try await offload {
            try self.database.execute(
                """
                INSERT INTO location_trail (latitude, longitude, horizontal_accuracy, place_label, recorded_at_ms)
                VALUES (?, ?, ?, ?, ?)
                """,
                [
                    .real(point.latitude),
                    .real(point.longitude),
                    .real(point.horizontalAccuracy),
                    .text(point.placeLabel),
                    .integer(point.recordedAt.millisecondsSince1970),
                ]
            )
            try self.database.execute("DELETE FROM location_trail WHERE recorded_at_ms < ?", [.integer(cutoffMs)])
        }
    }

    public func recent(since: Date, limit: Int = 120) async throws -> [LocationTrailRecord] {
        let cap = max(1, min(limit, 300))
        let sinceMs = since.millisecondsSince1970
        return try await offload {
            let rows = try self.database.query(
                "SELECT * FROM location_trail WHERE recorded_at_ms >= ? ORDER BY recorded_at_ms DESC LIMIT ?",
                [.integer(sinceMs), .integer(Int64(cap))]
            )
            return rows.compactMap(Self.record(from:)).reversed()
        }
    }

    public func clearAll() async throws {
        _ = try await offload {
            try self.database.execute("DELETE FROM location_trail")
        }
    }

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private static func record(from row: Row) -> LocationTrailRecord? {
        guard let lat = row.double("latitude"), let lon = row.double("longitude") else { return nil }
        return LocationTrailRecord(
            id: row.int64("id") ?? 0,
            latitude: lat,
            longitude: lon,
            horizontalAccuracy: row.double("horizontal_accuracy") ?? 0,
            placeLabel: row.string("place_label") ?? "",
            recordedAt: Date(millisecondsSince1970: row.int64("recorded_at_ms") ?? 0)
        )
    }
}
