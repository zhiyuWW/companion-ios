import Foundation

// M12b 原生子面板 / 明信片 / 快捷聊天的纯逻辑层。契约取证：
// Android CompanionAndroidBridge.kt（decodePostcardDataUrl :42-67、resolveSubViewTarget :77-85、
// normalizeViewName :87-93、parseQuickChatContext :126-148、sanitizeFileTitle :186-193、
// saveOrSharePostcard :317-348、savePostcardPng :350-353、openNative* :355-369、openQuickChat :379-383）。

/// openNativeSubView 的白名单目标（Android resolveSubViewTarget，CompanionAndroidBridge.kt:77-85）。
public enum MapSubViewTarget: String, Sendable, CaseIterable, Identifiable {
    /// privacy / places / location_privacy / privacy_places。
    case privacyPlaces
    /// indoor / indoor_stage / indoor_3d / room / floorplan / 3d / voxel / cobuild。
    case indoorStage
    /// radar / nearby / nearby_radar / local_radar。
    case localRadar
    /// trail / footprint / today_trail / timeline。
    case todayTrail

    public var id: String { rawValue }

    /// 原始 target → 面板；空白或无法识别返回 nil（Android 直接 return，不打开任何面板）。
    public static func resolve(_ raw: String?) -> MapSubViewTarget? {
        let normalized = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "privacy", "places", "location_privacy", "privacy_places":
            return .privacyPlaces
        case "indoor", "indoor_stage", "indoor_3d", "room", "floorplan", "3d", "voxel", "cobuild":
            return .indoorStage
        case "radar", "nearby", "nearby_radar", "local_radar":
            return .localRadar
        case "trail", "footprint", "today_trail", "timeline":
            return .todayTrail
        default:
            return nil
        }
    }
}

/// 网页视图名归一化（Android normalizeViewName，CompanionAndroidBridge.kt:87-93）。
/// 顶部三段切换与 onViewChanged 同步都用它（MapStageScreen.kt:237, 329-343）。
public enum MapViewName: String, Sendable, CaseIterable {
    case map
    case scene
    case indoor

    public static func normalize(_ raw: String?) -> MapViewName? {
        let normalized = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "map", "globe", "earth", "dual_city", "world":
            return .map
        case "scene", "vn", "stage", "moment_scene":
            return .scene
        case "indoor", "room", "floorplan", "indoor_stage", "indoor_3d", "3d", "voxel", "cobuild", "diorama":
            return .indoor
        default:
            return nil
        }
    }
}

/// 明信片 data URL 解码结果（Android DecodedPostcard，CompanionAndroidBridge.kt:34-38）。
public struct MapPostcardPayload: Equatable, Sendable {
    /// 原始 mime（如 image/png）。
    public let mimeType: String
    /// 落盘扩展名：jpeg/jpg→jpg、webp→webp、其余→png（CompanionAndroidBridge.kt:52-57）。
    public let fileExtension: String
    /// 图片字节。
    public let bytes: Data

    /// base64 载荷上限 12,000,000 字符（~9MB 图片），Android 同值（CompanionAndroidBridge.kt:59）。
    public static let maxBase64Length = 12_000_000

    /// 解码 `data:image/*;base64,...`；格式不合格返回 nil（Android decodePostcardDataUrl 逐条对齐）。
    public static func decode(dataURL: String?) -> MapPostcardPayload? {
        let raw = (dataURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.lowercased().hasPrefix("data:image/") else { return nil }
        guard let comma = raw.firstIndex(of: ",") else { return nil }
        let headerStart = raw.index(raw.startIndex, offsetBy: "data:".count)
        guard comma > headerStart, comma < raw.index(before: raw.endIndex) else { return nil }
        let header = raw[headerStart..<comma].lowercased()
        guard header.contains(";base64") else { return nil }
        let rawMime = header.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
        let mimeType = rawMime.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMime = mimeType.isEmpty ? "image/png" : mimeType
        let fileExtension: String
        switch resolvedMime {
        case "image/jpeg", "image/jpg": fileExtension = "jpg"
        case "image/webp": fileExtension = "webp"
        default: fileExtension = "png"
        }
        let payload = String(raw[raw.index(after: comma)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload.count <= maxBase64Length else { return nil }
        guard let bytes = Data(base64Encoded: payload, options: .ignoreUnknownCharacters), !bytes.isEmpty else {
            return nil
        }
        return MapPostcardPayload(mimeType: resolvedMime, fileExtension: fileExtension, bytes: bytes)
    }

    /// 文件名清洗（Android sanitizeFileTitle，CompanionAndroidBridge.kt:186-193）：
    /// 连续非法字符 `\ / : * ? " < > | \r \n` 合并为 `_`，截到 40 字符，去首尾 `_`/空格，空则兜底。
    public static func sanitizedFileTitle(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallbackTitle }
        let forbiddenScalars = CharacterSet(charactersIn: "\\/:*?\"<>|\r\n")
        var replaced = ""
        var pendingSeparator = false
        for character in trimmed {
            // 用 Unicode scalar 判定：Swift 里 "\r\n" 是单个 Character（CRLF 字素簇），
            // 按 Character 比对会漏掉换行，故逐个 scalar 检查。
            if character.unicodeScalars.contains(where: { forbiddenScalars.contains($0) }) {
                pendingSeparator = true
                continue
            }
            if pendingSeparator {
                replaced.append("_")
                pendingSeparator = false
            }
            replaced.append(character)
        }
        let limited = String(replaced.prefix(40))
        let cleaned = limited.trimmingCharacters(in: CharacterSet(charactersIn: "_ "))
        return cleaned.isEmpty ? fallbackTitle : cleaned
    }

    /// 落盘文件名：`${safeTitle}_${timestampMillis}.${ext}`（Android :325）。
    public static func fileName(title: String?, fileExtension: String, timestampMillis: Int64) -> String {
        sanitizedFileTitle(title) + "_" + String(timestampMillis) + "." + fileExtension
    }

    /// 兜底文件名（Android :191）。
    public static let fallbackTitle = "companion_postcard"
}

/// 地图快捷聊天上下文（Android QuickChatContext + parseQuickChatContext，CompanionAndroidBridge.kt:112-164）。
public struct MapQuickChatContext: Equatable, Sendable {
    /// place_name / landmark_name / name / title，截 64。
    public var placeName: String
    /// landmark_id / place_id / id，截 64。
    public var landmarkID: String
    /// kind / source / type，空则 landmark，截 32。
    public var kind: String
    /// prompt / message / text / hint / summary，截 200。
    public var promptHint: String
    /// sync_to_qq / push_to_qq / syncToQq，默认 false。
    public var syncToQQ: Bool
    /// 原始 JSON 前 1024 字符（Android rawJson）。
    public var rawJSON: String

    public init(
        placeName: String = "",
        landmarkID: String = "",
        kind: String = "landmark",
        promptHint: String = "",
        syncToQQ: Bool = false,
        rawJSON: String = ""
    ) {
        self.placeName = placeName
        self.landmarkID = landmarkID
        self.kind = kind
        self.promptHint = promptHint
        self.syncToQQ = syncToQQ
        self.rawJSON = rawJSON
    }

    /// 解析网页传入的 contextJson；非 JSON 时与 Android 一样回退为 promptHint=原文前 160 字符。
    public static func parse(_ contextJSON: String?) -> MapQuickChatContext {
        let raw = (contextJSON ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return MapQuickChatContext() }
        let rawTail = String(raw.prefix(1024))
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else {
            return MapQuickChatContext(promptHint: String(raw.prefix(160)), rawJSON: rawTail)
        }

        func firstString(_ keys: [String]) -> String {
            for key in keys {
                guard let value = root[key], let text = primitiveString(value) else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            return ""
        }

        let kind = firstString(["kind", "source", "type"])
        var syncToQQ = false
        for key in ["sync_to_qq", "push_to_qq", "syncToQq"] {
            if let value = root[key], let flag = primitiveBool(value) {
                syncToQQ = flag
                break
            }
        }
        return MapQuickChatContext(
            placeName: String(firstString(["place_name", "landmark_name", "name", "title"]).prefix(64)),
            landmarkID: String(firstString(["landmark_id", "place_id", "id"]).prefix(64)),
            kind: String((kind.isEmpty ? "landmark" : kind).prefix(32)),
            promptHint: String(firstString(["prompt", "message", "text", "hint", "summary"]).prefix(200)),
            syncToQQ: syncToQQ,
            rawJSON: rawTail
        )
    }

    /// JSON 原始值 → 字符串（对齐 kotlinx contentOrNull：null/对象/数组返回 nil）。
    private static func primitiveString(_ value: Any) -> String? {
        if value is NSNull { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// 仅接受 JSON 布尔（对齐 kotlinx booleanOrNull；数字不当作布尔）。
    private static func primitiveBool(_ value: Any) -> Bool? {
        if value is NSNull { return nil }
        // NSNumber(1) 也能桥接成 Bool，故要求 objCType 为 'c'（JSON 布尔），数字不算布尔。
        guard let number = value as? NSNumber, String(cString: number.objCType) == "c" else { return nil }
        return number.boolValue
    }
}
