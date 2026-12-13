import Testing
import Foundation
@testable import CompanionKit

@Suite("M45 诊断快照（DiagnosticSnapshot）")
struct DiagnosticSnapshotTests {
    private func snapshot(message: String?) -> DiagnosticSnapshot {
        DiagnosticSnapshot(
            capturedAtSeconds: 1_700_000_000,
            appVersion: "1.2.3", buildNumber: "42",
            platformName: "iOS", platformVersion: "18.0",
            deviceModel: "iPhone", connectionState: "已连接",
            gatewayHost: "192.0.2.10", apiVersion: "v2", isV2Capable: true,
            serverFeatures: ["map": true, "games": false, "presence": true],
            outboxPendingCount: 3, healthStatus: "健康",
            lastErrorCode: message == nil ? nil : "E1", lastErrorMessage: message)
    }

    @Test("导出文本含固定表头、版本、能力位按 key 排序")
    func exportShape() {
        let text = snapshot(message: nil).exportText()
        #expect(text.hasPrefix("=== 陪伴空间 · 诊断快照（已自动脱敏）==="))
        #expect(text.contains("应用：1.2.3 (42)"))
        #expect(text.contains("系统：iOS 18.0 / iPhone"))
        #expect(text.contains("能力位：games=否 map=是 presence=是"))
        #expect(text.contains("待发队列：3 条"))
        #expect(text.contains("V2 是"))
        #expect(!text.contains("最近错误"))
    }

    @Test("真实 IPv4 主机、Bearer、token、cookie、密码全部脱敏")
    func redactsCredentialsAndIP() {
        let text = snapshot(message:
            "Bearer abcdefghijklmnopqrstuvwxyz012345 token=supersecret password=hunter2 cookie=sessionid")
            .exportText()
        #expect(!text.contains("192.0.2"))
        #expect(text.contains("[已脱敏IP]"))
        #expect(!text.contains("abcdefghijklmnopqrstuvwxyz012345"))
        #expect(!text.contains("supersecret"))
        #expect(!text.contains("hunter2"))
        #expect(!text.contains("sessionid"))
        #expect(text.contains("[已脱敏凭证]"))
    }

    @Test("坐标与设备 UDID/UUID 脱敏")
    func redactsCoordinatesAndUDID() {
        let text = DiagnosticRedactor.sanitize(
            "位置 31.2304123, 121.4737333 设备 550e8400-e29b-41d4-a716-446655440000")
        #expect(!text.contains("31.2304123"))
        #expect(!text.contains("121.4737333"))
        #expect(!text.contains("550e8400-e29b-41d4-a716-446655440000"))
        #expect(text.contains("[已脱敏坐标]"))
        #expect(text.contains("[已脱敏设备ID]"))
    }

    @Test("40 位十六进制 UDID 与 32+ 长标识按凭证脱敏")
    func redactsLongIdentifiers() {
        let text = DiagnosticRedactor.sanitize(
            "udid 1234567890abcdef1234567890abcdef12345678 id 0123456789abcdef0123456789abcdef")
        #expect(!text.contains("1234567890abcdef1234567890abcdef12345678"))
        #expect(!text.contains("0123456789abcdef0123456789abcdef"))
        #expect(text.contains("[已脱敏凭证]"))
    }

    @Test("主机脱敏：IPv4 替换、普通域名保留、空值给未配置")
    func hostSanitizing() {
        #expect(DiagnosticRedactor.sanitizeHost("192.0.2.10") == "[已脱敏IP]")
        #expect(DiagnosticRedactor.sanitizeHost("gateway.example.test") == "gateway.example.test")
        #expect(DiagnosticRedactor.sanitizeHost("") == "未配置")
        #expect(DiagnosticRedactor.sanitizeHost("  ") == "未配置")
    }

    @Test("最后错误行仅在存在时输出且已脱敏")
    func errorLine() {
        let text = snapshot(message: "token=abc123 失败").exportText()
        #expect(text.contains("最近错误：E1"))
        #expect(!text.contains("abc123"))
    }
}

@Suite("M45 崩溃记录（CrashRecord / CrashReportRing）")
struct CrashRecordTests {
    private func record(_ index: Int, stack: String = "frame") -> CrashRecord {
        CrashRecord(occurredAtSeconds: 1_700_000_000 + Double(index),
                    threadName: "main", exceptionType: "E" + String(index),
                    message: "boom", stack: stack)
    }

    @Test("单条导出字段完整并带上游表头（:39-47）")
    func exportFields() {
        let rec = CrashRecord(occurredAtSeconds: 1_700_000_000, threadName: "main",
                             exceptionType: "NSRangeException",
                             message: "index out of range", stack: "frame A")
        let text = rec.exportText()
        #expect(text.contains("=== 陪伴空间 · 本地异常记录（已自动脱敏）==="))
        #expect(text.contains("时间："))
        #expect(text.contains("线程：main"))
        #expect(text.contains("异常：NSRangeException: index out of range"))
        #expect(text.contains("frame A"))
    }

    @Test("堆栈截断到上游上限 6000 字符（:17）")
    func stackTruncated() {
        let long = String(repeating: "x", count: 10_000)
        let rec = record(0, stack: long)
        #expect(CrashRecord.maxStackChars == 6_000)
        #expect(rec.stack.count == 6_000)
        #expect(record(0, stack: "short").stack == "short")
    }

    @Test("环形缓冲溢出后用最新 N 条覆盖最旧（容量 3）")
    func ringKeepsNewest() {
        var ring = CrashReportRing(maxRecords: 3)
        for index in 0..<5 { ring.append(record(index)) }
        #expect(ring.count == 3)
        #expect(ring.records.map(\.exceptionType) == ["E2", "E3", "E4"])
        let text = ring.exportText()
        #expect(text.contains("E4"))
        #expect(!text.contains("E0"))
        #expect(!text.contains("E1\n"))
    }

    @Test("默认最大条数为 5，导出只含保留记录且按旧->新")
    func defaultCapacityAndExportOrder() {
        var ring = CrashReportRing()
        for index in 0..<8 { ring.append(record(index)) }
        #expect(CrashReportRing.defaultMaxRecords == 5)
        #expect(ring.count == 5)
        let text = ring.exportText()
        let firstRange = text.range(of: "E3")
        let lastRange = text.range(of: "E7")
        #expect(firstRange != nil)
        #expect(lastRange != nil)
        if let first = firstRange, let last = lastRange {
            #expect(first.lowerBound < last.lowerBound)
        }
        #expect(!text.contains("E2\n"))
    }

    @Test("clear 清空且空导出返回空串")
    func clearRing() {
        var ring = CrashReportRing(maxRecords: 2)
        ring.append(record(1))
        ring.clear()
        #expect(ring.isEmpty)
        #expect(ring.exportText() == "")
    }

    @Test("崩溃消息与堆栈中的凭证 / IP 被脱敏")
    func crashRedactsSecrets() {
        let rec = CrashRecord(occurredAtSeconds: 0, threadName: "worker",
                             exceptionType: "Auth", message: "Bearer abcdefabcdefabcdef token=xyz",
                             stack: "host=192.0.2.10")
        let text = rec.exportText()
        #expect(!text.contains("192.0.2"))
        #expect(!text.contains("abcdefabcdefabcdef"))
        #expect(!text.contains("xyz"))
    }
}
