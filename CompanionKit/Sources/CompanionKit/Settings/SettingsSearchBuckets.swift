import Foundation

// MARK: - M22 设置内搜索剩余三 bucket + M46 条目级跳转接线
//
// 上游取证（只读 /tmp/companion_android，禁写）：
// - bucket 枚举逐字：CompanionSearchEngine.kt:9-14 `SearchResultBucket { ALL "全部", SETTINGS "设置",
//   FEATURES_AND_GAMES "功能与游戏", MY_RECORDS "我的记录" }`。上游**没有** CROSS_PAGE / GLOBAL / MINI_GAME
//   这三个枚举值；它们是 SettingSearchRegistry 的三段条目来源（docs 汇报里如实写明）：
//   · 跨页页面入口：SettingSearchRegistry.kt:1123-1262（14 条，bucket=SETTINGS，group 位置与隐私/通话与影音/阅读设置）
//   · 全局动作：SettingSearchRegistry.kt:1264-1417（14 条，bucket=FEATURES_AND_GAMES，group 陪伴功能/小游戏）
//   · 小游戏入口：SettingSearchRegistry.kt:1419-1431（19 条，由 BuiltInGamesCatalog.all 动态映射，bucket=FEATURES_AND_GAMES）
// - 条目字段：SearchCatalogEntry（SettingSearchRegistry.kt:241-254）；groupOrderMap（:1490-1500）。
// - 打分/阈值：与 SETTINGS 共用同一个 CompanionSearchEngine（CompanionSearchEngine.kt:83-151 / 160-368）；
//   层间提前返回阈值 950/620/420 在 scoreSingleToken 内，与 bucket 无关（:208/:294/:317）。
// - 点击行为：整页级 destination + 页面内 focus（AppDestination.kt:60-72、CompanionNavHost.kt:236-245），
//   不存在条目级深链路由；MY_RECORDS 在静态注册表内恒为空（SettingSearchRegistry.kt:1532）。
//
// iOS 口径（2026-12-10 收尾更新，硬规则：不得伪造入口）：M22 时 47 条全部 .notLinked；M46 先接 15 条；
// 本批再按「目标页/面板在本机真实存在」把可跳条目接成真实目标（设置内子页 push / 首页功能页 / 首页快捷面板），
// 目标确实不存在的保留 .notLinked 并逐条写清缺什么、卡在哪一端。目标标识只由枚举 rawValue 与条目 id 组成
// （SettingsSearchDestination.targetIdentifier），不随中文文案漂移；映射清单与原因见 docs/05-feature-matrix.md
// 与 docs/08-testing.md 本批次条目。

/// 搜索结果的筛选桶，逐字对齐 Android `SearchResultBucket`（CompanionSearchEngine.kt:9-14）。
public enum SettingsSearchResultBucket: String, CaseIterable, Equatable, Sendable {
    case all
    case settings
    case featuresAndGames
    case myRecords

    /// 中文标签逐字取上游 label（CompanionSearchEngine.kt:10-13）。
    public var label: String {
        switch self {
        case .all: return "全部"
        case .settings: return "设置"
        case .featuresAndGames: return "功能与游戏"
        case .myRecords: return "我的记录"
        }
    }
}

/// 上游 SettingSearchRegistry 的三段条目来源（不是 bucket 枚举值，见文件头取证）。
public enum SettingsSearchEntrySection: String, CaseIterable, Equatable, Sendable {
    /// 跨页页面入口（SettingSearchRegistry.kt:1123-1262）。
    case crossPage
    /// 全局动作 / 快速跳转（SettingSearchRegistry.kt:1264-1417）。
    case globalAction
    /// 小游戏入口（SettingSearchRegistry.kt:1419-1431）。
    case miniGame

    public var label: String {
        switch self {
        case .crossPage: return "跨页页面入口"
        case .globalAction: return "全局动作"
        case .miniGame: return "小游戏入口"
        }
    }
}

/// 后三 bucket 的条目表（SETTINGS 的 75 条仍在 SettingsSearchIndex，id 不改）。
public enum SettingsSearchBuckets {

    // MARK: - 跨页页面入口（14，SettingSearchRegistry.kt:1123-1262）

    /// 位置隐私/通话/一起看/一起读的页内设置入口。本批接线依据（逐条到源码核实）：
    /// 隐私预览面板（App/Home/PrivacyPreviewPanelView.swift，M49）与旅途面板（App/Home/TravelPlanPanelView.swift）
    /// 走 .homeQuick；清空云端位置在位置共享子页（App/System/LocationSettingsView.swift 的
    /// 「清空云端位置（隐藏行踪）」动作，M48）走 .subpage；通话说话模式/播报语种在通话页本机偏好
    /// （App/Call/CallView.swift speechPreferences）走 .appPage(.call)；一起读排版/纸纹/护眼/自动滚屏在
    /// 读者页工具栏 ReaderSettingsSheet（M48）走 .appPage(.read)。
    /// 仍无本机目标：1 小时限时隐身、活动备注、一起看自动降音、音量键翻页（iOS 无公开音量键 API）。
    public static let crossPageEntries: [SettingsSearchEntry] = [
        crossPage("loc_privacy_panel", "位置隐私透明预览面板",
                  ["位置隐私", "隐私面板", "位置预览", "不看位置", "隐身", "定位隐私"],
                  // M49 已交付本机位置隐私透明预览面板，与首页快捷入口同一条 .wired 路径。
                  .homeQuick(.privacyPanel),
                  group: "位置与隐私", order: 4),
        crossPage("loc_stealth_one_hour", "隐身 1 小时与结束隐身",
                  ["隐身", "1小时隐身", "一小时隐身", "暂停位置", "不想被看到", "悄悄", "ys"],
                  .notLinked(reason: "位置与隐私 · :1136-1146；iOS 没有「1 小时限时隐身/到时自动恢复」——位置共享页只有共享开关（关闭即停上报）与三档采样，没有限时隐身状态；要补需新增本机计时状态与到时恢复逻辑"),
                  group: "位置与隐私", order: 4),
        crossPage("loc_revoke_server", "清空云端已上报位置",
                  ["清空位置", "删位置", "删除位置", "清除定位", "抹除位置"],
                  // M48 已在位置共享子页提供「清空云端位置（隐藏行踪）」动作（POST /location/revoke + 停上报）。
                  .subpage(.locationShare),
                  group: "位置与隐私", order: 4),
        crossPage("loc_activity_note", "设置此刻活动备注",
                  ["活动备注", "状态备注", "正在自习", "此刻状态", "备注"],
                  .notLinked(reason: "位置与隐私 · :1157-1165；iOS 无活动备注输入框与展示位置（位置共享页只有开关/权限/最近定位/清空），要补需新增输入控件与本机存储"),
                  group: "位置与隐私", order: 4),
        crossPage("loc_saved_places", "常用地点与省电围栏",
                  ["常用地点", "地理围栏", "家和公司", "地点管理", "省电围栏"],
                  .homeQuick(.savedPlaces),
                  group: "位置与隐私", order: 4),
        crossPage("loc_travel_plan", "旅途与出行计划",
                  ["旅途计划", "出行计划", "航班计划", "高铁行程", "通勤", "12306"],
                  // 本机版旅途面板已实现（手动记录，仅 UserDefaults；服务端 /travel/* 仍为 V2，面板内常驻「仅本机保存」说明）。
                  .homeQuick(.travelPlan),
                  group: "位置与隐私", order: 4),
        crossPage("call_talk_mode", "通话说话模式切换",
                  ["说话模式", "按住说话", "持续聆听", "语音模式", "麦克风", "vad", "ptt"],
                  .subpage(.roomMedia),
                  group: "通话与影音", order: 5),
        crossPage("call_tts_language", "通话伙伴播报语种",
                  ["播报语种", "语音语言", "英文", "日文", "中文", "配音", "tts"],
                  .subpage(.roomMedia),
                  group: "通话与影音", order: 5),
        crossPage("watch_auto_duck_audio", "一起看点评自动降音",
                  ["自动降音", "降音", "看片声音", "观影降音", "音量压低", "一起看"],
                  .subpage(.roomMedia),
                  group: "通话与影音", order: 5),
        crossPage("read_typography_sheet", "一起读字号与行距排版",
                  ["字号", "行距", "字体", "排版", "宋体", "黑体", "放大字", "看书设置"],
                  .subpage(.readerPreferences),
                  group: "阅读设置", order: 6),
        crossPage("read_paper_theme", "一起读护眼纸纹背景",
                  ["纸纹", "阅读背景", "宣纸", "暖杏", "松绿", "夜墨", "护眼背景"],
                  .subpage(.readerPreferences),
                  group: "阅读设置", order: 6),
        crossPage("read_eye_care_filter", "一起读护眼暖光滤镜",
                  ["护眼", "暖光", "滤镜", "护眼模式", "防蓝光", "夜读"],
                  .subpage(.readerPreferences),
                  group: "阅读设置", order: 6),
        crossPage("read_auto_scroll", "一起读自动滚屏",
                  ["自动滚屏", "滚屏", "自动翻页", "解放双手", "看书滚动"],
                  .subpage(.readerPreferences),
                  group: "阅读设置", order: 6),
        crossPage("read_volume_page_turn", "一起读音量键翻页",
                  ["音量键翻页", "翻页", "单手看书", "音量翻页", "实体键翻页"],
                  .notLinked(reason: "阅读设置 · :1253-1262；iOS 无公开的音量键事件 API（ReaderSettingsSheet 内已同口径写明），不能做音量键翻页"),
                  group: "阅读设置", order: 6),
    ]

    // MARK: - 全局动作（14，SettingSearchRegistry.kt:1264-1417）

    /// M46：通话/一起看/一起读/一起工作/地图/游戏大厅有真实首页功能页（.appPage，经 AppRouter 切 Tab 后打开）；
    /// 今日健康速览接设置内健康数据子页（.subpage）；纪念日接首页快捷面板（.homeQuick，本机 SQLite 面板）。
    /// 本批：手记/瞬间三条仍无本机页面（V2 /moment 未提供），控制中心磁贴仍无实现，电脑端接力未实现。
    public static let globalEntries: [SettingsSearchEntry] = [
        global("nav_write_note", "写陪伴手记",
               ["写手记", "写日记", "记事", "手记", "新建笔记", "sj"],
               .notLinked(reason: "陪伴功能 · :1267-1276；iOS 无手记编辑页——手记走 V2 端点 /moment，网关 7.5.7 未提供（docs/05 §4）；本机只有游戏「一键手记草稿」落 SQLite，没有编辑界面"),
               group: "陪伴功能", order: 7, boost: 75),
        global("nav_moments_notebook", "时光与陪伴手记列表",
               ["手记", "时光", "笔记本", "日记本", "回忆", "历史记录", "sj"],
               .notLinked(reason: "陪伴功能 · :1277-1288；iOS 无手记列表页——列表数据来自 V2 /moment（7.5.7 未提供）；本机 SQLite 只有游戏手记草稿表（diary_entries），没有独立手记列表页"),
               group: "陪伴功能", order: 7, boost: 65),
        global("nav_anniversaries", "纪念日与倒数日管理",
               ["纪念日", "倒数日", "生日", "重要日子", "日程", "纪念"],
               .homeQuick(.anniversaries),
               group: "陪伴功能", order: 7, boost: 55),
        global("nav_share_moment", "分享此刻（拍照与语音）",
               ["分享此刻", "拍照", "发照片", "发语音", "此刻", "随手拍"],
               .notLinked(reason: "陪伴功能 · :1299-1308；iOS 无「分享此刻」拍照/语音页——此刻走 V2 /moment（7.5.7 未提供），本仓库没有对应拍摄与沉淀入口"),
               group: "陪伴功能", order: 7, boost: 65),
        global("nav_health_quick", "今日健康与步数速览",
               ["步数速览", "今日步数", "健康卡片", "看了多少步", "健康速览"],
               .subpage(.healthSummary),
               group: "陪伴功能", order: 7, boost: 50),
        global("nav_call_together", "一起语音与视频通话",
               ["通话", "打电话", "语音通话", "视频通话", "连麦", "语音聊天"],
               .appPage(.call),
               group: "陪伴功能", order: 7, boost: 60),
        global("nav_watch_together", "一起看影片与画中画",
               ["一起看", "看电影", "看片", "观影", "视频", "画中画", "小窗播放"],
               .appPage(.watch),
               group: "陪伴功能", order: 7, boost: 55),
        global("nav_read_together", "一起读本地电子书",
               ["一起读", "读书", "看书", "电子书", "小说", "txt", "epub", "书架"],
               .appPage(.read),
               group: "陪伴功能", order: 7, boost: 55),
        global("nav_work_together", "一起工作专注协同",
               ["一起工作", "专注空间", "办公协同", "自习室", "番茄陪伴", "工作协同"],
               .appPage(.work),
               group: "陪伴功能", order: 7),
        global("nav_games_hub", "双人互动小游戏大厅",
               ["游戏", "小游戏", "游戏大厅", "一起玩", "桌游", "下棋", "派对游戏"],
               .appPage(.gameLobby),
               group: "小游戏", order: 8, boost: 70),
        global("nav_map_stage", "双城地图与室内空间",
               ["地图", "双城地图", "室内空间", "小屋房间", "足迹", "陪伴地图"],
               .appPage(.map),
               group: "陪伴功能", order: 7, boost: 50),
        global("nav_desktop_widgets", "桌面小组件与色板同步",
               ["小组件", "桌面小组件", "桌面卡片", "插件", "widget", "zj", "主屏组件"],
               .notLinked(reason: "陪伴功能 · :1382-1394；小组件已用 WidgetKit 交付（M9d，三尺寸只读快照），但 iOS 没有设置内小组件页面——添加/移除走系统主屏的小组件库，App 内无对应入口"),
               group: "陪伴功能", order: 7, boost: 65),
        global("nav_quick_settings_tiles", "下拉快捷磁贴说明",
               ["快捷磁贴", "磁贴", "控制中心", "下拉栏", "快捷开关", "tile"],
               .notLinked(reason: "陪伴功能 · :1395-1407；iOS 未交付控制中心控件——仓库没有 ControlWidget/App Intents 实现（iOS 18 的 ControlWidget 是可行路径，本批未落地）；Android QS 磁贴无一对一等价物"),
               group: "陪伴功能", order: 7, boost: 40),
        global("nav_desktop_handoff", "电脑端房间接力",
               ["接力", "电脑接力", "房间接力", "跨端同步", "无缝切换"],
               .notLinked(reason: "陪伴功能 · :1408-1417；iOS 无电脑端房间接力实现"),
               group: "陪伴功能", order: 7, boost: 60),
    ]

    // MARK: - 小游戏入口（19，SettingSearchRegistry.kt:1419-1431 / BuiltInGamesCatalog.kt:22-192）

    /// iOS 原生棋盘已可玩的 6 种（docs/05 §1 #1：gomoku/tictactoe/blackjack/pig_dice/turtle_soup/draw_guess）；
    /// 另有 12 种非原生游戏由应用内网页对局页承载（GameRoomWebView.swift:6「12 款非原生游戏的房间页在
    /// 应用内打开」）。除 xiangqi（服务端 Pikafish 缺失）外，18 个结果均可打开大厅，实际可建房棋种以网关目录为准；
    /// 搜索条目统一打开首页游戏大厅（.appPage(.gameLobby)），不再按「原生棋盘是否移植」禁用。
    public static let iosNativeGameTypes: Set<String> = [
        "gomoku", "tictactoe", "blackjack", "pig_dice", "turtle_soup", "draw_guess",
    ]

    private static let gameRows: [(String, String, String, [String], Int)] = [
        ("gomoku", "五子棋", "棋类", ["五子棋", "连珠", "下棋", "棋类", "小游戏", "wzq"], 30),
        ("xiangqi", "中国象棋", "棋类", ["象棋", "中国象棋", "楚河汉界", "下棋", "棋类", "小游戏"], 34),
        ("tictactoe", "井字棋", "棋类", ["井字棋", "三子棋", "圈叉棋", "棋类", "小游戏"], 42),
        ("othello", "黑白棋", "棋类", ["黑白棋", "翻转棋", "奥赛罗", "棋类", "小游戏"], 51),
        ("connect4", "四子棋", "棋类", ["四子棋", "重力棋", "四连棋", "棋类", "小游戏"], 60),
        ("custom_board", "自由棋盘", "棋类", ["自由棋盘", "自定棋盘", "摆阵", "棋类", "小游戏"], 69),
        ("battleship", "海战棋", "策略", ["海战棋", "战舰", "策略", "布阵", "小游戏"], 78),
        ("ludo", "飞行棋", "策略", ["飞行棋", "骰子", "策略", "桌游", "小游戏"], 87),
        ("blackjack", "21 点", "策略", ["21点", "二十一点", "扑克", "纸牌", "策略", "小游戏"], 96),
        ("pig_dice", "掷骰竞分", "策略", ["掷骰竞分", "骰子", "摇骰子", "策略", "小游戏"], 105),
        ("liars_dice", "大话骰", "推理", ["大话骰", "吹牛骰", "摇骰子", "推理", "小游戏"], 114),
        ("mastermind", "密码破译", "推理", ["密码破译", "猜颜色", "珠玑妙算", "推理", "小游戏"], 123),
        ("twenty_questions", "二十问", "推理", ["二十问", "20问", "猜词", "推理", "小游戏"], 132),
        ("turtle_soup", "海龟汤", "推理", ["海龟汤", "情境推理", "猜谜", "推理", "小游戏"], 141),
        ("liars_bar", "骗子酒馆", "派对", ["骗子酒馆", "酒馆", "心理博弈", "派对", "小游戏"], 150),
        ("fate_roulette", "命运转盘", "派对", ["命运转盘", "轮盘", "大转盘", "抽签", "派对", "小游戏"], 159),
        ("old_maid", "抽鬼牌", "派对", ["抽鬼牌", "抽乌龟", "扑克", "纸牌", "派对", "小游戏"], 168),
        ("truth_or_dare", "真心话大冒险", "派对", ["真心话", "大冒险", "真心话大冒险", "问答", "派对", "小游戏"], 177),
        ("draw_guess", "你画我猜", "派对", ["你画我猜", "画画", "猜画", "涂鸦", "派对", "小游戏"], 186),
    ]

    public static let miniGameEntries: [SettingsSearchEntry] = gameRows.map { row in
        let (type, title, tag, synonyms, line) = row
        let destination: SettingsSearchDestination
        if type == "xiangqi" {
            destination = .notLinked(
                reason: "小游戏 · :\(line)；iOS 入口置灰：服务端 Pikafish 缺失（docs/05 §7 T2）"
            )
        } else {
            // 只跳大厅；大厅按当前网关目录决定可用棋种。
            destination = .appPage(.gameLobby)
        }
        return SettingsSearchEntry(
            id: "game_\(type)",
            title: title,
            category: .appearance,
            keywords: synonyms,
            destination: destination,
            priorityBoost: 25,
            bucket: .featuresAndGames,
            section: .miniGame,
            groupLabel: "小游戏",
            groupOrder: 8
        )
    }

    // MARK: - 汇总与检索

    /// 后三区段全部条目（47 条）。
    public static let allEntries: [SettingsSearchEntry] = crossPageEntries + globalEntries + miniGameEntries

    /// 全部可搜索条目 = 设置页 75 条（id 不变）+ 后三区段 47 条 = 122 条。
    public static let searchableEntries: [SettingsSearchEntry] = SettingsSearchIndex.entries + allEntries

    /// M46：已接真实目标的条数（目标页在本机存在，可点击跳转）。
    public static var linkedEntryCount: Int { allEntries.filter(\.isTappable).count }

    /// M46：仍无目标页的条数（保留 .notLinked + 中文原因，不可点）。
    public static var notLinkedEntryCount: Int {
        allEntries.filter { entry in
            if case .notLinked = entry.destination { return true }
            return false
        }.count
    }

    public static func entries(in bucket: SettingsSearchResultBucket) -> [SettingsSearchEntry] {
        switch bucket {
        case .all: return searchableEntries
        // 桶归属按上游 SearchCatalogEntry.bucket 判定（SettingSearchRegistry.kt:241-254）：跨页 14 条上游就是
        // bucket=SETTINGS（:1123-1262），所以「设置」= 设置页 75 条 + 跨页 14 条 = 89 条；
        // 「功能与游戏」= 全局动作 14 + 小游戏 19 = 33 条（上游 :1264-1431 同为 FEATURES_AND_GAMES）。
        case .settings: return SettingsSearchIndex.entries + crossPageEntries
        case .featuresAndGames: return globalEntries + miniGameEntries
        // 上游静态注册表对 MY_RECORDS 恒返回空（SettingSearchRegistry.kt:1532）；
        // iOS 无本地库（GRDB 未接，docs/05 §2），离线记录搜索未移植，故为空而不是造假数据。
        case .myRecords: return []
        }
    }

    public static func counts() -> [SettingsSearchResultBucket: Int] {
        var result: [SettingsSearchResultBucket: Int] = [:]
        for bucket in SettingsSearchResultBucket.allCases {
            result[bucket] = entries(in: bucket).count
        }
        return result
    }

    /// 检索：与 SETTINGS 共用同一个五层打分（SettingsSearchIndex.search(entries:)），
    /// 层间阈值 950/620/420 与 bucket 无关（CompanionSearchEngine.kt:208/294/317），只按 bucket 过滤条目。
    public static func search(
        _ rawQuery: String,
        bucket: SettingsSearchResultBucket = .all,
        limit: Int = 40
    ) -> [SettingsSearchHit] {
        SettingsSearchIndex.search(rawQuery, entries: entries(in: bucket), limit: limit)
    }
}

// MARK: - 条目工厂（逐条带上游行号，见数组注释；M46 起目标由调用方显式给出）

private func crossPage(
    _ id: String, _ title: String, _ keywords: [String], _ destination: SettingsSearchDestination,
    group: String, order: Int
) -> SettingsSearchEntry {
    SettingsSearchEntry(
        id: id, title: title, category: .privacyAbout, keywords: keywords,
        destination: destination,
        bucket: .settings, section: .crossPage, groupLabel: group, groupOrder: order
    )
}

private func global(
    _ id: String, _ title: String, _ keywords: [String], _ destination: SettingsSearchDestination,
    group: String, order: Int, boost: Int = 0
) -> SettingsSearchEntry {
    SettingsSearchEntry(
        id: id, title: title, category: .privacyAbout, keywords: keywords,
        destination: destination,
        priorityBoost: boost, bucket: .featuresAndGames, section: .globalAction,
        groupLabel: group, groupOrder: order
    )
}
