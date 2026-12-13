import Foundation

/// 传输层「最多自动重试一次」的统一策略（建房/游戏建房等**幂等**写请求用）。
///
/// 只重试传输层「网关不可达」类错误（连接被拒/超时/离线/主机解析失败：`GatewayTransportError.isGatewayUnreachable`），
/// HTTP 业务错误（4xx/5xx/信封）不在这里重试——那些由 Outbox 退避或 UI 手动重试负责。
///
/// 幂等前提由调用方保证：重试必须复用**同一个** `request_id`（vendor mobile_together.py:303-313 的
/// `stable_retry`：同 request_id + 同 arguments 复用同一次调用）。本类型只负责「恰好再试一次」。
public enum TransportRetry {
    /// 总尝试次数上限（1 次原始 + 1 次自动重试）。
    public static let maxAttempts = 2
    /// 自动重试前的等待（给本地网络授权弹窗/瞬时抖动一点时间，不阻塞 UI）。
    public static let retryDelay: Duration = .milliseconds(800)

    /// 是否值得用同一请求重试一次。
    public static func shouldRetry(_ error: Error) -> Bool {
        guard let error = error as? GatewayError, case .transport(let kind) = error else { return false }
        return kind.isGatewayUnreachable
    }

    /// 执行一次操作；失败且可重试时等待 `delay` 后**再执行恰好一次**。第二次失败原样抛出。
    /// `sleep` 可注入，测试不真实等待。
    public static func run<T>(
        delay: Duration = retryDelay,
        sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        _ operation: () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch {
            guard shouldRetry(error) else { throw error }
            await sleep(delay)
            return try await operation()
        }
    }
}
