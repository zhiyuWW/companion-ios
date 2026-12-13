import Foundation
import Security
import CompanionKit

/// Keychain 令牌库：CompanionKit.TokenStore 的系统实现（R7：令牌只进 Keychain）。
///
/// - 单条 kSecClassGenericPassword；kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly，
///   不随 iCloud 备份迁移，设备首次解锁后可读写。
/// - 值 = AuthTokens 的 JSON 编码；任何失败都不写日志、不打印令牌内容（R7）。
/// - 声明为 actor：TokenStore 的 3 个方法都是 async，读写天然串行，避免 add/update 竞争。
public actor KeychainTokenStore: TokenStore {
    /// 写进 Keychain 的载荷。AuthTokens 不是 Codable，故单独定义编解码结构。
    private struct StoredTokens: Codable {
        var accessToken: String?
        var refreshToken: String?
        var accessExpiresAt: Double?
        var refreshExpiresAt: Double?

        init(_ tokens: AuthTokens) {
            accessToken = tokens.accessToken
            refreshToken = tokens.refreshToken
            accessExpiresAt = tokens.accessExpiresAt
            refreshExpiresAt = tokens.refreshExpiresAt
        }

        var tokens: AuthTokens {
            AuthTokens(
                accessToken: accessToken,
                refreshToken: refreshToken,
                accessExpiresAt: accessExpiresAt,
                refreshExpiresAt: refreshExpiresAt
            )
        }
    }

    /// Keychain 错误：只带 OSStatus，不携带任何密文。
    public enum KeychainError: Error, Equatable {
        case unhandled(OSStatus)
    }

    private static let account = "gateway-tokens"
    private static let mapStandaloneTokenAccount = "map-standalone-token"
    private let service: String
    private let accessGroup: String?

    public init(service: String = "com.companion.space.CompanionApp.tokens", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    // MARK: - TokenStore

    public func read() async -> AuthTokens {
        guard let data = try? loadData() else { return AuthTokens() }
        guard let stored = try? JSONDecoder().decode(StoredTokens.self, from: data) else { return AuthTokens() }
        return stored.tokens
    }

    public func save(_ tokens: AuthTokens) async {
        guard let data = try? JSONEncoder().encode(StoredTokens(tokens)) else { return }
        try? writeData(data)
    }

    public func clear() async {
        _ = SecItemDelete(baseQuery() as CFDictionary)
    }

    // MARK: - 独立「陪伴地图」令牌（R7：令牌只进 Keychain）

    public func readMapStandaloneToken() async -> String? {
        var query = baseQuery(account: Self.mapStandaloneTokenAccount)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    public func saveMapStandaloneToken(_ raw: String?) async {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let query = baseQuery(account: Self.mapStandaloneTokenAccount)
        if trimmed.isEmpty {
            _ = SecItemDelete(query as CFDictionary)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    // MARK: - Security 框架封装

    private func baseQuery(account: String = KeychainTokenStore.account) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func loadData() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            return item as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.unhandled(status)
        }
    }

    private func writeData(_ data: Data) throws {
        let query = baseQuery()
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            addQuery[kSecAttrSynchronizable as String] = false
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unhandled(addStatus)
            }
        default:
            // 写失败保留旧密文（docs/04 §2.2）：不删除、不降级到 UserDefaults。
            throw KeychainError.unhandled(updateStatus)
        }
    }
}
