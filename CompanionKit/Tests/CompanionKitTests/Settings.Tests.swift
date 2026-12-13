import Foundation
import Testing
@testable import CompanionKit

// M9 设置页：本地设置存储 / 目录清单 / 诊断组装 / 临时缓存清理（纯逻辑，无 UI）。

private func makeDefaults() -> UserDefaults {
    let name = "SettingsTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite("Settings 存储与主题")
struct SettingsStoreTests {
    @Test func defaultsWhenNothingStored() {
        let store = SettingsStore(defaults: makeDefaults())
        #expect(store.load() == AppSettings())
        #expect(store.load().themeMode == .system)
        #expect(store.load().customAvatarPath == "")
        #expect(store.load().hapticsEnabled == true)
        #expect(store.load().mapDisplay == .full)
    }

    @Test func roundTripKeepsAllFields() {
        let store = SettingsStore(defaults: makeDefaults())
        let value = AppSettings(themeMode: .dark, hapticsEnabled: false, mapDisplay: .companionOnly, customAvatarPath: "custom_avatar.png")
        store.save(value)
        #expect(store.load() == value)
    }

    @Test func corruptDataFallsBackToDefaults() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: SettingsStore.dataKey)
        let store = SettingsStore(defaults: defaults)
        #expect(store.load() == AppSettings())
    }

    @Test func missingFieldsAreFilledWithDefaults() {
        let partial = Data(#"{"themeMode":"dark"}"#.utf8)
        let decoded = SettingsStore.decode(partial)
        #expect(decoded.themeMode == .dark)
        #expect(decoded.customAvatarPath == "")
        #expect(decoded.hapticsEnabled == true)
        #expect(decoded.mapDisplay == .full)
    }

    @Test func resetAppearanceKeepsNonAppearancePreferences() {
        let store = SettingsStore(defaults: makeDefaults())
        store.save(AppSettings(themeMode: .light, hapticsEnabled: false, mapDisplay: .companionOnly, dayWallpaperPath: "wallpaper_day.jpg"))
        let reset = store.resetAppearance()
        #expect(reset.themeMode == .system)
        #expect(reset.dayWallpaperPath == "")
        #expect(reset.hapticsEnabled == false)
        #expect(reset.mapDisplay == .companionOnly)
        #expect(store.load() == reset)
    }

    @Test func themeAndMapDisplayMatchAndroidEnumSurface() {
        #expect(ThemeMode.allCases.count == 3)
        #expect(ThemeMode.allCases.map(\.title) == ["跟随系统", "浅色", "深色"])
        #expect(MapDisplayPreference.allCases.map(\.title) == ["完整地图", "纯净陪伴"])
    }

    @Test func mediaFieldsDefaultToEmptyAndResetClearsThem() {
        let store = SettingsStore(defaults: makeDefaults())
        #expect(store.load().nightWallpaperPath == "")
        #expect(AppSettings().customAvatarPath == "")
        store.save(AppSettings(customAvatarPath: "custom_avatar.png", dayWallpaperPath: "d.jpg", nightWallpaperPath: "n.jpg"))
        let reset = store.resetAppearance()
        #expect(reset.customAvatarPath == "")
        #expect(reset.dayWallpaperPath == "")
        #expect(reset.nightWallpaperPath == "")
    }
}

@Suite("Settings 清单（Android 逐项可找到）")
struct SettingsCatalogTests {
    @Test func fourCategoriesMatchAndroidTitles() {
        #expect(SettingsCategory.allCases.count == 4)
        #expect(SettingsCategory.allCases.map(\.title) == ["小屋连接", "视觉与感官", "生活与健康感知", "隐私与关于"])
        for category in SettingsCategory.allCases {
            #expect(!SettingsCatalog.items(in: category).isEmpty)
        }
    }

    @Test func everyItemHasAndroidSourceAndUniqueID() {
        let items = SettingsCatalog.allItems
        #expect(items.count >= 20)
        #expect(items.allSatisfy { !$0.androidSource.isEmpty })
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func lifeHealthStatesMatchRealityInsteadOfBlanketNotIntegrated() {
        let items = SettingsCatalog.items(in: .lifeHealth)
        #expect(items.count == 5)
        // 不再整卡「暂未接入」：能用的写真实状态，缺端点/平台不支持各自标注。
        #expect(!items.contains { $0.availability == .notIntegrated })
        #expect(items.first { $0.id == "life.routine" }?.availability == .readOnly)
        #expect(items.first { $0.id == "life.routine" }?.detail?.contains("HealthKit") == true)
        #expect(items.first { $0.id == "life.music" }?.availability == .platformUnavailable)
        #expect(items.first { $0.id == "life.greeting" }?.detail?.contains("/device/life-signals") == true)
        #expect(items.first { $0.id == "life.travel" }?.detail?.contains("/travel/plan") == true)
        #expect(items.first { $0.id == "life.location" }?.availability == .actionable)
        // 健康上报端点缺失必须逐字写「需插件侧开通 /health/snapshot」类口径，不写成含糊的未接入。
        #expect(items.first { $0.id == "life.routine" }?.detail?.contains("/health/snapshot") == true)
    }

    @Test func implementedAppearanceItemsAndServerMissingAreHonestlyMarked() {
        // M49：头像壁纸 / 桌面图标早已实现（M28/M13b），不再标「押后」；设置清单与真实页面一致。
        let appearance = SettingsCatalog.items(in: .appearance)
        #expect(!appearance.contains { $0.availability == .deferred })
        #expect(appearance.first { $0.id == "appearance.avatarWallpaper" }?.availability == .actionable)
        #expect(appearance.first { $0.id == "appearance.appIcon" }?.availability == .actionable)
        #expect(appearance.first { $0.id == "appearance.appIcon" }?.detail?.contains("9 套") == true)
        let privacy = SettingsCatalog.items(in: .privacyAbout)
        #expect(privacy.contains { $0.availability == .serverMissing })
        #expect(privacy.first { $0.id == "privacy.devices" }?.detail?.contains("/auth/devices") == true)
    }

    @Test func connectionHasRealActions() {
        let connection = SettingsCatalog.items(in: .connection)
        #expect(connection.contains { $0.id == "pairing.signOut" && $0.availability == .actionable })
        #expect(connection.contains { $0.id == "connection.diagnostics" && $0.availability == .actionable })
        #expect(connection.contains { $0.id == "map.display" && $0.availability == .actionable })
    }
}

@Suite("Settings 诊断组装")
struct SettingsDiagnosticsTests {
    private func decodeStatus(_ json: String) throws -> StatusData {
        try JSONDecoder().decode(StatusData.self, from: Data(json.utf8))
    }

    private func decodeHealth(_ json: String) throws -> HealthResponse {
        try JSONDecoder().decode(HealthResponse.self, from: Data(json.utf8))
    }

    @Test func buildsFromStatusAndHealth() throws {
        let status = try decodeStatus(#"{"api_version":"1.0","paired":true,"user_id":"u_test","connections":{"execution_path":"v2_native"},"games":{"ready":true,"games":[{"game_type":"gomoku"},{"game_type":"tictactoe"}]}}"#)
        let health = try decodeHealth(#"{"service":"svc","api_version":"1.0","owner":"svc-owner","execution_path":"v2_native","gateway_version":"7.5.7"}"#)
        let diagnostics = SettingsDiagnosticsBuilder.build(
            status: status,
            health: health,
            gatewayAddress: "http://127.0.0.1:6322",
            reachable: true,
            lastError: nil
        )
        #expect(diagnostics.paired)
        #expect(diagnostics.reachable)
        #expect(diagnostics.gamesCount == 2)
        #expect(diagnostics.gamesReady == true)
        #expect(diagnostics.executionPath == "v2_native")
        #expect(diagnostics.gatewayVersion == "7.5.7")
        #expect(diagnostics.apiVersion == "1.0")
        #expect(diagnostics.userIdentifier == "u_test")
        #expect(diagnostics.ownerIdentifier == "svc-owner")
        #expect(diagnostics.lastError == nil)
    }

    @Test func nilInputsProduceSafeOfflineSnapshot() {
        let diagnostics = SettingsDiagnosticsBuilder.build(
            status: nil,
            health: nil,
            gatewayAddress: "http://127.0.0.1:6322",
            reachable: false,
            lastError: "地址不可达"
        )
        #expect(!diagnostics.paired)
        #expect(!diagnostics.reachable)
        #expect(diagnostics.gamesCount == 0)
        #expect(diagnostics.executionPath == nil)
        #expect(diagnostics.lastError == "地址不可达")
    }

    @Test func executionPathFallsBackToHealth() throws {
        let status = try decodeStatus(#"{"api_version":"1.0","paired":true}"#)
        let health = try decodeHealth(#"{"execution_path":"v2_native"}"#)
        let diagnostics = SettingsDiagnosticsBuilder.build(status: status, health: health, gatewayAddress: "x", reachable: true, lastError: nil)
        #expect(diagnostics.executionPath == "v2_native")
        #expect(diagnostics.gamesCount == 0)
    }
}

@Suite("Settings 临时缓存清理")
struct SettingsCacheCleanerTests {
    @Test func removesContentsButKeepsDirectory() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("SettingsCache." + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: dir.appendingPathComponent("a.json"))
        try Data("b".utf8).write(to: dir.appendingPathComponent("b.png"))
        let nested = dir.appendingPathComponent("images")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("c".utf8).write(to: nested.appendingPathComponent("c.jpg"))

        let removed = SettingsCacheCleaner.clearContents(of: dir)
        #expect(removed == 3)
        #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        #expect(fm.fileExists(atPath: dir.path))

        try? fm.removeItem(at: dir)
    }

    @Test func missingDirectoryReturnsZero() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsCacheMissing." + UUID().uuidString)
        #expect(SettingsCacheCleaner.clearContents(of: missing) == 0)
    }
}

// MARK: - M15b 设置内搜索与深链（D7 复刻 Android）
// 逐条对齐 /tmp/companion_android 取证结论：
//   SettingSearchRegistry.kt:309-1418（70 条 SETTINGS 条目）
//   CompanionSearchEngine.kt:160-368（五层打分）/ :143-148（排序）
//   AppDestination.kt:60-72（只有整页级 companion://settings，无 settings/<key> 路由）

@Suite("Settings 搜索归一化（对齐 CompanionSearchEngine）")
struct SettingsSearchNormalizerTests {
    @Test func normalizesFullWidthUmlautAndCase() {
        // 全角 U+FF01-FF5E 折算、ü/Ü 折成 v、统一小写（CompanionPinyinTable.kt:362-370）
        #expect(SettingsSearchNormalizer.normalize("ＱＱ") == "qq")
        #expect(SettingsSearchNormalizer.normalize("Über") == "vber")
        #expect(SettingsSearchNormalizer.normalize("Wi-Fi") == "wi-fi")
        #expect(SettingsSearchNormalizer.compact("Wi-Fi 家") == "wifi家")
    }

    @Test func tokenizeSplitsOnWhitespaceIncludingFullWidth() {
        // 全角空格 U+3000 也是分隔符（CompanionSearchEngine.kt:436-440）
        #expect(SettingsSearchNormalizer.tokenize("连接　状态") == ["连接", "状态"])
        #expect(SettingsSearchNormalizer.tokenize("IP 地址") == ["ip", "地址"])
        #expect(SettingsSearchNormalizer.tokenize("   ") == [])
        #expect(SettingsSearchNormalizer.tokenize("") == [])
    }

    @Test func editDistanceIsOneHandlesSingleEditOnly() {
        #expect(SettingsSearchNormalizer.editDistanceIsOne("诊段", "诊断"))
        #expect(SettingsSearchNormalizer.editDistanceIsOne("wiffi", "wifi"))
        #expect(SettingsSearchNormalizer.editDistanceIsOne("abc", "abc"))
        #expect(!SettingsSearchNormalizer.editDistanceIsOne("abcd", "wxyz"))
        #expect(!SettingsSearchNormalizer.editDistanceIsOne("ab", "xyz"))
    }
}

@Suite("Settings 搜索打分与排序（对齐五层打分）")
struct SettingsSearchScoringTests {
    @Test func blankQueryReturnsNothing() {
        #expect(SettingsSearchIndex.search("").isEmpty)
        #expect(SettingsSearchIndex.search("   ").isEmpty)
    }

    @Test func chineseTitlePrefixWinsAndPriorityBoostApplies() {
        let hits = SettingsSearchIndex.search("主题")
        #expect(hits.first?.entry.id == "app_theme_mode")
        #expect(hits.first?.matchKind == .titlePrefix)
        // 标题前缀 950 + Android priorityBoost 70
        #expect(hits.first?.score == 1020)
        #expect(hits.contains { $0.entry.id == "ios.appearance.themePresets" })
    }

    @Test func exactTitleGetsTopScoreAndIsTappable() {
        let hit = SettingsSearchIndex.search("退出配对").first
        #expect(hit?.entry.id == "conn_sign_out")
        #expect(hit?.matchKind == .titleExact)
        #expect(hit?.score == 1200)
        #expect(hit?.entry.isTappable == true)
    }

    @Test func asciiKeywordMatchesExactSynonym() {
        let hit = SettingsSearchIndex.search("IP").first
        #expect(hit?.entry.id == "conn_status")
        #expect(hit?.matchKind == .keyword)
        // 同义词等值 740（CompanionSearchEngine.kt:188-198）
        #expect(hit?.score == 740)
        #expect(hit?.reason == "关键词：ip")
    }

    @Test func numericKeywordMatchesInsideTitle() {
        let hit = SettingsSearchIndex.search("7").first
        #expect(hit?.entry.id == "app_accent_palette")
        #expect(hit?.matchKind == .titleContains)
        // 标题包含 760 + priorityBoost 55
        #expect(hit?.score == 815)
    }

    @Test func multiTokenRequiresAllTokensAndAddsWholeBonus() {
        let hits = SettingsSearchIndex.search("已配对 设备")
        #expect(hits.first?.entry.id == "conn_paired_devices")
        // 760 + 760 + 180（整串「已配对设备」包含命中且 >= 600，CompanionSearchEngine.kt:124-130）
        #expect(hits.first?.score == 1700)
        // AND 语义：只命中一个词的条目不出现
        #expect(!hits.contains { $0.entry.id == "conn_pairing" })
        #expect(SettingsSearchIndex.search("壁纸 心电图").isEmpty)
    }

    @Test func equalScoresBreakTieByIdAscending() {
        let hits = SettingsSearchIndex.search("壁纸")
        let ids = hits.map { $0.entry.id }
        guard let day = ids.firstIndex(of: "app_day_wallpaper"),
              let night = ids.firstIndex(of: "app_night_wallpaper") else {
            Issue.record("壁纸应命中日间与夜间两条壁纸条目")
            return
        }
        #expect(day < night)
    }

    @Test func fuzzyToleratesOneTypoInSynonym() {
        let hit = SettingsSearchIndex.search("诊段").first { $0.entry.id == "conn_diagnostics" }
        #expect(hit?.matchKind == .fuzzy)
        // 同义词 1 编辑距离 390 + priorityBoost 40
        #expect(hit?.score == 430)
        #expect(hit?.reason == "近似：诊断")
    }

    @Test func fuzzyToleratesAsciiTransposition() {
        let hit = SettingsSearchIndex.search("wiffi").first
        #expect(hit?.entry.id == "life_wifi_anchors")
        #expect(hit?.matchKind == .fuzzy)
        #expect(hit?.score == 390)
    }

    @Test func subsequenceMatchesAcrossTitleAndPenalizesSpan() {
        let hit = SettingsSearchIndex.search("连诊").first
        #expect(hit?.entry.id == "conn_diagnostics")
        #expect(hit?.matchKind == .subsequence)
        // 跨度 3、查询 2：340 - (3 - 2) * 18 = 322，加 priorityBoost 40
        #expect(hit?.score == 362)
    }

    @Test func notMigratedEntriesAreSearchableButNotTappable() {
        let hit = SettingsSearchIndex.search("已配对设备").first
        #expect(hit?.entry.id == "conn_paired_devices")
        #expect(hit?.entry.isTappable == false)
        #expect(hit?.entry.destination.notMigratedReason?.isEmpty == false)
    }

    @Test func resultsAreSortedByScoreDescending() {
        let hits = SettingsSearchIndex.search("连接")
        #expect(hits.count >= 2)
        for index in 1..<hits.count {
            #expect(hits[index - 1].score >= hits[index].score)
        }
    }

    @Test func limitCapsResultCount() {
        #expect(SettingsSearchIndex.search("连接", limit: 3).count == 3)
        #expect(SettingsSearchIndex.search("连接").count > 3)
    }
}

@Suite("Settings 搜索索引完备性（70 条 Android + 5 条 iOS 独有）")
struct SettingsSearchIndexIntegrityTests {
    @Test func entryCountsMatchRegistry() {
        // M20：iOS 独有项 3 → 5（追加 M19「桌面图标」「主题」两个子页条目）。
        #expect(SettingsSearchIndex.entries.count == 75)
        #expect(SettingsSearchIndex.entries.filter { $0.isAndroidAligned }.count == 70)
        #expect(SettingsSearchIndex.entries.filter { !$0.isAndroidAligned }.count == 5)
    }

    @Test func idsAreUnique() {
        let ids = SettingsSearchIndex.entries.map { $0.id }
        #expect(Set(ids).count == ids.count)
    }

    @Test func titlesAndKeywordsAreNeverEmpty() {
        for entry in SettingsSearchIndex.entries {
            #expect(!entry.title.isEmpty)
            #expect(!entry.keywords.isEmpty)
            #expect(entry.keywords.allSatisfy { !$0.isEmpty })
        }
    }

    @Test func notMigratedEntriesAreNotTappableAndSayWhy() {
        let blocked = SettingsSearchIndex.entries.filter { !$0.isTappable }
        #expect(!blocked.isEmpty)
        for entry in blocked {
            if case .notMigrated = entry.destination {
            } else {
                Issue.record("条目不可点却不是 notMigrated：\(entry.id)")
            }
            #expect(entry.subtitle.hasPrefix("未移植："))
        }
    }

    @Test func itemDestinationsPointAtRealRows() {
        // SettingsCatalog 是 SSOT；appearance.themePresets / appearance.location 是设置页里的
        // NavigationLink 行（不进 catalog，因为 catalog 只列「可内联改」的项），在此单列。
        var realIDs = Set(SettingsCatalog.allItems.map { $0.id })
        realIDs.insert("appearance.themePresets")
        realIDs.insert("appearance.location")
        realIDs.insert("appearance.appIcon")
        var linked = 0
        for entry in SettingsSearchIndex.entries {
            guard case .item(_, let itemID) = entry.destination else { continue }
            linked += 1
            #expect(realIDs.contains(itemID))
            #expect(entry.settingsItemID == itemID)
        }
        #expect(linked >= 8)
    }

    @Test func lookupByIdFindsEntries() {
        #expect(SettingsSearchIndex.entry(id: "conn_status")?.title == "小屋连接状态与地址")
        #expect(SettingsSearchIndex.entry(id: "missing.entry") == nil)
    }
}

@Suite("Settings 深链解析（整页级 companion://settings）")
struct SettingsDeepLinkTests {
    @Test func settingsHostOpensSettings() throws {
        let url = try #require(URL(string: "companion://settings"))
        #expect(SettingsDeepLink.parse(url) == .openSettings)
    }

    @Test func schemeAndHostAreCaseInsensitive() throws {
        let url = try #require(URL(string: "Companion://SETTINGS"))
        #expect(SettingsDeepLink.parse(url) == .openSettings)
    }

    @Test func otherCompanionHostsPassThrough() throws {
        let url = try #require(URL(string: "companion://pair?url=abc"))
        #expect(SettingsDeepLink.parse(url) == .passThrough(host: "pair"))
    }

    @Test func foreignSchemeIsDisplayableFailure() throws {
        let url = try #require(URL(string: "https://settings"))
        guard case .failure(let message) = SettingsDeepLink.parse(url) else {
            Issue.record("非 companion scheme 应返回 failure")
            return
        }
        #expect(!message.isEmpty)
        #expect(message.contains("companion://settings"))
    }

    @Test func missingHostIsDisplayableFailure() throws {
        let url = try #require(URL(string: "companion://"))
        guard case .failure(let message) = SettingsDeepLink.parse(url) else {
            Issue.record("缺主机名应返回 failure")
            return
        }
        #expect(!message.isEmpty)
    }
}

@Suite("Settings 搜索拼音层（对齐 CompanionSearchEngine L2）")
struct SettingsSearchPinyinTests {
    /// 索引文本里真实出现的汉字集合（标题/关键词/分区标题与副标题）。
    private func indexedHanzi() -> Set<Character> {
        var text = ""
        for entry in SettingsSearchIndex.entries {
            text += entry.title + " " + entry.keywords.joined(separator: " ")
            text += " " + entry.category.title + " " + entry.category.subtitle
        }
        return Set(text.filter { SettingsSearchIndex.isHanzi($0) })
    }

    @Test func pinyinTableCoversEveryIndexedHanzi() {
        // 覆盖口径：只覆盖索引汉字（非全字库）；索引新增表外汉字会让这条测试直接报出该字。
        let hanzi = indexedHanzi()
        #expect(hanzi.count >= 500, "索引汉字实际数量：\(hanzi.count)")
        let uncovered = hanzi.filter { SettingsPinyinTable.readings(of: $0).isEmpty }.sorted()
        #expect(uncovered.isEmpty, "拼音字表缺字：\(String(uncovered))")
        #expect(SettingsPinyinTable.indexedCharCount >= hanzi.count)
    }

    @Test func readingsFollowPrimaryAndPolyphoneOrder() {
        #expect(SettingsPinyinTable.readings(of: "主") == ["zhu"])
        #expect(SettingsPinyinTable.readings(of: "题") == ["ti"])
        // 上游 POLYPHONE_OVERRIDES 首读音优先（CompanionPinyinTable.kt:81/112）。
        #expect(SettingsPinyinTable.readings(of: "重").contains("zhong"))
        #expect(SettingsPinyinTable.readings(of: "重").contains("chong"))
        #expect(SettingsPinyinTable.readings(of: "解").first == "jie")
        // 上游表缺的索引用字（昵/驿）按普通话补在 polyphones。
        #expect(SettingsPinyinTable.readings(of: "昵") == ["ni"])
        #expect(SettingsPinyinTable.readings(of: "驿") == ["yi"])
    }

    @Test func profileBuildsFullAndInitialVariants() {
        let profile = SettingsPinyinTable.profile(for: "主题模式")
        #expect(profile.fullVariants.contains("zhutimoshi"))
        #expect(profile.initialsVariants.contains("ztms"))
        #expect(SettingsPinyinTable.profile(for: "ip 地址").fullVariants.contains("ipdizhi"))
    }

    @Test func fullPinyinMatchesTitle() {
        let hit = SettingsSearchIndex.search("zhuti").first { $0.entry.id == "app_theme_mode" }
        #expect(hit != nil)
        #expect(hit?.matchKind == .pinyinFull)
        #expect(hit?.titleHighlight != nil)
    }

    @Test func initialsMatchTitle() {
        let hit = SettingsSearchIndex.search("zt").first { $0.entry.id == "app_theme_mode" }
        #expect(hit?.matchKind == .pinyinInitials)
    }

    @Test func mixedHanziAndPinyinMatchesHybrid() {
        // Android 同名用例（CompanionSearchEngine.kt:242）："mb玻璃" → "毛玻璃"。
        let hit = SettingsSearchIndex.search("mb玻璃").first { $0.entry.id == "app_frosted_depth" }
        #expect(hit?.matchKind == .pinyinHybrid)
    }

    @Test func chineseTitleHitStillOutranksPinyinLayer() {
        // 中文标题 prefix（950）必须压过拼音层（880 上限），且 priorityBoost 参与排序。
        let hits = SettingsSearchIndex.search("主题")
        #expect(hits.first?.matchKind == .titlePrefix || hits.first?.matchKind == .titleExact)
        #expect(hits.first?.entry.id == "app_theme_mode")
    }
}

@Suite("Settings 搜索大白话同义簇（对齐 CompanionSearchEngine L3）")
struct SettingsSearchColloquialTests {
    @Test func clustersMirrorAndroidData() {
        #expect(SettingsColloquialClusters.clusterCount == 13)
        let peers = SettingsColloquialClusters.peers(of: "毛玻璃")
        #expect(peers.contains("主题"))
        #expect(peers.contains("配色"))
        #expect(!peers.contains("毛玻璃"))
        // token 长度 <2 不展开（CompanionSearchEngine.kt:432）。
        #expect(SettingsColloquialClusters.peers(of: "图").isEmpty)
        #expect(SettingsColloquialClusters.peers(of: "不存在的词").isEmpty)
    }

    @Test func colloquialPeerMatchesTitle() {
        // "续航" 不在任何条目标题/关键词里，经同簇 "电池" 命中标题（470 分档）。
        let hit = SettingsSearchIndex.search("续航").first { $0.entry.id == "priv_keep_alive_battery" }
        #expect(hit?.matchKind == .synonymCluster)
        // 簇内第一个命中的同簇词是「耗电」（关键词精确，440 分档），不是后面的「电池」（标题，470）。
        #expect(hit?.score == 440)
        #expect(hit?.reason == "相关：续航")
    }

    @Test func colloquialPeerMatchesKeyword() {
        // "收不到消息" 的同簇词 "断连" 只在 conn_diagnostics 关键词里（440 分档 + 40 boost）。
        let hit = SettingsSearchIndex.search("收不到消息").first { $0.entry.id == "conn_diagnostics" }
        #expect(hit?.matchKind == .synonymCluster)
        #expect(hit?.score == 480)
    }

    @Test func zeroJargonPhraseFindsTechnicalEntry() {
        // "不想被看到" → 同簇 "隐私" → 命中隐私说明标题。
        let hit = SettingsSearchIndex.search("不想被看到").first { $0.entry.id == "priv_disclosure" }
        #expect(hit?.matchKind == .synonymCluster)
    }
}

@Suite("Settings 搜索 M19 子页索引（图标 / 主题）")
struct SettingsSearchM19SubpageTests {
    @Test func appIconSubpageEntryIsTappableAndAnchored() {
        let entry = SettingsSearchIndex.entry(id: "ios.appearance.appIconPage")
        #expect(entry?.isTappable == true)
        #expect(entry?.destination == .item(.appearance, itemID: "appearance.appIcon"))
        #expect(entry?.settingsItemID == "appearance.appIcon")
        let hits = SettingsSearchIndex.search("桌面图标")
        #expect(hits.contains { $0.entry.id == "ios.appearance.appIconPage" })
        #expect(hits.contains { $0.entry.id == "app_icon_customizer" })
    }

    @Test func themeSubpageEntryIsTappableAndAnchored() {
        let entry = SettingsSearchIndex.entry(id: "ios.appearance.themePage")
        #expect(entry?.isTappable == true)
        #expect(entry?.destination == .item(.appearance, itemID: "appearance.themePresets"))
        let hits = SettingsSearchIndex.search("主题预设")
        #expect(hits.contains { $0.entry.id == "ios.appearance.themePage" })
        #expect(hits.contains { $0.entry.id == "ios.appearance.themePresets" })
    }
}
