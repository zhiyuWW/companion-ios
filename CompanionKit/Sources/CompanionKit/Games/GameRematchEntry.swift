import Foundation

/// 棋盘页「再来一局」的入口上下文（M42）。
///
/// 大厅入口带 GameLobbyModel（内存里有本局 room_id）；深链/其他入口直接进棋盘页时没有大厅模型，
/// 只能靠本机持久化的上一次房间记忆（键 companion.game.lastRoomMemory.v1）恢复网关 rematch 能力。
public enum GameRematchEntry: String, CaseIterable, Sendable, Equatable {
    /// 从游戏大厅进入：用大厅模型里的房间记忆。
    case lobby
    /// 深链/其他入口直接进棋盘页：没有大厅模型，退回本机持久化记忆。
    case deepLink
}

/// 深链进棋盘页时「再来一局」的可用性决策（M42，纯逻辑）。
///
/// 铁律：没有持久化 room_id 就如实禁用并给中文说明，不得伪造按钮可用状态；
/// 有 room_id 时完全复用 M41 的 GameLobbyModel.rematchRoom() 与
/// GameRematchPolicy 的 404/405 回落（不另写一套降级逻辑）。
public enum GameDeepLinkRematch {
    /// App 层持久化键（与 GameRoomMemory 的 UserDefaults 存储一致；两边勿各自漂移）。
    public static let persistedRoomMemoryKey = "companion.game.lastRoomMemory.v1"

    /// 深链入口、本机无持久化房间记忆时的中文说明（非错误，是如实禁用理由）。
    public static let notFromLobbyReason = "本局不是从大厅进入，无法再来一局。"
    /// 本机有 room_id 但当前页拿不到网关配置（无法发请求）时的中文说明。
    public static let missingGatewayConfigReason = "本页缺少网关配置，暂时无法再来一局。"

    /// room_id 是否合法（可拼出 /game/room/{room_id}/rematch）。
    public static func canUseRoomID(_ roomID: String) -> Bool {
        GameRematchPolicy.rematchPath(roomID: roomID) != nil
    }

    /// 深链可用的持久化 room_id：非空 + 通过 URL 安全校验才返回；否则 nil。
    public static func usablePersistedRoomID(_ memory: GameRoomMemory?) -> String? {
        guard let memory else { return nil }
        let trimmed = memory.roomID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, canUseRoomID(trimmed) else { return nil }
        return trimmed
    }

    /// 按钮可用性：大厅入口完全沿用 M41 决策；深链入口无记忆时给本入口专属中文理由。
    public static func decision(
        entry: GameRematchEntry,
        memory: GameRoomMemory?,
        requestID: String,
        fallbackGameType: String = "gomoku"
    ) -> GameRematchLaunch.Decision {
        switch entry {
        case .lobby:
            return GameRematchLaunch.decision(
                memory: memory, requestID: requestID, fallbackGameType: fallbackGameType)
        case .deepLink:
            guard usablePersistedRoomID(memory) != nil else {
                return .disabled(reason: notFromLobbyReason)
            }
            return GameRematchLaunch.decision(
                memory: memory, requestID: requestID, fallbackGameType: fallbackGameType)
        }
    }

    /// 失败分类：404/405 仍按 GameRematchPolicy 回落建房，其余上抛给 App 层中文文案。
    public static func failureHandling(
        for error: Error, gameType: String, requestID: String
    ) -> GameRematchLaunch.FailureHandling {
        GameRematchLaunch.failureHandling(for: error, gameType: gameType, requestID: requestID)
    }
}
