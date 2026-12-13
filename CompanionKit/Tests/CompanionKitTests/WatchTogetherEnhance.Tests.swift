import Foundation
import Testing
@testable import CompanionKit

/// M25 一起看增强：通知触发（A1）、清晰度标签 + 画中画（A2）。
/// 上游出处见各断言与生产类型注释（D8：每条机制带 file:line）。

@Suite("一起看通知事件（M25）")
struct WatchTogetherNotificationTests {
    @Test func startedDeliversWatchContent() {
        let directive = CompanionNotificationEventMapper.directive(
            for: .watchStarted(companionName: "小满", mediaTitle: "爱乐之城"))
        guard case .deliver(let content, let delay) = directive else {
            Issue.record("应为投递"); return
        }
        #expect(content.key == "watch-active")
        #expect(content.title == "和小满一起看")
        #expect(content.body == "爱乐之城")
        #expect(content.target == .watch)
        #expect(delay == 1)
    }

    @Test func startedBlankTitleFallsBackToFixedSubtitle() {
        // WatchTogetherViewModel.kt:261 subtitle = mediaTitle.ifBlank { "同步观影进行中" }
        let directive = CompanionNotificationEventMapper.directive(
            for: .watchStarted(companionName: "小满", mediaTitle: "   "))
        guard case .deliver(let content, _) = directive else {
            Issue.record("应为投递"); return
        }
        #expect(content.body == "同步观影进行中")
    }

    @Test func startedBlankCompanionNameFallsBack() {
        let directive = CompanionNotificationEventMapper.directive(
            for: .watchStarted(companionName: " ", mediaTitle: ""))
        guard case .deliver(let content, _) = directive else {
            Issue.record("应为投递"); return
        }
        #expect(content.title == "和陪伴伙伴一起看")
    }

    @Test func startedTrimsNameAndTitle() {
        let directive = CompanionNotificationEventMapper.directive(
            for: .watchStarted(companionName: " 小满 ", mediaTitle: " 沙丘 "))
        guard case .deliver(let content, _) = directive else {
            Issue.record("应为投递"); return
        }
        #expect(content.title == "和小满一起看")
        #expect(content.body == "沙丘")
    }

    @Test func endedCancelsWatchKey() {
        // WatchTogetherViewModel.kt:424 cancelLiveUpdate(LIVE_UPDATE_WATCH_ID)
        #expect(CompanionNotificationEventMapper.cancelKeys(for: .watchEnded) == ["watch-active"])
        guard case .cancel(let keys) = CompanionNotificationEventMapper.directive(for: .watchEnded) else {
            Issue.record("应为撤销"); return
        }
        #expect(keys == ["watch-active"])
    }

    @Test func callMappingUnchangedAfterAddingWatchCases() {
        // 新增 case 不得改变既有通话文案（CallViewModel.kt:149-150）。
        guard case .deliver(let content, _) = CompanionNotificationEventMapper.directive(
            for: .callConnected(companionName: "小满")) else {
            Issue.record("应为投递"); return
        }
        #expect(content.title == "正在与小满通话")
        #expect(content.key == CompanionNotificationEventMapper.callActiveKey)
    }

    @Test func watchKeysAreDistinctFromCall() {
        #expect(CompanionNotificationEventMapper.watchActiveKey != CompanionNotificationEventMapper.callActiveKey)
        #expect(CompanionNotificationEventMapper.cancelKeys(
            for: .watchStarted(companionName: "a", mediaTitle: "")).isEmpty)
    }
}

@Suite("一起看清晰度标签（M25）")
struct WatchQualityLabelTests {
    @Test func incomingLabelWinsVerbatim() {
        // 服务端给的就是中文展示串（vendor together/media.py:138），不做本地映射。
        #expect(WatchQualityLabel.resolve(incoming: "1080P 高码率", hasNewMedia: false, current: "720P") == "1080P 高码率")
        #expect(WatchQualityLabel.resolve(incoming: "4K", hasNewMedia: true, current: "") == "4K")
    }

    @Test func blankLabelWithNewMediaClears() {
        // WatchTogetherViewModel.kt:160 qualityLabel = event.qualityLabel?.takeIf{isNotBlank} ?: if (hasNewMedia) "" else cur
        #expect(WatchQualityLabel.resolve(incoming: "", hasNewMedia: true, current: "1080P") == "")
        #expect(WatchQualityLabel.resolve(incoming: nil, hasNewMedia: true, current: "1080P") == "")
    }

    @Test func blankLabelWithoutNewMediaKeeps() {
        #expect(WatchQualityLabel.resolve(incoming: "", hasNewMedia: false, current: "1080P") == "1080P")
        #expect(WatchQualityLabel.resolve(incoming: nil, hasNewMedia: false, current: "1080P") == "1080P")
    }

    @Test func whitespaceIncomingCountsAsBlank() {
        // Kotlin isNotBlank 视空白为 blank。
        #expect(WatchQualityLabel.resolve(incoming: "   ", hasNewMedia: false, current: "720P") == "720P")
        #expect(WatchQualityLabel.resolve(incoming: "   ", hasNewMedia: true, current: "720P") == "")
    }

    @Test func incomingIsTrimmed() {
        #expect(WatchQualityLabel.resolve(incoming: " 1080P ", hasNewMedia: false, current: "") == "1080P")
    }
}

@Suite("一起看画中画（M25）")
struct WatchPictureInPictureTests {
    @Test func accessibilityLabelsAreVerbatim() {
        // WatchTogetherScreen.kt:425 画中画、:417 全屏横屏播放
        #expect(WatchPictureInPicturePolicy.accessibilityLabel == "画中画")
        #expect(WatchPictureInPicturePolicy.fullscreenAccessibilityLabel == "全屏横屏播放")
    }

    @Test func unsupportedPlatformIsFirstGuard() {
        // MainActivity.kt:272-273 hasSystemFeature 缺失即 return
        #expect(WatchPictureInPicturePolicy.eligibility(
            platformSupported: false, mediaLoaded: true, pictureInPicturePossible: true) == .platformUnsupported)
    }

    @Test func noMediaIsNotEligible() {
        #expect(WatchPictureInPicturePolicy.eligibility(
            platformSupported: true, mediaLoaded: false, pictureInPicturePossible: false) == .noMedia)
    }

    @Test func mediaWithoutPossibleContentIsNotEligible() {
        #expect(WatchPictureInPicturePolicy.eligibility(
            platformSupported: true, mediaLoaded: true, pictureInPicturePossible: false) == .notPossible)
    }

    @Test func allPreconditionsEligible() {
        let result = WatchPictureInPicturePolicy.eligibility(
            platformSupported: true, mediaLoaded: true, pictureInPicturePossible: true)
        #expect(result == .eligible)
        #expect(result.isEligible)
    }

    @Test func machineStartStopCycle() {
        var machine = WatchPictureInPictureMachine()
        let started = machine.handle(.startRequested)
        #expect(started)
        #expect(machine.phase == .starting)
        #expect(machine.isBusy)
        let didStart = machine.handle(.started)
        #expect(didStart)
        #expect(machine.isActive)
        let askedStop = machine.handle(.stopRequested)
        #expect(askedStop)
        #expect(machine.phase == .stopping)
        let stopped = machine.handle(.stopped)
        #expect(stopped)
        #expect(machine.phase == .idle)
    }

    @Test func machineStartFailureReturnsToIdle() {
        var machine = WatchPictureInPictureMachine()
        let started = machine.handle(.startRequested)
        let failed = machine.handle(.startFailed)
        #expect(started && failed)
        #expect(machine.phase == .idle)
        #expect(machine.isActive == false)
    }

    @Test func machineSystemStopFromActiveIsAccepted() {
        // 系统 PiP 窗口被关闭时只有 didStop，没有用户 stopRequested。
        var machine = WatchPictureInPictureMachine()
        _ = machine.handle(.startRequested)
        _ = machine.handle(.started)
        let stopped = machine.handle(.stopped)
        #expect(stopped)
        #expect(machine.phase == .idle)
    }

    @Test func machineRejectsIllegalTransitions() {
        var machine = WatchPictureInPictureMachine()
        let startedFromIdle = machine.handle(.started)
        let stoppedFromIdle = machine.handle(.stopped)
        #expect(startedFromIdle == false)
        #expect(stoppedFromIdle == false)
        #expect(machine.phase == .idle)
        _ = machine.handle(.startRequested)
        let doubleStart = machine.handle(.startRequested)
        let stopWhileStarting = machine.handle(.stopRequested)
        #expect(doubleStart == false)
        #expect(stopWhileStarting == false)
        #expect(machine.phase == .starting)
    }
}

@Suite("一起看 media_ready 解码（M25）")
struct WatchMediaReadyDecodingTests {
    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    @Test func decodesQualityLabelAndFields() throws {
        let data = bytes(#"{"type":"media_ready","url":"/media/t1","audio_url":"/media/t1/audio","title":"爱乐之城","duration":7200.5,"source":"bilibili","resume_time":12.5,"quality_label":"1080P 高码率"}"#)
        guard case .mediaReady(let ready)? = TogetherServerEvent.decode(data) else {
            Issue.record("应解析为 mediaReady"); return
        }
        #expect(ready.url == "/media/t1")
        #expect(ready.audioURL == "/media/t1/audio")
        #expect(ready.title == "爱乐之城")
        #expect(abs(ready.durationSeconds - 7200.5) < 0.001)
        #expect(ready.source == "bilibili")
        #expect(abs(ready.resumeTimeSeconds - 12.5) < 0.001)
        #expect(ready.qualityLabel == "1080P 高码率")
    }

    @Test func missingFieldsDefaultEmpty() {
        guard case .mediaReady(let ready)? = TogetherServerEvent.decode(bytes(#"{"type":"media_ready"}"#)) else {
            Issue.record("缺字段不应丢帧（Android orEmpty）"); return
        }
        #expect(ready.url.isEmpty && ready.qualityLabel.isEmpty && ready.durationSeconds == 0)
    }

    @Test func acceptsNumericStringsForDurationAndResume() {
        let data = bytes(#"{"type":"media_ready","duration":"60","resume_time":"3.5"}"#)
        guard case .mediaReady(let ready)? = TogetherServerEvent.decode(data) else {
            Issue.record("应解析"); return
        }
        #expect(abs(ready.durationSeconds - 60) < 0.001)
        #expect(abs(ready.resumeTimeSeconds - 3.5) < 0.001)
    }

    @Test func playbackSyncStillDecodes() {
        // 新增 media_ready 分支不得影响既有 playback_sync（TogetherSocketClient.kt:880-889）。
        guard case .playbackSync(let state)? = TogetherServerEvent.decode(
            bytes(#"{"type":"playback_sync","is_playing":true,"position_ms":2000}"#)) else {
            Issue.record("playbackSync 回归"); return
        }
        #expect(state.paused == false)
    }

    @Test func unknownTypeStillUnknown() {
        guard case .unknown = TogetherServerEvent.decode(bytes(#"{"type":"media_weird"}"#)) else {
            Issue.record("未知帧应静默忽略"); return
        }
    }
}

@Suite("一起看全屏（M32 补 M25 遗留）")
struct WatchFullscreenTests {
    @Test func 上游文案逐字() {
        // WatchTogetherScreen.kt:417 全屏横屏播放、:330/:335 退出全屏
        #expect(WatchFullscreenPolicy.enterAccessibilityLabel == "全屏横屏播放")
        #expect(WatchFullscreenPolicy.exitAccessibilityLabel == "退出全屏")
        #expect(WatchFullscreenPolicy.exitTitle == "退出全屏")
        #expect(WatchFullscreenPolicy.enterAccessibilityLabel
            == WatchPictureInPicturePolicy.fullscreenAccessibilityLabel)
    }

    @Test func 入口显隐跟随媒体载入() {
        // WatchTogetherScreen.kt:413 if (state.mediaUrl.isNotBlank()) 才显示全屏按钮
        #expect(!WatchFullscreenPolicy.isEntryAvailable(mediaLoaded: false))
        #expect(WatchFullscreenPolicy.isEntryAvailable(mediaLoaded: true))
    }

    @Test func 沉浸式容器只在全屏态() {
        // WatchTogetherScreen.kt:292 if (isFullscreen) 分支整体替换页面
        #expect(!WatchFullscreenPolicy.showsImmersiveContainer(isFullscreen: false))
        #expect(WatchFullscreenPolicy.showsImmersiveContainer(isFullscreen: true))
    }
}

