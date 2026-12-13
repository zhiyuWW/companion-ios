import Foundation
import Testing
@testable import CompanionKit

// M13a 系统集成第一批（纯逻辑，无 UI / 无系统框架）：
// ② 本地通知策略/队列；⑤ GitHub Releases 解码与语义化版本比较；⑧ 本地搜索索引。

@Suite("System 本地通知策略")
struct CompanionNotificationTests {
    private func content(_ key: String = "gateway", title: String = "陪伴空间", body: String = "已重新连接") -> CompanionNotificationContent {
        CompanionNotificationContent(key: key, title: title, body: body)
    }

    @Test func disabledRejectsEvenWhenAuthorized() {
        let decision = CompanionNotificationPolicy.standard.decide(
            enabled: false,
            permission: .authorized,
            content: content(),
            delaySeconds: 5
        )
        #expect(decision == .reject(.notificationsDisabled))
    }

    @Test func notDeterminedPermissionRejects() {
        let decision = CompanionNotificationPolicy.standard.decide(
            enabled: true,
            permission: .notDetermined,
            content: content(),
            delaySeconds: 5
        )
        #expect(decision.rejection == .permissionNotDetermined)
    }

    @Test func deniedPermissionRejects() {
        let decision = CompanionNotificationPolicy.standard.decide(
            enabled: true,
            permission: .denied,
            content: content(),
            delaySeconds: 5
        )
        #expect(decision.rejection == .permissionDenied)
    }

    @Test func provisionalPermissionAllowsSilentDelivery() {
        let decision = CompanionNotificationPolicy.standard.decide(
            enabled: true,
            permission: .provisional,
            content: content(),
            delaySeconds: 5
        )
        guard case .schedule(let plan) = decision else {
            Issue.record("provisional 应当允许调度")
            return
        }
        #expect(plan.key == "gateway")
        #expect(plan.delaySeconds == 5)
    }

    @Test func emptyKeyOrTitleRejected() {
        let policy = CompanionNotificationPolicy.standard
        let emptyKey = policy.decide(enabled: true, permission: .authorized, content: content("  "), delaySeconds: 1)
        #expect(emptyKey.rejection == .emptyKey)
        let emptyTitle = policy.decide(enabled: true, permission: .authorized, content: content(title: " \n "), delaySeconds: 1)
        #expect(emptyTitle.rejection == .emptyTitle)
    }

    @Test func delayClippedToWindow() {
        let policy = CompanionNotificationPolicy.standard
        #expect(policy.clipDelay(-10) == 1)
        #expect(policy.clipDelay(0) == 1)
        #expect(policy.clipDelay(5) == 5)
        #expect(policy.clipDelay(100_000) == 3600)
        #expect(policy.clipDelay(.nan) == 1)
        #expect(policy.clipDelay(.infinity) == 1)
    }

    @Test func schedulePlanTrimsKeyAndTitle() {
        let decision = CompanionNotificationPolicy.standard.decide(
            enabled: true,
            permission: .authorized,
            content: CompanionNotificationContent(key: "  call ", title: " 通话 ", body: "进行中"),
            delaySeconds: 2
        )
        guard case .schedule(let plan) = decision else {
            Issue.record("应当可调度")
            return
        }
        #expect(plan.key == "call")
        #expect(plan.title == "通话")
        #expect(plan.body == "进行中")
    }

    @Test func queueReplacesSameKey() {
        var queue = CompanionNotificationQueue()
        let first = CompanionNotificationPlan(key: "call", title: "通话中", body: "", delaySeconds: 1)
        let second = CompanionNotificationPlan(key: "call", title: "通话结束", body: "", delaySeconds: 2)
        #expect(queue.enqueue(first) == .init(replaced: false, evictedKey: nil))
        let result = queue.enqueue(second)
        #expect(result.replaced == true)
        #expect(queue.pendingCount == 1)
        #expect(queue.plan(forKey: "call")?.title == "通话结束")
    }

    @Test func queueIsFIFOAtCapacity() {
        var queue = CompanionNotificationQueue(capacity: 2)
        queue.enqueue(.init(key: "a", title: "A", body: "", delaySeconds: 1))
        queue.enqueue(.init(key: "b", title: "B", body: "", delaySeconds: 1))
        let evicted = queue.enqueue(.init(key: "c", title: "C", body: "", delaySeconds: 1))
        #expect(evicted.evictedKey == "a")
        #expect(queue.pendingKeys == ["b", "c"])
    }

    @Test func queueKeepsInsertionOrderOnReplacement() {
        var queue = CompanionNotificationQueue()
        queue.enqueue(.init(key: "a", title: "A", body: "", delaySeconds: 1))
        queue.enqueue(.init(key: "b", title: "B", body: "", delaySeconds: 1))
        queue.enqueue(.init(key: "a", title: "A2", body: "", delaySeconds: 3))
        #expect(queue.pendingKeys == ["a", "b"])
        #expect(queue.plan(forKey: "a")?.delaySeconds == 3)
    }

    @Test func queueRemoveAndRemoveAll() {
        var queue = CompanionNotificationQueue()
        queue.enqueue(.init(key: "a", title: "A", body: "", delaySeconds: 1))
        queue.enqueue(.init(key: "b", title: "B", body: "", delaySeconds: 1))
        #expect(queue.remove(key: "a") == true)
        #expect(queue.remove(key: "a") == false)
        queue.removeAll()
        #expect(queue.pendingCount == 0)
    }

    @Test func policyRejectsNonPositiveWindowInputsSafely() {
        let policy = CompanionNotificationPolicy(minDelaySeconds: 0, maxDelaySeconds: 0.5)
        #expect(policy.minDelaySeconds == 1)
        #expect(policy.maxDelaySeconds >= policy.minDelaySeconds)
        #expect(policy.clipDelay(2) == 1)
    }

    // MARK: - M16a 通知业务联动（覆盖真实生产路径：事件映射 / 深链 target / 去重节流）

    @Test func callConnectedMapsToAndroidCallCopy() {
        guard case .deliver(let content, let delay) = CompanionNotificationEventMapper.directive(for: .callConnected(companionName: "小雨")) else {
            Issue.record("通话接通应投递通知")
            return
        }
        #expect(content.key == CompanionNotificationEventMapper.callActiveKey)
        #expect(content.title == "正在与小雨通话")
        #expect(content.body == "全双工语音连线中 · 支持返回画中画")
        #expect(content.target == .call)
        #expect(delay == 1)
        // 深链 target 必须透传进投递计划（系统适配器据此写 userInfo）。
        let decision = CompanionNotificationPolicy.standard.decide(
            enabled: true,
            permission: .authorized,
            content: content,
            delaySeconds: delay
        )
        guard case .schedule(let plan) = decision else {
            Issue.record("授权后应可调度")
            return
        }
        #expect(plan.target == .call)
        #expect(plan.key == CompanionNotificationEventMapper.callActiveKey)
    }

    @Test func callConnectedFallsBackWhenCompanionNameBlank() {
        guard case .deliver(let content, _) = CompanionNotificationEventMapper.directive(for: .callConnected(companionName: "   ")) else {
            Issue.record("空昵称也应投递（回落默认称呼）")
            return
        }
        #expect(content.title == "正在与陪伴伙伴通话")
    }

    @Test func callEndedCancelsFixedCallKey() {
        #expect(CompanionNotificationEventMapper.directive(for: .callEnded) == .cancel(keys: ["call-active"]))
        #expect(CompanionNotificationEventMapper.cancelKeys(for: .callEnded) == [CompanionNotificationEventMapper.callActiveKey])
        #expect(CompanionNotificationEventMapper.cancelKeys(for: .callConnected(companionName: "小雨")).isEmpty)
    }

    @Test func gatewayEventsKeepM13aCopyAndHomeTarget() {
        guard case .deliver(let reconnected, _) = CompanionNotificationEventMapper.directive(for: .gatewayConnected) else {
            Issue.record("网关恢复应投递")
            return
        }
        #expect(reconnected.key == "gateway-reconnected")
        #expect(reconnected.title == "已重新连接陪伴网关")
        #expect(reconnected.body == "首页状态已恢复。")
        #expect(reconnected.target == .home)
        guard case .deliver(let disconnected, _) = CompanionNotificationEventMapper.directive(for: .gatewayDisconnected) else {
            Issue.record("网关中断应投递")
            return
        }
        #expect(disconnected.key == "gateway-disconnected")
        #expect(disconnected.title == "陪伴网关连接中断")
    }

    @Test func throttleSuppressesSameKeyWithinInterval() {
        var throttle = CompanionNotificationThrottle.standard
        // call-active 规则 60s：第一次放行，60s 内抑制，超过后再放行。
        #expect(throttle.admit(key: CompanionNotificationEventMapper.callActiveKey, fingerprint: "A|B", now: 100) == true)
        #expect(throttle.admit(key: CompanionNotificationEventMapper.callActiveKey, fingerprint: "A|C", now: 159) == false)
        #expect(throttle.admit(key: CompanionNotificationEventMapper.callActiveKey, fingerprint: "A|B", now: 161) == true)
    }

    @Test func throttleDedupesIdenticalContentAcrossKeys() {
        var throttle = CompanionNotificationThrottle.standard
        #expect(throttle.admit(key: "gateway-reconnected", fingerprint: "同名|同文", now: 10) == true)
        // 不同 key、同内容，且在上一条被投递后立刻到达 → 跨 key 去重。
        #expect(throttle.admit(key: "gateway-disconnected", fingerprint: "同名|同文", now: 20) == false)
        // 窗口外同内容重新放行。
        #expect(throttle.admit(key: "gateway-disconnected", fingerprint: "同名|同文", now: 60) == true)
    }

    @Test func throttleKeepsDifferentKeysIndependent() {
        var throttle = CompanionNotificationThrottle(defaultRule: .init(minimumInterval: 30), duplicateWindow: 0)
        #expect(throttle.admit(key: "a", fingerprint: "x", now: 1) == true)
        #expect(throttle.admit(key: "b", fingerprint: "y", now: 2) == true)
        #expect(throttle.admit(key: "a", fingerprint: "z", now: 3) == false)
        throttle.reset()
        #expect(throttle.admit(key: "a", fingerprint: "z", now: 4) == true)
    }

    @Test func throttleSanitizesNonFiniteWindows() {
        let throttle = CompanionNotificationThrottle(
            defaultRule: .init(minimumInterval: -10),
            duplicateWindow: .nan
        )
        #expect(throttle.defaultRule.minimumInterval == 0)
        #expect(throttle.duplicateWindow == 30)
    }
}

@Suite("System 更新检查")
struct AppUpdateCheckerTests {
    private let configured = AppUpdateSource(owner: "example-owner", repository: "example-repo")

    @Test func unconfiguredSourceNeverChecks() {
        #expect(AppUpdateSource.unconfigured.isConfigured == false)
        #expect(AppUpdateSource.unconfigured.releasesListURL() == nil)
        let result = AppUpdateChecker.evaluate(
            currentVersion: "0.1.0",
            releases: [GitHubRelease(tagName: "v9.9.9", htmlURL: "https://example.invalid/r")],
            source: .unconfigured
        )
        #expect(result == .notConfigured)
    }

    @Test func decodesSnakeCaseFixtureAndIgnoresUnknownFields() throws {
        let json = """
        [
          {
            "tag_name": "v0.2.0",
            "html_url": "https://example.invalid/releases/v0.2.0",
            "draft": false,
            "prerelease": false,
            "name": "0.2.0",
            "unknown_field": { "nested": true }
          },
          {
            "tag_name": "v0.3.0-beta.1",
            "html_url": "https://example.invalid/releases/beta"
          }
        ]
        """
        let releases = try AppUpdateChecker.decodeReleases(from: Data(json.utf8))
        #expect(releases.count == 2)
        #expect(releases[0].tagName == "v0.2.0")
        #expect(releases[0].htmlURL == "https://example.invalid/releases/v0.2.0")
        #expect(releases[0].name == "0.2.0")
        #expect(releases[0].prerelease == false)
        #expect(releases[1].draft == false)
        #expect(releases[1].prerelease == false)
        #expect(releases[1].publishedAt == nil)
    }

    @Test func semanticVersionParsingAndOrdering() {
        #expect(SemanticVersion("v0.1.0") == SemanticVersion("0.1.0"))
        #expect(SemanticVersion("1.2") == SemanticVersion("1.2.0"))
        #expect(SemanticVersion("1.10.0")! > SemanticVersion("1.9.9")!)
        #expect(SemanticVersion("2.0.0")! > SemanticVersion("1.99.99")!)
        #expect(SemanticVersion("not-a-version") == nil)
        #expect(SemanticVersion("") == nil)
        #expect(SemanticVersion("v") == nil)
    }

    @Test func newerStableReleaseIsUpdate() {
        let releases = [
            GitHubRelease(tagName: "v0.1.0", htmlURL: "https://example.invalid/r/010"),
            GitHubRelease(tagName: "v0.2.0", htmlURL: "https://example.invalid/r/020")
        ]
        let result = AppUpdateChecker.evaluate(currentVersion: "0.1.0", releases: releases, source: configured)
        #expect(result == .updateAvailable(
            current: "0.1.0",
            latest: "0.2.0",
            tag: "v0.2.0",
            releaseURL: "https://example.invalid/r/020"
        ))
    }

    @Test func equalOrOlderReleasesAreUpToDate() {
        let releases = [
            GitHubRelease(tagName: "v0.1.0", htmlURL: "https://example.invalid/r/010"),
            GitHubRelease(tagName: "v0.0.9", htmlURL: "https://example.invalid/r/009")
        ]
        #expect(AppUpdateChecker.evaluate(currentVersion: "0.1.0", releases: releases, source: configured) == .upToDate(current: "0.1.0"))
    }

    @Test func draftsAndPrereleasesAreIgnored() {
        let releases = [
            GitHubRelease(tagName: "v1.0.0", htmlURL: "https://example.invalid/r/100", draft: true),
            GitHubRelease(tagName: "v1.1.0", htmlURL: "https://example.invalid/r/110", prerelease: true),
            GitHubRelease(tagName: "v0.2.0", htmlURL: "https://example.invalid/r/020")
        ]
        let result = AppUpdateChecker.evaluate(currentVersion: "0.1.0", releases: releases, source: configured)
        #expect(result == .updateAvailable(current: "0.1.0", latest: "0.2.0", tag: "v0.2.0", releaseURL: "https://example.invalid/r/020"))
    }

    @Test func emptyReleaseListIsUpToDate() {
        #expect(AppUpdateChecker.evaluate(currentVersion: "0.1.0", releases: [], source: configured) == .upToDate(current: "0.1.0"))
    }

    @Test func invalidCurrentVersionReported() {
        let result = AppUpdateChecker.evaluate(
            currentVersion: "abc",
            releases: [GitHubRelease(tagName: "v1.0.0", htmlURL: "https://example.invalid/r")],
            source: configured
        )
        #expect(result == .invalidCurrentVersion)
    }

    @Test func releaseURLIsBuiltFromConfiguredCoordinatesOnly() {
        let url = configured.releasesListURL()
        #expect(url?.host == "api.github.com")
        #expect(url?.path == "/repos/example-owner/example-repo/releases")
        #expect(AppUpdateSource.unconfigured.releasesListURL() == nil)
    }
}

@Suite("System 本地搜索索引")
struct CompanionSearchIndexTests {
    private func makeIndex() -> CompanionSearchIndex {
        CompanionSearchIndex(entries: [
            SearchEntry(id: "page.map", title: "地图", subtitle: "打开电脑端地图插件页面", keywords: ["室内", "位置"], group: "页面"),
            SearchEntry(id: "page.call", title: "语音通话", subtitle: "实时语音通话", keywords: ["通话", "麦克风"], group: "页面"),
            SearchEntry(id: "setting.theme", title: "主题模式", subtitle: "跟随系统 / 浅色 / 深色", keywords: ["主题", "外观"], group: "设置"),
            SearchEntry(id: "setting.accent", title: "主题色板", subtitle: "4 个基础预设", keywords: ["配色", "外观"], group: "设置"),
            SearchEntry(id: "page.about", title: "关于与更新", subtitle: "版本、开源许可与更新检查", keywords: ["关于", "版本"], group: "页面")
        ])
    }

    @Test func emptyQueryReturnsNothing() {
        let index = makeIndex()
        #expect(index.search("").isEmpty)
        #expect(index.search("   \n").isEmpty)
    }

    @Test func chineseSubstringMatchesWithoutTokenization() {
        let matches = makeIndex().search("图")
        #expect(matches.first?.entry.id == "page.map")
        // 「房间」类词未出现的条目不应命中
        #expect(makeIndex().search("房间").isEmpty)
    }

    @Test func exactTitleOutranksLongerContainsTitle() {
        let index = CompanionSearchIndex(entries: [
            SearchEntry(id: "a", title: "地图", group: "页面"),
            SearchEntry(id: "b", title: "打开地图", group: "页面")
        ])
        let matches = index.search("地图")
        #expect(matches.first?.entry.id == "a")
        #expect(matches.count == 2)
        #expect(matches[0].score > matches[1].score)
    }

    @Test func titlePrefixOutranksContains() {
        let index = CompanionSearchIndex(entries: [
            SearchEntry(id: "prefix", title: "地图设置", group: "页面"),
            SearchEntry(id: "contains", title: "打开地图", group: "页面")
        ])
        let matches = index.search("地图")
        #expect(matches.map(\.entry.id) == ["prefix", "contains"])
    }

    @Test func keywordHitIsBelowTitleHit() {
        let index = CompanionSearchIndex(entries: [
            SearchEntry(id: "title", title: "通话", group: "页面"),
            SearchEntry(id: "keyword", title: "语音", keywords: ["通话"], group: "页面")
        ])
        let matches = index.search("通话")
        #expect(matches.map(\.entry.id) == ["title", "keyword"])
        #expect(matches.first?.field == .title)
        #expect(matches.last?.field == .keyword)
    }

    @Test func asciiCaseInsensitive() {
        let index = CompanionSearchIndex(entries: [SearchEntry(id: "a", title: "Map Stage", group: "页面")])
        #expect(index.search("map").first?.entry.id == "a")
        #expect(index.search("STAGE").first?.entry.id == "a")
    }

    @Test func multiTermQueryRequiresAllTerms() {
        let index = CompanionSearchIndex(entries: [
            SearchEntry(id: "both", title: "主题模式", keywords: ["外观"], group: "设置"),
            SearchEntry(id: "one", title: "主题模式", group: "设置"),
            SearchEntry(id: "other", title: "地图", keywords: ["外观"], group: "页面")
        ])
        #expect(index.search("主题 外观").map(\.entry.id) == ["both"])
    }

    @Test func subtitleAndGroupMatches() {
        let index = CompanionSearchIndex(entries: [
            SearchEntry(id: "a", title: "地图", subtitle: "室内平面图", group: "页面"),
            SearchEntry(id: "b", title: "语音通话", group: "设置")
        ])
        #expect(index.search("平面图").first?.entry.id == "a")
        #expect(index.search("设置").first?.entry.id == "b")
    }

    @Test func limitAndDeterministicTieBreak() {
        let index = CompanionSearchIndex(entries: [
            SearchEntry(id: "b", title: "设置 B", group: "页面"),
            SearchEntry(id: "a", title: "设置 B", group: "页面"),
            SearchEntry(id: "c", title: "设置 B", group: "页面")
        ])
        let matches = index.search("设置", limit: 2)
        #expect(matches.count == 2)
        #expect(matches.map(\.entry.id) == ["a", "b"])
        #expect(index.search("设置", limit: 0).isEmpty)
    }

    @Test func normalizationCollapsesWhitespaceAndCase() {
        #expect(CompanionSearchIndex.normalized("  Map   STAGE  ") == "map stage")
        #expect(CompanionSearchIndex.normalized("主题   模式") == "主题 模式")
    }
}


// M13b 系统集成第二批（纯逻辑，无 UI / 无系统框架）：
// ⑥ App 图标目录与切换计划；⑦ OKLCH 主题引擎；④ 定位授权与定位点校验。

@Suite("System App 图标与切换计划")
struct CompanionAppIconTests {
    @Test func ninePresetsWithDefaultHavingNoAlternateName() {
        #expect(CompanionAppIcon.allCases.count == 9)
        #expect(CompanionAppIcon.botanical.alternateIconName == nil)
        #expect(CompanionAppIcon.botanical.alternateInfoPlistKey == nil)
        #expect(CompanionAppIcon.allCases.filter { $0.alternateIconName != nil }.count == 8)
    }

    @Test func alternateNamesAndPlistKeysAreOneToOne() {
        let names = CompanionAppIcon.allCases.compactMap(\.alternateIconName)
        #expect(Set(names).count == names.count)
        #expect(names.count == 8)
        for icon in CompanionAppIcon.allCases {
            guard let name = icon.alternateIconName, let key = icon.alternateInfoPlistKey else { continue }
            #expect(name.hasPrefix("AppIcon-"))
            #expect(key == String(name.dropFirst("AppIcon-".count)))
            #expect(!key.isEmpty)
        }
    }

    @Test func resolveUnknownOrEmptyFallsBackToDefault() {
        #expect(CompanionAppIcon.resolve(storedID: "kazusa_companion") == .kazusaCompanion)
        #expect(CompanionAppIcon.resolve(storedID: "no_such_icon") == .botanical)
        #expect(CompanionAppIcon.resolve(storedID: nil) == .botanical)
        #expect(CompanionAppIcon.resolve(storedID: "") == .botanical)
    }

    @Test func plannerReturnsUnchangedForSameIcon() {
        #expect(AppIconSwitchPlanner().action(current: .minimal, target: .minimal) == .unchanged)
    }

    @Test func plannerSetsAlternateNameWhenLeavingDefault() {
        #expect(AppIconSwitchPlanner().action(current: .botanical, target: .warmPaper) == .setAlternate("AppIcon-WarmPaper"))
        #expect(AppIconSwitchPlanner().action(current: .blossom, target: .kazusaCompanion) == .setAlternate("AppIcon-KazusaCompanion"))
    }

    @Test func plannerResetsToPrimaryWhenTargetingDefault() {
        #expect(AppIconSwitchPlanner().action(current: .starlight, target: .botanical) == .resetToPrimary)
    }

    @Test func selectionCodableUsesSnakeCaseIconID() throws {
        let data = try JSONEncoder().encode(AppIconSelection(icon: .terracotta))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"icon_id\""))
        #expect(!text.contains("iconId"))
        let decoded = try JSONDecoder().decode(AppIconSelection.self, from: data)
        #expect(decoded.icon == .terracotta)
        #expect(AppIconSelection.storageKey == "companion.appIcon.selected")
    }

    @Test func everyIconHasCopyAndInRangeColors() {
        for icon in CompanionAppIcon.allCases {
            #expect(!icon.title.isEmpty)
            #expect(!icon.subtitle.isEmpty)
            for hex in [icon.backgroundColorHex, icon.haloColorHex, icon.leafColorHex, icon.starColorHex, icon.notificationAccentHex] {
                #expect(hex <= 0xFF_FFFF)
            }
        }
    }
}

@Suite("System OKLCH 主题引擎")
struct CompanionThemeEngineTests {
    private let referenceColors: [UInt32] = [0xFF0000, 0x00FF00, 0x0000FF, 0x2D6A4F, 0x9F3D5E, 0xC4B0F7, 0x808080]

    @Test func whiteIsNeutralAtUnitLightness() {
        let lab = CompanionColorScience.sRGBToOKLab(SRGBColor(hex: 0xFFFFFF))
        #expect(abs(lab.l - 1) < 1e-6)
        #expect(abs(lab.a) < 1e-6)
        #expect(abs(lab.b) < 1e-6)
    }

    @Test func midGrayMatchesReferenceLightness() {
        let lab = CompanionColorScience.sRGBToOKLab(SRGBColor(hex: 0x808080))
        #expect(abs(lab.l - 0.5998708017) < 1e-6)
        let half = CompanionColorScience.sRGBToOKLab(SRGBColor(red: 0.5, green: 0.5, blue: 0.5))
        #expect(abs(half.l - 0.5981807266) < 1e-6)
    }

    @Test func primaryColorReferencesMatchUpstreamFormula() {
        let red = CompanionColorScience.sRGBToOKLCH(SRGBColor(hex: 0xFF0000))
        #expect(abs(red.l - 0.6279553606) < 1e-6)
        #expect(abs(red.c - 0.2576833077) < 1e-6)
        #expect(abs(red.h - 29.2338851923) < 1e-4)

        let green = CompanionColorScience.sRGBToOKLCH(SRGBColor(hex: 0x00FF00))
        #expect(abs(green.l - 0.8664396115) < 1e-6)
        #expect(abs(green.c - 0.2948272403) < 1e-6)
        #expect(abs(green.h - 142.4953388878) < 1e-4)

        let blue = CompanionColorScience.sRGBToOKLCH(SRGBColor(hex: 0x0000FF))
        #expect(abs(blue.l - 0.4520137184) < 1e-6)
        #expect(abs(blue.c - 0.3132143717) < 1e-6)
        #expect(abs(blue.h - 264.0520206381) < 1e-4)
    }

    @Test func hueIsNormalizedIntoZeroTo360() {
        #expect(OKLCHColor(l: 0.5, c: 0.1, h: -30).h == 330)
        #expect(OKLCHColor(l: 0.5, c: 0.1, h: 390).h == 30)
        #expect(OKLCHColor(l: 0.5, c: 0.1, h: 720).h == 0)
        #expect(OKLCHColor(l: 0.5, c: 0.1, h: 359).h == 359)
        #expect(OKLCHColor(l: 0.5, c: 0.1, h: .nan).h == 0)
    }

    @Test func oklchToSRGBRoundTripIsStable() {
        for hex in referenceColors {
            let original = SRGBColor(hex: hex)
            let restored = CompanionColorScience.oklchToSRGB(CompanionColorScience.sRGBToOKLCH(original))
            #expect(abs(restored.red - original.red) < 1e-6)
            #expect(abs(restored.green - original.green) < 1e-6)
            #expect(abs(restored.blue - original.blue) < 1e-6)
        }
    }

    @Test func outOfGamutChromaIsClippedWithoutChangingHue() {
        let vivid = OKLCHColor(l: 0.5, c: 0.4, h: 150)
        let clipped = CompanionColorScience.sRGBToOKLCH(CompanionColorScience.oklchToSRGB(vivid))
        #expect(clipped.c < 0.4)
        #expect(abs(clipped.l - 0.5) < 0.02)
        #expect(abs(clipped.h - 150) < 1)
        let out = CompanionColorScience.oklchToSRGB(vivid)
        #expect(out.red >= 0 && out.red <= 1)
        #expect(out.green >= 0 && out.green <= 1)
        #expect(out.blue >= 0 && out.blue <= 1)
    }

    @Test func contrastRatioMatchesWCAG() {
        let white = SRGBColor(hex: 0xFFFFFF)
        let black = SRGBColor(hex: 0x000000)
        #expect(abs(CompanionColorScience.relativeLuminance(white) - 1) < 1e-9)
        #expect(abs(CompanionColorScience.relativeLuminance(black)) < 1e-9)
        #expect(abs(CompanionColorScience.contrastRatio(white, black) - 21) < 1e-9)
        #expect(abs(CompanionColorScience.contrastRatio(white, white) - 1) < 1e-9)
    }

    @Test func eightThemesCoverSevenStaticPlusOneDynamic() {
        #expect(CompanionTheme.allCases.count == 8)
        #expect(CompanionTheme.allCases.filter { !$0.isDynamic }.count == 7)
        for theme in CompanionTheme.allCases where !theme.isDynamic {
            #expect(theme.lightAccentHex != nil)
            #expect(theme.darkAccentHex != nil)
            #expect(theme.lightSoftHex != nil)
            #expect(theme.darkSoftHex != nil)
        }
        #expect(CompanionTheme.avatarDynamic.lightAccentHex == nil)
    }

    @Test func staticPalettesReuseUpstreamHexValues() {
        for theme in CompanionTheme.allCases where !theme.isDynamic {
            let light = CompanionThemeEngine.staticPalette(theme: theme, isDark: false)
            let dark = CompanionThemeEngine.staticPalette(theme: theme, isDark: true)
            #expect(light.accentPrimary.hex == theme.lightAccentHex)
            #expect(light.accentSoft.hex == theme.lightSoftHex)
            #expect(dark.accentPrimary.hex == theme.darkAccentHex)
            #expect(dark.accentSoft.hex == theme.darkSoftHex)
        }
    }

    @Test func dynamicThemeWithoutSeedFallsBackToBotanical() {
        let fallback = CompanionThemeEngine.palette(for: .avatarDynamic, isDark: false)
        let botanical = CompanionThemeEngine.staticPalette(theme: .botanicalJade, isDark: false)
        #expect(fallback == botanical)
    }

    @Test func dynamicPaletteMeetsContrastFloors() {
        let seeds: [UInt32] = [0xE8A87C, 0x2D6A4F, 0x9F3D5E, 0x808080, 0x1F5B8C]
        for seed in seeds {
            let light = CompanionThemeEngine.dynamicPalette(seed: SRGBColor(hex: seed), isDark: false)
            #expect(CompanionColorScience.contrastRatio(light.accentPrimary, CompanionThemeEngine.lightCard) >= 5.2 - 1e-9)
            #expect(CompanionColorScience.contrastRatio(light.accentPrimary, light.accentOnPrimary) >= 4.5 - 1e-9)

            let dark = CompanionThemeEngine.dynamicPalette(seed: SRGBColor(hex: seed), isDark: true)
            #expect(CompanionColorScience.contrastRatio(dark.accentPrimary, CompanionThemeEngine.darkCard) >= 5.6 - 1e-9)
            #expect(CompanionColorScience.contrastRatio(dark.accentPrimary, dark.accentOnPrimary) >= 4.5 - 1e-9)
        }
    }

    @Test func dynamicPaletteIsDeterministicAndInRange() {
        let seed = SRGBColor(hex: 0xE8A87C)
        let first = CompanionThemeEngine.dynamicPalette(seed: seed, isDark: true)
        let second = CompanionThemeEngine.dynamicPalette(seed: seed, isDark: true)
        #expect(first == second)
        for color in [first.accentPrimary, first.accentOnPrimary, first.accentSoft, first.accentBorder] {
            #expect((0...1).contains(color.red) && (0...1).contains(color.green) && (0...1).contains(color.blue))
        }
    }

    @Test func achromaticSeedUsesMonochromeFallbackHue() {
        let neutral = CompanionThemeEngine.dynamicPalette(seed: SRGBColor(hex: 0x808080), isDark: false)
        let lch = CompanionColorScience.sRGBToOKLCH(neutral.accentPrimary)
        #expect(abs(lch.h - CompanionThemeEngine.monochromeFallbackHue) < 1)
        #expect(lch.c <= 0.032)
    }

    @Test func themePreferenceRoundTripUsesSnakeCaseSeedHex() throws {
        let data = try JSONEncoder().encode(ThemePreference(theme: .avatarDynamic, seedHex: 0x2D6A4F))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"seed_hex\""))
        #expect(!text.contains("seedHex"))
        let decoded = try JSONDecoder().decode(ThemePreference.self, from: data)
        #expect(decoded == ThemePreference(theme: .avatarDynamic, seedHex: 0x2D6A4F))
        #expect(ThemePreference.storageKey == "companion.theme.preference")
        #expect(decoded.palette(isDark: false) == CompanionThemeEngine.dynamicPalette(seed: SRGBColor(hex: 0x2D6A4F), isDark: false))
    }
}

@Suite("System 定位授权与定位点校验")
struct CompanionLocationTests {
    private var now: Date { Date(timeIntervalSince1970: 1_700_000_000) }

    private func fix(
        latitude: Double = 31.2304,
        longitude: Double = 121.4737,
        accuracy: Double = 10,
        age: TimeInterval = 0
    ) -> CompanionLocationFix {
        CompanionLocationFix(
            latitude: latitude,
            longitude: longitude,
            horizontalAccuracy: accuracy,
            timestamp: now.addingTimeInterval(-age)
        )
    }

    @Test func onlyNotDeterminedCanRequestAuthorization() {
        #expect(CompanionLocationAuthorization.notDetermined.canRequestAuthorization)
        for status in CompanionLocationAuthorization.allCases where status != .notDetermined {
            #expect(!status.canRequestAuthorization)
        }
    }

    @Test func deniedAndRestrictedNeedSettingsRedirect() {
        #expect(CompanionLocationAuthorization.denied.needsSettingsRedirect)
        #expect(CompanionLocationAuthorization.restricted.needsSettingsRedirect)
        #expect(!CompanionLocationAuthorization.authorizedWhenInUse.needsSettingsRedirect)
        #expect(!CompanionLocationAuthorization.notDetermined.needsSettingsRedirect)
    }

    @Test func authorizedStatesAreRecognized() {
        #expect(CompanionLocationAuthorization.authorizedWhenInUse.isAuthorized)
        #expect(CompanionLocationAuthorization.authorizedAlways.isAuthorized)
        #expect(!CompanionLocationAuthorization.denied.isAuthorized)
        #expect(!CompanionLocationAuthorization.restricted.isAuthorized)
        #expect(!CompanionLocationAuthorization.notDetermined.isAuthorized)
        #expect(!CompanionLocationAuthorization.unknown.isAuthorized)
    }

    @Test func coreLocationRawValuesMapToAuthorizationStates() {
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: 0) == .notDetermined)
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: 1) == .restricted)
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: 2) == .denied)
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: 3) == .authorizedAlways)
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: 4) == .authorizedWhenInUse)
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: 9) == .unknown)
        #expect(CompanionLocationAuthorization(clAuthorizationStatusRawValue: -1) == .unknown)
    }

    @Test func plannerDerivesActionFromAuthorizationState() {
        let planner = CompanionLocationRequestPlanner()
        #expect(planner.action(for: .notDetermined) == .requestAuthorization)
        #expect(planner.action(for: .authorizedWhenInUse) == .requestSingleFix)
        #expect(planner.action(for: .authorizedAlways) == .requestSingleFix)
        #expect(planner.action(for: .denied) == .openSettings)
        #expect(planner.action(for: .restricted) == .openSettings)
        guard case .blocked(let reason) = planner.action(for: .unknown) else {
            Issue.record("unknown 状态应返回 blocked")
            return
        }
        #expect(!reason.isEmpty)
        guard case .blocked = planner.action(for: .authorizedWhenInUse, hasActiveRequest: true) else {
            Issue.record("已有进行中请求时应返回 blocked")
            return
        }
    }

    @Test func outOfRangeCoordinatesAreRejected() {
        #expect(CompanionLocationFixValidator.rejection(for: fix(latitude: 90.5), gate: .upload, now: now) == .latitudeOutOfRange)
        #expect(CompanionLocationFixValidator.rejection(for: fix(latitude: -91), gate: .upload, now: now) == .latitudeOutOfRange)
        #expect(CompanionLocationFixValidator.rejection(for: fix(longitude: 180.5), gate: .upload, now: now) == .longitudeOutOfRange)
        #expect(CompanionLocationFixValidator.rejection(for: fix(longitude: -181), gate: .upload, now: now) == .longitudeOutOfRange)
        #expect(CompanionLocationFixValidator.rejection(for: fix(latitude: 90, longitude: 180), gate: .upload, now: now) == nil)
    }

    @Test func nonFiniteCoordinatesAreRejected() {
        #expect(CompanionLocationFixValidator.rejection(for: fix(latitude: .nan), gate: .upload, now: now) == .coordinateNotFinite)
        #expect(CompanionLocationFixValidator.rejection(for: fix(longitude: .infinity), gate: .upload, now: now) == .coordinateNotFinite)
        #expect(CompanionLocationFixValidator.rejection(for: fix(latitude: -.infinity), gate: .acquisition, now: now) == .coordinateNotFinite)
    }

    @Test func uploadGateRejectsStaleFixBeyondTenMinutes() {
        #expect(CompanionLocationFixValidator.rejection(for: fix(age: 599), gate: .upload, now: now) == nil)
        #expect(CompanionLocationFixValidator.rejection(for: fix(age: 601), gate: .upload, now: now) != nil)
        guard case .tooOld = CompanionLocationFixValidator.rejection(for: fix(age: 601), gate: .upload, now: now) else {
            Issue.record("超过 600s 应判 tooOld")
            return
        }
        guard case .timestampInFuture = CompanionLocationFixValidator.rejection(for: fix(age: -601), gate: .upload, now: now) else {
            Issue.record("未来超过 600s 应判 timestampInFuture")
            return
        }
        #expect(CompanionLocationFixValidator.rejection(for: fix(accuracy: 5000), gate: .upload, now: now) == nil)
    }

    @Test func acquisitionGateEnforcesAccuracyAndFreshness() {
        #expect(CompanionLocationFixValidator.rejection(for: fix(accuracy: 50), gate: .acquisition, now: now) == nil)
        #expect(CompanionLocationFixValidator.rejection(for: fix(accuracy: 51), gate: .acquisition, now: now) == .accuracyExceedsLimit(50))
        #expect(CompanionLocationFixValidator.rejection(for: fix(accuracy: 0), gate: .acquisition, now: now) == .accuracyInvalid)
        #expect(CompanionLocationFixValidator.rejection(for: fix(accuracy: -3), gate: .acquisition, now: now) == .accuracyInvalid)
        #expect(CompanionLocationFixValidator.rejection(for: fix(age: 9), gate: .acquisition, now: now) == nil)
        guard case .tooOld = CompanionLocationFixValidator.rejection(for: fix(age: 11), gate: .acquisition, now: now) else {
            Issue.record("超过 10s 应判 tooOld")
            return
        }
        guard case .timestampInFuture = CompanionLocationFixValidator.rejection(for: fix(age: -6), gate: .acquisition, now: now) else {
            Issue.record("未来超过 5s 应判 timestampInFuture")
            return
        }
        #expect(CompanionLocationFixValidator.isAcceptable(fix(age: -5), gate: .acquisition, now: now))
    }

    @Test func rejectionAndStatusCopyAreChineseAndExplicit() {
        let rejections: [CompanionLocationFixRejection] = [
            .coordinateNotFinite, .latitudeOutOfRange, .longitudeOutOfRange,
            .accuracyInvalid, .accuracyExceedsLimit(50), .tooOld(700), .timestampInFuture(700)
        ]
        for rejection in rejections {
            #expect(!rejection.message.isEmpty)
            #expect(rejection.message.contains("定位") || rejection.message.contains("经纬度") || rejection.message.contains("精度"))
        }
        for status in CompanionLocationAuthorization.allCases {
            #expect(!status.statusMessage.isEmpty)
            #expect(status.statusMessage.contains("定位"))
        }
        #expect(CompanionLocationAuthorization.usageScopeNote.contains("陪伴网关"))
    }
}
