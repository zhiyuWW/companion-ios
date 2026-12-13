import Foundation

/// 小组件点按深链（ADR-0005 追加，2026-12-10）。
///
/// 小组件是整块部件一个 URL（WidgetKit 的 `widgetURL`），点按后由 App 根视图的
/// `.onOpenURL` 交给 `DeepLinkRouter` / `AppRouter` 落到首页（Tab 0）。
/// 主机名不在这里另写一份：复用 `DeepLinkRouter.homeHost`，与
/// `CompanionNotificationTarget.home` 同一字面量（单测锁定）。
///
/// 纯 Foundation、无平台依赖（R4）；测试见 `Widget.Tests.swift`。
public enum WidgetDeepLink {
    /// 小组件整块点按 URL：`companion://home`。
    public static let homeURLString = DeepLinkRouter.scheme + "://" + DeepLinkRouter.homeHost

    /// 供 `widgetURL` 使用的 URL；常量本身恒为合法 URL，这里只为省去调用方强解包。
    public static var homeURL: URL? { URL(string: homeURLString) }
}
