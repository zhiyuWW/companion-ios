import Foundation
import SQLite3

/// 本地持久层错误。所有 reason 都是可直接展示给用户的中文，App 层降级文案直接用它。
public enum StoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case openFailed(reason: String)
    case statementFailed(sql: String, message: String)
    case transactionFailed(reason: String)
    case migrationFailed(version: Int, reason: String)
    case invalidData(reason: String)

    public var description: String {
        switch self {
        case .openFailed(let reason):
            return reason
        case .statementFailed(_, let message):
            return "本地数据库语句执行失败：\(message)"
        case .transactionFailed(let reason):
            return "本地数据库事务失败：\(reason)"
        case .migrationFailed(let version, let reason):
            return "本地数据库迁移到 v\(version) 失败：\(reason)"
        case .invalidData(let reason):
            return "本地数据无法解析：\(reason)"
        }
    }
}

/// SQL 绑定值。只暴露 Foundation 类型，不向上层泄漏 sqlite3 句柄/指针。
public enum SQLiteValue: Sendable, Equatable {
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
    case null
}

/// 一行查询结果：按列名取值，取不到/类型不符返回 nil（不 crash）。
public struct Row: Sendable, Equatable {
    private let storage: [String: SQLiteValue]

    public init(_ storage: [String: SQLiteValue]) {
        self.storage = storage
    }

    public var columnNames: [String] { storage.keys.sorted() }

    public func value(_ column: String) -> SQLiteValue? { storage[column] }

    public func int64(_ column: String) -> Int64? {
        guard let value = storage[column] else { return nil }
        switch value {
        case .integer(let number): return number
        case .real(let number): return Int64(number)
        case .text(let text): return Int64(text)
        default: return nil
        }
    }

    public func double(_ column: String) -> Double? {
        guard let value = storage[column] else { return nil }
        switch value {
        case .real(let number): return number
        case .integer(let number): return Double(number)
        case .text(let text): return Double(text)
        default: return nil
        }
    }

    public func string(_ column: String) -> String? {
        guard let value = storage[column] else { return nil }
        if case .text(let text) = value { return text }
        return nil
    }

    public func blob(_ column: String) -> Data? {
        guard let value = storage[column] else { return nil }
        if case .blob(let data) = value { return data }
        return nil
    }
}

/// 执行非查询语句的结果。
public struct StatementResult: Sendable, Equatable {
    public let lastInsertRowID: Int64
    public let changes: Int

    public init(lastInsertRowID: Int64, changes: Int) {
        self.lastInsertRowID = lastInsertRowID
        self.changes = changes
    }
}

/// 薄 SQLite 封装（系统 libsqlite3，ADR-0003；不引 GRDB/SwiftData）。
///
/// 并发：final class + 内部 NSRecursiveLock。锁而不是裸 @unchecked Sendable，是因为
/// sqlite3 句柄本身不是线程安全的；递归是因为 transaction 的闭包里会再调 execute/query。
/// 实例由调用方持有，不做全局单例。
public final class SQLiteDatabase: @unchecked Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let lock = NSRecursiveLock()
    private var handle: OpaquePointer?
    private let storagePath: String

    /// nil = 内存库（:memory:），测试与降级用；否则按路径打开（不存在则创建）。
    public init(path: String?) throws {
        let target = path ?? ":memory:"
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(target, &opened, flags, nil)
        guard rc == SQLITE_OK, let database = opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "无法分配数据库句柄"
            if let opened { _ = sqlite3_close_v2(opened) }
            throw StoreError.openFailed(reason: "本地数据库打不开：\(message)（路径：\(target)）")
        }
        self.handle = database
        self.storagePath = target
        sqlite3_busy_timeout(database, 5_000)
        do {
            try rawExec("PRAGMA foreign_keys=ON")
            do {
                try rawExec("PRAGMA journal_mode=WAL")
            } catch where target == ":memory:" {
            }
        } catch {
            _ = sqlite3_close_v2(database)
            self.handle = nil
            throw error
        }
    }

    deinit {
        if let handle { _ = sqlite3_close_v2(handle) }
    }

    public var databasePath: String { storagePath }
    public var isInMemory: Bool { storagePath == ":memory:" }

    /// 执行非查询语句（INSERT/UPDATE/DELETE/DDL）。一次只执行一条语句。
    @discardableResult
    public func execute(_ sql: String, _ bindings: [SQLiteValue] = []) throws -> StatementResult {
        lock.lock()
        defer { lock.unlock() }
        return try executeLocked(sql, bindings)
    }

    /// 查询，返回全部行。
    public func query(_ sql: String, _ bindings: [SQLiteValue] = []) throws -> [Row] {
        lock.lock()
        defer { lock.unlock() }
        return try queryLocked(sql, bindings)
    }

    /// BEGIN IMMEDIATE / COMMIT / ROLLBACK；闭包抛错时回滚并原样抛出。
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        do {
            try executeLocked("BEGIN IMMEDIATE", [])
            let value = try body()
            try executeLocked("COMMIT", [])
            return value
        } catch {
            try? executeLocked("ROLLBACK", [])
            throw error
        }
    }

    /// 读 PRAGMA user_version（迁移版本）。
    public func readUserVersion() throws -> Int {
        guard let row = try query("PRAGMA user_version").first,
              let version = row.int64("user_version") else {
            throw StoreError.invalidData(reason: "读不到 user_version")
        }
        return Int(version)
    }

    /// 写 PRAGMA user_version（值走格式化而不是绑定，PRAGMA 不支持占位符）。
    public func writeUserVersion(_ version: Int) throws {
        try execute("PRAGMA user_version = \(version)")
    }

    /// 显式关闭（deinit 也会关；测试清理时可提前调用）。
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            _ = sqlite3_close_v2(handle)
            self.handle = nil
        }
    }

    // MARK: - 内部实现（调用方已持锁）

    private func executeLocked(_ sql: String, _ bindings: [SQLiteValue]) throws -> StatementResult {
        let statement = try prepareLocked(sql)
        defer { sqlite3_finalize(statement) }
        try bindLocked(statement, bindings)
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            if rc == SQLITE_ROW { continue }
            throw StoreError.statementFailed(sql: sql, message: lastErrorMessage())
        }
        return StatementResult(
            lastInsertRowID: sqlite3_last_insert_rowid(handle),
            changes: Int(sqlite3_changes(handle))
        )
    }

    private func queryLocked(_ sql: String, _ bindings: [SQLiteValue]) throws -> [Row] {
        let statement = try prepareLocked(sql)
        defer { sqlite3_finalize(statement) }
        try bindLocked(statement, bindings)
        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            if rc != SQLITE_ROW {
                throw StoreError.statementFailed(sql: sql, message: lastErrorMessage())
            }
            rows.append(readRow(statement))
        }
        return rows
    }

    private func prepareLocked(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else {
            throw StoreError.statementFailed(sql: sql, message: lastErrorMessage())
        }
        return statement
    }

    private func bindLocked(_ statement: OpaquePointer, _ bindings: [SQLiteValue]) throws {
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch binding {
            case .integer(let value):
                rc = sqlite3_bind_int64(statement, index, value)
            case .real(let value):
                rc = sqlite3_bind_double(statement, index, value)
            case .text(let value):
                rc = value.withCString { sqlite3_bind_text(statement, index, $0, -1, Self.sqliteTransient) }
            case .blob(let data):
                if data.isEmpty {
                    rc = sqlite3_bind_blob(statement, index, "", 0, Self.sqliteTransient)
                } else {
                    rc = data.withUnsafeBytes {
                        sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), Self.sqliteTransient)
                    }
                }
            case .null:
                rc = sqlite3_bind_null(statement, index)
            }
            guard rc == SQLITE_OK else {
                throw StoreError.statementFailed(sql: "绑定第 \(index) 个参数", message: lastErrorMessage())
            }
        }
    }

    private func readRow(_ statement: OpaquePointer) -> Row {
        var storage: [String: SQLiteValue] = [:]
        for index in 0..<sqlite3_column_count(statement) {
            guard let namePointer = sqlite3_column_name(statement, index) else { continue }
            let name = String(cString: namePointer)
            switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER:
                storage[name] = .integer(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT:
                storage[name] = .real(sqlite3_column_double(statement, index))
            case SQLITE_TEXT:
                if let text = sqlite3_column_text(statement, index) {
                    storage[name] = .text(String(cString: text))
                } else {
                    storage[name] = .null
                }
            case SQLITE_BLOB:
                let count = Int(sqlite3_column_bytes(statement, index))
                if let bytes = sqlite3_column_blob(statement, index), count > 0 {
                    storage[name] = .blob(Data(bytes: bytes, count: count))
                } else {
                    storage[name] = .blob(Data())
                }
            default:
                storage[name] = .null
            }
        }
        return Row(storage)
    }

    private func rawExec(_ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
        defer { sqlite3_free(errorPointer) }
        guard rc == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? lastErrorMessage()
            throw StoreError.openFailed(reason: "本地数据库初始化失败：\(message)")
        }
    }

    private func lastErrorMessage() -> String {
        guard let handle else { return "数据库已关闭" }
        return String(cString: sqlite3_errmsg(handle))
    }
}
