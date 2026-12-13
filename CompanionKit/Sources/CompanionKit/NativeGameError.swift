import Foundation

/// 原生对局服务端业务错误：HTTP 400 且 message 就是错误码字符串。
///
/// 证据：NativeGameError(ValueError) 由中间件按 ValueError 捕获 → HTTP 400，
/// message = str(exc)（provider.py:166-171、:1788-1808；server.py:651-689）。
/// 典型码见 docs/04「原生对局子服务」：invalid_game_arguments / game_illegal_move /
/// game_not_active / game_still_active / game_drawer_only / game_guesser_only /
/// game_xiangqi_engine_unavailable / game_web_link_expired。
public struct NativeGameError: Error, Equatable, Sendable, CustomStringConvertible {
    public let code: String
    public let httpStatus: Int

    public init(code: String, httpStatus: Int) {
        self.code = code
        self.httpStatus = httpStatus
    }

    public var description: String { code }

    public var isXiangqiEngineUnavailable: Bool { code == "game_xiangqi_engine_unavailable" }
    public var isLinkExpired: Bool { code == "game_web_link_expired" || code == "game_web_link_invalid" }
    public var isGameInactive: Bool { code == "game_not_active" }
    public var isStillActive: Bool { code == "game_still_active" }
    public var isRoleMismatch: Bool { code == "game_drawer_only" || code == "game_guesser_only" }
    public var isInvalidArguments: Bool { code == "invalid_game_arguments" || code == "game_illegal_move" }
}
