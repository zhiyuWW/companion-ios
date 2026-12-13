import Foundation
import Testing
@testable import CompanionKit

@Suite("一起看 B 站输入解析与 resolve_media 帧")
struct WatchBilibiliLinkageTests {
    @Test func extractsBilibiliURLFromShareCopy() {
        let copy = "【超治愈的猫猫视频】 https://b23.tv/AbCdEf1，快来看看！"
        #expect(WatchMediaSourceInput.classify(copy) == .bilibili(canonicalURL: "https://b23.tv/AbCdEf1"))
    }

    @Test func normalizesBareBVIDAndAVID() {
        #expect(
            WatchMediaSourceInput.classify("BV1xx411c7mD")
                == .bilibili(canonicalURL: "https://www.bilibili.com/video/BV1xx411c7mD")
        )
        #expect(
            WatchMediaSourceInput.classify("av170001")
                == .bilibili(canonicalURL: "https://www.bilibili.com/video/av170001")
        )
    }

    @Test func classifiesDirectStreamAndRejectsInvalidInput() {
        let direct = WatchMediaSourceInput.classify("https://media.example.test/video.m3u8")
        #expect(direct == .directStream(url: URL(string: "https://media.example.test/video.m3u8")!))
        if case .invalid = WatchMediaSourceInput.classify("   ") {
            // ok
        } else {
            Issue.record("空白输入应判定 invalid")
        }
    }

    @Test func resolvesRelativeMediaPathAgainstRoomOrigin() {
        let resolved = WatchMediaSourceInput.resolveRoomMediaURL(
            "/media/tok123456789012345678901234/audio",
            roomURL: "https://companion.example.test:8443/room/abc?ticket=xyz"
        )
        #expect(resolved?.absoluteString == "https://companion.example.test:8443/media/tok123456789012345678901234/audio")
        #expect(WatchMediaSourceInput.resolveRoomMediaURL("//evil.example/a.mp4", roomURL: "https://companion.example.test/room/a") == nil)
    }

    @Test func encodesResolveMediaFrameAndDecodesPlaybackMode() throws {
        let data = try #require(TogetherClientFrame.resolveMedia(url: "https://www.bilibili.com/video/BV1xx411c7mD").encode())
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["type"] as? String == "resolve_media")
        #expect(json["url"] as? String == "https://www.bilibili.com/video/BV1xx411c7mD")

        let ready = WatchMediaReady.parse([
            "url": "/media/tok012345678901234567890123",
            "audio_url": "/media/tok012345678901234567890123/audio",
            "playback_mode": "dash",
            "title": "测试视频",
            "quality_label": "1080P",
            "source": "bilibili",
            "duration": 180
        ])
        #expect(ready.playbackMode == "dash")
        #expect(ready.audioURL == "/media/tok012345678901234567890123/audio")
        #expect(ready.qualityLabel == "1080P")
    }
}

@Suite("远程 HTTPS 策略与陪伴地图独立联动")
struct RemoteEndpointAndMapLinkageTests {
    @Test func remoteBaseURLRequiresHTTPSAndRejectsLoopbackOrQuery() {
        #expect(RemoteEndpointPolicy.validateRemoteBaseURL("") == .empty)
        #expect(
            RemoteEndpointPolicy.validateRemoteBaseURL("https://companion.example.test/")
                == .valid(URL(string: "https://companion.example.test")!)
        )
        if case .invalid = RemoteEndpointPolicy.validateRemoteBaseURL("http://companion.example.test") {
        } else {
            Issue.record("公网明文 http 必须被拒绝以遵守 ATS")
        }
        if case .invalid = RemoteEndpointPolicy.validateRemoteBaseURL("https://127.0.0.1:6322") {
        } else {
            Issue.record("远程地址应拒绝 loopback")
        }
        if case .invalid = RemoteEndpointPolicy.validateRemoteBaseURL("https://companion.example.test?token=abc") {
        } else {
            Issue.record("远程地址应拒绝查询参数")
        }
    }

    @Test func standaloneMapURLAllowsPrivateHTTPAndPublicHTTPS() throws {
        #expect(
            RemoteEndpointPolicy.validateMapStandaloneURL("192.168.1.10:18768/")
                == .valid(URL(string: "http://192.168.1.10:18768")!)
        )
        if case .invalid = RemoteEndpointPolicy.validateMapStandaloneURL("http://map.example.test") {
        } else {
            Issue.record("公网地图地址必须使用 https")
        }
        let pageURL = try MapPageURL.buildStandalone(
            baseURL: URL(string: "http://192.168.1.10:18768")!,
            token: "map-tok",
            theme: .dark
        )
        #expect(pageURL.absoluteString == "http://192.168.1.10:18768/?token=map-tok&embed=android&theme=dark")
        let req = try MapCookiePriming.standalonePrimingRequest(
            baseURL: URL(string: "http://192.168.1.10:18768")!,
            token: "map-tok"
        )
        #expect(req.value(forHTTPHeaderField: MapCookiePriming.standaloneTokenHeader) == "map-tok")
    }

    @Test func orderedCandidatesPreferLANThenRemote() {
        let lan = URL(string: "http://192.168.1.20:6322")!
        let remote = URL(string: "https://companion.example.test")!
        #expect(RemoteEndpointPolicy.orderedCandidates(lanBaseURL: lan, remoteBaseURL: remote) == [lan, remote])
        #expect(RemoteEndpointPolicy.orderedCandidates(lanBaseURL: nil, remoteBaseURL: remote) == [remote])
    }
}
