import Foundation

/// App 数据库装配：打开 + 迁移到最新版；打开失败不 crash，返回降级态。
public final class AppDatabase: @unchecked Sendable {
    /// 打开结果：ready 可用；unavailable 带可读中文原因（给 UI 展示）。
    public enum State: Sendable {
        case ready(SQLiteDatabase)
        case unavailable(StoreError)
    }

    public let state: State

    /// nil = 内存库（测试）；生产传 defaultPath()。
    public init(path: String?) {
        do {
            let database = try SQLiteDatabase(path: path)
            try StoreMigrator.migrate(database)
            if let path {
                Self.applyFileProtectionIfNeeded(path: path)
            }
            state = .ready(database)
        } catch let error as StoreError {
            state = .unavailable(error)
        } catch {
            state = .unavailable(.openFailed(reason: "本地数据库初始化失败：\(error.localizedDescription)"))
        }
    }

    /// 直接构造降级态（App 层准备目录失败时用，避免静默退化成内存库）。
    public init(unavailable error: StoreError) {
        state = .unavailable(error)
    }

    public var database: SQLiteDatabase? {
        if case .ready(let database) = state { return database }
        return nil
    }

    public var isReady: Bool { database != nil }

    /// 库打不开时的中文原因；可用时为 nil。
    public var unavailableReason: String? {
        if case .unavailable(let error) = state { return error.description }
        return nil
    }

    /// Application Support/Companion/companion.sqlite（目录不存在则创建，目录排除 iCloud 备份）。
    public static func defaultPath() throws -> URL {
        let fileManager = FileManager.default
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base.appendingPathComponent("Companion", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        try? mutableDirectory.setResourceValues(values)
        return directory.appendingPathComponent("companion.sqlite")
    }

    /// 文件保护：completeUntilFirstUserAuthentication（首帧前可读，不要求解锁）。
    /// 只在 iOS 上设置（macOS 测试宿主没有 Data Protection）。
    public static func applyFileProtectionIfNeeded(path: String) {
        #if os(iOS)
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: path
            )
        }
        #endif
    }
}
