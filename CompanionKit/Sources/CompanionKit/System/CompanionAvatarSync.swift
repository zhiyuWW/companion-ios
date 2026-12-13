import Foundation

/// 伙伴真实头像的地址解析与缓存键（M44 A3，纯逻辑）。
///
/// 对齐上游 core/network/CompanionAvatarSyncer.kt:26-31/54-120 的语义：服务端 `/avatar` 与
/// `avatar_url` 可能是绝对地址或相对路径；无头像 / 解析失败时回退首字母占位，不伪造远端头像。
/// 网络下载与 Keychain 鉴权在 App 层（复用既有 AuthedImageLoader）。
public enum CompanionAvatarSync {
    /// 上游 `SYNCED_AVATAR_FILENAME`（CompanionAvatarSyncer.kt:49-52）的 iOS 落盘名。
    public static let cacheFileName = "synced_companion_avatar.png"
    /// 无远端头像时的占位文案（如实标注，不冒充真实头像）。
    public static let placeholderNote = "未同步到伙伴头像"

    /// raw 是否为 http(s) 绝对地址（`data:image/...` 由调用方本地解码或直接兜底）。
    public static func isRemoteAvatarURL(_ raw: String) -> Bool {
        loadableRemoteURL(raw) != nil
    }

    /// 服务端给的头像地址 → 绝对 http(s) 地址；空串 / data: / 非法地址 → nil（回退占位）。
    public static func resolveAvatarURL(baseURLString: String?, raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = loadableRemoteURL(trimmed) { return absolute }
        guard !trimmed.hasPrefix("data:"), let base = normalizedBaseURL(baseURLString) else { return nil }
        if trimmed.hasPrefix("/") {
            return loadableRemoteURL(base.absoluteString + trimmed)
        }
        return loadableRemoteURL(trimmed, relativeTo: base)
    }

    /// 服务端隔离的缓存键：解析后的绝对地址原样；无头像或非 http(s) → 空串（不缓存）。
    public static func cacheKey(baseURLString: String?, raw: String) -> String {
        resolveAvatarURL(baseURLString: baseURLString, raw: raw)?.absoluteString ?? ""
    }

    /// 无远端头像 / 加载失败时的首字母：CJK 取首字符；拉丁取前两个单词首字母大写；空名给「伴」。
    public static func fallbackInitials(displayName: String?) -> String {
        let name = (displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "伴" }
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
        let isLatin = words.allSatisfy { word in
            guard let scalar = word.unicodeScalars.first else { return false }
            return scalar.value < 0x2E80
        }
        if isLatin, words.count >= 2 {
            let result = String(words.prefix(2).compactMap(\.first)).uppercased()
            if !result.isEmpty { return result }
        }
        return String(name.prefix(1)).uppercased()
    }

    private static func loadableRemoteURL(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else { return nil }
        return url
    }

    private static func normalizedBaseURL(_ raw: String?) -> URL? {
        var trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return loadableRemoteURL(trimmed)
    }
}

/// 按服务器隔离的 `/avatar` 404 负缓存（上游 CompanionAvatarSyncer.kt:38-47 `resetAvatarProbeCache`）。
/// 只记「这台服务器没有 /avatar」，避免无头像服务器被反复探测；线程安全、与时钟无关。
public final class CompanionAvatarProbeCache: @unchecked Sendable {
    private let lock = NSLock()
    private var missingServers: Set<String> = []

    public init() {}

    /// 是否还应探测该服务器的 `/avatar`（从未 404 过 → true；无 baseURL → false）。
    public func shouldProbe(baseURLString: String?) -> Bool {
        guard let key = Self.serverKey(baseURLString) else { return false }
        lock.lock()
        defer { lock.unlock() }
        return !missingServers.contains(key)
    }

    /// 记录该服务器 `/avatar` 返回 404（后续不再探测，直到 reset）。
    public func markMissing(baseURLString: String?) {
        guard let key = Self.serverKey(baseURLString) else { return }
        lock.lock()
        defer { lock.unlock() }
        missingServers.insert(key)
    }

    /// 清空负缓存：不传 = 全部；传 = 只清该服务器（重新配对 / 切服务器后调用）。
    public func reset(baseURLString: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let key = Self.serverKey(baseURLString) {
            missingServers.remove(key)
        } else {
            missingServers.removeAll()
        }
    }

    public func missingServerCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return missingServers.count
    }

    private static func serverKey(_ raw: String?) -> String? {
        var trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return scheme + "://" + host.lowercased() + ":" + String(port)
    }
}
