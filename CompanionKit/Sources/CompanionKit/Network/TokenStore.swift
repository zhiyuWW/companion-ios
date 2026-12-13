import Foundation

/// 网关令牌快照（access + refresh + 过期时间）。只允许驻留内存或 Keychain，禁止日志/UserDefaults（R7）。
public struct AuthTokens: Equatable, Sendable {
    public var accessToken: String?
    public var refreshToken: String?
    public var accessExpiresAt: Double?
    public var refreshExpiresAt: Double?

    public init(
        accessToken: String? = nil,
        refreshToken: String? = nil,
        accessExpiresAt: Double? = nil,
        refreshExpiresAt: Double? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accessExpiresAt = accessExpiresAt
        self.refreshExpiresAt = refreshExpiresAt
    }

    public var isEmpty: Bool {
        (accessToken ?? "").isEmpty && (refreshToken ?? "").isEmpty
    }
}

/// 令牌存取协议。P1 只提供内存实现；**Keychain 落点在 App 层（R7），P2 再做**。
///
/// 为什么不把 Keychain 写进 CompanionKit：`Security` 是平台框架，进了包会让
/// `swift test` 依赖 macOS host 的钥匙串语义，且违反 R4/R7 的「平台能力留 App 层」分工。
/// `AuthCoordinator` 只依赖本协议，P2 注入 Keychain 实现即可，网络层无需改动。
public protocol TokenStore: Sendable {
    /// 读取当前令牌快照（未配对返回空快照，不返回 nil）。
    func read() async -> AuthTokens
    /// 覆盖写入（配对成功 / 刷新成功时调用）。
    func save(_ tokens: AuthTokens) async
    /// 清空全部令牌（刷新失败 / 登出 / AUTH_EXPIRED）。
    func clear() async
}

/// 内存实现：P1 与测试使用；actor 保证并发读写串行。
public actor InMemoryTokenStore: TokenStore {
    private var tokens: AuthTokens

    public init(_ tokens: AuthTokens = AuthTokens()) {
        self.tokens = tokens
    }

    public func read() async -> AuthTokens { tokens }
    public func save(_ tokens: AuthTokens) async { self.tokens = tokens }
    public func clear() async { tokens = AuthTokens() }
}
