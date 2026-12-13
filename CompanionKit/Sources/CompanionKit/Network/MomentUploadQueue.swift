import Foundation

/// `/moment` 的本地留存队列（M35）。
///
/// 复用既有 `Network/Outbox.swift` + `OutboxFileStore`（R1：不新造存储层）。
/// 只用于**瞬时失败**（离线/5xx）：`OutboxEnqueuePolicy` 对 `endpointUnavailable` 返回 `.drop`，
/// 即服务端无 `/moment` 时**不入队**（只返回 `savedLocalOnly`），避免永久堆积无意义条目。
///
/// 未移植：Android 的「日记表 `sync_moment_id='pending'` 领域队列」
/// （`core/sync/OfflineOutboxSyncWorker.kt:49`、`core/database/Daos.kt:92-110`）——
/// iOS 尚无本地日记表，原因与边界见 docs/15 §1.3。
public struct MomentUploadQueue: Sendable {
    private let outbox: Outbox

    public init(outbox: Outbox) {
        self.outbox = outbox
    }

    /// 入队一条待上报瞬间；幂等键在入队时固定（重试全程复用）。
    /// 返回 nil 只表示编码失败（本类型不可能发生），不表示服务端拒绝。
    @discardableResult
    public func enqueue(_ moment: MomentUploadRequest, idempotencyKey: String) async -> OutboxItem? {
        guard let body = try? JSONEncoder().encode(moment) else { return nil }
        return await outbox.enqueue(
            path: Endpoints.moment.path,
            method: "POST",
            body: body,
            idempotencyKey: idempotencyKey
        )
    }

    /// 启动/回前台重放未完成项（成功出队，404/405 转 `.unsupported` 终态）。
    @discardableResult
    public func replayPending() async -> OutboxDrainReport {
        await outbox.replayPending()
    }
}
