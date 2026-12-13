import Foundation

// 迁移自上游（只读参考）core/security/CrashReportStore.kt：
//  报告格式 :39-47；MAX_STACK_CHARS = 6000（:17）；sanitize :61-65。
// 上游只保留最后一份崩溃文件；iOS 侧按本批要求做成「有界环形缓冲」内存模型（本批不落盘）。

/// 一条崩溃记录（字段完整：时间/线程/异常类型/消息/堆栈）。
public struct CrashRecord: Sendable, Equatable {
    /// 上游 :17 单条堆栈上限。
    public static let maxStackChars = 6_000

    public let occurredAtSeconds: Double
    public let threadName: String
    public let exceptionType: String
    public let message: String
    public let stack: String

    public init(occurredAtSeconds: Double, threadName: String, exceptionType: String,
                message: String, stack: String,
                maxStackChars: Int = CrashRecord.maxStackChars) {
        self.occurredAtSeconds = occurredAtSeconds
        self.threadName = threadName
        self.exceptionType = exceptionType
        self.message = message
        self.stack = String(stack.prefix(max(0, maxStackChars)))
    }

    /// 单条记录导出（格式对齐上游 :39-47，脱敏后输出）。
    public func exportText() -> String {
        let header = "=== 陪伴空间 · 本地异常记录（已自动脱敏）==="
        let time = "时间：" + DiagnosticText.iso8601(occurredAtSeconds)
        let thread = "线程：" + DiagnosticRedactor.sanitize(threadName)
        let exception = "异常：" + DiagnosticRedactor.sanitize(exceptionType)
            + ": " + DiagnosticRedactor.sanitize(message)
        let body = DiagnosticRedactor.sanitize(stack)
        return [header, time, thread, exception, "", body].joined(separator: "\n")
    }
}

/// 有界崩溃环形缓冲（满时丢最旧；默认保留 5 条）。
public struct CrashReportRing: Sendable, Equatable {
    public static let defaultMaxRecords = 5

    public let maxRecords: Int
    private var storage: [CrashRecord] = []

    public init(maxRecords: Int = CrashReportRing.defaultMaxRecords) {
        self.maxRecords = max(1, maxRecords)
    }

    /// 当前保留的记录（旧 -> 新）。
    public var records: [CrashRecord] { storage }

    public var isEmpty: Bool { storage.isEmpty }
    public var count: Int { storage.count }

    /// 追加一条；超出上限时丢弃最旧记录（上游单文件只留最后一份，这里保留最近 N 条）。
    public mutating func append(_ record: CrashRecord) {
        storage.append(record)
        if storage.count > maxRecords {
            storage.removeFirst(storage.count - maxRecords)
        }
    }

    public mutating func clear() {
        storage.removeAll()
    }

    /// 导出全部记录（旧 -> 新，块之间空一行），每条都已脱敏。
    public func exportText() -> String {
        if storage.isEmpty { return "" }
        return storage.map { $0.exportText() }.joined(separator: "\n\n")
    }
}
