import Foundation

/// 鉴权协调错误。上层（连接状态机）据此回锁屏/配对页（AUTH_EXPIRED），不进入死循环。
public enum AuthCoordinatorError: Error, Equatable, Sendable {
    /// 没有 refresh token（未配对 / 已被清空）。
    case notPaired
    /// 刷新端点失败（错误信封、传输失败、刷新返回空令牌等）：令牌已清空，上层回锁屏。
    case refreshFailed(message: String?)
    /// 服务端没有刷新能力（/auth/refresh 404/405）：**令牌保留**，由上层决定重新配对（04-protocol §2.2）。
    ///
    /// ⚠ M39 起不再抛出：403/404/405/410 统一走 `authExpired` 终态；保留该 case 只为不破坏既有 switch。
    case refreshUnsupported
    /// 刷新后重试仍然 401。
    case unauthorized
    /// 终态（AUTH_EXPIRED，**不可重试**）：/auth/refresh 返回 403/404/405/410。
    /// 403（或刷新端点自身 401）= 配对凭证被撤销；404/405/410 = 旧网关/端点缺失，会话无法续签。
    case authExpired(reason: AuthExpiryReason, message: String)
}

/// 鉴权终态原因 + 中文可读文案（上游 `AuthRepositoryImpl.kt:539-575`）。
public enum AuthExpiryReason: String, Equatable, Sendable {
    /// 配对凭证已失效或已被电脑端撤销（403，或刷新端点自身 401）。
    case credentialsRevoked
    /// 电脑端网关不提供 /auth/refresh（404/405/410），会话无法续签。
    case refreshEndpointMissing

    /// 面向用户的中文引导文案（逐字可读，不含英文错误码）。
    public var userMessage: String {
        switch self {
        case .credentialsRevoked:
            return "配对凭证已失效或已被电脑端撤销，请重新扫码配对"
        case .refreshEndpointMissing:
            return "配对凭证已失效或电脑端网关版本不匹配，请重新扫码配对"
        }
    }

    /// AUTH_EXPIRED 终态：上层应回锁屏/配对页，**不得**自动重试。
    public var isTerminal: Bool { true }
}

public extension AuthCoordinatorError {
    /// 是否为 AUTH_EXPIRED 终态（403/404/405/410）：不可重试，直接引导重新配对。
    var isTerminal: Bool {
        if case .authExpired = self { return true }
        return false
    }
}

/// 令牌刷新协调器：**单飞互斥**（并发 N 个 401 只触发 1 次刷新）。
///
/// ⚠ 7.5.7 实况：`/pair` 不返回 refresh_token，也没有 `/auth/refresh`（docs/12 §4）→
/// `refreshIfNeeded()` 因无 refresh token 抛 `.notPaired` 并清空令牌，上层据此回配对页
/// ——**会话到期只能重新配对**。刷新分支本身是 V2 预留，7.5.7 永不成功。
///
/// 选 actor：令牌、in-flight Task 都是可变状态，actor 天然串行化「判断 → 置 Task」
/// 这段临界区；后到者直接 `await` 同一个 Task（等价 Android `Mutex` + 共享结果）。
/// 二次判定：401 重试前比较 access token 是否已变化——若别的调用方刚刷新过就不重复刷新。
/// 时间注入 `now`（预刷新阈值 300s），测试不 sleep、不依赖真实时钟。
public actor AuthCoordinator {
    /// 预刷新阈值：`session_expires_at` 前 300s 触发（04-protocol §2.2）。
    public static let refreshSkew: TimeInterval = 300

    private let store: any TokenStore
    private let performRefresh: @Sendable (String) async throws -> AuthSessionData
    private let now: @Sendable () -> Date
    private var inFlight: Task<AuthSessionData, Error>?

    public init(
        store: any TokenStore,
        refresh: @escaping @Sendable (String) async throws -> AuthSessionData,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.performRefresh = refresh
        self.now = now
    }

    /// 配对成功后写入会话（access + refresh + 过期时间）。
    public func adopt(_ session: AuthSessionData) async {
        var tokens = await store.read()
        if let token = session.sessionToken { tokens.accessToken = token }
        if let token = session.refreshToken { tokens.refreshToken = token }
        if let expiry = session.sessionExpiresAt { tokens.accessExpiresAt = expiry }
        if let expiry = session.refreshExpiresAt { tokens.refreshExpiresAt = expiry }
        await store.save(tokens)
    }

    public func currentTokens() async -> AuthTokens {
        await store.read()
    }

    /// 清空令牌并取消进行中的刷新（登出 / AUTH_EXPIRED）。
    public func clear() async {
        inFlight?.cancel()
        inFlight = nil
        await store.clear()
    }

    /// 预刷新判定：有 access 过期时间且已进入 300s 窗口。
    public func shouldRefresh() async -> Bool {
        let tokens = await store.read()
        guard let expiry = tokens.accessExpiresAt else { return false }
        return now().timeIntervalSince1970 >= expiry - Self.refreshSkew
    }

    /// 单飞刷新：并发调用共享同一个 in-flight Task；失败清空令牌并抛 `AuthCoordinatorError`。
    @discardableResult
    public func refreshIfNeeded() async throws -> AuthSessionData {
        if let task = inFlight {
            return try await task.value
        }
        let tokens = await store.read()
        // store.read() 是 await 点，期间可能已有别人置了 in-flight Task，必须重查。
        if let task = inFlight {
            return try await task.value
        }
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            await store.clear()
            throw AuthCoordinatorError.notPaired
        }
        // 令牌回写必须发生在 Task body 内：等待者 await task.value 返回时新令牌已落库，
        // 否则等待者会拿旧 access 重试 → 二次 401 → 误清令牌。
        let task = Task<AuthSessionData, Error> { [store, performRefresh] in
            do {
                let session = try await performRefresh(refreshToken)
                var updated = await store.read()
                if let token = session.sessionToken { updated.accessToken = token }
                if let token = session.refreshToken { updated.refreshToken = token }
                if let expiry = session.sessionExpiresAt { updated.accessExpiresAt = expiry }
                if let expiry = session.refreshExpiresAt { updated.refreshExpiresAt = expiry }
                await store.save(updated)
                return session
            } catch let error as GatewayError {
                if let reason = Self.expiryReason(for: error) {
                    if reason == .credentialsRevoked {
                        await store.clear()
                    }
                    // 404/405/410 保留令牌：旧网关无 /auth/refresh，会话本身仍可能有效至过期（04 §2.2）。
                    throw AuthCoordinatorError.authExpired(reason: reason, message: reason.userMessage)
                }
                await store.clear()
                throw AuthCoordinatorError.refreshFailed(message: Self.describe(error))
            } catch {
                await store.clear()
                throw AuthCoordinatorError.refreshFailed(message: Self.describe(error))
            }
        }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    /// 业务层入口：执行一次操作；401 → 单飞刷新 → 重试一次。
    /// 刷新失败或重试仍 401 → 清空令牌并抛 `AuthCoordinatorError`（上层回锁屏/配对页）。
    public func withAutoAuthRetry<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        let tokenBefore = (await store.read()).accessToken
        do {
            return try await operation()
        } catch let error as GatewayError where error.httpStatus == 401 {
            let tokenNow = (await store.read()).accessToken
            if tokenNow == tokenBefore {
                try await refreshIfNeeded()
            }
            do {
                return try await operation()
            } catch let retryError as GatewayError where retryError.httpStatus == 401 {
                await store.clear()
                throw AuthCoordinatorError.unauthorized
            }
        }
    }

    /// /auth/refresh 错误 → AUTH_EXPIRED 终态原因（上游 `AuthRepositoryImpl.kt:539-575`）：
    /// 401/403 = 凭证撤销；404/405/410 = 端点缺失/版本不匹配；其余返回 nil（走 refreshFailed 可重试分类）。
    static func expiryReason(for error: GatewayError) -> AuthExpiryReason? {
        switch error {
        case .httpStatus(let code, _):
            if code == 401 || code == 403 { return .credentialsRevoked }
            if code == 404 || code == 405 || code == 410 { return .refreshEndpointMissing }
            return nil
        case .endpointUnavailable(let status):
            if status == 404 || status == 405 || status == 410 { return .refreshEndpointMissing }
            return nil
        default:
            return nil
        }
    }

    private static func describe(_ error: Error) -> String {
        if let authError = error as? AuthCoordinatorError {
            switch authError {
            case .notPaired: return "notPaired"
            case .refreshFailed(let message): return message ?? "refreshFailed"
            case .refreshUnsupported: return "refreshUnsupported"
            case .unauthorized: return "unauthorized"
            case .authExpired(let reason, _): return "authExpired(\(reason.rawValue))"
            }
        }
        if let gatewayError = error as? GatewayError {
            switch gatewayError {
            case .transport(let kind): return "transport(\(kind.rawValue))"
            case .httpStatus(let code, let message): return "http(\(code)):\(message ?? "")"
            case .httpFailure(let status, let failure): return "httpFailure(\(status)):\(failure.code ?? "nil")"
            case .envelope(let failure): return "envelope(\(failure.code ?? "nil"))"
            case .uncertain(let failure): return "uncertain(\(failure.code ?? "nil"))"
            case .decoding(let failure): return "decoding(\(failure.type))"
            case .endpointUnavailable(let status): return "endpointUnavailable(\(status))"
            case .configurationMismatch(let path): return "configurationMismatch(\(path))"
            }
        }
        return String(describing: type(of: error))
    }
}
