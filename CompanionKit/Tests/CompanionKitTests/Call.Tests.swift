import Foundation
import Testing
@testable import CompanionKit

@Suite("CallProtocol")
struct CallProtocolTests {
    private func jsonObject(_ frame: CallClientFrame) throws -> [String: Any] {
        let data = try #require(frame.encode())
        let object = try JSONSerialization.jsonObject(with: data)
        return try #require(object as? [String: Any])
    }

    @Test func audioUtteranceUsesMeasuredFieldNames() throws {
        let pcm = Data(repeating: 0, count: 1280)
        let utterance = AudioUtterance(pcm16: pcm, utteranceID: "u-1")
        let object = try jsonObject(.audio(utterance))

        #expect(object["type"] as? String == "audio_utterance")
        // 实测协议：data/mime/utterance_id（不是 spec 快照的 audio/mime_type）
        #expect((object["data"] as? String)?.count ?? 0 > 1000)
        #expect(object["mime"] as? String == "audio/wav")
        #expect(object["utterance_id"] as? String == "u-1")
        #expect(object["client_local_time"] as? String != nil)
        #expect(object["client_timezone"] as? String != nil)
        #expect(object["audio"] == nil)
        #expect(object["mime_type"] == nil)
    }

    @Test func audioUtteranceDecodeAcceptsLegacyAndMeasured() throws {
        let measured = #"{"data":"AAAA","mime":"audio/wav","utterance_id":"u-2","sample_rate":16000}"#
        let legacy = #"{"audio":"AAAA","mime_type":"audio/wav","sample_rate":16000}"#
        let a = try JSONDecoder().decode(AudioUtterance.self, from: Data(measured.utf8))
        let b = try JSONDecoder().decode(AudioUtterance.self, from: Data(legacy.utf8))
        #expect(a.audio == "AAAA" && a.utteranceID == "u-2" && a.sampleRate == 16000)
        #expect(b.audio == "AAAA" && b.mimeType == "audio/wav")
        #expect(a.audio == b.audio)
    }

    @Test func callFrameEncodesDataURLAndDecodesLegacyField() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let object = try jsonObject(.videoFrame(jpeg: jpeg))
        #expect(object["type"] as? String == "call_frame")
        #expect(object["active"] as? Bool == true)
        #expect((object["image"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)

        // 旧 fixture 形态 {type,active,frame} 仍可解（R6 兼容）。
        let legacy = #"{"type":"call_frame","active":true,"frame":"/9j/4AAQ"}"#
        let decoded = try JSONDecoder().decode(CallFrame.self, from: Data(legacy.utf8))
        #expect(decoded.active)
        #expect(decoded.frame == "/9j/4AAQ")
        #expect(decoded.jpegData != nil)

        let reencoded = try JSONDecoder().decode(
            CallFrame.self,
            from: try JSONEncoder().encode(CallFrame(active: true, jpegData: jpeg))
        )
        #expect(reencoded.jpegData == jpeg)
    }

    @Test func controlFramesMatchAndroidPayloads() throws {
        #expect(try jsonObject(.callState(active: true))["type"] as? String == "call_state")
        #expect(try jsonObject(.callActivity)["type"] as? String == "call_activity")
        let idle = try jsonObject(.callIdle)
        #expect(idle["type"] as? String == "call_idle")
        #expect(idle["client_local_time"] as? String != nil)
        #expect(idle["client_timezone"] as? String != nil)
        #expect(try jsonObject(.ping)["type"] as? String == "ping")
        #expect(try jsonObject(.interrupt)["type"] as? String == "interrupt")
        #expect(try jsonObject(.callFrameActive(false))["active"] as? Bool == false)
    }

    @Test func webSocketURLDerivedFromJoinTicket() throws {
        let derived = try #require(CallSocketURL.derive(roomURL: "https://example.test/join/abc123?x=1"))
        #expect(derived.url.scheme == "wss")
        #expect(derived.url.host == "example.test")
        #expect(derived.url.path == "/ws")
        let query = try #require(derived.url.query)
        #expect(query.contains("ticket=abc123"))
        #expect(query.contains("x=1"))
        #expect(derived.origin == "https://example.test")
    }

    @Test func webSocketURLResumeReplacesTicket() throws {
        let derived = try #require(
            CallSocketURL.derive(roomURL: "http://gateway.example.test:6322/ws?ticket=old", resumeToken: "resume-1")
        )
        #expect(derived.url.scheme == "ws")
        #expect(derived.url.port == 6322)
        let query = try #require(derived.url.query)
        #expect(query.contains("resume=resume-1"))
        #expect(!query.contains("ticket=old"))
        // 空 resume 不覆盖 ticket。
        let kept = try #require(CallSocketURL.derive(roomURL: "http://host:1/ws?ticket=t", resumeToken: "  "))
        #expect(try #require(kept.url.query).contains("ticket=t"))
    }

    @Test func webSocketURLRejectsInvalidRoomURL() {
        #expect(CallSocketURL.derive(roomURL: "") == nil)
        #expect(CallSocketURL.derive(roomURL: "not a url") == nil)
    }

    @Test func readyFrameDecodesNestedRoomAndCall() throws {
        let json = """
        {"type":"ready","resume_token":"r-1","resumed":true,
         "room":{"room_id":"room-9","mode":"call","bot_name":"小满",
                 "call":{"idle_seconds":120,"tts_enabled":true}}}
        """
        let event = try #require(CallServerEvent.decode(Data(json.utf8)))
        guard case .ready(let frame) = event else {
            Issue.record("expected ready")
            return
        }
        #expect(frame.resumeToken == "r-1")
        #expect(frame.roomID == "room-9")
        #expect(frame.companionName == "小满")
        #expect(frame.resumed)
        #expect(frame.callIdleSeconds == 120)
        #expect(frame.callTTSEnabled)
    }

    @Test func inboundAudioUsesDataAndMime() throws {
        let json = #"{"type":"audio","data":"AAAA","mime":"audio/mpeg","display_text":"你好","source":"tts"}"#
        let event = try #require(CallServerEvent.decode(Data(json.utf8)))
        guard case .audio(let frame) = event else {
            Issue.record("expected audio")
            return
        }
        #expect(frame.audio == "AAAA")
        #expect(frame.mimeType == "audio/mpeg")
        #expect(frame.displayText == "你好")
        #expect(frame.sampleRate == 24000)
        #expect(!frame.isPCM)
    }

    @Test func unknownServerEventIsIgnoredNotThrown() throws {
        let json = #"{"type":"new_fancy_event","data":{"x":1}}"#
        let event = try #require(CallServerEvent.decode(Data(json.utf8)))
        #expect(event == .unknown(type: "new_fancy_event"))
        // 坏 JSON / 缺 type 返回 nil（上层静默丢弃）。
        #expect(CallServerEvent.decode(Data("not json".utf8)) == nil)
        #expect(CallServerEvent.decode(Data(#"{"data":{}}"#.utf8)) == nil)
    }

    @Test func stopAudioAndHangupFramesDecode() throws {
        #expect(CallServerEvent.decode(Data(#"{"type":"stop_audio","interrupted":true}"#.utf8)) == .stopAudio(interrupted: true))
        #expect(CallServerEvent.decode(Data(#"{"type":"hangup"}"#.utf8)) == .hangup)
        #expect(CallServerEvent.decode(Data(#"{"type":"tts_fallback","text":"兜底"}"#.utf8)) == .ttsFallback(text: "兜底", displayText: nil, source: nil, language: nil))
    }

    @Test func ttsFallbackDecodesLanguageAndReadyEffectiveTTSLanguage() throws {
        // M15a 复审 S3：帧内 language 与 ready.call.effective_tts_language 都要解析，
        // 否则本地 TTS 生产路径永远按 zh-CN 朗读（ja/en/ko 分支不可达）。
        #expect(CallServerEvent.decode(Data(#"{"type":"tts_fallback","text":"おはよう","language":"ja"}"#.utf8))
            == .ttsFallback(text: "おはよう", displayText: nil, source: nil, language: "ja"))
        // root 级 language 也兼容。
        #expect(CallServerEvent.decode(Data(#"{"type":"tts_fallback","text":"hi","data":{"text":"hi"},"language":"en-US"}"#.utf8))
            == .ttsFallback(text: "hi", displayText: nil, source: nil, language: "en-US"))
        let readyJSON = #"{"type":"ready","room":{"id":"r1","call":{"tts_enabled":true,"effective_tts_language":"en-US"}}}"#
        guard case .ready(let ready)? = CallServerEvent.decode(Data(readyJSON.utf8)) else {
            Issue.record("ready 帧解码失败")
            return
        }
        #expect(ready.effectiveTTSLanguage == "en-US")
        #expect(ready.callTTSEnabled)
    }

    @Test func audioUtteranceCarriesCachedCameraFrame() throws {
        // M15a 复审 S2-A：2s 缓存帧必须真正随 audio_utterance.frame 上行（对齐 Android）。
        let pcm = Data(repeating: 7, count: 1280)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let utterance = AudioUtterance(pcm16: pcm, utteranceID: "u-frame", frameJPEG: jpeg)
        let encoded = try #require(CallClientFrame.audio(utterance).encode())
        let object = try JSONSerialization.jsonObject(with: encoded)
        let root = try #require(object as? [String: Any])
        #expect(root["type"] as? String == "audio_utterance")
        #expect(root["frame"] as? String == "data:image/jpeg;base64," + jpeg.base64EncodedString())
        let decoded = try JSONDecoder().decode(AudioUtterance.self, from: encoded)
        #expect(decoded.frameJPEG == jpeg)
        // 无缓存帧时不得带 frame 键（避免对端收到空 data URL）。
        let plain = try #require(CallClientFrame.audio(AudioUtterance(pcm16: pcm, utteranceID: "u-plain")).encode())
        let plainRoot = try #require(try JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(plainRoot["frame"] == nil)
    }

    @Test func heartbeatAndHandshakeConstantsMatchAndroid() {
        #expect(CallTiming.heartbeatInterval == 25)
        #expect(CallTiming.handshakeTimeout == 10)
        #expect(CallTiming.maxSendQueue == 32)
        #expect(CallTiming.nativeClientHeader == "X-Together-Native-Client")
        #expect(CallTiming.nativeClientValue == "ios-v1")
    }
}

@Suite("CallStateMachine")
struct CallStateMachineTests {
    @Test func dialingToConnectedToHangup() {
        var machine = CallStateMachine()
        #expect(machine.phase == .idle)
        machine.startDialing()
        #expect(machine.phase == .dialing)
        machine.roomCreated()
        #expect(machine.phase == .connecting)
        let now = Date(timeIntervalSince1970: 1_000)
        machine.handshakeReady(now: now)
        #expect(machine.phase == .connected)
        #expect(machine.elapsedSeconds(now: now.addingTimeInterval(65)) == 65)
        machine.hangUp()
        #expect(machine.phase == .ended(.local))
        machine.dismiss()
        #expect(machine.phase == .idle)
        #expect(machine.connectedAt == nil)
    }

    @Test func failureAndRemoteHangupAreTerminal() {
        var machine = CallStateMachine()
        machine.startDialing()
        machine.fail("建房失败")
        #expect(machine.phase == .failed(message: "建房失败"))
        #expect(machine.phase.isTerminal)
        // 终态不可被后续事件改写。
        machine.hangUp()
        #expect(machine.phase == .failed(message: "建房失败"))

        var remote = CallStateMachine()
        remote.startDialing()
        remote.roomCreated()
        remote.handshakeReady()
        remote.remoteHangUp()
        #expect(remote.phase == .ended(.remote))
    }

    @Test func muteAndSpeakerOnlyAllowedDuringCall() {
        var machine = CallStateMachine()
        machine.toggleMute()
        #expect(!machine.isMuted)
        machine.startDialing()
        machine.toggleMute()
        #expect(!machine.isMuted)
        machine.roomCreated()
        machine.toggleMute()
        #expect(machine.isMuted)
        machine.setSpeaker(true)
        #expect(machine.isSpeakerOn)
        machine.handshakeReady()
        machine.toggleMute()
        #expect(!machine.isMuted)
        #expect(machine.canSendAudio)
    }

    @Test func connectionLossEntersReconnecting() {
        var machine = CallStateMachine()
        machine.startDialing()
        machine.roomCreated()
        machine.handshakeReady()
        let delay = machine.connectionLost(attempt: 1, delay: 2)
        #expect(delay == 2)
        #expect(machine.phase == .reconnecting(attempt: 1, delay: 2))
        #expect(machine.isActive)
        machine.handshakeReady()
        #expect(machine.phase == .connected)
        // idle 状态不允许「掉线」。
        var idle = CallStateMachine()
        #expect(idle.connectionLost(attempt: 1, delay: 2) == nil)
    }

    @Test func reconnectBackoffDoublesCapsAt30sWithJitter() {
        let backoff = ReconnectBackoff()
        #expect(backoff.baseDelay(attempt: 1) == 2)
        #expect(backoff.baseDelay(attempt: 2) == 4)
        #expect(backoff.baseDelay(attempt: 3) == 8)
        #expect(backoff.baseDelay(attempt: 4) == 16)
        #expect(backoff.baseDelay(attempt: 5) == 30)
        #expect(backoff.baseDelay(attempt: 9) == 30)
        // ±25% 抖动边界（不引入随机：注入 -1 / 0 / +1）。
        #expect(backoff.delay(attempt: 1, jitterFraction: 0) == 2)
        #expect(backoff.delay(attempt: 1, jitterFraction: 1) == 2.5)
        #expect(backoff.delay(attempt: 1, jitterFraction: -1) == 1.5)
        #expect(backoff.delay(attempt: 8, jitterFraction: 1) == 37.5)
    }
}


@Suite("CallMediaPolicy")
struct CallMediaPolicyTests {
    @Test func scaledSizeKeepsLongEdgeAt720WithoutUpscaling() {
        let landscape = CallVideoPolicy.scaledSize(width: 1280, height: 720)
        #expect(landscape.width == 720)
        #expect(landscape.height == 405)
        let portrait = CallVideoPolicy.scaledSize(width: 720, height: 1280)
        #expect(portrait.width == 405)
        #expect(portrait.height == 720)
        let small = CallVideoPolicy.scaledSize(width: 320, height: 240)
        #expect(small.width == 320)
        #expect(small.height == 240)
        #expect(CallVideoPolicy.scaledSize(width: 0, height: 100).width == 0)
    }

    @Test func frameEncodingMatchesAndroidConstants() {
        // Android CallScreen.kt:1390-1393（5s / 2s / 720 / 72），CallViewModel.kt:41-42（默认关、前置）。
        #expect(CallVideoPolicy.maxEdgePixels == 720)
        #expect(CallVideoPolicy.jpegQuality == 0.72)
        #expect(CallVideoPolicy.sendInterval == 5)
        #expect(CallVideoPolicy.cachedFrameInterval == 2)
        #expect(CallVideoPolicy.defaultCameraEnabled == false)
        #expect(CallVideoPolicy.defaultUseFrontCamera == true)
    }

    @Test func throttleSendsEveryFiveSecondsAndCachesEveryTwo() {
        var throttle = CallFrameThrottle()
        #expect(throttle.shouldSend(at: 100))
        #expect(throttle.shouldEncode(at: 100))
        throttle.markEncoded(at: 100)
        throttle.markSent(at: 100)
        #expect(!throttle.shouldSend(at: 104.9))
        #expect(!throttle.shouldEncode(at: 101))
        // 2s 缓存到期但未到 5s 发送：只编码、不上行。
        #expect(throttle.shouldEncode(at: 102))
        #expect(!throttle.shouldSend(at: 102))
        throttle.markEncoded(at: 102)
        #expect(!throttle.shouldEncode(at: 103.9))
        #expect(throttle.shouldSend(at: 105))
        #expect(throttle.shouldEncode(at: 105))
        throttle.markSent(at: 105)
        #expect(!throttle.shouldSend(at: 105.5))
    }

    @Test func throttleResetAllowsImmediateFrame() {
        var throttle = CallFrameThrottle()
        throttle.markEncoded(at: 10)
        throttle.markSent(at: 10)
        #expect(!throttle.shouldSend(at: 11))
        throttle.reset()
        #expect(throttle.shouldSend(at: 11))
        #expect(throttle.lastSentAt == nil)
        #expect(throttle.lastEncodedAt == nil)
    }

    @Test func cameraDefaultsOffWithFrontCamera() {
        let machine = CallCameraStateMachine()
        #expect(machine.state == .off)
        #expect(machine.isEnabled == false)
        #expect(machine.useFrontCamera == true)
    }

    @Test func cameraRequiresUsageDescriptionBeforeSystemPrompt() {
        var machine = CallCameraStateMachine()
        // 未配置 NSCameraUsageDescription 时不得触发系统授权（会 TCC 崩溃），直接降级。
        #expect(machine.requestEnable(hasUsageDescription: false, permissionGranted: true) == .none)
        #expect(machine.isEnabled == false)
        #expect(machine.state == .unavailable(reason: "未配置相机权限说明，视频暂不可用（仅音频）"))
    }

    @Test func cameraRequestsPermissionWhenNotGranted() {
        var machine = CallCameraStateMachine()
        #expect(machine.requestEnable(hasUsageDescription: true, permissionGranted: false) == .requestPermission)
        #expect(machine.state == .requestingPermission)
        #expect(machine.permissionResolved(granted: true) == .startCapture(useFrontCamera: true))
        #expect(machine.isEnabled)
    }

    @Test func cameraDeniedDegradesToAudioOnly() {
        var machine = CallCameraStateMachine()
        _ = machine.requestEnable(hasUsageDescription: true, permissionGranted: false)
        #expect(machine.permissionResolved(granted: false) == .none)
        #expect(machine.state == .unavailable(reason: "未获得相机权限，视频已降级为仅音频"))
        #expect(!machine.isEnabled)
    }

    @Test func cameraFlipRestartsAndDisableStops() {
        var machine = CallCameraStateMachine()
        #expect(machine.requestEnable(hasUsageDescription: true, permissionGranted: true) == .startCapture(useFrontCamera: true))
        #expect(machine.flip() == .restartCapture(useFrontCamera: false))
        #expect(machine.useFrontCamera == false)
        #expect(machine.disable() == .stopCapture)
        #expect(machine.state == .off)
        #expect(machine.callEnded() == .none)
    }

    @Test func cameraCaptureFailureStopsCapture() {
        var machine = CallCameraStateMachine()
        _ = machine.requestEnable(hasUsageDescription: true, permissionGranted: true)
        #expect(machine.captureFailed(reason: "相机被占用") == .stopCapture)
        #expect(machine.state == .unavailable(reason: "相机被占用"))
        #expect(!machine.isEnabled)
    }

    @Test func localTTSOnlySpeaksServerFallbackWithUserSwitchOn() {
        #expect(CallLocalTTSPolicy.shouldSpeak(
            text: "你好", displayText: nil, userEnabled: true, serverTTSEnabled: true,
            lastSpokenText: nil, lastSpokenAt: nil, now: 0
        ))
        #expect(!CallLocalTTSPolicy.shouldSpeak(
            text: "你好", displayText: nil, userEnabled: false, serverTTSEnabled: true,
            lastSpokenText: nil, lastSpokenAt: nil, now: 0
        ))
        #expect(!CallLocalTTSPolicy.shouldSpeak(
            text: "你好", displayText: nil, userEnabled: true, serverTTSEnabled: false,
            lastSpokenText: nil, lastSpokenAt: nil, now: 0
        ))
        #expect(!CallLocalTTSPolicy.shouldSpeak(
            text: "  ", displayText: " ", userEnabled: true, serverTTSEnabled: true,
            lastSpokenText: nil, lastSpokenAt: nil, now: 0
        ))
    }

    @Test func localTTSDedupesWithinWindow() {
        #expect(!CallLocalTTSPolicy.shouldSpeak(
            text: "晚安", displayText: nil, userEnabled: true, serverTTSEnabled: true,
            lastSpokenText: "晚安", lastSpokenAt: 10, now: 12
        ))
        #expect(CallLocalTTSPolicy.shouldSpeak(
            text: "晚安", displayText: nil, userEnabled: true, serverTTSEnabled: true,
            lastSpokenText: "晚安", lastSpokenAt: 10, now: 13
        ))
    }

    @Test func localTTSSpokenTextCollapsesWhitespaceAndTruncates() {
        #expect(CallLocalTTSPolicy.spokenText(text: " 你好\n世界 ", displayText: nil) == "你好 世界")
        #expect(CallLocalTTSPolicy.spokenText(text: "  ", displayText: "副标题") == "副标题")
        #expect(CallLocalTTSPolicy.spokenText(text: "", displayText: nil) == nil)
        let long = String(repeating: "字", count: 600)
        #expect(CallLocalTTSPolicy.spokenText(text: long, displayText: nil)?.count == 500)
    }

    @Test func localTTSLanguageNormalizationMatchesAndroid() {
        // Android LocalTtsFallbackPlayer.kt:105-122。
        #expect(CallLocalTTSPolicy.resolveLanguage(nil) == "zh-CN")
        #expect(CallLocalTTSPolicy.resolveLanguage("zh-cn") == "zh-CN")
        #expect(CallLocalTTSPolicy.resolveLanguage("jp") == "ja-JP")
        #expect(CallLocalTTSPolicy.resolveLanguage("en") == "en-US")
        #expect(CallLocalTTSPolicy.resolveLanguage("ko_kr") == "ko-KR")
        #expect(CallLocalTTSPolicy.resolveLanguage("fr") == "zh-CN")
    }
}

