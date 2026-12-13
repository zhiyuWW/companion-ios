import Foundation
import Testing
@testable import CompanionKit

@Suite("M54 真机运行期修复（VAD 分句 / 实时事件 WS / 能力雷达）")
struct M54RealDeviceRuntimeFixesTests {
    private func makeFrame(amplitude: Int16, samples: Int = 640) -> Data {
        var data = Data(capacity: samples * 2)
        for i in 0..<samples {
            let val: Int16 = (i % 2 == 0) ? amplitude : -amplitude
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    @Test("CallUtteranceAssembler 连续模式：检测开口 → 缓冲整句 → 静音尾停后只吐出 1 次完整 PCM")
    func continuousVADProducesSingleUtteranceAfterSilence() {
        var vad = CallUtteranceAssembler(
            sampleRate: 16_000,
            speechRMSThreshold: 400,
            silenceEndSeconds: 0.24,
            minUtteranceSeconds: 0.16,
            maxUtteranceSeconds: 5.0,
            preRollSeconds: 0.08
        )
        let silence = makeFrame(amplitude: 20)
        let speech = makeFrame(amplitude: 2500)

        // 纯静音不触发
        for _ in 0..<5 {
            #expect(vad.ingestContinuous(silence) == .none)
        }
        // 开口第一帧触发 speechStarted
        #expect(vad.ingestContinuous(speech) == .speechStarted)
        // 持续说话 8 帧（320ms）不提前切句
        for _ in 0..<8 {
            #expect(vad.ingestContinuous(speech) == .none)
        }
        // 静音 6 帧（240ms）后吐出整句
        var emitted: Data?
        for _ in 0..<6 {
            if case .utterance(let pcm) = vad.ingestContinuous(silence) {
                emitted = pcm
            }
        }
        #expect(emitted != nil)
        #expect((emitted?.count ?? 0) >= 640 * 2 * 10)
    }

    @Test("CallUtteranceAssembler 对讲模式：按住期间缓冲，松手时一次性输出整句")
    func pushToTalkFlushesOnRelease() {
        var vad = CallUtteranceAssembler(minUtteranceSeconds: 0.16)
        let frame = makeFrame(amplitude: 1800)
        for _ in 0..<6 { vad.appendPushToTalk(frame) }
        let flushed = vad.finishPushToTalk()
        #expect(flushed?.count == 640 * 2 * 6)
        #expect(vad.finishPushToTalk() == nil)
    }

    @Test("EventsSocket.deriveURL 正确把 http/https 转为 ws/wss 并拼接 /events/ws")
    func eventsSocketDerivesWebSocketURL() throws {
        let lan = try #require(EventsSocket.deriveURL(baseURL: URL(string: "http://192.168.1.2:6322")!))
        #expect(lan.absoluteString == "ws://192.168.1.2:6322/events/ws")
        let remote = try #require(EventsSocket.deriveURL(baseURL: URL(string: "https://companion.example.test:49000/")!))
        #expect(remote.absoluteString == "wss://companion.example.test:49000/events/ws")
    }

    @Test("ServerCapabilityRadar 跟随 /health 或 /status 的 events_ws 真实能力位")
    func radarReflectsRealEventsWsCapability() async throws {
        let cache = ServerCapabilityCache()
        let base = "https://companion.example.test"
        let health = try JSONDecoder().decode(
            HealthResponse.self,
            from: Data(#"{"api_version":"2.0","features":{"events_ws":true}}"#.utf8)
        )
        _ = await cache.update(fromHealth: health, for: base)
        let caps = await cache.capabilities(for: base)
        #expect(caps.eventsWsSupported == true)
        let row = ServerCapabilityRadar.build(capabilities: caps).first { $0.id == "events" }
        #expect(row?.status == .available)
        #expect(row?.statusText == "已接入")
    }
}