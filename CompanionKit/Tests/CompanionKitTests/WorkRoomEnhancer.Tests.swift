import Foundation
import Testing
@testable import CompanionKit

/// M30 一起工作 Web 视觉增强（A3）：逐字移植 Android `WorkRoomWebEnhancer.kt:13` 的 JS/CSS 生成、
/// persona slug 判定、同源注入闸门。上游出处见各断言注释（D8）。

@Suite("一起工作增强脚本逐字对齐（M30）")
struct WorkRoomEnhancerScriptTests {
    @Test func styleElementIDMatchesUpstream() {
        // WorkRoomWebEnhancer.kt:23 const val STYLE_ELEMENT_ID = "companion-android-work-polish"
        #expect(WorkRoomWebEnhancer.styleElementID == "companion-android-work-polish")
    }

    @Test func scriptIsStableIIFE() {
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "林晚", isDark: false)
        #expect(script.hasPrefix("(function() {"))
        #expect(script.hasSuffix("})();"))
    }

    @Test func scriptCarriesPolishMarkers() {
        // 上游 V123UiSyncAndTilesTest.kt:381-387 断言：STYLE_ELEMENT_ID / nowrap / 999px / work-context-list
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "林晚", isDark: false)
        #expect(script.contains(WorkRoomWebEnhancer.styleElementID))
        #expect(script.contains("white-space: nowrap"))
        #expect(script.contains("border-radius: 999px"))
        #expect(script.contains("work-context-list"))
        #expect(script.contains("MutationObserver"))
        #expect(script.contains("林晚"))
    }

    @Test func scriptTargetsFourNameElements() {
        // WorkRoomWebEnhancer.kt:70 ids = ['brandName','workBotName','callName','cameraBotName']
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "林晚", isDark: false)
        #expect(script.contains("'brandName', 'workBotName', 'callName', 'cameraBotName'"))
        #expect(script.contains("window.__companionWorkNameObserver"))
    }

    @Test func scriptSkipsFixedSloganAndUsesSlugPattern() {
        // WorkRoomWebEnhancer.kt:59-67 shouldReplaceName：兜底不吃「我会和你在一起」、只换 slug 形态
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "林晚", isDark: false)
        #expect(script.contains("clean === '我会和你在一起'"))
        #expect(script.contains("/^[a-z0-9_-]{2,32}$/i"))
    }

    @Test func blankRoleNameFallsBackToPartner() {
        // WorkRoomWebEnhancer.kt:44 roleName.trim().ifBlank { "伙伴" }
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "   ", isDark: false)
        #expect(script.contains("var preferredName = \"伙伴\";"))
        #expect(WorkRoomWebEnhancer.fallbackRoleName == "伙伴")
    }

    @Test func preferredPartnerNameMakesNameSyncInert() {
        // WorkRoomWebEnhancer.kt:71 if (!preferredName || preferredName === '伙伴') return;
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "", isDark: false)
        #expect(script.contains("preferredName === '伙伴'"))
    }

    @Test func lightCSSMatchesBotanicalPaperPalette() {
        // WorkRoomWebEnhancer.kt:145-153 浅色值
        let css = WorkRoomWebEnhancer.buildBotanicalWorkCSS(isDark: false)
        #expect(css.contains("--bg: #F4F7F3;"))
        #expect(css.contains("--surface: #FFFFFF;"))
        #expect(css.contains("--surface-2: #EBF1EB;"))
        #expect(css.contains("--text: #1D2621;"))
        #expect(css.contains("--green: #1E6B4B;"))
        #expect(css.contains("--green-strong: #16553B;"))
        #expect(css.contains("--green-soft: #E3F1E9;"))
    }

    @Test func darkCSSMatchesBotanicalPaperPalette() {
        // WorkRoomWebEnhancer.kt:145-153 深色值
        let css = WorkRoomWebEnhancer.buildBotanicalWorkCSS(isDark: true)
        #expect(css.contains("--bg: #111A16;"))
        #expect(css.contains("--surface: #1A2621;"))
        #expect(css.contains("--surface-2: #22312B;"))
        #expect(css.contains("--text: #EFF5F0;"))
        #expect(css.contains("--green: #6EC99B;"))
        #expect(css.contains("--green-strong: #83D7AC;"))
        #expect(css.contains("--green-soft: #1D362B;"))
    }

    @Test func cssCoversTabsOverflowAndWorkLayout() {
        // WorkRoomWebEnhancer.kt:174-310：模式切换条不换行、pill 不溢出、工作区纵向流式
        let css = WorkRoomWebEnhancer.buildBotanicalWorkCSS(isDark: false)
        #expect(css.contains("grid-template-columns: minmax(0, 1fr) auto !important;"))
        #expect(css.contains("grid-column: 1 / -1 !important;"))
        #expect(css.contains("body[data-mode=\"work\"]"))
        #expect(css.contains("min-height: 100dvh !important;"))
        #expect(css.contains("grid-template-columns: 40px minmax(0, 1fr) 44px 38px !important;"))
    }

    @Test func cssQuotesColorMixLiterally() {
        // WorkRoomWebEnhancer.kt:246/250/253 color-mix 原样保留
        let css = WorkRoomWebEnhancer.buildBotanicalWorkCSS(isDark: false)
        #expect(css.contains("color-mix(in srgb, var(--surface-2) 55%, transparent) !important"))
        #expect(css.contains("color-mix(in srgb, var(--green-soft) 72%, transparent) !important"))
        #expect(css.contains("color-mix(in srgb, var(--green) 16%, transparent) !important"))
    }

    @Test func darkAndLightDifferOnlyInPaletteValues() {
        let light = WorkRoomWebEnhancer.buildBotanicalWorkCSS(isDark: false)
        let dark = WorkRoomWebEnhancer.buildBotanicalWorkCSS(isDark: true)
        #expect(light != dark)
        #expect(light.replacingOccurrences(of: "#F4F7F3", with: "#111A16") != dark)
        #expect(light.components(separatedBy: "\n").count == dark.components(separatedBy: "\n").count)
    }

    @Test func scriptEmbedsEscapedCSSAndName() {
        // WorkRoomWebEnhancer.kt:47-52：CSS 与名字都以 JS 字符串字面量嵌入
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "林晚", isDark: false)
        #expect(script.contains("styleEl.textContent = \":root {"))
        #expect(script.contains("\\n"))
        #expect(script.contains("var preferredName = \"林晚\";"))
    }
}

@Suite("一起工作增强判定与转义（M30）")
struct WorkRoomEnhancerLogicTests {
    @Test func slugRegexMatchesUpstreamCases() {
        // WorkRoomWebEnhancer.kt:25 + V123UiSyncAndTilesTest.kt:377-379
        #expect(WorkRoomWebEnhancer.looksLikeRawPersonaSlug("linwan_01"))
        #expect(WorkRoomWebEnhancer.looksLikeRawPersonaSlug("LINWAN"))
        #expect(WorkRoomWebEnhancer.looksLikeRawPersonaSlug("  a-b  "))
        #expect(!WorkRoomWebEnhancer.looksLikeRawPersonaSlug("林晚"))
        #expect(!WorkRoomWebEnhancer.looksLikeRawPersonaSlug(""))
        #expect(!WorkRoomWebEnhancer.looksLikeRawPersonaSlug("a"))
        #expect(!WorkRoomWebEnhancer.looksLikeRawPersonaSlug("lin wan"))
        #expect(!WorkRoomWebEnhancer.looksLikeRawPersonaSlug(String(repeating: "a", count: 33)))
    }

    @Test func escapeJSStringMatchesUpstream() {
        // WorkRoomWebEnhancer.kt:105-124 escapeJsString
        #expect(WorkRoomWebEnhancer.escapeJSString("ab") == "\"ab\"")
        #expect(WorkRoomWebEnhancer.escapeJSString("a\"b") == "\"a\\\"b\"")
        #expect(WorkRoomWebEnhancer.escapeJSString("a\\b") == "\"a\\\\b\"")
        #expect(WorkRoomWebEnhancer.escapeJSString("a\nb\tc\rd") == "\"a\\nb\\tc\\rd\"")
        #expect(WorkRoomWebEnhancer.escapeJSString("\u{2028}x\u{2029}") == "\"\\u2028x\\u2029\"")
    }

    @Test func originDefaultsHTTPSPortTo443() {
        // SafeWebView.kt:96-104：https 未写端口按 443
        let origin = WorkRoomWebEnhancer.origin(of: "https://Gateway.Example.Test/room/abc")
        #expect(origin == WorkRoomOrigin(scheme: "https", host: "gateway.example.test", port: 443))
    }

    @Test func originDefaultsHTTPPortTo80() {
        // SafeWebView.kt:96-104：http 未写端口按 80
        let origin = WorkRoomWebEnhancer.origin(of: "http://192.0.2.10:8000/path?x=1#frag")
        #expect(origin == WorkRoomOrigin(scheme: "http", host: "192.0.2.10", port: 8000))
    }

    @Test func originRejectsNonHTTPAndBlank() {
        #expect(WorkRoomWebEnhancer.origin(of: "ftp://gateway.example.test/x") == nil)
        #expect(WorkRoomWebEnhancer.origin(of: "javascript:alert(1)") == nil)
        #expect(WorkRoomWebEnhancer.origin(of: "   ") == nil)
        #expect(WorkRoomWebEnhancer.origin(of: nil) == nil)
    }

    @Test func sameOriginComparesSchemeHostPort() {
        // SafeWebView.kt:106-111 严格同源（含有效端口）
        #expect(WorkRoomWebEnhancer.isSameOrigin(
            trusted: "https://gateway.example.test/room",
            candidate: "https://GATEWAY.example.test/other?q=1"))
        #expect(!WorkRoomWebEnhancer.isSameOrigin(
            trusted: "https://gateway.example.test/room",
            candidate: "https://gateway.example.test:8443/room"))
        #expect(!WorkRoomWebEnhancer.isSameOrigin(
            trusted: "https://gateway.example.test/room",
            candidate: "http://gateway.example.test/room"))
        #expect(!WorkRoomWebEnhancer.isSameOrigin(
            trusted: "https://gateway.example.test/room",
            candidate: "https://192.0.2.10/room"))
        #expect(!WorkRoomWebEnhancer.isSameOrigin(trusted: nil, candidate: "https://gateway.example.test/room"))
    }

    @Test func shouldInjectRequiresTrustedSameOriginPage() {
        // SafeWebView.kt:375-385：非空脚本 + 非 about:blank + 同源
        let script = WorkRoomWebEnhancer.buildPolishScript(roleName: "林晚", isDark: false)
        #expect(WorkRoomWebEnhancer.shouldInject(
            script: script,
            trustedRoomURL: "https://gateway.example.test/room/abc",
            finishedURL: "https://gateway.example.test/room/abc"))
        #expect(!WorkRoomWebEnhancer.shouldInject(
            script: script,
            trustedRoomURL: "https://gateway.example.test/room/abc",
            finishedURL: "about:blank"))
        #expect(!WorkRoomWebEnhancer.shouldInject(
            script: script,
            trustedRoomURL: "https://gateway.example.test/room/abc",
            finishedURL: "https://evil.example.test/room/abc"))
        #expect(!WorkRoomWebEnhancer.shouldInject(
            script: "   ",
            trustedRoomURL: "https://gateway.example.test/room/abc",
            finishedURL: "https://gateway.example.test/room/abc"))
        #expect(!WorkRoomWebEnhancer.shouldInject(
            script: script, trustedRoomURL: nil, finishedURL: nil))
    }
}
