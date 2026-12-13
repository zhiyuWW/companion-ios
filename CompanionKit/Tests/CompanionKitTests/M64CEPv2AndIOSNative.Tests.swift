import Foundation
import Testing
@testable import CompanionKit

@Suite("M64 CEP v2 此刻状态与 iOS Live Activity 纯逻辑")
struct M64CEPv2AndIOSNativeTests {

    @Test("点亮此刻状态生成有效 CEP v2 卡片并在切换时通过 removed_card_keys 原子移除旧状态")
    func presenceActivateAndAtomicReplace() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = ActiveUserPresence(preset: .focus, customNote: "写论文", startedAt: now, durationMinutes: 45)
        #expect(!first.isExpired(at: now.addingTimeInterval(100)))
        #expect(first.isExpired(at: now.addingTimeInterval(45 * 60)))
        #expect(first.remainingMinutes(at: now.addingTimeInterval(15 * 60)) == 30)

        let batch1 = PresenceLifeSignalBuilder.activateBatch(first, now: now)
        #expect(batch1.cards.count == 1)
        #expect(batch1.cards[0].cardKey == "ios.presence.focus")
        #expect(batch1.cards[0].summary?.contains("写论文") == true)
        #expect(batch1.removedCardKeys.isEmpty)

        // 切换为「在路上」应自动把旧的 ios.presence.focus 放入 removed_card_keys
        let second = ActiveUserPresence(preset: .commute, startedAt: now.addingTimeInterval(600), durationMinutes: 30)
        let batch2 = PresenceLifeSignalBuilder.activateBatch(second, replacing: first, now: now.addingTimeInterval(600))
        #expect(batch2.cards.count == 1)
        #expect(batch2.cards[0].cardKey == "ios.presence.commute")
        #expect(batch2.proactiveTravelMode == "en_route")
        #expect(batch2.removedCardKeys == ["ios.presence.focus"])

        // 校验 JSON 序列化字段为 snake_case（R6）
        let encoded = try JSONEncoder().encode(batch2)
        let obj = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect((obj?["removed_card_keys"] as? [String]) == ["ios.presence.focus"])
    }

    @Test("撤销此刻状态生成空 cards 与 removed_card_keys")
    func presenceClearBatch() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let clear = PresenceLifeSignalBuilder.clearBatch(removing: .meal, now: now)
        #expect(clear.cards.isEmpty)
        #expect(clear.removedCardKeys == ["ios.presence.meal"])
    }

    @Test("LiveActivity 快照按 一起看 > 电脑操作 > 语音通话 > 普通相伴 优先级归一")
    func liveActivitySnapshotPriority() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let watch = CompanionLiveActivitySnapshot.forWithYou(
            companionName: "小伴",
            isVoiceActive: true,
            watchTitle: "星际穿越片段",
            isCUAActive: true,
            cuaAppName: "Safari",
            cuaAction: "点击",
            startedAt: start
        )
        #expect(watch.mode == .watchTogether)
        #expect(watch.detail == "星际穿越片段")

        let cua = CompanionLiveActivitySnapshot.forWithYou(
            companionName: "小伴",
            isVoiceActive: true,
            watchTitle: nil,
            isCUAActive: true,
            cuaAppName: "WeChat",
            cuaAction: "正在查看电脑屏幕",
            startedAt: start
        )
        #expect(cua.mode == .cuaDesktop)
        #expect(cua.detail.contains("WeChat"))

        let voice = CompanionLiveActivitySnapshot.forWithYou(
            companionName: "小伴",
            isVoiceActive: true,
            watchTitle: nil,
            isCUAActive: false,
            cuaAppName: nil,
            cuaAction: nil,
            startedAt: start
        )
        #expect(voice.mode == .voiceActive)

        let base = CompanionLiveActivitySnapshot.forWithYou(
            companionName: "   ",
            isVoiceActive: false,
            watchTitle: nil,
            isCUAActive: false,
            cuaAppName: nil,
            cuaAction: nil,
            startedAt: start
        )
        #expect(base.mode == .withYou)
        #expect(base.companionName == "陪伴伙伴")
    }

    @Test("语音瞬间构造严格对齐 CEP v2 POST /moment 契约（audio_base64 / audio/m4a / deliver_to_chat）")
    func voiceMomentMatchesCEPv2Contract() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entry = DiaryEntry(
            id: 42,
            title: "夜风语音",
            content: "晚安呀",
            moodEmoji: "🌙",
            authorRole: "user",
            createdAt: now,
            updatedAt: now,
            tagsCSV: "语音",
            weatherLabel: "晴",
            locationLabel: "阳台",
            imageURI: nil,
            audioURI: "voice-42.m4a",
            isPinned: false,
            isDraft: false,
            syncedAt: nil,
            syncMomentID: nil
        )
        let fakeM4A = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])
        let req = NotebookPolicy.makeMomentRequest(
            entry: entry,
            photoJPEG: nil,
            voiceAudioM4A: fakeM4A,
            voiceDurationSec: 8.4,
            pinToMap: true,
            deliverToChat: true
        )
        #expect(req.kind == "voice")
        #expect(req.mediaType == "audio")
        #expect(req.mimeType == "audio/m4a")
        #expect(req.mediaBase64 == nil)
        #expect(req.audioBase64 == fakeM4A.base64EncodedString())
        #expect(req.durationMs == 8400)
        #expect(req.deliverToChat == true)

        let data = try JSONEncoder().encode(req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["kind"] as? String == "voice")
        #expect(obj?["media_type"] as? String == "audio")
        #expect(obj?["mime_type"] as? String == "audio/m4a")
        #expect(obj?["deliver_to_chat"] as? Bool == true)
        #expect(obj?["pin_to_map"] as? Bool == true)
        #expect(obj?["media_base64"] == nil)
    }

    @Test("CEP 生态扩展中心动态归并 4 类注册源并维护有界实时事件环")
    func cepExtensionHubCatalogAndEvents() {
        let catalog = CEPExtensionCatalog(
            cepVersion: "cep.v2",
            gatewayExtensions: [
                CEPGatewayExtensionItem(namespace: "map", prefix: "/map", hasWS: true)
            ],
            actions: [
                "pc_companion": [
                    CEPMobileActionItem(action: "viewer_lease", description: "画面租约"),
                    CEPMobileActionItem(action: "latest_frame", description: "拉取最新帧"),
                ],
                "video_watch": [
                    CEPMobileActionItem(action: "resolve_preview", description: "解析视频预览"),
                ],
            ],
            mediaResolvers: [
                CEPMediaResolverItem(providerID: "video_watch.media", namespace: "video_watch", priority: 80)
            ],
            gameProviders: [
                CEPGameProviderItem(providerID: "game:astrbot", namespace: "game")
            ]
        )
        let cards = CEPExtensionHubPolicy.buildCards(from: catalog)
        #expect(cards.count == 4)
        let video = cards.first(where: { $0.namespace == "video_watch" })
        #expect(video?.displayName == "一起刷视频")
        #expect(video?.mediaResolvers == ["video_watch.media"])
        #expect(video?.actions.count == 1)

        var ring: [CEPLiveEventItem] = []
        for idx in 1...30 {
            ring = CEPExtensionHubPolicy.appendEvent(
                CEPLiveEventItem(type: "ext.demo.tick", namespace: "demo", summary: "tick-\(idx)"),
                to: ring
            )
        }
        #expect(ring.count == CEPExtensionHubPolicy.maxRecentEvents)
        #expect(ring.first?.summary == "tick-30")
    }
}
