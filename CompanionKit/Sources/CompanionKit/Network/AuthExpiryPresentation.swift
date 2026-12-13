import Foundation

/// 「鉴权过期（AUTH_EXPIRED）终态」的展示口径：**判定 + 中文文案 + 恢复方式**。
///
/// 为什么下沉到 Kit：
/// - 终态判定只有一处真源 —— `AuthCoordinator.expiryReason(for:)`（/auth/refresh 403/404/405/410）
///   与 `AuthCoordinatorError.isTerminal`；App 层不得再用「HTTP 401」之类的局部规则重新发明一遍。
/// - 中文文案复用 `AuthExpiryReason.userMessage`（`AuthCoordinator.swift:28-35`），App 只做展示与导航。
///
/// 只收**确定不可恢复**的错误：
/// - `AuthCoordinatorError.authExpired`（刷新端点四码终态）；
/// - `AuthCoordinatorError.unauthorized`（刷新后同一次操作重试仍 401）；
/// - `GatewayError.httpStatus(401)`（业务请求直接 401：会话令牌已失效）。
///
/// **不**把业务错误的 403/404/405/410 收进来：那是能力层「端点未启用」的降级信号
/// （V2-only 端点 404 → 静默降级，见 docs/04 §3 铁律），冒泡成「重新配对」会把
/// 「端点缺失」误报成「令牌失效」。
public struct AuthExpiryPresentation: Equatable, Sendable {
    /// 恢复方式。当前唯一可达路径是回配对页重新扫码（R7：失效令牌只经 Keychain 清除，
    /// 不写 UserDefaults / 日志 / 导出物）。
    public enum Recovery: Equatable, Sendable {
        case rePairing
    }

    /// 终态原因（由 Kit 判定，App 不自行推断）。
    public let reason: AuthExpiryReason
    /// 恢复方式（决定 App 跳哪儿；当前恒为 `.rePairing`）。
    public let recovery: Recovery

    public init(reason: AuthExpiryReason) {
        self.reason = reason
        self.recovery = .rePairing
    }

    /// 面向用户的中文说明 —— 逐字取自 Kit 的 `AuthExpiryReason.userMessage`，不另写文案。
    public var message: String { reason.userMessage }

    /// 恢复入口的按钮文案（「重新扫码配对」的短标签；不含错误码/英文）。
    public var actionTitle: String { "重新配对" }

    /// 从任意错误判定是否为 AUTH_EXPIRED 终态；非终态返回 nil（继续走既有错误展示链路）。
    public static func resolve(for error: Error) -> AuthExpiryPresentation? {
        if let authError = error as? AuthCoordinatorError {
            switch authError {
            case .authExpired(let reason, _):
                return AuthExpiryPresentation(reason: reason)
            case .unauthorized:
                // 刷新后重试仍 401：令牌已清空，与「凭证被撤销」同一恢复路径。
                return AuthExpiryPresentation(reason: .credentialsRevoked)
            case .notPaired, .refreshFailed, .refreshUnsupported:
                // 非 AUTH_EXPIRED 终态（未配对 / 可重试刷新失败 / 旧 case）：不在此处抢展示。
                return nil
            }
        }
        if let gatewayError = error as? GatewayError,
           case .httpStatus(let code, _) = gatewayError,
           code == 401 {
            // 业务端点直接 401：会话令牌已失效（不是能力缺失，不能静默降级）。
            return AuthExpiryPresentation(reason: .credentialsRevoked)
        }
        return nil
    }
}
