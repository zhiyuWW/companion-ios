import Foundation

/// 双认证请求头：Authorization: Bearer <t> 且 X-Companion-Mobile-Token: <t>（同一个值）。
///
/// 纯函数：token 由调用方传入，本类型不落盘、不打日志（R7：令牌只进 Keychain）。
public struct AuthHeaders: Equatable, Sendable {
    public static let authorizationField = "Authorization"
    public static let mobileTokenField = "X-Companion-Mobile-Token"
    public static let scheme = "Bearer"

    public let token: String

    public init(token: String) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 有效令牌才会生成请求头；空串/纯空白返回 false，调用方应进入 UNPAIRED。
    public var isValid: Bool { !token.isEmpty }

    public var authorizationValue: String { Self.scheme + " " + token }

    public var dictionary: [String: String] {
        guard isValid else { return [:] }
        return [
            Self.authorizationField: authorizationValue,
            Self.mobileTokenField: token,
        ]
    }

    /// 注入到 URLRequest；令牌为空时不做任何事（不能发空鉴权头）。
    public func apply(to request: inout URLRequest) {
        for (field, value) in dictionary {
            request.setValue(value, forHTTPHeaderField: field)
        }
    }
}
