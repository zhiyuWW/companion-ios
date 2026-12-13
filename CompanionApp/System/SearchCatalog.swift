import Foundation
import CompanionKit

/// 搜索结果点击去向。所有目标都是 App 内**已存在**的页面/入口；跳不到的目标用 `.notWired` 如实标注。
enum SearchDestination: Hashable {
    case call
    case watch
    case read
    case work
    case map
    case gameLobby
    case about
    /// M46：首页快捷面板（本机数据面板）——纪念日 / 常用地点。
    case anniversaries
    case savedPlaces
    /// 2026-12-10：首页快捷面板——位置隐私透明预览（M49）/ 旅途与出行计划（本机版面板）。
    /// 供设置内搜索「位置与隐私」条目跨页跳转到同一批 sheet。
    case privacyPanel
    case travelPlan
    /// 设置项：跳到设置 Tab（具体分区/项定位未接入）。
    case settings
    case notWired(String)
}

/// 一条搜索目录项（条目 + 点击去向）。
struct SearchCatalogItem: Identifiable, Equatable {
    let entry: SearchEntry
    let destination: SearchDestination
    var id: String { entry.id }
}

/// 搜索目录：页面入口 + 现有设置项（`SettingsCatalog` 全量）。
///
/// 上游：Android `core/search/`（`CompanionSearchEngine.kt:83 search` 统一检索、
/// `SettingSearchRegistry.kt` 1,570 行设置注册表、`OfflineRecordsSearchRepository.kt` 260 行离线记录）；
/// 本批只做纯本地子集：拼音表（`CompanionPinyinTable.kt`）、模糊纠错、设置项深链定位**未接入**（如实标注）。
/// 本地记录（手记/瞬间）不生成条目：GRDB 本地库（M8）未开始，且服务端缺 V2 端点（docs/05 §4）。
enum SearchCatalog {
    static func items(ecosystem: CEPEcosystemAvailability = .unprobed) -> [SearchCatalogItem] {
        var result: [SearchCatalogItem] = buildPageItems(ecosystem: ecosystem)
        for category in SettingsCategory.allCases {
            for item in SettingsCatalog.items(in: category) {
                if !ecosystem.mapAvailable && (item.id.contains("map") || item.title.contains("陪伴地图")) {
                    continue
                }
                if !ecosystem.gamesAvailable && (item.id.contains("game") || item.title.contains("游戏")) {
                    continue
                }
                result.append(
                    SearchCatalogItem(
                        entry: SearchEntry(
                            id: "setting.\(item.id)",
                            title: item.title,
                            subtitle: categoryTitle(category),
                            keywords: [item.detail ?? "", item.androidSource],
                            group: "设置"
                        ),
                        destination: .settings
                    )
                )
            }
        }
        return result
    }

    private static func buildPageItems(ecosystem: CEPEcosystemAvailability) -> [SearchCatalogItem] {
        var workParts = ["语音通话", "文字聊天", "相册发图"]
        var workKeywords = ["与你", "语音", "通话", "相册"]
        if ecosystem.canShowWatchTogether {
            workParts.append("一起看")
            workKeywords.append("一起看")
        }
        if ecosystem.pcCompanionAvailable {
            workParts.append("电脑实时画面")
            workKeywords.append("电脑画面")
        }
        if ecosystem.touchCompanionAvailable {
            workParts.append("牵手互动")
            workKeywords.append(contentsOf: ["牵手", "触摸", "互动"])
        }
        var pages: [SearchCatalogItem] = [
            SearchCatalogItem(
                entry: SearchEntry(
                    id: "page.work",
                    title: "与你",
                    subtitle: workParts.joined(separator: "、"),
                    keywords: workKeywords,
                    group: "页面"
                ),
                destination: .work
            )
        ]
        if ecosystem.readTogetherAvailable {
            pages.append(
                SearchCatalogItem(
                    entry: SearchEntry(id: "page.read", title: "一起读", subtitle: "导入 txt / markdown / epub 共读", keywords: ["共读", "读书", "epub"], group: "页面"),
                    destination: .read
                )
            )
        }
        if ecosystem.mapAvailable {
            pages.append(
                SearchCatalogItem(
                    entry: SearchEntry(id: "page.map", title: "地图", subtitle: "陪伴地图、室内平面与场景轻聊", keywords: ["室内", "位置", "地图"], group: "页面"),
                    destination: .map
                )
            )
        }
        if ecosystem.gamesAvailable {
            pages.append(
                SearchCatalogItem(
                    entry: SearchEntry(id: "page.game", title: "游戏大厅", subtitle: "创建/加入陪伴游戏房间", keywords: ["游戏", "房间码", "建房"], group: "页面"),
                    destination: .gameLobby
                )
            )
        }
        pages.append(
            SearchCatalogItem(
                entry: SearchEntry(id: "page.about", title: "关于与更新", subtitle: "版本、开源许可、更新检查与通知设置", keywords: ["版本", "许可", "通知", "关于"], group: "页面"),
                destination: .about
            )
        )
        return pages
    }

    private static func categoryTitle(_ category: SettingsCategory) -> String {
        switch category {
        case .connection: return "小屋连接"
        case .appearance: return "视觉与感官"
        case .lifeHealth: return "生活与健康感知"
        case .privacyAbout: return "隐私与关于"
        }
    }
}
