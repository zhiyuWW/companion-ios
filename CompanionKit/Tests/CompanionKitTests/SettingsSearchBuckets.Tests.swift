import Foundation
import Testing
@testable import CompanionKit

// M22 设置内搜索剩余区段：跨页页面入口 / 全局动作 / 小游戏入口。
// 上游取证见 Settings/SettingsSearchBuckets.swift 文件头：CompanionSearchEngine.kt:9-14 只有 4 个 bucket 枚举值，
// 三个区段是 SettingSearchRegistry.kt:1123-1431 的条目来源；打分/阈值与 SETTINGS 共用同一引擎（:160-368）。

private func hit(
    _ query: String,
    _ id: String,
    bucket: SettingsSearchResultBucket = .all
) -> SettingsSearchHit? {
    SettingsSearchBuckets.search(query, bucket: bucket, limit: 200).first { $0.entry.id == id }
}

@Suite("Settings 搜索三区段（M22）")
struct SettingsSearchBucketsTests {

    // MARK: - bucket 枚举与上游逐字一致

    @Test func bucketEnumMatchesUpstreamLabels() {
        // CompanionSearchEngine.kt:9-14：ALL/SETTINGS/FEATURES_AND_GAMES/MY_RECORDS 四个值，无第五个。
        #expect(SettingsSearchResultBucket.allCases.count == 4)
        #expect(SettingsSearchResultBucket.all.label == "全部")
        #expect(SettingsSearchResultBucket.settings.label == "设置")
        #expect(SettingsSearchResultBucket.featuresAndGames.label == "功能与游戏")
        #expect(SettingsSearchResultBucket.myRecords.label == "我的记录")
    }

    @Test func sectionLabelsAreTheThreeTaskGroups() {
        #expect(SettingsSearchEntrySection.allCases.count == 3)
        #expect(SettingsSearchEntrySection.crossPage.label == "跨页页面入口")
        #expect(SettingsSearchEntrySection.globalAction.label == "全局动作")
        #expect(SettingsSearchEntrySection.miniGame.label == "小游戏入口")
    }

    // MARK: - 条目归属（14 / 14 / 19）

    @Test func entryCountsMatchUpstreamRegistry() {
        // SettingSearchRegistry.kt:1123-1262 / :1264-1417 / :1419-1431；117 条 = 70 设置 + 14 跨页 + 14 全局 + 19 小游戏。
        #expect(SettingsSearchBuckets.crossPageEntries.count == 14)
        #expect(SettingsSearchBuckets.globalEntries.count == 14)
        #expect(SettingsSearchBuckets.miniGameEntries.count == 19)
        #expect(SettingsSearchBuckets.allEntries.count == 47)
    }

    @Test func crossPageEntriesBelongToSettingsBucket() {
        // 上游 :1123-1262 这 14 条的 bucket 就是 SearchResultBucket.SETTINGS。
        #expect(SettingsSearchBuckets.crossPageEntries.allSatisfy { $0.bucket == .settings })
        #expect(SettingsSearchBuckets.crossPageEntries.allSatisfy { $0.section == .crossPage })
    }

    @Test func globalAndGameEntriesBelongToFeaturesAndGamesBucket() {
        // 上游 :1264-1431 这 33 条的 bucket 是 SearchResultBucket.FEATURES_AND_GAMES。
        #expect(SettingsSearchBuckets.globalEntries.allSatisfy { $0.bucket == .featuresAndGames })
        #expect(SettingsSearchBuckets.globalEntries.allSatisfy { $0.section == .globalAction })
        #expect(SettingsSearchBuckets.miniGameEntries.allSatisfy { $0.bucket == .featuresAndGames })
        #expect(SettingsSearchBuckets.miniGameEntries.allSatisfy { $0.section == .miniGame })
    }

    @Test func bucketCountsCoverAllEntriesOnce() {
        let counts = SettingsSearchBuckets.counts()
        #expect(counts[.all] == 122)              // 75 设置页 + 47 后三区段
        #expect(counts[.settings] == 89)          // 75 + 14 跨页（上游 bucket=SETTINGS）
        #expect(counts[.featuresAndGames] == 33)  // 14 全局 + 19 小游戏
        #expect(counts[.myRecords] == 0)          // 上游静态注册表恒空（SettingSearchRegistry.kt:1532）

        #expect(SettingsSearchBuckets.entries(in: .all).count
                == SettingsSearchBuckets.entries(in: .settings).count
                 + SettingsSearchBuckets.entries(in: .featuresAndGames).count)
        #expect(SettingsSearchBuckets.searchableEntries.count == 122)
    }

    @Test func entriesPayloadPerBucketIsExactlyTheBucketEntries() {
        let all = SettingsSearchBuckets.entries(in: .all)
        #expect(all.count == 122)
        #expect(all.allSatisfy { $0.bucket == .settings || $0.bucket == .featuresAndGames })
        #expect(SettingsSearchBuckets.entries(in: .myRecords).isEmpty)
        #expect(!SettingsSearchBuckets.searchableEntries.isEmpty)
    }

    @Test func entryIDsAreUniqueAndDoNotTouchExistingSeventyFive() {
        // 既有 75 条的 id 不改（Settings.Tests.swift 断言 75/70/5），M22 只追加 47 条且 id 不冲突。
        let legacy = SettingsSearchIndex.entries
        #expect(legacy.count == 75)
        #expect(legacy.allSatisfy { $0.section == nil })
        let allIDs = SettingsSearchBuckets.searchableEntries.map(\.id)
        #expect(Set(allIDs).count == allIDs.count)
        #expect(Set(allIDs).count == 122)
        let newIDs = Set(SettingsSearchBuckets.allEntries.map(\.id)).subtracting(legacy.map(\.id))
        #expect(newIDs.count == 47)
        // 上游 id 前缀沿用（loc_ / call_ / read_ / watch_ / nav_ / game_）。
        let prefixes = ["loc_", "call_", "read_", "watch_", "nav_", "game_"]
        #expect(SettingsSearchBuckets.allEntries.allSatisfy { entry in
            prefixes.contains { entry.id.hasPrefix($0) }
        })
    }

    // MARK: - 分组与排序（groupOrderMap :1490-1500）

    @Test func groupLabelsAndOrderMatchUpstreamGroupOrderMap() {
        // 位置与隐私 4 / 通话与影音 5 / 阅读设置 6 / 陪伴功能 7 / 小游戏 8。
        let expected: [String: Int] = [
            "位置与隐私": 4, "通话与影音": 5, "阅读设置": 6, "陪伴功能": 7, "小游戏": 8,
        ]
        for entry in SettingsSearchBuckets.allEntries {
            guard let label = entry.groupLabel, let order = entry.groupOrder else {
                Issue.record("M22 条目缺少 groupLabel/groupOrder：\(entry.id)")
                continue
            }
            #expect(expected[label] == order)
            #expect(entry.sortOrder == order)
            #expect(entry.displayGroupLabel == label)
        }
    }

    @Test func crossPageGroupsAreSplitSixThreeFive() {
        let byGroup = Dictionary(grouping: SettingsSearchBuckets.crossPageEntries) { $0.groupLabel ?? "" }
        #expect(byGroup["位置与隐私"]?.count == 6)
        #expect(byGroup["通话与影音"]?.count == 3)
        #expect(byGroup["阅读设置"]?.count == 5)
    }

    @Test func gameEntriesUseGameGroupAndBoost() {
        // 上游小游戏条目由 BuiltInGamesCatalog.all 动态映射，group=小游戏、boost=25。
        #expect(SettingsSearchBuckets.miniGameEntries.allSatisfy { $0.groupLabel == "小游戏" })
        #expect(SettingsSearchBuckets.miniGameEntries.allSatisfy { $0.groupOrder == 8 })
        #expect(SettingsSearchBuckets.miniGameEntries.allSatisfy { $0.priorityBoost == 25 })
        #expect(SettingsSearchBuckets.miniGameEntries.map(\.id).contains("game_gomoku"))
        #expect(SettingsSearchBuckets.miniGameEntries.map(\.id).contains("game_battleship"))
    }

    @Test func settingsEntriesFallBackToCategorySectionOrder() {
        // SETTINGS 的 75 条没有 groupOrder，回落到分区序号（与 M15b 排序等价）。
        let first = SettingsSearchIndex.entries[0]
        #expect(first.groupOrder == nil)
        #expect(first.sortOrder == SettingsSearchIndex.sectionOrder(first.category))
        #expect(SettingsSearchBuckets.allEntries.allSatisfy { $0.groupOrder != nil })
    }

    // MARK: - 禁用标记（不伪造入口）

    // 2026-12-10 收尾：47 条里目标页/面板在本机真实存在的接成真实目标（30 条）；
    // 其余保留 .notLinked 且必须给中文原因（17 条）。

    @Test func mappedEntriesUseRealTargetsAndRemainingEntriesSayWhy() {
        let mapped = SettingsSearchBuckets.allEntries.filter(\.isTappable)
        let blocked = SettingsSearchBuckets.allEntries.filter { !$0.isTappable }
        #expect(mapped.count == 37)
        #expect(blocked.count == 10)
        for entry in mapped {
            // 已接条目必须能给出稳定目标标识，且既不是未移植也不是「无入口」。
            #expect(entry.destination.targetIdentifier != nil)
            #expect(entry.destination.disabledReason == nil)
            #expect(entry.destination.notMigratedReason == nil)
            #expect(entry.subtitle.hasPrefix("打开"))
        }
        for entry in blocked {
            // 与「未移植」区分：.notLinked 表示入口/面板不在设置内可达范围，不是功能不存在。
            guard case .notLinked = entry.destination else {
                Issue.record("M46 仍未接线的条目必须是 .notLinked：\(entry.id)")
                continue
            }
            let reason = entry.destination.disabledReason ?? ""
            #expect(!reason.isEmpty)
            // 必须写中文原因，不能只剩英文/空串。
            #expect(reason.range(of: "\\p{Han}", options: .regularExpression) != nil)
            #expect(entry.subtitle.hasPrefix("入口不在设置页："))
        }
        // 47 条一条不漏、不重复。
        #expect(mapped.count + blocked.count == SettingsSearchBuckets.allEntries.count)
        #expect(SettingsSearchBuckets.linkedEntryCount == 37)
        #expect(SettingsSearchBuckets.notLinkedEntryCount == 10)
    }

    @Test func preferenceResultsDoNotStartRooms() {
        let ids = ["read_typography_sheet",
                   "read_paper_theme", "read_eye_care_filter", "read_auto_scroll"]
        for id in ids {
            let entry = SettingsSearchBuckets.crossPageEntries.first { $0.id == id }
            #expect(entry?.destination == .subpage(.readerPreferences))
        }
    }

    @Test func mappedEntryTargetsAreStableIdentifiers() {
        // 目标标识只由枚举 rawValue + 条目 id 组成：改中文标题/副标题不会改变跳转目标（单测锚点）。
        let expected: [String: String] = [
            // 全局动作：6 个首页功能页 + 健康子页 + 纪念日面板
            "read_typography_sheet": "settings.readerPreferences",
            "read_paper_theme": "settings.readerPreferences",
            "read_eye_care_filter": "settings.readerPreferences",
            "read_auto_scroll": "settings.readerPreferences",
            "watch_auto_duck_audio": "settings.roomMedia",
            "call_talk_mode": "settings.roomMedia",
            "call_tts_language": "settings.roomMedia",
            "nav_health_quick": "settings.healthSummary",
            "nav_call_together": "app.call",
            "nav_watch_together": "app.watch",
            "nav_read_together": "app.read",
            "nav_work_together": "app.work",
            "nav_games_hub": "app.gameLobby",
            "nav_map_stage": "app.map",
            "nav_anniversaries": "home.quick.anniversaries",
            // 跨页：常用地点/隐私预览/旅途面板 + 清空云端位置子页
            "loc_saved_places": "home.quick.saved_places",
            "loc_privacy_panel": "home.quick.privacy_panel",
            "loc_travel_plan": "home.quick.travel_plan",
            "loc_revoke_server": "settings.locationShare",
            // 小游戏：6 种原生 + 12 种应用内网页对局，都能在大厅建房
            "game_gomoku": "app.gameLobby",
            "game_tictactoe": "app.gameLobby",
            "game_blackjack": "app.gameLobby",
            "game_pig_dice": "app.gameLobby",
            "game_turtle_soup": "app.gameLobby",
            "game_draw_guess": "app.gameLobby",
            "game_othello": "app.gameLobby",
            "game_connect4": "app.gameLobby",
            "game_custom_board": "app.gameLobby",
            "game_battleship": "app.gameLobby",
            "game_ludo": "app.gameLobby",
            "game_liars_dice": "app.gameLobby",
            "game_mastermind": "app.gameLobby",
            "game_twenty_questions": "app.gameLobby",
            "game_liars_bar": "app.gameLobby",
            "game_fate_roulette": "app.gameLobby",
            "game_old_maid": "app.gameLobby",
            "game_truth_or_dare": "app.gameLobby",
        ]
        let mapped = SettingsSearchBuckets.allEntries.filter(\.isTappable)
        #expect(Set(mapped.map(\.id)) == Set(expected.keys))
        for entry in mapped {
            #expect(entry.destination.targetIdentifier == expected[entry.id])
        }
        #expect(SettingsAppPage.allCases.map(\.rawValue) ==
                ["app.call", "app.watch", "app.read", "app.work", "app.map", "app.gameLobby"])
        #expect(SettingsSubpage.allCases.map(\.rawValue) ==
                ["settings.healthSummary", "settings.locationShare", "settings.appIcon", "settings.themePresets", "settings.roomMedia", "settings.readerPreferences"])
    }

    @Test func mappingCountsPerSectionMatchDeliveredPages() {
        // 跨页 14 条：4 条可达（常用地点/隐私预览/旅途三面板 + 位置共享子页）；
        // 全局 14 条：6 个首页功能页 + 健康子页 + 纪念日面板；小游戏 19 条：6 种原生 + 12 种应用内网页对局。
        #expect(SettingsSearchBuckets.crossPageEntries.filter(\.isTappable).count == 11)
        #expect(SettingsSearchBuckets.globalEntries.filter(\.isTappable).count == 8)
        #expect(SettingsSearchBuckets.miniGameEntries.filter(\.isTappable).count == 18)
        // 只有置灰的中国象棋不可点（服务端 Pikafish 缺失）；网页对局棋种不再冒充「未移植」。
        let blockedGames = Set(SettingsSearchBuckets.miniGameEntries.filter { !$0.isTappable }.map(\.id))
        #expect(blockedGames == ["game_xiangqi"])
        #expect(SettingsSearchBuckets.searchableEntries.count == 122)
    }

    @Test func nativeBoardSetMatchesDocumentedSix() {
        // docs/05 §1 #1 口径：原生棋盘 6 种；xiangqi 不在其中（服务端 Pikafish 缺失置灰）。
        #expect(SettingsSearchBuckets.iosNativeGameTypes ==
                ["gomoku", "tictactoe", "blackjack", "pig_dice", "turtle_soup", "draw_guess"])
        #expect(!SettingsSearchBuckets.iosNativeGameTypes.contains("xiangqi"))
    }

    @Test func homeQuickTargetsOnlyPointToWiredPanels() {
        // 搜索条目能跳的首页快捷面板必须与 HomeQuickRegistry 的 availability 一致（.wired 才可跳，
        // 避免「条目可点但面板仍是说明页」的假入口）。
        let quickEntries = SettingsSearchBuckets.allEntries.filter {
            if case .homeQuick = $0.destination { return true }
            return false
        }
        #expect(quickEntries.count == 4) // 常用地点 / 隐私预览 / 旅途 / 纪念日
        for entry in quickEntries {
            guard case .homeQuick(let signal) = entry.destination else { continue }
            #expect(HomeQuickRegistry.availability(for: signal) == .wired(signal.target))
        }
    }

    @Test func notLinkedAndNotMigratedAreDistinct() {
        let linked = SettingsSearchDestination.notLinked(reason: "入口在首页")
        let migrated = SettingsSearchDestination.notMigrated(reason: "iOS 无此功能")
        #expect(linked.isTappable == false)
        #expect(migrated.isTappable == false)
        #expect(linked.disabledReason == "入口在首页")
        #expect(migrated.disabledReason == "iOS 无此功能")
        #expect(linked.notMigratedReason == nil)
        #expect(migrated.notMigratedReason == "iOS 无此功能")
        #expect(SettingsSearchDestination.item(.appearance, itemID: "appearance.theme").isTappable)
    }

    // MARK: - 与 SETTINGS 共用同一套打分（bucket 不加权）

    @Test func exactTitleScores1200PlusBoost() {
        // 五子棋（title 精确 1200 + 上游优先 25）。
        let result = hit("五子棋", "game_gomoku")
        #expect(result?.score == 1225)
        #expect(result?.matchKind == .titleExact)
    }

    @Test func prefixTitleScores950() {
        // 「隐身 1 小时与结束隐身」标题以「隐身」开头 → titlePrefix 950（无 boost）。
        let result = hit("隐身", "loc_stealth_one_hour")
        #expect(result?.score == 950)
        #expect(result?.matchKind == .titlePrefix)
    }

    @Test func containsTitleScores760PlusBoost() {
        // 「分享此刻（拍照与语音）」标题含「拍照」→ titleContains 760 + 65。
        let result = hit("拍照", "nav_share_moment")
        #expect(result?.score == 825)
        #expect(result?.matchKind == .titleContains)
    }

    @Test func keywordExactScores740() {
        // SETTINGS 的 conn_status 同义词含「连不上」→ 关键词精确 740，证明底层权重未被 M22 改动。
        let result = hit("连不上", "conn_status", bucket: .settings)
        #expect(result?.score == 740)
        #expect(result?.matchKind == .keyword)
    }

    @Test func oneEditFuzzyStaysAt420PlusBoost() {
        // 「五子旗」对「五子棋」1 编辑距离 → fuzzy 420 + 25。
        let result = hit("五子旗", "game_gomoku")
        #expect(result?.score == 445)
        #expect(result?.matchKind == .fuzzy)
    }

    @Test func bucketFilterDoesNotChangeScores() {
        // 同一条目在 .all 与所属 bucket 下分数/层级完全一致：bucket 只过滤条目，不加权、不改阈值。
        for query in ["五子棋", "隐身", "拍照", "护眼", "海战棋", "小游戏"] {
            let allHits = SettingsSearchBuckets.search(query, bucket: .all, limit: 200)
            for bucket in [SettingsSearchResultBucket.settings, .featuresAndGames] {
                for scoped in SettingsSearchBuckets.search(query, bucket: bucket, limit: 200) {
                    let same = allHits.first { $0.entry.id == scoped.entry.id }
                    #expect(same?.score == scoped.score)
                    #expect(same?.matchKind == scoped.matchKind)
                }
            }
        }
    }

    @Test func scoresAreDescendingWithGroupOrderTieBreak() {
        for query in ["小游戏", "游戏", "位置", "读"] {
            let hits = SettingsSearchBuckets.search(query, bucket: .all, limit: 200)
            #expect(zip(hits, hits.dropFirst()).allSatisfy { $0.score >= $1.score })
            for index in 1..<max(hits.count, 1) where hits[index - 1].score == hits[index].score {
                #expect(hits[index - 1].entry.sortOrder <= hits[index].entry.sortOrder)
            }
        }
    }

    // MARK: - 检索行为

    @Test func bucketFilterOnlyReturnsThatBucket() {
        for (bucket, query) in [
            (SettingsSearchResultBucket.settings, "隐身"),
            (SettingsSearchResultBucket.featuresAndGames, "小游戏"),
        ] {
            let hits = SettingsSearchBuckets.search(query, bucket: bucket, limit: 200)
            #expect(!hits.isEmpty)
            #expect(hits.allSatisfy { $0.entry.bucket == bucket })
        }
        // 跨页条目按上游 bucket=SETTINGS 归入「设置」，不出现在「功能与游戏」。
        #expect(SettingsSearchBuckets.search("隐身", bucket: .settings, limit: 200)
            .contains { $0.entry.id == "loc_stealth_one_hour" })
        #expect(SettingsSearchBuckets.search("隐身", bucket: .featuresAndGames, limit: 200)
            .allSatisfy { $0.entry.bucket == .featuresAndGames })
    }

    @Test func myRecordsBucketIsEmpty() {
        // 上游静态注册表对 MY_RECORDS 恒返回空（SettingSearchRegistry.kt:1532）；iOS 无本地库。
        #expect(SettingsSearchBuckets.entries(in: .myRecords).isEmpty)
        #expect(SettingsSearchBuckets.search("五子棋", bucket: .myRecords).isEmpty)
    }

    @Test func multiTokenANDAndLimitWork() {
        let hits = SettingsSearchBuckets.search("小游戏 海战", bucket: .all, limit: 200)
        #expect(hits.contains { $0.entry.id == "game_battleship" })
        #expect(hits.allSatisfy { $0.entry.id == "game_battleship" || $0.entry.section != nil })
        #expect(SettingsSearchBuckets.search("小游戏", bucket: .all, limit: 5).count == 5)
    }

    @Test func emptyQueryReturnsNoHitsInEveryBucket() {
        for bucket in SettingsSearchResultBucket.allCases {
            #expect(SettingsSearchBuckets.search("", bucket: bucket).isEmpty)
            #expect(SettingsSearchBuckets.search("   ", bucket: bucket).isEmpty)
        }
    }

    @Test func resultsNeverExplainEntriesFromAnotherBucket() {
        for query in ["小游戏", "五子棋", "隐身", "护眼"] {
            let hits = SettingsSearchBuckets.search(query, bucket: .all, limit: 200)
            let ids = hits.map(\.entry.id)
            #expect(Set(ids).count == ids.count)
            #expect(hits.allSatisfy { SettingsSearchBuckets.searchableEntries.contains($0.entry) })
        }
    }
}
