import Foundation

/// 对局终局结构（上游 U13：服务端结构化 outcome win/loss/draw）。
public enum GameDiaryOutcome: String, Codable, Sendable, Equatable, CaseIterable {
    case win, loss, draw
    public var label: String {
        switch self { case .win: return "赢了"; case .loss: return "输了"; case .draw: return "和棋" }
    }
}

/// 对局一键存时光手记草稿（上游 GameRoomBridge.kt:254-262）。0 网络：只落本机，
/// 不排队出网、不调 /moment；无服务端 /moment 时不得显示已同步。
public struct GameDiaryDraft: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let createdAt: Date
    public let gameType: String
    public let title: String
    public let body: String
    public let outcome: GameDiaryOutcome?
    public init(id: String, createdAt: Date, gameType: String, title: String, body: String, outcome: GameDiaryOutcome?) {
        self.id = id; self.createdAt = createdAt; self.gameType = gameType
        self.title = title; self.body = body; self.outcome = outcome
    }
    /// 本批唯一语义：草稿绝不联网（测试锁定）。
    public var requiresNetworkSync: Bool { false }
}

public enum GameDiaryDraftBuilder {
    public static func build(gameType: String, gameTitle: String, outcome: GameDiaryOutcome?,
                             partnerName: String?, moves: Int?, endedAt: Date, draftID: String) -> GameDiaryDraft {
        let resultLabel = outcome?.label ?? "结束了"
        var lines: [String] = []
        if let p = partnerName?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            lines.append("和" + p + "玩了一局" + gameTitle + "。")
        } else {
            lines.append("玩了一局" + gameTitle + "。")
        }
        lines.append("结果：" + resultLabel + "。")
        if let moves, moves > 0 { lines.append("共走了 " + String(moves) + " 步。") }
        return GameDiaryDraft(id: draftID, createdAt: endedAt, gameType: gameType,
                              title: gameTitle + " · " + resultLabel,
                              body: lines.joined(separator: "\n"), outcome: outcome)
    }
}


/// 手记草稿 tags 编码：`diary_entries.tags_csv` 承载 gameType / outcome / 本机草稿 id。
///
/// 为什么复用 `tags_csv` 而不是新增列：`diary_entries` 的 16 列是上游 Room v5 的契约，
/// 新增列会偏离 Android schema（ADR-0006）。gameType 取自固定棋种目录、outcome 是固定枚举、
/// 草稿 id 是本机 UUID，三者都不含逗号，因此 `game:<type>,outcome:<win|loss|draw>,draft:<id>`
/// 的逗号分隔编码可无损往返；outcome 为 nil 时省略该段，解码回来仍是 nil。
public enum GameDiaryDraftTags {
    static let gamePrefix = "game:"
    static let outcomePrefix = "outcome:"
    static let draftIDPrefix = "draft:"

    /// 草稿 → tags_csv（gameType 必写，outcome 可缺，id 必写）。
    public static func encode(id: String, gameType: String, outcome: GameDiaryOutcome?) -> String {
        var segments = [gamePrefix + gameType]
        if let outcome { segments.append(outcomePrefix + outcome.rawValue) }
        segments.append(draftIDPrefix + id)
        return segments.joined(separator: ",")
    }

    /// 取 `game:` 段（未知/缺失返回 nil）。
    public static func gameType(from tagsCSV: String) -> String? { value(prefix: gamePrefix, in: tagsCSV) }

    /// 取 `outcome:` 段；非 win/loss/draw 的值返回 nil（不猜）。
    public static func outcome(from tagsCSV: String) -> GameDiaryOutcome? {
        value(prefix: outcomePrefix, in: tagsCSV).flatMap(GameDiaryOutcome.init(rawValue:))
    }

    /// 取 `draft:` 段（本机草稿 id；未来 V2 /moment 行没有该段，返回 nil）。
    public static func draftID(from tagsCSV: String) -> String? { value(prefix: draftIDPrefix, in: tagsCSV) }

    private static func value(prefix: String, in tagsCSV: String) -> String? {
        for segment in tagsCSV.split(separator: ",") {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(prefix) else { continue }
            let value = String(trimmed.dropFirst(prefix.count))
            if !value.isEmpty { return value }
        }
        return nil
    }
}

/// 本地草稿库（actor 串行写，不联网）：2026-12-10 起从单 JSON 文件迁入本机 SQLite 的
/// `diary_entries` 表（v4 迁移，16 列对齐上游 Room v5）。旧 `game-diary-drafts.json` 在首次
/// 读写时一次性导入并按 id 去重，随后改名备份（`.migrated.bak`，**不删除用户数据**）。
/// 草稿仍不上报 /moment：`is_draft = 1`、`synced_at_ms = NULL`（从未同步，不写 0/1970 冒充已同步）。
public actor GameDiaryDraftStore {
    /// 旧 JSON 文件名（仅迁移/备份用；新数据不再写这个文件）。
    public static let fileName = "game-diary-drafts.json"
    /// 旧 JSON 导入后的备份后缀（改名而不删除）。
    public static let migratedBackupSuffix = ".migrated.bak"
    /// 未注入主库时（测试 / 降级）自建 SQLite 的文件名。
    static let sqliteFileName = "game-diary.sqlite"

    public nonisolated let directory: URL
    private let injectedDatabase: SQLiteDatabase?
    private var database: SQLiteDatabase?
    private var repository: SQLiteDiaryEntryRepository?
    private var didFinishLegacyImport = false

    /// - Parameters:
    ///   - directory: 旧 JSON 所在目录（未注入库时也是 SQLite 文件落点）。
    ///   - database: App 注入的本机主库（`AppDatabase` 的 `companion.sqlite`，须已迁移）。
    ///     传 nil 时在本 actor 内自建 `game-diary.sqlite` 并迁移（测试/降级路径）。
    public init(directory: URL, database: SQLiteDatabase? = nil) {
        self.directory = directory
        self.injectedDatabase = database
    }

    /// 存草稿：同 `id` 覆盖同一行（按 tags_csv 里的 `draft:` 段匹配），不产生重复行。
    /// 返回真实落盘位置（注入库时为主库文件；内存库返回约定路径，仅用于调用方展示）。
    @discardableResult
    public func save(_ draft: GameDiaryDraft) async throws -> URL {
        let repository = try await readyRepository()
        let existing = try await repository.all()
        let matchedID = existing.first { GameDiaryDraftTags.draftID(from: $0.tagsCSV) == draft.id }?.id ?? 0
        _ = try await repository.upsert(Self.entry(from: draft, id: matchedID))
        return storageURL
    }

    /// 全部游戏手记草稿（按行 id 升序；未来 V2 `/moment` 手记不含游戏 tag 的行不会混进来）。
    public func drafts() async throws -> [GameDiaryDraft] {
        let repository = try await readyRepository()
        return try await repository.all().compactMap(Self.draft(from:))
    }

    public func count() async throws -> Int { try await drafts().count }

    // MARK: - 库装配（懒打开：init 不做 IO）

    private func readyRepository() async throws -> SQLiteDiaryEntryRepository {
        if let existing = self.repository { return existing }
        let database: SQLiteDatabase
        if let injectedDatabase {
            database = injectedDatabase
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let opened = try SQLiteDatabase(path: directory.appendingPathComponent(Self.sqliteFileName).path)
            try StoreMigrator.migrate(opened)
            database = opened
        }
        let repository = SQLiteDiaryEntryRepository(database: database)
        self.database = database
        self.repository = repository
        try await importLegacyDraftsIfNeeded(into: repository)
        return repository
    }

    /// 旧 JSON 一次性导入：按草稿 id 去重（重复执行不会重复插入），导入成功后把原文件改名备份；
    /// 文件损坏时按空库处理、**不删除也不改名**（不猜数据、不丢用户文件）。
    private func importLegacyDraftsIfNeeded(into repository: SQLiteDiaryEntryRepository) async throws {
        guard !didFinishLegacyImport else { return }
        let legacyURL = directory.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: legacyURL.path) else {
            didFinishLegacyImport = true
            return
        }
        guard let data = try? Data(contentsOf: legacyURL), !data.isEmpty else {
            didFinishLegacyImport = true
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let legacy = try? decoder.decode([GameDiaryDraft].self, from: data) else {
            didFinishLegacyImport = true
            return
        }
        let existing = try await repository.all()
        var existingIDs = Set(existing.compactMap { GameDiaryDraftTags.draftID(from: $0.tagsCSV) })
        for draft in legacy where !existingIDs.contains(draft.id) {
            _ = try await repository.upsert(Self.entry(from: draft, id: 0))
            existingIDs.insert(draft.id)
        }
        didFinishLegacyImport = true
        backupLegacyFile(at: legacyURL)
    }

    private func backupLegacyFile(at url: URL) {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent(Self.fileName + Self.migratedBackupSuffix)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(Self.fileName + ".migrated-\(index).bak")
            index += 1
        }
        try? fileManager.moveItem(at: url, to: candidate)
    }

    private var storageURL: URL {
        guard let database = self.database else { return directory.appendingPathComponent(Self.sqliteFileName) }
        return database.isInMemory
            ? directory.appendingPathComponent(Self.sqliteFileName)
            : URL(fileURLWithPath: database.databasePath)
    }

    // MARK: - 列映射（GameDiaryDraft ↔ DiaryEntry）

    /// 草稿 → 行：title/content/毫秒时间 + `tags_csv`（gameType/outcome/草稿 id）；
    /// author_role="user"、is_draft=1、is_pinned=0；其余可空列 NULL，synced_at_ms=NULL。
    static func entry(from draft: GameDiaryDraft, id: Int64) -> DiaryEntry {
        DiaryEntry(
            id: id,
            title: draft.title,
            content: draft.body,
            moodEmoji: nil,
            authorRole: "user",
            createdAt: draft.createdAt,
            updatedAt: draft.createdAt,
            tagsCSV: GameDiaryDraftTags.encode(id: draft.id, gameType: draft.gameType, outcome: draft.outcome),
            weatherLabel: nil,
            locationLabel: nil,
            imageURI: nil,
            audioURI: nil,
            isPinned: false,
            isDraft: true,
            syncedAt: nil,
            syncMomentID: nil
        )
    }

    /// 行 → 草稿；只认带 `game:` + `draft:` 两段的行（避免未来 `/moment` 手记混入游戏手记库）。
    static func draft(from entry: DiaryEntry) -> GameDiaryDraft? {
        guard let id = GameDiaryDraftTags.draftID(from: entry.tagsCSV),
              let gameType = GameDiaryDraftTags.gameType(from: entry.tagsCSV) else { return nil }
        return GameDiaryDraft(
            id: id,
            createdAt: entry.createdAt,
            gameType: gameType,
            title: entry.title,
            body: entry.content,
            outcome: GameDiaryDraftTags.outcome(from: entry.tagsCSV)
        )
    }
}
