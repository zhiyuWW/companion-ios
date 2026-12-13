import Foundation
import Testing
@testable import CompanionKit

// 通话页本机偏好（说话模式 / 播报语种）：默认值、可选值域、上行闸门、语言映射与持久化。
// 只落本机 UserDefaults，不写协议、不发请求（见 CallPreferences.swift 文件头）。

private func makeCallPrefsDefaults() -> UserDefaults {
    let name = "CallPreferencesTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite("通话本机偏好：默认值与可选值域")
struct CallPreferencesValuesTests {
    @Test func defaultsMatchUpstreamLocalPrivacySettings() {
        let prefs = CallPreferences()
        #expect(prefs.talkMode == .continuous)
        #expect(prefs.speechLanguage == .followServer)
        #expect(CallTalkMode.defaultValue == .continuous)
        #expect(CallSpeechLanguage.defaultValue == .followServer)
    }

    @Test func talkModeTitlesAndValuesAreStable() {
        #expect(CallTalkMode.allCases.map(\.title) == ["对讲", "连续"])
        #expect(CallTalkMode.pushToTalk.rawValue == "push_to_talk")
        #expect(CallTalkMode.continuous.rawValue == "continuous")
    }

    @Test func speechLanguageValuesMatchUpstreamDefaultAndBcp47() {
        #expect(CallSpeechLanguage.followServer.rawValue == "follow_plugin_tts")
        #expect(CallSpeechLanguage.allCases.map(\.title) == ["跟随伙伴", "中文", "English", "日本語", "한국어"])
        #expect(CallSpeechLanguage.zhCN.resolvedLanguage(serverLanguage: "en-US") == "zh-CN")
        #expect(CallSpeechLanguage.enUS.resolvedLanguage(serverLanguage: nil) == "en-US")
        #expect(CallSpeechLanguage.jaJP.resolvedLanguage(serverLanguage: nil) == "ja-JP")
        #expect(CallSpeechLanguage.koKR.resolvedLanguage(serverLanguage: nil) == "ko-KR")
    }

    @Test func followServerReusesExistingLanguageResolution() {
        // 与非「跟随伙伴」共用既有 CallLocalTTSPolicy.resolveLanguage（zh/ja/en/ko 四族，其余回落中文）。
        #expect(CallSpeechLanguage.followServer.resolvedLanguage(serverLanguage: "ja") == "ja-JP")
        #expect(CallSpeechLanguage.followServer.resolvedLanguage(serverLanguage: "ko-KR") == "ko-KR")
        #expect(CallSpeechLanguage.followServer.resolvedLanguage(serverLanguage: "en") == "en-US")
        #expect(CallSpeechLanguage.followServer.resolvedLanguage(serverLanguage: "fr") == "zh-CN")
        #expect(CallSpeechLanguage.followServer.resolvedLanguage(serverLanguage: nil) == "zh-CN")
    }

    @Test func uplinkGateOnlyBlocksInPushToTalkWhenNotPressed() {
        let continuous = CallPreferences(talkMode: .continuous)
        #expect(continuous.allowsUplink(isPushToTalkPressed: false))
        #expect(continuous.allowsUplink(isPushToTalkPressed: true))
        let ptt = CallPreferences(talkMode: .pushToTalk)
        #expect(!ptt.allowsUplink(isPushToTalkPressed: false))
        #expect(ptt.allowsUplink(isPushToTalkPressed: true))
    }

    @Test func boundaryNoteStatesLocalOnly() {
        #expect(CallPreferences.boundaryNote.contains("仅本机偏好"))
        #expect(CallPreferences.boundaryNote.contains("不上报服务端"))
    }
}

@Suite("通话本机偏好：持久化与容错")
struct CallPreferencesStoreTests {
    @Test func roundTripThroughUserDefaults() {
        let defaults = makeCallPrefsDefaults()
        let store = CallPreferencesStore(defaults: defaults)
        #expect(store.load() == CallPreferences())
        let prefs = CallPreferences(talkMode: .pushToTalk, speechLanguage: .enUS)
        store.save(prefs)
        #expect(store.load() == prefs)
    }

    @Test func dataKeyIsNamespacedAndVersioned() {
        #expect(CallPreferencesStore.dataKey == "companion.call.prefs.v1")
    }

    @Test func corruptDataFallsBackToDefaultsWithoutCrash() {
        let defaults = makeCallPrefsDefaults()
        defaults.set(Data([0x00, 0x01, 0x02]), forKey: CallPreferencesStore.dataKey)
        let loaded = CallPreferencesStore(defaults: defaults).load()
        #expect(loaded == CallPreferences())
    }

    @Test func missingFieldAndUnknownEnumFallBackFieldByField() {
        let partial = Data("{\"talkMode\":\"push_to_talk\"}".utf8)
        let decoded = CallPreferencesStore.decode(partial)
        #expect(decoded.talkMode == .pushToTalk)
        #expect(decoded.speechLanguage == .followServer)

        let unknown = Data("{\"talkMode\":\"walkie\",\"speechLanguage\":\"fr\"}".utf8)
        #expect(CallPreferencesStore.decode(unknown) == CallPreferences())
    }
}
