import Testing
import Foundation
@testable import CompanionKit

@Suite("M58 上游 Android beta.4–beta.6 与 CEP v1 7.6.0 对齐")
struct M58Beta6AndCEPHubAlignmentTests {

    // MARK: - 1. 7.6.0 GamesStatus game_items 优先解码与 CEP 扩展目录

    @Test("7.6.0 外置游戏 Provider 返回 game_items 时保留中文名、简介、分类与 provider_id")
    func gamesStatusPrefersRichGameItems() throws {
        let json = """
        {
          "available": true,
          "enabled": true,
          "running": true,
          "ready": true,
          "engine": "external_game_companion",
          "provider_id": "astrbot_plugin_game_companion",
          "games": ["gomoku", "starlight_auction"],
          "game_items": [
            {
              "game_type": "gomoku",
              "label": "五子棋",
              "title": "五子棋",
              "description": "经典黑白对弈",
              "enabled": true,
              "engine": "external_plugin",
              "category": "board"
            },
            {
              "game_type": "starlight_auction",
              "label": "星穹拍卖行",
              "title": "星穹拍卖行",
              "description": "策略竞拍博弈",
              "enabled": true,
              "engine": "external_plugin",
              "category": "strategy"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(GamesStatus.self, from: Data(json.utf8))
        #expect(decoded.engine == "external_game_companion")
        #expect(decoded.providerID == "astrbot_plugin_game_companion")
        #expect(decoded.providers == ["astrbot_plugin_game_companion"])
        #expect(decoded.games?.count == 2)
        #expect(decoded.games?[1].gameType == "starlight_auction")
        #expect(decoded.games?[1].label == "星穹拍卖行")
        #expect(decoded.games?[1].category == "strategy")
    }

    @Test("CEPExtensionCatalog 解码 /extensions 与 /status.extensions 并支持动作查询与雷达摘要")
    func cepExtensionCatalogDecodeAndSummary() async throws {
        let statusJSON = """
        {
          "api_version": "2.0",
          "paired": true,
          "extensions": {
            "cep_version": "cep.v1",
            "gateway_extensions": [{"namespace": "map", "prefix": "/map", "has_ws": true}],
            "actions": {"video_watch": [{"action": "resolve_preview", "description": "解析视频摘要"}]},
            "media_resolvers": [{"provider_id": "video_watch.media", "namespace": "video_watch", "priority": 80}],
            "game_providers": [{"provider_id": "astrbot_plugin_game_companion", "namespace": "game_companion"}]
          }
        }
        """
        let status = try JSONDecoder().decode(StatusData.self, from: Data(statusJSON.utf8))
        let catalog = try #require(status.extensions)
        #expect(catalog.cepVersion == "cep.v1")
        #expect(catalog.hasAction(namespace: "video_watch", action: "resolve_preview"))
        #expect(!catalog.hasAction(namespace: "video_watch", action: "nonexistent"))
        #expect(catalog.activeNamespaces == ["game_companion", "map", "video_watch"])

        let cache = ServerCapabilityCache()
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: status), for: "https://gateway.example.test")
        let summary = try #require(ServerCapabilityRadar.extensionSummary(capabilities: caps))
        #expect(summary.contains("map"))
        #expect(summary.contains("外置游戏：1"))
        #expect(summary.contains("媒体解析：1"))
        #expect(summary.contains("扩展动作：1"))
    }

    // MARK: - 2. beta.4 67 顶点中国大陆精准多边形纠偏（港澳台日韩零误偏）

    @Test("67 顶点多边形准确包含大陆与海南，并精准排除香港、澳门、台北、首尔、大阪")
    func preciseMainlandPolygonExcludesCrossBorderRegions() {
        // 必须命中大陆 GCJ-02
        #expect(CoordinateTransform.isInChinaMainland(.init(latitude: 39.9087, longitude: 116.3975))) // 北京
        #expect(CoordinateTransform.isInChinaMainland(.init(latitude: 22.485, longitude: 113.918)))  // 深圳蛇口
        #expect(CoordinateTransform.isInChinaMainland(.init(latitude: 22.219, longitude: 113.550)))  // 珠海拱北
        #expect(CoordinateTransform.isInChinaMainland(.init(latitude: 22.145, longitude: 113.530)))  // 珠海横琴
        #expect(CoordinateTransform.isInChinaMainland(.init(latitude: 19.200, longitude: 109.750)))  // 海南中部

        // 必须排除（原样保持 WGS-84，不偏移 ~500m）
        #expect(!CoordinateTransform.isInChinaMainland(.init(latitude: 22.3193, longitude: 114.1694))) // 香港九龙
        #expect(!CoordinateTransform.isInChinaMainland(.init(latitude: 22.1987, longitude: 113.5439))) // 澳门半岛
        #expect(!CoordinateTransform.isInChinaMainland(.init(latitude: 25.0330, longitude: 121.5654))) // 台北
        #expect(!CoordinateTransform.isInChinaMainland(.init(latitude: 37.5665, longitude: 126.9780))) // 首尔
        #expect(!CoordinateTransform.isInChinaMainland(.init(latitude: 34.6937, longitude: 135.5023))) // 大阪
    }

    // MARK: - 3. beta.4 retry_nonce / grace_retry 与 beta.6 语音动态字段

    @Test("RefreshRequest 编码 retry_nonce 且 AuthSessionData 解码 grace_retry")
    func refreshRetryNonceAndGraceRetry() throws {
        let req = RefreshRequest(refreshToken: "ref-1", deviceID: "dev-1", retryNonce: "nonce-abc")
        let encoded = try JSONEncoder().encode(req)
        let dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict["retry_nonce"] as? String == "nonce-abc")

        let respJSON = #"{"session_token":"tok","grace_retry":true}"#
        let session = try JSONDecoder().decode(AuthSessionData.self, from: Data(respJSON.utf8))
        #expect(session.graceRetry == true)
    }

    @Test("MomentUploadRequest 编码 beta.6 CEP v2 语音动态字段")
    func momentVoiceFieldsEncode() throws {
        let req = MomentUploadRequest(
            kind: "voice",
            caption: "晚安",
            capturedAt: 1700000000,
            mediaType: "audio/m4a",
            audioBase64: "AAEC",
            audioDurationSec: 4.5,
            transcript: "今天天气不错"
        )
        let data = try JSONEncoder().encode(req)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["media_type"] as? String == "audio/m4a")
        #expect(obj["audio_base64"] as? String == "AAEC")
        #expect(obj["audio_duration_sec"] as? Double == 4.5)
        #expect(obj["transcript"] as? String == "今天天气不错")
    }

    // MARK: - 4. beta.6 安全边界：跨源重定向剥离凭证 & 伪装 IPv4 拒绝 & 零明文 Token 地图 URL

    @Test("URLSessionTransport 跨源重定向时剥离 Authorization / X-Companion-Mobile-Token / Cookie，同源保留")
    func crossOriginRedirectStripsCredentials() {
        var orig = URLRequest(url: URL(string: "https://gateway.example.test/map/")!)
        orig.setValue("Bearer secret-tok", forHTTPHeaderField: "Authorization")
        orig.setValue("secret-tok", forHTTPHeaderField: "X-Companion-Mobile-Token")
        orig.setValue("mc_map_sid=abc", forHTTPHeaderField: "Cookie")

        var sameOriginNext = URLRequest(url: URL(string: "https://gateway.example.test/map/index.html")!)
        sameOriginNext.allHTTPHeaderFields = orig.allHTTPHeaderFields
        let kept = URLSessionTransport.sanitizedRedirectRequest(from: orig, to: sameOriginNext)
        #expect(kept.value(forHTTPHeaderField: "Authorization") == "Bearer secret-tok")
        #expect(kept.value(forHTTPHeaderField: "X-Companion-Mobile-Token") == "secret-tok")

        var crossOriginNext = URLRequest(url: URL(string: "https://evil.example.net/steal")!)
        crossOriginNext.allHTTPHeaderFields = orig.allHTTPHeaderFields
        let stripped = URLSessionTransport.sanitizedRedirectRequest(from: orig, to: crossOriginNext)
        #expect(stripped.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(stripped.value(forHTTPHeaderField: "X-Companion-Mobile-Token") == nil)
        #expect(stripped.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test("RemoteEndpointPolicy 拒绝十六进制、八进制、整型与错位数字 IPv4，放行标准域名与私网 IP")
    func malformedIpv4Detection() {
        #expect(RemoteEndpointPolicy.isMalformedIPv4Literal("0x08080808"))
        #expect(RemoteEndpointPolicy.isMalformedIPv4Literal("01002004010"))
        #expect(RemoteEndpointPolicy.isMalformedIPv4Literal("134744072"))
        #expect(RemoteEndpointPolicy.isMalformedIPv4Literal("010.8.8.8"))
        #expect(RemoteEndpointPolicy.isMalformedIPv4Literal("100.0.9.80.4"))
        #expect(RemoteEndpointPolicy.isMalformedIPv4Literal("192.168.1.999"))
        #expect(!RemoteEndpointPolicy.isMalformedIPv4Literal("192.168.1.10"))
        #expect(!RemoteEndpointPolicy.isMalformedIPv4Literal("companion.example.com"))
    }

    @Test("MapPageURL 零明文 Token 认证 URL 与 beta.6 桥方法 navigateToCottage / closeMapView")
    func mapZeroTokenUrlAndBeta6BridgeMethods() throws {
        let url = try MapPageURL.buildCookieAuthenticated(baseURL: URL(string: "https://gateway.example.test")!, theme: .dark)
        #expect(url.absoluteString == "https://gateway.example.test/map/?embed=android&theme=dark")
        #expect(!url.absoluteString.contains("token="))
        #expect(MapInboundParser.parse(json: #"{"method":"navigateToCottage","args":[]}"#) == .bridge(.navigateToCottage))
        #expect(MapInboundParser.parse(json: #"{"method":"closeMapView","args":[]}"#) == .bridge(.closeMapView))
    }

    // MARK: - 5. beta.6 扫描线重叠睡眠去重 & 抖音链接识别 & 场景轻聊回包解析 & WS ext_action_result

    @Test("HealthAggregator 扫描线合并重叠睡眠区间，不双倍计数 Watch + iPhone 重叠样本")
    func sleepSweepLineDeduplicatesOverlaps() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let samples = [
            RawSleepSample(start: base, end: base.addingTimeInterval(3600), stage: .asleepCore),
            RawSleepSample(start: base.addingTimeInterval(1800), end: base.addingTimeInterval(5400), stage: .asleepDeep),
        ]
        let nights = HealthAggregator.nights(from: samples)
        #expect(nights.count == 1)
        // [0, 60m] ∪ [30m, 90m] = 90 分钟，而非 60 + 60 = 120 分钟
        #expect(nights[0].asleepMinute == 90)
        #expect(nights[0].deepMinute == 60)
    }

    @Test("WatchMediaSourceInput 识别抖音分享文案并路由至 CEP 媒体解析，且场景轻聊正确提取 reply_message.text")
    func douyinClassificationAndSceneChatParse() throws {
        let dy = WatchMediaSourceInput.classify("看这个超好玩 https://v.douyin.com/iRNBho6u/ 复制打开")
        if case .bilibili(let canonical) = dy {
            #expect(canonical == "https://v.douyin.com/iRNBho6u/")
        } else {
            Issue.record("Expected Douyin URL to route through server resolve_media")
        }

        let chatJSON = #"{"ok":true,"data":{"reply_message":{"text":"窗外起风了，我刚泡好茶。"}}}"#
        #expect(GatewayClient.parseMapSceneChatReply(from: Data(chatJSON.utf8)) == "窗外起风了，我刚泡好茶。")

        let wsJSON = #"{"type":"ext_action_result","request_id":"r-1","namespace":"video_watch","action":"resolve_preview","ok":true,"data":{"title":"测试视频"}}"#
        let wsEvent = try JSONDecoder().decode(WSEvent.self, from: Data(wsJSON.utf8))
        #expect(wsEvent.isExtensionActionResult)
        #expect(wsEvent.requestID == "r-1")
        #expect(wsEvent.namespace == "video_watch")
        #expect(wsEvent.ok == true)
    }
}
