import Foundation

/// 一起看媒体源输入解析（纯逻辑，Foundation-only / R4）。
///
/// 对齐 AstrBot「我会陪你刷视频」（`astrbot_plugin_video_watch/video_watch/url_parser.py`）
/// 与「我会永远陪着你」（`together/media.py`）的 B 站识别规则：
/// - 支持 B 站完整链接（`bilibili.com` / 子域）、短链（`b23.tv` / `bili2233.cn`）；
/// - 支持从整段分享文案（如 `【标题】 https://b23.tv/xxxxx`）中自动提取链接并剥离尾部标点；
/// - 支持裸 BV 号（`BV1xxxxxxxxx`）与裸 av 号（`av12345`），归一化为标准 B 站视频地址；
/// - 其余合法 http(s) 地址作为直链播放（MP4 / HLS）。
public enum WatchMediaSourceInput: Equatable, Sendable {
    /// 需要经 Together 房间 `resolve_media` 交由服务端解析并代理的视频页面地址。
    case bilibili(canonicalURL: String)
    /// 可由本机 AVPlayer 直接加载的 http(s) 媒体直链（MP4 / HLS）。
    case directStream(url: URL)
    /// 无法识别的输入，附带可读中文提示。
    case invalid(reason: String)

    /// 允许通过房间 `resolve_media` 解析的 B 站与抖音域名后缀（由 CEP `video_watch.media` / 宿主默认解析）。
    public static let bilibiliHostSuffixes: [String] = ["bilibili.com", "b23.tv", "bili2233.cn", "douyin.com", "iesdouyin.com"]

    private static let trailingTrimSet = CharacterSet(charactersIn: ".,;:!?)]}>\"'\\，。！？；：】）》”’")

    /// 解析用户输入（直链、B 站 URL、分享口令文案、裸 BV/av 号）。
    public static func classify(_ raw: String) -> WatchMediaSourceInput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(reason: "请输入 B 站链接 / BV 号，或 MP4 / HLS 直链。")
        }

        // 1. 优先从整段文本中提取 B 站 URL（兼容 B 站 App 分享文案）
        if let biliURL = extractBilibiliURL(from: trimmed) {
            return .bilibili(canonicalURL: biliURL)
        }

        // 2. 匹配裸 BV 号或 av 号（对齐 video_watch/url_parser.py:35-39）
        if let bvid = extractBareBVID(from: trimmed) {
            return .bilibili(canonicalURL: "https://www.bilibili.com/video/\(bvid)")
        }
        if let avid = extractBareAVID(from: trimmed) {
            return .bilibili(canonicalURL: "https://www.bilibili.com/video/av\(avid)")
        }

        // 3. 普通 http(s) 直链（MP4 / HLS）
        if let direct = extractAnyHTTPURL(from: trimmed) {
            if isBilibiliHost(direct.host) {
                return .bilibili(canonicalURL: direct.absoluteString)
            }
            return .directStream(url: direct)
        }

        return .invalid(reason: "未识别到有效链接：请粘贴 B 站链接 / 分享文案 / BV 号，或 http(s) 媒体直链。")
    }

    /// 把服务端 `media_ready` 下发的 `url` / `audio_url`（如 `/media/{token}`）解析为同源完整 URL。
    ///
    /// - Parameters:
    ///   - raw: 服务端下发的路径或绝对地址。
    ///   - roomURL: 当前房间的完整 URL（取其 origin 作为相对路径基准）。
    /// - Returns: 合法 http(s) URL；非法或协议相对路径返回 nil。
    public static func resolveRoomMediaURL(_ raw: String, roomURL: String?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return nil }
        if let absolute = URL(string: trimmed),
           let scheme = absolute.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           let host = absolute.host, !host.isEmpty {
            return absolute
        }
        guard trimmed.hasPrefix("/"),
              let roomStr = roomURL,
              let room = URL(string: roomStr),
              let scheme = room.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = room.host, !host.isEmpty else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = room.port
        guard let originURL = components.url else { return nil }
        return URL(string: trimmed, relativeTo: originURL)?.absoluteURL
    }

    /// 校验主机名是否命中 B 站白名单域名。
    public static func isBilibiliHost(_ host: String?) -> Bool {
        guard let raw = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return false }
        let normalized = raw.hasSuffix(".") ? String(raw.dropLast()) : raw
        return bilibiliHostSuffixes.contains { suffix in
            normalized == suffix || normalized.hasSuffix(".\(suffix)")
        }
    }

    // MARK: - 内部提取器

    private static func extractBilibiliURL(from text: String) -> String? {
        let withScheme = #"https?://(?:(?:[a-zA-Z0-9-]+\.)?(?:bilibili\.com|douyin\.com|iesdouyin\.com)|b23\.tv|bili2233\.cn)/[^\s<>"'`\\\u3000\u3002\uff0c\uff01\uff1f\uff1b\uff1a\u3010\u3011\uff08\uff09\u300a\u300b\u201c\u201d\u2018\u2019]+"#
        if let range = text.range(of: withScheme, options: [.regularExpression, .caseInsensitive]) {
            var candidate = String(text[range])
            while let last = candidate.unicodeScalars.last, trailingTrimSet.contains(last) {
                candidate.removeLast()
            }
            if let url = URL(string: candidate), isBilibiliHost(url.host) {
                return url.absoluteString
            }
        }
        // 兼容无协议头的分享短链，例如 "【标题】b23.tv/xxxxxx" 或 "v.douyin.com/xxxx/"
        let bareDomain = #"(?<![A-Za-z0-9:/._-])((?:(?:www\.|m\.)?bilibili\.com|b23\.tv|bili2233\.cn|(?:v\.|jx\.|www\.)?douyin\.com|iesdouyin\.com)/[^\s<>"'`\\\u3000\u3002\uff0c\uff01\uff1f\uff1b\uff1a\u3010\u3011\uff08\uff09\u300a\u300b\u201c\u201d\u2018\u2019]+)"#
        guard let range = text.range(of: bareDomain, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        var candidate = "https://" + String(text[range])
        while let last = candidate.unicodeScalars.last, trailingTrimSet.contains(last) {
            candidate.removeLast()
        }
        guard let url = URL(string: candidate), isBilibiliHost(url.host) else { return nil }
        return url.absoluteString
    }

    private static func extractBareBVID(from text: String) -> String? {
        let pattern = #"(?<![A-Za-z0-9/._-])(BV[0-9A-Za-z]{10})(?![A-Za-z0-9])"#
        guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let matched = String(text[range])
        guard matched.count == 12 else { return nil }
        return "BV" + matched.dropFirst(2)
    }

    private static func extractBareAVID(from text: String) -> String? {
        let pattern = #"(?<![A-Za-z0-9/._-])av([1-9][0-9]{2,11})(?![A-Za-z0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges >= 2,
              let idRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[idRange])
    }

    private static func extractAnyHTTPURL(from text: String) -> URL? {
        guard !text.contains(where: { $0.isWhitespace }) else { return nil }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}
