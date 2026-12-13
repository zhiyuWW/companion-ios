import Foundation

/// 「清空云端位置（隐藏行踪）」的服务端回执语义（POST /location/revoke，成功 data `{revoked: true}`）。
///
/// 只回答**云端**结论：本机是否停止上报由 App 层的动作另行决定，两者不合并进同一句判据
/// （docs/07-decisions/ADR-0004 §4 第 6 条：不得出现「已同步 / 已清空」类虚假状态）。
/// 上游证据：vendor mobile_gateway.py:2568-2582（成功回 `{revoked: true}`）。
public enum LocationRevokeOutcome: Equatable, Sendable {
    /// 服务端明确回 `revoked: true` —— 只有这一支允许对用户说「已清空」。
    case revoked
    /// 服务端回执明确 `revoked: false` —— 云端未被清空，必须如实说未清空。
    case notRevoked
    /// 回执缺 `revoked` 字段（老服务端 / 字段漂移）—— 只能说「已请求清空，以服务端回执为准」。
    case unconfirmed

    /// 云端是否已被服务端确认清空（仅 `.revoked` 为 true）。
    public var cloudCleared: Bool {
        self == .revoked
    }

    /// 面向用户的**云端结论**文案；「本机已停止上报」由 App 层按实际动作拼接，不在这里预支。
    public var cloudMessage: String {
        switch self {
        case .revoked:
            return "服务端已确认清空云端位置（revoked=true）"
        case .notRevoked:
            return "服务端回执 revoked=false：云端位置未清空"
        case .unconfirmed:
            return "已请求清空，以服务端回执为准（回执未给出 revoked 字段）"
        }
    }
}

/// 回执 → 结论的纯判定（不渲染 UI、不发起网络；App 层只做绑定）。
public enum LocationRevokePolicy {
    /// 把 `POST /location/revoke` 的成功响应归一成三档结论。
    /// `revoked` 为 nil（缺字段）时**不得**当成成功，按 `.unconfirmed` 如实降级。
    public static func outcome(for response: LocationRevokeResponse) -> LocationRevokeOutcome {
        switch response.revoked {
        case .some(true):
            return .revoked
        case .some(false):
            return .notRevoked
        case .none:
            return .unconfirmed
        }
    }
}
