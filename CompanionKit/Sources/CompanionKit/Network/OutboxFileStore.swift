import Foundation

/// Outbox 落盘格式版本。
///
/// - v1（当前）：`{"version":1,"items":[OutboxItem...]}` —— 带版本号，未来字段变更走迁移。
/// - v0（历史/外部写入）：裸数组 `[OutboxItem...]`；读取时自动迁移为 v1 并回写。
///
/// 版本不识别（如 v99 / 非法 JSON）⇒ 原文件备份为 `<文件名>.corrupt`，队列从空开始，不崩溃。
public enum OutboxFileFormat {
    public static let currentVersion = 1
}

/// 落盘失败（写文件/建目录/原子替换失败）。存储层把它记录为 `lastPersistError` 并回滚内存。
public enum OutboxFileStoreError: Error, Equatable, CustomStringConvertible {
    case persistenceFailed(String)
    case unsupportedVersion(Int)
    case invalidPayload

    public var description: String {
        switch self {
        case .persistenceFailed(let detail): return "persistenceFailed(\(detail))"
        case .unsupportedVersion(let version): return "unsupportedVersion(\(version))"
        case .invalidPayload: return "invalidPayload"
        }
    }
}

/// `OutboxStorage` 的文件实现：整条队列序列化为一个 JSON 文件，**原子写**（临时文件 + replaceItemAt）。
///
/// 设计约束（M14a）：
/// - 纯 Foundation，无第三方依赖；目录由 App 层注入（Application Support/CompanionOutbox）。
/// - 入队/出队/改状态每次都重写整个文件；队列上限默认 200（由 `Outbox` 裁剪），文件体积可控。
/// - 内存是读缓存：写盘失败 ⇒ 回滚本次内存修改（保持内存与磁盘一致），并记录 `lastPersistError`。
/// - 文件损坏/版本不识别 ⇒ 备份 `.corrupt` 后缀后从空队列继续，绝不让 App 起不来。
public actor OutboxFileStore: OutboxStorage {
    public static let defaultFileName = "outbox.json"
    public static let corruptSuffix = "corrupt"

    /// 队列文件完整路径（App 注入目录 + 文件名）。
    public nonisolated let fileURL: URL

    private let fileManager: FileManager
    private let log: (@Sendable (String) -> Void)?
    private var items: [OutboxItem] = []
    private var loaded = false
    /// 最近一次写盘失败原因（成功写盘后清空）；只含路径/系统错误，不含正文（R7）。
    public private(set) var lastPersistError: String?
    /// 写盘失败累计次数（诊断用）。
    public private(set) var persistFailureCount: Int = 0

    /// - Parameters:
    ///   - directoryURL: App 注入的落盘目录（如 `Application Support/CompanionOutbox`），不存在时首次写入自动创建。
    ///   - fileName: 队列文件名，默认 `outbox.json`。
    ///   - fileManager: 可注入（测试用）。
    ///   - log: 诊断回调（损坏备份/迁移/写盘失败）；默认 nil。
    public init(
        directoryURL: URL,
        fileName: String = OutboxFileStore.defaultFileName,
        fileManager: FileManager = .default,
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        self.fileManager = fileManager
        self.log = log
    }

    /// 队列入队顺序 = 数组顺序；重启后保持。
    public func load() async -> [OutboxItem] {
        ensureLoaded()
        return items
    }

    public func upsert(_ item: OutboxItem) async {
        ensureLoaded()
        mutate { current in
            if let index = current.firstIndex(where: { $0.id == item.id }) {
                current[index] = item
            } else {
                current.append(item)
            }
        }
    }

    public func remove(id: String) async {
        ensureLoaded()
        mutate { current in
            current.removeAll { $0.id == id }
        }
    }

    public func clear() async {
        ensureLoaded()
        mutate { $0 = [] }
    }

    // MARK: - 内存 / 磁盘

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        items = readFromDisk()
    }

    /// 读取磁盘；任何失败都降级为空队列（损坏文件先备份），不抛错。
    private func readFromDisk() -> [OutboxItem] {
        guard fileManager.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL) else {
            backupCorruptFile(reason: "unreadable")
            return []
        }
        do {
            return try decodeItems(from: data)
        } catch {
            backupCorruptFile(reason: String(describing: error))
            return []
        }
    }

    /// 先按 v1 信封解析；失败再按 v0 裸数组解析（迁移并回写 v1）。
    private func decodeItems(from data: Data) throws -> [OutboxItem] {
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(OutboxFileEnvelope.self, from: data) {
            guard envelope.version == OutboxFileFormat.currentVersion else {
                throw OutboxFileStoreError.unsupportedVersion(envelope.version)
            }
            return envelope.items
        }
        if let legacy = try? decoder.decode([OutboxItem].self, from: data) {
            log?("outbox.file.migrated v0->v1 count=\(legacy.count)")
            // 迁移写回：失败不阻塞读取（下次成功写盘时自然转 v1）。
            var migrated = legacy
            persist(migrated)
            return legacy
        }
        throw OutboxFileStoreError.invalidPayload
    }

    /// 应用一次内存修改并落盘；失败回滚内存（内存与磁盘保持一致）并记录错误。
    private func mutate(_ body: (inout [OutboxItem]) -> Void) {
        let previous = items
        body(&items)
        let snapshot = items
        if !persist(snapshot) {
            items = previous
        }
    }

    /// 原子写：先写临时文件，再 `replaceItemAt` 替换目标；失败返回 false（调用方回滚）。
    @discardableResult
    private func persist(_ snapshot: [OutboxItem]) -> Bool {
        do {
            let data = try encodeItems(snapshot)
            try writeAtomically(data)
            lastPersistError = nil
            return true
        } catch {
            lastPersistError = String(describing: error)
            persistFailureCount += 1
            log?("outbox.file.persistFailed error=\(lastPersistError ?? "unknown") count=\(persistFailureCount)")
            return false
        }
    }

    private func encodeItems(_ snapshot: [OutboxItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(OutboxFileEnvelope(version: OutboxFileFormat.currentVersion, items: snapshot))
    }

    private func writeAtomically(_ data: Data) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempURL = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)",
            isDirectory: false
        )
        do {
            try data.write(to: tempURL, options: [.atomic])
            if fileManager.fileExists(atPath: fileURL.path) {
                _ = try fileManager.replaceItemAt(fileURL, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: fileURL)
            }
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw OutboxFileStoreError.persistenceFailed(error.localizedDescription)
        }
    }

    /// 备份损坏/版本不识别的文件为 `<文件名>.corrupt`（已存在则覆盖），随后队列从空开始。
    private func backupCorruptFile(reason: String) {
        let backupURL = fileURL.appendingPathExtension(OutboxFileStore.corruptSuffix)
        try? fileManager.removeItem(at: backupURL)
        try? fileManager.moveItem(at: fileURL, to: backupURL)
        log?("outbox.file.corrupt reason=\(reason) backup=\(backupURL.lastPathComponent)")
    }
}

/// 磁盘格式（v1）。`internal`：文件格式是存储层私有细节，测试用 JSON 字面量验证。
struct OutboxFileEnvelope: Codable {
    let version: Int
    let items: [OutboxItem]
}
