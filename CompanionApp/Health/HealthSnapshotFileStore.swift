import Foundation
import CompanionKit

/// 健康待发快照的落盘位置（Application Support/CompanionHealth；随 App 卸载清理）。
enum HealthUploadStorage {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("CompanionHealth", isDirectory: true)
    }
}

/// 待发健康快照的文件实现（M34）：**复用既有** `HealthSnapshotStoring` 协议，
/// 与 `OutboxFileStore` 同思路（版本化 JSON + 原子写 + 损坏文件改后缀兜底），不新建第二套持久层。
///
/// 只存「尚未上报」的快照与上次尝试时间；不含令牌（令牌只在 Keychain，R7）。
/// 最多保留 3 份最新待发快照（服务端未开通端点时防止每次前台都无限追加）。
actor HealthSnapshotFileStore: HealthSnapshotStoring {

    struct Envelope: Codable {
        var version: Int = 1
        /// 上次尝试上报的时刻（秒）；用于前台触发的 30 分钟节流。
        var lastAttemptAt: Double?
        var snapshots: [HealthPendingSnapshot] = []
    }

    nonisolated let fileURL: URL
    private let maxPending: Int

    init(
        directoryURL: URL,
        fileName: String = "health_pending.json",
        maxPending: Int = 3
    ) {
        self.fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        self.maxPending = max(1, maxPending)
    }

    // MARK: - HealthSnapshotStoring

    func save(_ snapshot: HealthPendingSnapshot) async {
        var envelope = readEnvelope()
        // 同一 request_id 只留一份；正文完全相同（同一天重复抓取）也不重复堆叠。
        if let index = envelope.snapshots.firstIndex(where: {
            $0.requestID == snapshot.requestID || $0.body == snapshot.body
        }) {
            envelope.snapshots[index] = snapshot
        } else {
            envelope.snapshots.append(snapshot)
        }
        envelope.snapshots.sort { $0.createdAt > $1.createdAt }
        if envelope.snapshots.count > maxPending {
            envelope.snapshots = Array(envelope.snapshots.prefix(maxPending))
        }
        persist(envelope)
    }

    func load() async -> [HealthPendingSnapshot] {
        readEnvelope().snapshots
    }

    func removeAll() async {
        var envelope = readEnvelope()
        envelope.snapshots.removeAll()
        persist(envelope)
    }

    // MARK: - 节流元数据（非协议方法，仅 App 装配层使用）

    func lastAttemptAt() async -> Date? {
        readEnvelope().lastAttemptAt.map { Date(timeIntervalSince1970: $0) }
    }

    func recordAttempt(at date: Date) async {
        var envelope = readEnvelope()
        envelope.lastAttemptAt = date.timeIntervalSince1970
        persist(envelope)
    }

    // MARK: - 文件

    private func readEnvelope() -> Envelope {
        guard let data = try? Data(contentsOf: fileURL) else { return Envelope() }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.version == 1 else {
            quarantineCorruptFile()
            return Envelope()
        }
        return envelope
    }

    private func persist(_ envelope: Envelope) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func quarantineCorruptFile() {
        let corruptURL = fileURL.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: corruptURL)
        try? FileManager.default.moveItem(at: fileURL, to: corruptURL)
    }
}
