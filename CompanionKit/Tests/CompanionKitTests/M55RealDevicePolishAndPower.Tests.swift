import Foundation
import Testing
@testable import CompanionKit

@Suite("M55 真机精修：通话事件解码、对局退出关房、低能耗定位与通知事件")
struct M55RealDevicePolishAndPowerTests {

    @Test("CallServerEvent 正确解码 bot_text / bot_delta / user_text / error")
    func callServerEventDecodesReplyAndError() {
        let botText = Data(#"{"type":"bot_text","text":"听到了，刚才信号有点卡"}"#.utf8)
        #expect(CallServerEvent.decode(botText) == .botText(text: "听到了，刚才信号有点卡", isDelta: false))

        let botDelta = Data(#"{"type":"bot_delta","text":"正在想"}"#.utf8)
        #expect(CallServerEvent.decode(botDelta) == .botText(text: "正在想", isDelta: true))

        let userText = Data(#"{"type":"user_text","text":"你好呀"}"#.utf8)
        #expect(CallServerEvent.decode(userText) == .transcript(text: "你好呀", fromCompanion: false))

        let errFrame = Data(#"{"type":"error","code":"stt_failed","message":"语音识别失败"}"#.utf8)
        #expect(CallServerEvent.decode(errFrame) == .serverError(message: "语音识别失败", code: "stt_failed"))

        let workCtx = Data(#"{"type":"work_context","context":{"current":{"app_name":"Xcode","scene":"coding"},"observation":{"summary":"正在调试 SwiftUI 页面"}}}"#.utf8)
        #expect(CallServerEvent.decode(workCtx) == .workContext(summary: "正在调试 SwiftUI 页面", appName: "Xcode", scene: "coding"))

        let userTextData = CallClientFrame.userText(text: "帮我看看这段代码").encode()
        #expect(userTextData != nil)
        let refreshData = CallClientFrame.refreshWorkContext.encode()
        #expect(refreshData != nil)
    }

    @Test("CallUtteranceAssembler 默认阈值 220 能可靠识别日常说话音量")
    func utteranceAssemblerDetectsNormalVoice() {
        var assembler = CallUtteranceAssembler(silenceEndSeconds: 0.25, minUtteranceSeconds: 0.12)
        // 生成一帧振幅 320 的 16-bit PCM（旧 420 阈值会漏掉轻声说话，新 220 阈值可捕获）
        var voicePCM = Data(capacity: 1280)
        for _ in 0..<640 {
            var s = Int16(320).littleEndian
            withUnsafeBytes(of: &s) { voicePCM.append(contentsOf: $0) }
        }
        let silentPCM = Data(repeating: 0, count: 1280)

        #expect(assembler.ingestContinuous(voicePCM) == .speechStarted)
        _ = assembler.ingestContinuous(voicePCM)
        _ = assembler.ingestContinuous(voicePCM)
        var emitted: Data?
        for _ in 0..<8 {
            if case .utterance(let data) = assembler.ingestContinuous(silentPCM) {
                emitted = data
                break
            }
        }
        #expect(emitted != nil)
    }

    @Test("LocationEnergyStrategyPolicy 后台严禁常开高精度 GPS，仅用显著位移与停留事件")
    func locationEnergyStrategyUsesLowPowerInBackground() {
        let policy = LocationEnergyStrategyPolicy()
        let bg = policy.hardwareStrategy(
            mode: .backgroundLimited,
            powerMode: .highAccuracyGPS,
            isLowPowerMode: false,
            isNighttime: false,
            stationaryDurationSeconds: 0
        )
        #expect(bg == .backgroundSignificantAndVisits)

        let fgNight = policy.hardwareStrategy(
            mode: .foreground,
            powerMode: .balancedMotion,
            isLowPowerMode: false,
            isNighttime: true,
            stationaryDurationSeconds: 0
        )
        #expect(fgNight == .foregroundStationaryLowPower)

        let fgDwell = policy.hardwareStrategy(
            mode: .foreground,
            powerMode: .balancedMotion,
            isLowPowerMode: false,
            isNighttime: false,
            stationaryDurationSeconds: 200
        )
        #expect(fgDwell == .foregroundStationaryLowPower)

        let now = Date()
        #expect(policy.shouldRequestBoundedSingleFix(
            lastUploadAt: now.addingTimeInterval(-3600),
            lastSingleFixAt: nil,
            now: now,
            triggeredByDeparture: false,
            isLowPowerMode: false
        ))
        #expect(!policy.shouldRequestBoundedSingleFix(
            lastUploadAt: now.addingTimeInterval(-3600),
            lastSingleFixAt: now.addingTimeInterval(-60),
            now: now,
            triggeredByDeparture: true,
            isLowPowerMode: false
        ))
    }

    @Test("BackgroundRefreshPolicy 按低电量与夜间动态延长刷新间隔并支持新鲜度跳过")
    func backgroundRefreshAdaptiveInterval() {
        #expect(BackgroundRefreshPolicy.recommendedIntervalSeconds(isLowPowerMode: true, localHour: 14) == 60 * 60)
        #expect(BackgroundRefreshPolicy.recommendedIntervalSeconds(isLowPowerMode: false, localHour: 2) == 45 * 60)
        #expect(BackgroundRefreshPolicy.recommendedIntervalSeconds(isLowPowerMode: false, localHour: 14) == 15 * 60)

        let now = Date()
        #expect(BackgroundRefreshPolicy.isSyncFresh(lastSyncedAt: now.addingTimeInterval(-600), now: now))
        #expect(!BackgroundRefreshPolicy.isSyncFresh(lastSyncedAt: now.addingTimeInterval(-1000), now: now))
    }

    @Test("GameRoomWebPolicy.rebasedToGatewayOrigin 把内网/异源房间链接统一改写为当前网关同源，避免不同源报错")
    func gameRoomRebasesToActiveGatewayOrigin() throws {
        let lanRoom = try #require(URL(string: "http://192.0.2.10:6322/room/abcdefghijklmnopqrstuvwx?foo=1"))
        let httpsGateway = try #require(URL(string: "https://gateway.example.test:8443"))
        let rebased = GameRoomWebPolicy.rebasedToGatewayOrigin(lanRoom, gatewayBaseURL: httpsGateway)
        #expect(rebased.absoluteString == "https://gateway.example.test:8443/room/abcdefghijklmnopqrstuvwx?foo=1")
        #expect(GameRoomWebPolicy.isSameOrigin(rebased, baseURL: httpsGateway))

        // 非房间路径不改写
        let external = try #require(URL(string: "https://other.example.net/help"))
        #expect(GameRoomWebPolicy.rebasedToGatewayOrigin(external, gatewayBaseURL: httpsGateway) == external)
    }

    @Test("NativeGameClient.closeRoom 发送 action=close 且海龟汤 DTO 解码汤底 solution")
    func nativeGameCloseRoomAndTurtleSolution() async throws {
        let link = try #require(GameRoomLink(urlString: "http://192.0.2.10:6322/native/abcdefghij1234567890abcd"))
        let box = M55Box<Data>()
        let mock = M55MockTransport { req in
            box.set(req.httpBody)
            let body = Data(#"""
            {
              "status": "ok",
              "data": {
                "game": {
                  "game_id": "g-ts-1",
                  "game_type": "turtle_soup",
                  "status": "closed",
                  "state": {
                    "puzzle": {
                      "title": "午夜电梯",
                      "surface": "他在十楼按下了门铃",
                      "solution": "因为他是盲人"
                    },
                    "finished": true
                  }
                }
              }
            }
            """#.utf8)
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (body, resp)
        }
        let client = try #require(NativeGameClient(link: link, transport: mock))
        let snapshot = try await client.closeRoom()
        #expect(snapshot.game?.status == "closed")
        #expect(snapshot.game?.turtleSoup?.puzzle?.solution == "因为他是盲人")
        let reqObj = try JSONSerialization.jsonObject(with: try #require(box.get())) as? [String: Any]
        #expect(reqObj?["action"] as? String == "close")
    }

    @Test("CompanionNotificationEventMapper 映射纪念日提醒与生态扩展推送事件")
    func notificationMapperHandlesAnniversaryAndExtensionEvent() {
        let d1 = CompanionNotificationEventMapper.directive(for: .anniversaryReminder(title: "相识纪念日", daysRemaining: 0))
        if case .deliver(let content, _) = d1 {
            #expect(content.title == "纪念日提醒")
            #expect(content.body.contains("今天就是"))
            #expect(content.target == .home)
        } else {
            Issue.record("expected deliver")
        }

        let d2 = CompanionNotificationEventMapper.directive(
            for: .companionEvent(key: "ext.video.ready", title: "刷视频提醒", body: "找到新视频", target: .watch)
        )
        if case .deliver(let content, _) = d2 {
            #expect(content.key == "ext.video.ready")
            #expect(content.target == .watch)
        } else {
            Issue.record("expected deliver")
        }
    }

    @Test("与你统一房间协议：带图片附件 user_text、set_mode 与一起看媒体帧双向编解码")
    func withYouUnifiedProtocolFrames() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let encodedUser = try #require(CallClientFrame.userText(text: "看这张照片", frameJPEG: jpeg).encode())
        let userObj = try JSONSerialization.jsonObject(with: encodedUser) as? [String: Any]
        #expect(userObj?["type"] as? String == "user_text")
        #expect((userObj?["frame"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)

        let modeData = try #require(CallClientFrame.setMode("watch").encode())
        let modeObj = try JSONSerialization.jsonObject(with: modeData) as? [String: Any]
        #expect(modeObj?["type"] as? String == "set_mode")
        #expect(modeObj?["mode"] as? String == "watch")

        let resolveData = try #require(CallClientFrame.resolveMedia(url: "https://b23.tv/demo123").encode())
        let resolveObj = try JSONSerialization.jsonObject(with: resolveData) as? [String: Any]
        #expect(resolveObj?["type"] as? String == "resolve_media")
        #expect(resolveObj?["url"] as? String == "https://b23.tv/demo123")

        let mediaReadyRaw = Data(#"{"type":"media_ready","url":"/media/tok123","audio_url":"/media/tok123/audio","title":"测试影片","duration":125,"quality_label":"1080P"}"#.utf8)
        if case .mediaReady(let ready)? = CallServerEvent.decode(mediaReadyRaw) {
            #expect(ready.url == "/media/tok123")
            #expect(ready.audioURL == "/media/tok123/audio")
            #expect(ready.title == "测试影片")
            #expect(ready.qualityLabel == "1080P")
        } else {
            Issue.record("expected mediaReady")
        }

        let modeChangedRaw = Data(#"{"type":"mode","mode":"watch"}"#.utf8)
        #expect(CallServerEvent.decode(modeChangedRaw) == .modeChanged("watch"))

        // 一起看短链与整条分享文案（含无协议头 b23.tv 短链）均应被识别并交由 CEP 解析
        if case .bilibili(let url1) = WatchMediaSourceInput.classify("【超好看的纪录片】 https://b23.tv/abc1234?share_medium=iphone") {
            #expect(url1 == "https://b23.tv/abc1234?share_medium=iphone")
        } else {
            Issue.record("expected bilibili short link with share copy")
        }
        if case .bilibili(let url2) = WatchMediaSourceInput.classify("快看这个视频 b23.tv/xyz9876！") {
            #expect(url2 == "https://b23.tv/xyz9876")
        } else {
            Issue.record("expected bare schemeless b23.tv short link")
        }
    }
}

private final class M55MockTransport: HTTPTransport, @unchecked Sendable {
    let handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try handler(request)
    }
}

private final class M55Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    func set(_ newValue: T?) { lock.lock(); defer { lock.unlock() }; value = newValue }
    func get() -> T? { lock.lock(); defer { lock.unlock() }; return value }
}
