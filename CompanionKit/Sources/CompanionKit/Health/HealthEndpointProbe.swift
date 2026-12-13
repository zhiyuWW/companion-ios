import Foundation

/// 端点可用性三态：可用 / 服务端没有这个端点 / 网络暂时不可达。
///
/// 只有 `.available` 才能入 Outbox；另外两态都**不得**声称「已上报」，也不得永久重试。
public enum HealthEndpointAvailability: String, Sendable, Equatable {
    case available
    case unsupportedEndpoint
    case unreachable
}

/// 端点探测注入点（测试替身实现它，不碰真实网络）。
public protocol HealthEndpointProbing: Sendable {
    func probeHealthSnapshotEndpoint() async -> HealthEndpointAvailability
}

/// `/health/snapshot` 探测（M37 按 docs/14 §6.4 + §9 步 3 订正）。
///
/// 判定口径（表见 docs/14 §6.4）：
/// | 响应 | 结论 | 理由 |
/// | 404/405（非 JSON） | `.unsupportedEndpoint` | 旧服务端/前缀错，唯一可判「无此端点」的信号 |
/// | 422 | `.available` | 路由存在且已过鉴权，只是探针载荷不合契约 |
/// | 401/403 | `.available` | 路由存在，身份问题另行处理 |
/// | 200 | `.available` + 诊断日志 | 路由存在（1 天最小合法载荷会真实写入一行） |
/// | 网络错误/超时 | `.unreachable`（未知，**不改判**） | 不可达 ≠ 不支持，不写能力位 |
///
/// 探针载荷：1 天最小合法 body（对齐插件 `fixtures/apple_health/request-minimal.json`），
/// 不用 GET 乱撞、也不再用空 `days`（空数组在契约校验里必 422，虽仍能证明路由存在，但会把
/// 「探针本身不合契约」和「端点实现漂移」混在一起）。
///
/// 去重：注入同一 `ServerCapabilityCache` 时，某 serverURL 一旦被判 404/405 → 能力位落 false，
/// 同一次会话/同一服务器不再重复探测（M35/M36 的 404 去重 + per-server 隔离语义）。
public struct HealthEndpointProbe: HealthEndpointProbing {
    private let client: GatewayClient
    private let serverURL: String
    private let capabilityCache: ServerCapabilityCache?
    /// 诊断回调：只记结果摘要，**不记健康数值明细**（隐私边界，docs/14 §8）。
    private let diagnostics: (@Sendable (String) -> Void)?

    public init(
        client: GatewayClient,
        serverURL: String = "",
        capabilityCache: ServerCapabilityCache? = nil,
        diagnostics: (@Sendable (String) -> Void)? = nil
    ) {
        self.client = client
        self.serverURL = serverURL
        self.capabilityCache = capabilityCache
        self.diagnostics = diagnostics
    }

    public func probeHealthSnapshotEndpoint() async -> HealthEndpointAvailability {
        // 1) 能力位已判不支持 ⇒ 直接降级，不发请求（同一会话不重复探测）。
        if let capabilityCache, !serverURL.isEmpty {
            let caps = await capabilityCache.capabilities(for: serverURL)
            if !caps.healthSnapshotSupported {
                diagnostics?("health.snapshot probe: skipped (capability=false)")
                return .unsupportedEndpoint
            }
        }

        do {
            let response = try await client.healthSnapshot(Self.minimalProbeRequest())
            // 2) 200：路由存在；记录诊断（accepted/days_written 只记计数，不含健康数值）。
            let accepted = response.accepted.map { $0 ? "true" : "false" } ?? "nil"
            let written = response.daysWritten.map(String.init) ?? "nil"
            diagnostics?("health.snapshot probe: 200 accepted=\(accepted) days_written=\(written)")
            await mark(true)
            return .available
        } catch {
            let verdict = Self.classify(error)
            switch verdict {
            case .unsupportedEndpoint:
                await mark(false)
                diagnostics?("health.snapshot probe: endpoint unavailable (capability=false)")
            case .available:
                await mark(true)
                diagnostics?("health.snapshot probe: reachable (contract error)")
            case .unreachable:
                break // 3) 网络错误不改变既有判定（不改能力位）。
            }
            return verdict
        }
    }

    /// 1 天最小合法载荷：今天的本地日 + 单指标 steps=1。
    ///
    /// 与插件 `request-minimal.json` 同形（`schema_version/source/timezone/captured_at/days[1]`），
    /// `request_id` 每次独立（审计用，不是幂等键），`captured_at` 取当前时刻。
    public static func minimalProbeRequest(now: Date = Date(), timeZone: TimeZone = .current) -> HealthSnapshotRequest {
        let date = HealthSnapshotBuilder.dayString(now, timeZone: timeZone)
        return HealthSnapshotRequest(
            requestID: "probe-\(UUID().uuidString)",
            capturedAt: Int(now.timeIntervalSince1970),
            timezone: timeZone.identifier,
            days: [HealthSnapshotDay(date: date, steps: 1)]
        )
    }

    /// 失败分类：端点缺失 → `.unsupportedEndpoint`；可重试（断网/超时/5xx）→ `.unreachable`（未知）；
    /// 其余错误（422/401/403 等）证明路由**存在** → `.available`。
    public static func classify(_ error: Error) -> HealthEndpointAvailability {
        guard let gatewayError = error as? GatewayError else { return .unreachable }
        if gatewayError.isEndpointUnavailable { return .unsupportedEndpoint }
        if gatewayError.isRetryable { return .unreachable }
        return .available
    }

    private func mark(_ supported: Bool) async {
        guard let capabilityCache, !serverURL.isEmpty else { return }
        _ = await capabilityCache.set(\.healthSnapshotSupported, to: supported, for: serverURL)
    }
}
