import Foundation

/// 首页壁纸渲染的纯逻辑（M44 A5）：设置页已保存日夜壁纸文件名（CompanionApp/Settings/SettingsModel.swift:163-184
/// → `Application Support/custom_media/`，仅本机），首页按当前明暗取对应文件并校验真实存在；
/// 未设置 / 文件缺失 / 读取失败返回 nil，首页保持现有渐变配色不变。
public enum HomeWallpaperPolicy {
    /// 当前配色应渲染的壁纸文件名；空串 = 未自定义（回退现有渐变）。
    public static func wallpaperKey(settings: AppSettings, isDark: Bool) -> String {
        isDark ? settings.nightWallpaperPath : settings.dayWallpaperPath
    }

    /// 壁纸目录下的绝对地址：key 为空、含路径分隔符 / `..`（防目录穿越）、文件不存在或 0 字节 → nil。
    public static func resolvedURL(directory: URL, key: String, fileManager: FileManager = .default) -> URL? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains("/"), !trimmed.contains("\\"), trimmed != ".", trimmed != ".." else { return nil }
        let url = directory.appendingPathComponent(trimmed)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              size > 0 else { return nil }
        return url
    }

    /// 壁纸之上的本机可读性遮罩：日间浅纸轻遮罩、夜间暗幕更重。
    /// 上游 ImageCropSheet.kt:109 只定文案「护眼遮罩 / 柔和暗幕」未给数值，这里取固定下限；
    /// **无壁纸时不渲染，因此不改变现有配色口径**。
    public static func scrimOpacity(isDark: Bool) -> Double {
        isDark ? 0.45 : 0.22
    }
}
