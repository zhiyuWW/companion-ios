import Foundation

/// A13 本地头像 / 日夜壁纸（M28）。
///
/// 上游证据：`feature/settings/ImageCropSheet.kt:74-106`（`LocalMediaCropTarget`：头像 512×512 圆形、
/// 日间/夜间壁纸 1080×1920，保存到 `filesDir/custom_media/`）、`feature/settings/SettingsScreen.kt:989-1016`
/// （三行入口 + 恢复同步胶囊）、`feature/settings/SettingsViewModel.kt:914-987`（保存/清空后的状态文案）、
/// `core/model/PrivacySettings.kt:274-276`（customAvatarPath / dayWallpaperPath / nightWallpaperPath）。
///
/// iOS 平台差异（如实声明，D8）：iOS 应用容器路径在升级/重装后会变化，因此这里持久化的是
/// `custom_media/` 下的**文件名**，不是绝对路径；路径在读取时用 `Application Support` 重新拼接。
public enum LocalMediaCropTarget: String, CaseIterable, Sendable, Identifiable {
    case avatar
    case dayWallpaper
    case nightWallpaper

    public var id: String { rawValue }

    /// 逐字取自 ImageCropSheet.kt:83 / :91 / :99。
    public var title: String {
        switch self {
        case .avatar: return "自定义伙伴头像"
        case .dayWallpaper: return "浅色日间背景壁纸"
        case .nightWallpaper: return "深色夜间背景壁纸"
        }
    }

    /// 逐字取自 ImageCropSheet.kt:84 / :92 / :100。
    public var subtitle: String {
        switch self {
        case .avatar: return "仅保存在本机，裁剪为 512×512 圆形头像；清空后恢复同步服务端头像"
        case .dayWallpaper: return "仅保存在本机，浅色模式下柔和展示并自动添加文字护眼遮罩"
        case .nightWallpaper: return "仅保存在本机，暗夜模式下展示并自动叠加柔和暗幕确保可读性"
        }
    }

    /// 逐字取自 ImageCropSheet.kt:85 / :93 / :101。
    public var fileName: String {
        switch self {
        case .avatar: return "custom_avatar.png"
        case .dayWallpaper: return "wallpaper_day.jpg"
        case .nightWallpaper: return "wallpaper_night.jpg"
        }
    }

    /// 逐字取自 ImageCropSheet.kt:86 / :94 / :102。
    public var isCircular: Bool { self == .avatar }

    /// 逐字取自 ImageCropSheet.kt:87-88 / :95-96 / :103-104。
    public var outputWidth: Int {
        switch self {
        case .avatar: return 512
        case .dayWallpaper, .nightWallpaper: return 1080
        }
    }

    public var outputHeight: Int {
        switch self {
        case .avatar: return 512
        case .dayWallpaper, .nightWallpaper: return 1920
        }
    }

    /// 输出像素尺寸文案（UI 展示用）。
    public var pixelSizeText: String { "\(outputWidth)×\(outputHeight)" }
}

/// 本地媒体持久化命名（上游 `filesDir/custom_media/` 的 iOS 对应目录）。
public enum LocalMediaStorage {
    /// 上游目录名 `custom_media`（ImageCropSheet.kt:110）。
    public static let directoryName = "custom_media"

    /// 已存文件名 → 相对存储键（本仓持久化的是文件名本身）。
    public static func storageKey(for target: LocalMediaCropTarget) -> String { target.fileName }
}

/// 设置页三行文案，逐字对齐 SettingsScreen.kt:990-1016 与 SettingsViewModel.kt:914-987。
public enum LocalMediaCopy {
    public static let avatarRowTitle = "本地伙伴头像裁剪"
    public static let avatarCustomizedSubtitle = "已使用本机自选圆形头像"
    public static let avatarDefaultSubtitle = "已自动同步电脑端伙伴头像"
    public static let restoreAvatarAction = "恢复自动同步电脑端头像"
    public static let dayRowTitle = "浅色日间背景壁纸"
    public static let dayCustomizedSubtitle = "已设置日间自定义壁纸"
    public static let dayDefaultSubtitle = "默认温润浅纸渐变背景"
    public static let nightRowTitle = "深色夜间背景壁纸"
    public static let nightCustomizedSubtitle = "已设置夜间自定义壁纸"
    public static let nightDefaultSubtitle = "默认深翠暗夜渐变背景"

    public static let restoreAvatarStatus = "已恢复同步默认头像"
    public static let avatarSavedStatus = "已更新本地伙伴头像"
    public static let daySavedStatus = "已设置浅色日间壁纸"
    public static let dayClearedStatus = "已恢复默认浅色背景"
    public static let nightSavedStatus = "已设置深色夜间壁纸"
    public static let nightClearedStatus = "已恢复默认暗夜背景"

    /// 行标题/副标题由目标 + 是否已自定义决定，避免 UI 重复判断。
    public static func rowTitle(for target: LocalMediaCropTarget) -> String {
        switch target {
        case .avatar: return avatarRowTitle
        case .dayWallpaper: return dayRowTitle
        case .nightWallpaper: return nightRowTitle
        }
    }

    public static func subtitle(for target: LocalMediaCropTarget, isCustomized: Bool) -> String {
        switch target {
        case .avatar: return isCustomized ? avatarCustomizedSubtitle : avatarDefaultSubtitle
        case .dayWallpaper: return isCustomized ? dayCustomizedSubtitle : dayDefaultSubtitle
        case .nightWallpaper: return isCustomized ? nightCustomizedSubtitle : nightDefaultSubtitle
        }
    }
}
