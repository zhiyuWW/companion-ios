import Foundation
import CompanionKit

/// SQLite v6 三项持久化仓储 App 层装配点（watch_resume / local_books / location_trail）。
enum PersistenceTrioSupport {
    private static let box = TrioRepoBox()

    static func configure(database: SQLiteDatabase?) {
        guard let database else {
            box.set(watch: nil, books: nil, trail: nil)
            return
        }
        box.set(
            watch: SQLiteWatchResumeRepository(database: database),
            books: SQLiteLocalBooksRepository(database: database),
            trail: SQLiteLocationTrailRepository(database: database)
        )
    }

    // MARK: - watch_resume

    static func findWatchResume(mediaKey: String) async -> WatchResumeRecord? {
        guard let repo = box.watch else { return nil }
        return try? await repo.find(mediaKey: mediaKey)
    }

    static func saveWatchResume(_ record: WatchResumeRecord) {
        guard let repo = box.watch else { return }
        Task.detached { _ = try? await repo.upsert(record) }
    }

    // MARK: - local_books（书架文件 + SQLite 元数据/进度）

    static func booksDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("LocalBooks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func loadLocalBooks() async -> [LocalBookRecord] {
        guard let repo = box.books else { return [] }
        return (try? await repo.all()) ?? []
    }

    @discardableResult
    static func persistLocalBook(data: Data, originalFileName: String, book: ImportedBook) async -> LocalBookRecord? {
        guard let repo = box.books else { return nil }
        let ext = URL(fileURLWithPath: originalFileName).pathExtension.lowercased()
        let safeExt = ["txt", "md", "markdown", "epub"].contains(ext) ? ext : "txt"
        let stableID = "book-" + String(abs(book.title.hashValue)) + "-" + String(data.count)
        let storedFileName = stableID + "." + safeExt
        let fileURL = booksDirectory().appendingPathComponent(storedFileName)
        do {
            try data.write(to: fileURL, options: .atomic)
            let existing = (try? await repo.all())?.first(where: { $0.id == stableID })
            let record = LocalBookRecord(
                id: stableID,
                title: book.title,
                author: "",
                format: safeExt,
                fileName: storedFileName,
                chapterIndex: existing?.chapterIndex ?? 0,
                paragraphIndex: existing?.paragraphIndex ?? 0,
                chapterCount: book.chapters.count,
                updatedAt: Date()
            )
            try await repo.upsert(record)
            return record
        } catch {
            return nil
        }
    }

    static func readStoredBookData(_ record: LocalBookRecord) -> Data? {
        let url = booksDirectory().appendingPathComponent(record.fileName)
        return try? Data(contentsOf: url)
    }

    static func updateLocalBookProgress(id: String, chapterIndex: Int, paragraphIndex: Int) {
        guard let repo = box.books, !id.isEmpty else { return }
        Task.detached {
            _ = try? await repo.updateProgress(id: id, chapterIndex: chapterIndex, paragraphIndex: paragraphIndex, updatedAt: Date())
        }
    }

    static func deleteLocalBook(_ record: LocalBookRecord) async {
        guard let repo = box.books else { return }
        try? FileManager.default.removeItem(at: booksDirectory().appendingPathComponent(record.fileName))
        _ = try? await repo.delete(id: record.id)
    }

    // MARK: - location_trail（本机 7 天离线轨迹缓冲）

    static func appendLocationTrail(fix: CompanionLocationFix, placeLabel: String = "") {
        guard let repo = box.trail else { return }
        let rec = LocationTrailRecord(
            latitude: fix.latitude,
            longitude: fix.longitude,
            horizontalAccuracy: fix.horizontalAccuracy,
            placeLabel: placeLabel,
            recordedAt: fix.timestamp
        )
        Task.detached { _ = try? await repo.append(rec, retentionDays: 7) }
    }

    static func recentTrail(hours: Double = 24) async -> [LocationTrailRecord] {
        guard let repo = box.trail else { return [] }
        let since = Date().addingTimeInterval(-hours * 3600)
        return (try? await repo.recent(since: since, limit: 120)) ?? []
    }
}

private final class TrioRepoBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _watch: (any WatchResumeRepository)?
    private var _books: (any LocalBooksRepository)?
    private var _trail: (any LocationTrailRepository)?

    var watch: (any WatchResumeRepository)? { lock.lock(); defer { lock.unlock() }; return _watch }
    var books: (any LocalBooksRepository)? { lock.lock(); defer { lock.unlock() }; return _books }
    var trail: (any LocationTrailRepository)? { lock.lock(); defer { lock.unlock() }; return _trail }

    func set(watch: (any WatchResumeRepository)?, books: (any LocalBooksRepository)?, trail: (any LocationTrailRepository)?) {
        lock.lock(); defer { lock.unlock() }
        _watch = watch
        _books = books
        _trail = trail
    }
}
