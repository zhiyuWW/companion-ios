import Foundation
import Testing
@testable import CompanionKit

// M14a Outbox 落盘（OutboxFileStore）14 条：持久化/重放/幂等/损坏兜底/版本迁移/上限/并发/空队列/写盘失败回滚。
// 全部用临时目录，不碰真实 Application Support。

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("outbox-persist-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// 同步日志收集（`Outbox.log` 是同步回调，断言前必须已写入）。
private final class SyncLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ message: String) {
        lock.lock(); storage.append(message); lock.unlock()
    }
    func all() -> [String] {
        lock.lock(); defer { lock.unlock() }; return storage
    }
}

private func makeSender(_ scripts: [OutboxStep] = []) -> ScriptedOutboxSender {
    ScriptedOutboxSender(scripts)
}

// 1. 入队即落盘：换一个新 store 实例（模拟重启）仍能读到条目。
@Test func enqueuePersistsAcrossStoreInstances() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let outbox = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch })
    await outbox.enqueue(path: "/moment", body: Data("{\"text\":\"hi\"}".utf8), idempotencyKey: "persist-1")

    let reopened = OutboxFileStore(directoryURL: dir)
    let items = await reopened.load()
    #expect(items.count == 1)
    #expect(items[0].idempotencyKey == "persist-1")
    #expect(items[0].path == "/moment")
    #expect(items[0].body == Data("{\"text\":\"hi\"}".utf8))
    #expect(items[0].state == .pending)
    #expect((await reopened.lastPersistError) == nil)
}

// 2. 启动重放：新 Outbox 接同一目录，按入队顺序发送（顺序保持）。
@Test func replayPendingRestoresOrder() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let seed = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch })
    for path in ["/a", "/b", "/c"] {
        await seed.enqueue(path: path, idempotencyKey: "order-\(path)")
    }
    let sender = makeSender([.success, .success, .success])
    let restarted = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: sender, clock: { epoch }, jitter: { 0.5 })
    let report = await restarted.replayPending()
    #expect(report.sent == 3)
    #expect(await restarted.items().isEmpty)
    #expect((await sender.recordedCalls()).map(\.path) == ["/a", "/b", "/c"])
}

// 3. 幂等去重（同一 Outbox 内）：同键第二次 enqueue 不追加，返回原条目。
@Test func duplicateIdempotencyKeyNotEnqueuedTwice() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = SyncLog()
    let outbox = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch }, log: { log.append($0) })
    let first = await outbox.enqueue(path: "/moment", idempotencyKey: "dup-key")
    let second = await outbox.enqueue(path: "/moment", idempotencyKey: "dup-key")
    #expect(first.id == second.id)
    #expect(await outbox.items().count == 1)
    #expect(log.all().contains { $0.contains("outbox.deduped") })
}

// 4. 幂等去重（跨重启）：磁盘里已有同键条目时不再追加。
@Test func duplicateIdempotencyKeyDedupedAfterRestart() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch })
    await first.enqueue(path: "/moment", idempotencyKey: "restart-dup")
    let second = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch })
    await second.enqueue(path: "/moment", idempotencyKey: "restart-dup")
    #expect(await second.items().count == 1)
}

// 5. 损坏文件：不崩溃，备份为 .corrupt，从空队列继续。
@Test func corruptFileBacksUpAndStartsEmpty() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let fileURL = dir.appendingPathComponent("outbox.json")
    try Data("{ not json".utf8).write(to: fileURL)
    let store = OutboxFileStore(directoryURL: dir)
    #expect(await store.load().isEmpty)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("outbox.json.corrupt").path))
    // 备份后原文件已移走；新入队照常落盘。
    let outbox = Outbox(storage: store, sender: makeSender(), clock: { epoch })
    await outbox.enqueue(path: "/after-corrupt", idempotencyKey: "after-corrupt")
    #expect(await store.load().count == 1)
}

// 6. 版本不识别：v99 信封同样备份 .corrupt 并从空队列继续。
@Test func unknownVersionBacksUpAndStartsEmpty() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let payload = #"{"version":99,"items":[]}"#
    try Data(payload.utf8).write(to: dir.appendingPathComponent("outbox.json"))
    let store = OutboxFileStore(directoryURL: dir)
    #expect(await store.load().isEmpty)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("outbox.json.corrupt").path))
}

// 7. 版本迁移：v0 裸数组被读取并回写为 v1（文件内含 version:1）。
@Test func legacyBareArrayMigratesToVersioned() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let legacy = OutboxItem(id: "legacy-1", idempotencyKey: "legacy-key", path: "/legacy", nextAttemptAt: epoch)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode([legacy]).write(to: dir.appendingPathComponent("outbox.json"))
    let store = OutboxFileStore(directoryURL: dir)
    let items = await store.load()
    #expect(items.count == 1)
    #expect(items[0].idempotencyKey == "legacy-key")
    let rewritten = try String(contentsOf: store.fileURL, encoding: .utf8)
    #expect(rewritten.contains("\"version\":1"))
}

// 8. 上限裁剪：maxItems=3，入队 5 条只留最后 3 条（FIFO），并回调日志。
@Test func queueCapTrimsOldestFIFOAndLogs() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = SyncLog()
    let outbox = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch }, maxItems: 3, log: { log.append($0) })
    for index in 1...5 {
        await outbox.enqueue(path: "/p\(index)", idempotencyKey: "cap-\(index)")
    }
    let ids = (await outbox.items()).map(\.idempotencyKey)
    #expect(ids == ["cap-3", "cap-4", "cap-5"])
    #expect(log.all().contains { $0.contains("outbox.trimmed") })
    // 落盘也只剩 3 条。
    #expect(await OutboxFileStore(directoryURL: dir).load().count == 3)
}

// 9. 原子写：操作完成后目录里没有临时文件残留。
@Test func atomicWriteLeavesNoTempFiles() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = OutboxFileStore(directoryURL: dir)
    await store.upsert(OutboxItem(idempotencyKey: "atomic-1", path: "/atomic", nextAttemptAt: epoch))
    await store.upsert(OutboxItem(idempotencyKey: "atomic-2", path: "/atomic", nextAttemptAt: epoch))
    await store.remove(id: (await store.load())[0].id)
    let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(contents == ["outbox.json"])
}

// 10. 写盘失败：内存回滚到修改前，错误被记录且不崩溃（目录路径被普通文件占住 → 无法建目录）。
@Test func writeFailureRollsBackMemoryAndSurfacesError() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let blocker = dir.appendingPathComponent("blocked")
    try Data("not a directory".utf8).write(to: blocker)
    let store = OutboxFileStore(directoryURL: blocker)
    let outbox = Outbox(storage: store, sender: makeSender(), clock: { epoch })
    await outbox.enqueue(path: "/lost", idempotencyKey: "write-fail")
    #expect(await outbox.items().isEmpty)          // 回滚：内存不保留未落盘的条目
    #expect(await store.lastPersistError != nil)    // 失败被记录，不静默吞掉
    #expect(await store.persistFailureCount >= 1)
}

// 11. 出队即删：发送成功后重启读不到（文件里已删除）。
@Test func removalPersistsAcrossInstances() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sender = makeSender([.success])
    let outbox = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: sender, clock: { epoch })
    await outbox.enqueue(path: "/moment", idempotencyKey: "removed")
    #expect(await outbox.drain().sent == 1)
    #expect(await OutboxFileStore(directoryURL: dir).load().isEmpty)
}

// 12. 终态保留：failed/needsReview 状态与 lastError 跨重启可读（不自动重试）。
@Test func terminalStateSurvivesRestart() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sender = makeSender([.failure(.configurationMismatch(path: "/status"))])
    let outbox = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: sender, clock: { epoch })
    await outbox.enqueue(path: "/status", idempotencyKey: "terminal-1")
    #expect(await outbox.drain().failed == 1)
    let reopened = await OutboxFileStore(directoryURL: dir).load()
    #expect(reopened.count == 1)
    #expect(reopened[0].state == .failed)
    #expect(reopened[0].lastError == "configurationMismatch(/status)")
}

// 13. 空队列：不创建文件、drain 无副作用。
@Test func emptyQueueCreatesNoFileAndDrainsNoop() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = OutboxFileStore(directoryURL: dir)
    let outbox = Outbox(storage: store, sender: makeSender(), clock: { epoch })
    #expect(await store.load().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    let report = await outbox.replayPending()
    #expect(report.sent == 0 && report.retried == 0 && report.skipped == 0)
    #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
}

// 14. 并发入队：actor 串行，40 条全部落盘且不丢。
@Test func concurrentEnqueuesPersistAll() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let outbox = Outbox(storage: OutboxFileStore(directoryURL: dir), sender: makeSender(), clock: { epoch })
    await withTaskGroup(of: Void.self) { group in
        for index in 0..<40 {
            group.addTask { await outbox.enqueue(path: "/c\(index)", idempotencyKey: "concurrent-\(index)") }
        }
    }
    #expect(await outbox.items().count == 40)
    #expect(await OutboxFileStore(directoryURL: dir).load().count == 40)
}
