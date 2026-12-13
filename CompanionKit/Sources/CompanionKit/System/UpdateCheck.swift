import Foundation

/// GitHub Releases 响应的一行。
///
/// 显式 `CodingKeys` 对齐 snake_case（R6）：未知字段忽略、可选字段 `decodeIfPresent`，
/// `draft`/`prerelease` 缺失时按 false 处理（与 GitHub 语义一致：缺省即非草稿/非预发布）。
public struct GitHubRelease: Decodable, Equatable, Sendable {
    public let tagName: String
    public let htmlURL: String
    public let draft: Bool
    public let prerelease: Bool
    public let name: String?
    public let publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case draft
        case prerelease
        case name
        case publishedAt = "published_at"
    }

    public init(
        tagName: String,
        htmlURL: String,
        draft: Bool = false,
        prerelease: Bool = false,
        name: String? = nil,
        publishedAt: String? = nil
    ) {
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.name = name
        self.publishedAt = publishedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        htmlURL = try container.decode(String.self, forKey: .htmlURL)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        name = try container.decodeIfPresent(String.self, forKey: .name)
        publishedAt = try container.decodeIfPresent(String.self, forKey: .publishedAt)
    }
}

/// 语义化版本（只比较数字段）。
///
/// 允许 `v` 前缀、1–3 段数字（`1.2` 等价 `1.2.0`）；`-beta`/`+build` 后缀不参与比较
/// （是否预发布由 GitHub 响应的 `prerelease` 字段决定）。非法输入返回 nil。
public struct SemanticVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    public let components: [Int]

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        let numericPrefix = text.prefix { $0.isNumber || $0 == "." }
        guard !numericPrefix.isEmpty else { return nil }
        let parts = numericPrefix.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 1, parts.count <= 3 else { return nil }
        var parsed: [Int] = []
        for part in parts {
            guard !part.isEmpty, let value = Int(part), value >= 0 else { return nil }
            parsed.append(value)
        }
        while parsed.count < 3 {
            parsed.append(0)
        }
        components = parsed
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    public var description: String {
        components.map(String.init).joined(separator: ".")
    }
}

/// 更新源坐标。本仓库尚未发布（零 commit、无远端），因此显式 `.unconfigured`：
/// 不指向 Android 的 APK 仓库，也不发任何网络请求；发布后再填 owner/repository。
public struct AppUpdateSource: Equatable, Sendable {
    public let owner: String?
    public let repository: String?

    public static let unconfigured = AppUpdateSource(owner: nil, repository: nil)

    public init(owner: String?, repository: String?) {
        self.owner = owner
        self.repository = repository
    }

    public var isConfigured: Bool {
        guard let owner, let repository else { return false }
        return !owner.isEmpty && !repository.isEmpty
    }

    /// GitHub Releases 列表端点（仅在已配置时构造；本仓库当前恒为 nil，不发起请求）。
    public func releasesListURL(perPage: Int = 5) -> URL? {
        guard isConfigured, let owner, let repository else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(owner)/\(repository)/releases"
        components.queryItems = [URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100)))]
        return components.url
    }
}

/// 更新检查结果（纯值，UI 直接映射文案）。
public enum UpdateCheckResult: Equatable, Sendable {
    case notConfigured
    case invalidCurrentVersion
    case upToDate(current: String)
    case updateAvailable(current: String, latest: String, tag: String, releaseURL: String)
}

/// 更新检查纯逻辑：GitHub Releases 响应解码 + 语义化版本比较 + 远端更新判定。
///
/// 上游出处：Android `core/network/AppUpdateChecker.kt:35-37`（GitHub Releases API，非陪伴网关），
/// 这里只保留「查版本 + 跳转」降级形态（应用内下载安装禁止，见 docs/02 §1.1）。
public enum AppUpdateChecker {
    public static func decodeReleases(from data: Data) throws -> [GitHubRelease] {
        try JSONDecoder().decode([GitHubRelease].self, from: data)
    }

    public static func evaluate(
        currentVersion: String,
        releases: [GitHubRelease],
        source: AppUpdateSource
    ) -> UpdateCheckResult {
        guard source.isConfigured else { return .notConfigured }
        guard let current = SemanticVersion(currentVersion) else { return .invalidCurrentVersion }

        let candidates: [(release: GitHubRelease, version: SemanticVersion)] = releases.compactMap { release in
            guard !release.draft, !release.prerelease else { return nil }
            guard let version = SemanticVersion(release.tagName) else { return nil }
            return (release, version)
        }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.version != rhs.version { return lhs.version > rhs.version }
            return lhs.release.tagName < rhs.release.tagName
        }
        guard let best = sorted.first else { return .upToDate(current: current.description) }
        if best.version > current {
            return .updateAvailable(
                current: current.description,
                latest: best.version.description,
                tag: best.release.tagName,
                releaseURL: best.release.htmlURL
            )
        }
        return .upToDate(current: current.description)
    }
}
