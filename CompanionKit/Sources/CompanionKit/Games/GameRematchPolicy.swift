import Foundation

/// 原生 rematch（上游 GatewayApiClient.kt:994-1018，path :1014）的回落判定。
/// 与另一层 NativeGameRematch（POST /api/native/{ticket}/rematch）区分：本策略只服务
/// 网关 POST /game/room/{room_id}/rematch（body request_id/game_type，回 RoomCreateResult）。
/// 404/405 → 回落 createGameRoom，不报错、不阻塞；其它错误照常抛给上层。
public enum GameRematchPolicy {
    public static let fallbackStatusCodes: Set<Int> = [404, 405]

    public static func shouldFallback(after error: Error) -> Bool {
        guard let gateway = error as? GatewayError else { return false }
        switch gateway {
        case .endpointUnavailable: return true
        case .httpStatus(let code, _): return fallbackStatusCodes.contains(code)
        case .httpFailure(let code, _): return fallbackStatusCodes.contains(code)
        default: return false
        }
    }

    /// 回落建房请求：game_type 不变，request_id 由调用方新生成（再来一局是新的建房操作）。
    public static func fallbackCreateRequest(gameType: String, requestID: String) -> GameRoomCreateRequest {
        GameRoomCreateRequest(requestId: requestID, gameType: gameType)
    }

    /// 端点路径；room_id 做最小 URL 安全校验。
    public static func rematchPath(roomID: String) -> String? {
        let t = roomID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("/"), !t.contains("?") else { return nil }
        return "/game/room/" + t + "/rematch"
    }
}