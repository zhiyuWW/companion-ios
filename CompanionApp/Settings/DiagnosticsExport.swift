import Foundation
import SwiftUI
import UIKit
import CompanionKit

// M47：把 Kit 既有「诊断快照 + 崩溃记录」（M45）接到 App 层。
// 复用边界：脱敏规则 / 导出文本格式 / 6000 字截断 / 环形缓冲上限全部沿用
// `CompanionKit/Diagnostics/DiagnosticSnapshot.swift` 与 `CrashRecord.swift`；
// App 只做三件事——把本机状态装进 `DiagnosticSnapshot`、包一层带版本号的 JSON 信封写临时文件、
// 把崩溃记录落到 Application Support（不写 UserDefaults）。

/// 诊断相关落盘位置（App 容器内）。
enum DiagnosticsStorage {
    /// 崩溃记录目录：`Application Support/CompanionDiagnostics`（随 App 卸载清理）。
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("CompanionDiagnostics", isDirectory: true)
    }

    /// 导出包目录：系统临时目录（分享后由系统清理，不长期占容器）。
    static var exportDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CompanionDiagnostics", isDirectory: true)
    }

    static let crashFileName = "crash_records.json"
}

/// 崩溃记录文件仓库：磁盘环形缓冲，上限复用 Kit `CrashReportRing.defaultMaxRecords`（5 条）。
///
/// - 不加锁会从「主线程 UI 清除」与「崩溃线程写入」两处并发访问，故用 `NSLock`；
/// - 写盘失败 fail-soft：返回中文提示，不抛错、不阻断 UI（任务要求）；
/// - 落盘前先过 Kit 的 `DiagnosticRedactor`（不在 App 层另造脱敏）。
final class DiagnosticsCrashStore: @unchecked Sendable {
    static let shared = DiagnosticsCrashStore()

    /// 落盘形状（显式 snake_case CodingKeys，R6）。
    struct StoredRecord: Codable {
        var occurredAtSeconds: Double
        var threadName: String
        var exceptionType: String
        var message: String
        var stack: String

        enum CodingKeys: String, CodingKey {
            case occurredAtSeconds = "occurred_at_seconds"
            case threadName = "thread_name"
            case exceptionType = "exception_type"
            case message
            case stack
        }

        init(record: CrashRecord) {
            occurredAtSeconds = record.occurredAtSeconds
            threadName = DiagnosticRedactor.sanitize(record.threadName)
            exceptionType = DiagnosticRedactor.sanitize(record.exceptionType)
            message = DiagnosticRedactor.sanitize(record.message)
            stack = DiagnosticRedactor.sanitize(record.stack)
        }

        func makeRecord() -> CrashRecord {
            CrashRecord(
                occurredAtSeconds: occurredAtSeconds,
                threadName: threadName,
                exceptionType: exceptionType,
                message: message,
                stack: stack
            )
        }
    }

    struct Envelope: Codable {
        var version: Int
        var records: [StoredRecord]

        enum CodingKeys: String, CodingKey {
            case version
            case records
        }

        init(version: Int = 1, records: [StoredRecord] = []) {
            self.version = version
            self.records = records
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
            records = try container.decodeIfPresent([StoredRecord].self, forKey: .records) ?? []
        }
    }

    nonisolated let fileURL: URL
    private let lock = NSLock()

    init(fileURL: URL = DiagnosticsStorage.directory
        .appendingPathComponent(DiagnosticsStorage.crashFileName, isDirectory: false)) {
        self.fileURL = fileURL
    }

    /// 当前保留的记录（旧 → 新）。
    func load() -> [CrashRecord] {
        lock.lock()
        defer { lock.unlock() }
        return readEnvelopeLocked().records.map { $0.makeRecord() }
    }

    /// 追加一条；超出上限丢最旧。成功返回 nil，失败返回中文提示。
    @discardableResult
    func append(_ record: CrashRecord) -> String? {
        lock.lock()
        defer { lock.unlock() }
        var envelope = readEnvelopeLocked()
        envelope.records.append(StoredRecord(record: record))
        let maxRecords = CrashReportRing.defaultMaxRecords
        if envelope.records.count > maxRecords {
            envelope.records.removeFirst(envelope.records.count - maxRecords)
        }
        return persistLocked(envelope)
    }

    /// 清空全部记录（文件保留为空信封）。成功返回 nil，失败返回中文提示。
    @discardableResult
    func clear() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return persistLocked(Envelope())
    }

    // MARK: - 文件

    private func readEnvelopeLocked() -> Envelope {
        guard let data = try? Data(contentsOf: fileURL) else { return Envelope() }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            // 损坏文件改名兜底（不删，便于事后取证），与 OutboxFileStore / HealthSnapshotFileStore 同口径。
            let corruptURL = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: corruptURL)
            try? FileManager.default.moveItem(at: fileURL, to: corruptURL)
            return Envelope()
        }
        return envelope
    }

    private func persistLocked(_ envelope: Envelope) -> String? {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(envelope).write(to: fileURL, options: .atomic)
            return nil
        } catch {
            return "崩溃记录写入失败：\(error.localizedDescription)（本次记录未保存，不影响继续使用）"
        }
    }
}

/// 崩溃捕获：只装 `NSSetUncaughtExceptionHandler`（等价 Android 的 UncaughtExceptionHandler 能覆盖的部分）。
///
/// 如实边界：Swift 运行时错误（fatalError / 数组越界）与信号类崩溃到不了这里，
/// 需要 Xcode Organizer 的标准崩溃日志；本页不宣称能记录全部崩溃。
enum DiagnosticsCrashCapture {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        // 注意：handler 是 C 函数指针，闭包不能捕获上下文；存储只能经静态入口取（`DiagnosticsCrashStore.shared`）。
        NSSetUncaughtExceptionHandler { exception in
            let record = CrashRecord(
                occurredAtSeconds: Date().timeIntervalSince1970,
                threadName: Thread.current.name ?? "未命名线程",
                exceptionType: exception.name.rawValue,
                message: exception.reason ?? "",
                stack: exception.callStackSymbols.joined(separator: "\n")
            )
            _ = DiagnosticsCrashStore.shared.append(record)
        }
    }
}

/// 导出包 JSON 信封（显式 snake_case，R6）。正文用 Kit 的 `exportText()`，App 不另造格式。
struct DiagnosticsExportPayload: Codable {
    var formatVersion: Int
    var generatedAtSeconds: Double
    var generatedAt: String
    var snapshotText: String
    var crashRecordCount: Int
    var crashRecordsText: String

    enum CodingKeys: String, CodingKey {
        case formatVersion = "format_version"
        case generatedAtSeconds = "generated_at_seconds"
        case generatedAt = "generated_at"
        case snapshotText = "snapshot_text"
        case crashRecordCount = "crash_record_count"
        case crashRecordsText = "crash_records_text"
    }
}

/// 诊断包组装：本机状态 → Kit `DiagnosticSnapshot` → JSON 信封 → 临时文件。全部沿用 Kit 既有字段与脱敏。
@MainActor
enum DiagnosticsExportBuilder {
    enum Outcome {
        case success(URL)
        case failure(String)
    }

    static func make(model: SettingsModel) async -> Outcome {
        let now = Date()
        let snapshot = await snapshot(for: model)
        let crashes = DiagnosticsCrashStore.shared.load()
        var ring = CrashReportRing()
        for crash in crashes { ring.append(crash) }
        let payload = DiagnosticsExportPayload(
            formatVersion: 1,
            generatedAtSeconds: now.timeIntervalSince1970,
            generatedAt: DiagnosticText.iso8601(now.timeIntervalSince1970),
            snapshotText: snapshot.exportText(),
            crashRecordCount: crashes.count,
            crashRecordsText: ring.exportText()
        )
        do {
            try FileManager.default.createDirectory(
                at: DiagnosticsStorage.exportDirectory,
                withIntermediateDirectories: true
            )
            let url = DiagnosticsStorage.exportDirectory.appendingPathComponent(fileName(for: now))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(payload).write(to: url, options: .atomic)
            return .success(url)
        } catch {
            return .failure("导出诊断包失败：\(error.localizedDescription)。请稍后重试。")
        }
    }

    /// A3：复制到剪贴板的脱敏纯文本。正文全部来自 Kit 既有导出实现
    /// （DiagnosticSnapshot.exportText 已脱敏主机；CrashReportRing.exportText 已脱敏堆栈），
    /// App 不另拼一份格式、不追加任何令牌/地址字段，保证复制内容与 JSON 导出同源。
    static func copyText(model: SettingsModel) async -> String {
        let snapshot = await snapshot(for: model)
        var lines = ["=== 陪伴空间 · 诊断文本（已自动脱敏，可直接粘贴）===", snapshot.exportText()]
        var ring = CrashReportRing()
        for crash in DiagnosticsCrashStore.shared.load() { ring.append(crash) }
        let crashText = ring.exportText()
        if !crashText.isEmpty {
            lines.append("")
            lines.append(crashText)
        }
        return lines.joined(separator: "\n")
    }

    private static func snapshot(for model: SettingsModel) async -> DiagnosticSnapshot {
        let diagnostics = model.diagnostics
        let capabilities = await AppCapabilities.coordinator.snapshot(for: model.gatewayAddress)
        let outboxPending = await OutboxFileStore(directoryURL: AppOutbox.storageDirectory).load().count
        let healthPending = await HealthSnapshotFileStore(directoryURL: HealthUploadStorage.directory)
            .load().count
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info?["CFBundleVersion"] as? String ?? "未知"

        let connectionState: String
        if let diagnostics {
            connectionState = (diagnostics.reachable ? "已连接" : "不可达")
                + " / " + (diagnostics.paired ? "已配对" : "未配对")
        } else {
            connectionState = "未探测"
        }
        let healthStatus = model.settings.healthUploadEnabled
            ? "投递开 · 待发 \(healthPending) 条"
            : "投递关（仅本机读取与展示）"

        return DiagnosticSnapshot(
            capturedAtSeconds: Date().timeIntervalSince1970,
            appVersion: version,
            buildNumber: build,
            platformName: UIDevice.current.systemName,
            platformVersion: UIDevice.current.systemVersion,
            deviceModel: UIDevice.current.model,
            connectionState: connectionState,
            gatewayHost: URL(string: model.gatewayAddress)?.host ?? model.gatewayAddress,
            apiVersion: diagnostics?.apiVersion ?? "",
            isV2Capable: diagnostics?.executionPath?.lowercased().contains("v2") ?? false,
            serverFeatures: [
                "map": capabilities.mapAvailable,
                "games": capabilities.gamesAvailable,
                "life_signals": capabilities.lifeSignalsSupported,
                "travel_events": capabilities.travelEventsSupported,
                "travel_plan": capabilities.travelPlanSupported,
                "moment": capabilities.momentSupported,
                "qr_pairing": capabilities.qrPairingSupported,
                "presence": capabilities.presenceSupported,
                "health_snapshot": capabilities.healthSnapshotSupported,
            ],
            outboxPendingCount: outboxPending,
            healthStatus: healthStatus,
            lastErrorCode: nil,
            lastErrorMessage: model.lastErrorText
        )
    }

    private static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "companion-diagnostics-\(formatter.string(from: date)).json"
    }
}

/// 诊断 Sheet 内的小节：导出诊断包（JSON + 系统分享）+ 崩溃记录查看/清除。
struct DiagnosticsExportSection: View {
    let model: SettingsModel

    @State private var exportState: ExportState = .idle
    @State private var crashRecords: [CrashRecord] = []
    @State private var crashNotice: String?
    /// A3：复制成功后的中文轻提示（自动消失）。
    @State private var copyNotice: String?

    private enum ExportState: Equatable {
        case idle
        case generating
        case ready(URL)
        case failed(String)
    }

    var body: some View {
        Section("导出诊断包") {
            switch exportState {
            case .idle:
                Button {
                    generate()
                } label: {
                    Label("生成诊断包（JSON）", systemImage: "doc.badge.plus")
                }
            case .generating:
                Label("正在生成…", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            case .ready(let url):
                ShareLink(item: url) {
                    Label("分享诊断包", systemImage: "square.and.arrow.up")
                }
                Text("已生成 \(url.lastPathComponent)；文件在系统临时目录，分享后由系统清理。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("重新生成") { generate() }
                    .font(.caption)
            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                Button("重试") { generate() }
                    .font(.caption)
            }
            Button {
                copyDiagnostics()
            } label: {
                Label("复制诊断文本", systemImage: "doc.on.doc")
            }
            .accessibilityHint("复制已脱敏的诊断文本，可直接粘贴给开发者排查")
            if let copyNotice {
                Text(copyNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("内容 = Kit 诊断快照（已脱敏）+ 最近崩溃记录；令牌、设备标识、坐标由 Kit 既有脱敏规则处理，App 不另做一套。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }

        Section("崩溃记录（最多 \(CrashReportRing.defaultMaxRecords) 条）") {
            if crashRecords.isEmpty {
                Text("暂无崩溃记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(crashRecords.enumerated()), id: \.offset) { _, record in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(DiagnosticText.iso8601(record.occurredAtSeconds))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text("\(record.exceptionType)：\(record.message.isEmpty ? "（无消息）" : record.message)")
                            .font(.subheadline)
                        DisclosureGroup("堆栈（\(record.stack.count) 字）") {
                            Text(record.stack)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 2)
                }
            }
            if let crashNotice {
                Text(crashNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button("清除崩溃记录", role: .destructive) {
                crashNotice = DiagnosticsCrashStore.shared.clear()
                reloadCrashes()
            }
            .disabled(crashRecords.isEmpty)
            Text("只记录 Objective-C 未捕获异常（NSSetUncaughtExceptionHandler）；Swift 运行时与信号崩溃需看 Xcode 崩溃日志。落盘 Application Support/CompanionDiagnostics，写盘失败只提示不阻断。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .task { reloadCrashes() }
    }

    private func generate() {
        exportState = .generating
        Task {
            switch await DiagnosticsExportBuilder.make(model: model) {
            case .success(let url):
                exportState = .ready(url)
            case .failure(let message):
                exportState = .failed(message)
            }
        }
    }

    /// A3：复制脱敏诊断文本到系统剪贴板；成功后给中文轻提示并自动消失。
    /// 复制内容只来自 DiagnosticsExportBuilder.copyText（Kit 脱敏导出），不含令牌与真实内网 IP。
    private func copyDiagnostics() {
        Task {
            let text = await DiagnosticsExportBuilder.copyText(model: model)
            UIPasteboard.general.string = text
            copyNotice = "已复制脱敏诊断文本，可直接粘贴给开发者"
            try? await Task.sleep(for: .seconds(2))
            copyNotice = nil
        }
    }

    private func reloadCrashes() {
        crashRecords = DiagnosticsCrashStore.shared.load()
    }
}
