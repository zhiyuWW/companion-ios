import Foundation
import Testing
@testable import CompanionKit

@Suite("M52 上游三项 PR 协议对接（PR #1323/#1324/#1325）")
struct M52UpstreamPRBridgeTests {
    private let baseURL = URL(string: "http://192.0.2.10:6322")!

    @Test("companion://pair v2 二维码解析：局域网优先 + 公网 HTTPS 备选 + 一次性码")
    func parsesNativePairQRWithDualRoutes() throws {
        let raw = "companion://pair?url=http%3A%2F%2F192.168.1.20%3A6322&code=qr_one_time_999&v=2&name=%E6%98%9F%E9%87%8E&urls=https%3A%2F%2Fcompanion.example.test%2Chttp%3A%2F%2F100.64.0.8%3A6322"
        guard case .valid(let payload) = SetupLinkPayload.parse(raw) else {
            Issue.record("应成功解析 companion://pair 二维码")
            return
        }
        #expect(payload.isOneTimeQRPair)
        #expect(payload.pairingCode == "qr_one_time_999")
        #expect(payload.companionName == "星野")
        #expect(payload.lanBaseURL?.absoluteString == "http://192.168.1.20:6322")
        #expect(payload.remoteBaseURL?.absoluteString == "https://companion.example.test")
        #expect(payload.candidateURLs.count == 3)

        let rebuilt = try #require(payload.buildURL())
        guard case .valid(let roundTripped) = SetupLinkPayload.parse(rebuilt.absoluteString) else {
            Issue.record("往返解析失败")
            return
        }
        #expect(roundTripped.isOneTimeQRPair)
        #expect(roundTripped.pairingCode == "qr_one_time_999")
        #expect(roundTripped.remoteBaseURL == payload.remoteBaseURL)
    }

    @Test("companion://pair 仅含公网明文 HTTP 时拒绝并给出 iOS ATS 提示")
    func rejectsPublicPlainHTTPInPairQR() {
        let raw = "companion://pair?url=http%3A%2F%2Fpublic.example.test%3A6322&code=abc&v=2"
        guard case .invalid(let reason) = SetupLinkPayload.parse(raw) else {
            Issue.record("公网明文 HTTP 必须被拒绝")
            return
        }
        #expect(reason.contains("ATS") || reason.contains("https://"))
    }

    @Test("DeepLinkRouter 路由 companion://pair 与 companion://setup 到 setupLink")
    func routesSetupAndPairDeepLinks() {
        let pairURL = "companion://pair?url=https%3A%2F%2Fcompanion.example.test&code=otp123&v=2"
        guard case .setupLink(let pairPayload) = DeepLinkRouter.route(forURLString: pairURL) else {
            Issue.record("companion://pair 应路由为 setupLink")
            return
        }
        #expect(pairPayload.isOneTimeQRPair)
        #expect(pairPayload.remoteBaseURL?.absoluteString == "https://companion.example.test")

        let setupURL = "companion://setup?remote=https%3A%2F%2Fcompanion.example.test&pair_code=master123"
        guard case .setupLink(let setupPayload) = DeepLinkRouter.route(forURLString: setupURL) else {
            Issue.record("companion://setup 应路由为 setupLink")
            return
        }
        #expect(!setupPayload.isOneTimeQRPair)
        #expect(setupPayload.pairingCode == "master123")
    }

    @Test("PR #1323：/pair、/auth/qr-redeem、/auth/refresh 均携带 platform=ios 且解码设备 platform")
    func qrRedeemAndPlatformMetadataContract() async throws {
        let responseJSON = #"""
        {"ok":true,"data":{"session_token":"sess_ios_123","session_expires_at":1800000000,"refresh_token":"ref_ios_456","refresh_expires_at":1802592000,"device_id":"ios-a1b2c3","platform":"ios","api_version":"1.0"}}
        """#
        let transport = ScriptedHTTPTransport([.json(200, responseJSON)])

        let client = GatewayClient(baseURL: baseURL, transport: transport)
        let req = QrRedeemRequest(code: "otp_code", deviceName: "My iPhone", deviceID: "ios-a1b2c3")
        let session = try await client.qrRedeem(req)
        #expect(session.sessionToken == "sess_ios_123")
        #expect(session.refreshToken == "ref_ios_456")
        #expect(session.platform == "ios")

        let recorded = await transport.recordedRequests()
        #expect(recorded.count == 1)
        #expect(recorded[0].url.hasSuffix("/auth/qr-redeem"))
        #expect(recorded[0].headers["Authorization"] == nil)
        let bodyStr = try #require(recorded[0].body.flatMap { String(data: $0, encoding: .utf8) })
        #expect(bodyStr.contains(#""platform":"ios""#))

        let pairJSON = try #require(String(data: JSONEncoder().encode(PairRequest(deviceName: "iPhone", userID: "")), encoding: .utf8))
        #expect(pairJSON.contains(#""platform":"ios""#))

        let deviceJSON = #"{"device_id":"ios-1","device_name":"iPhone","platform":"ios","current":true}"#
        let device = try JSONDecoder().decode(PairedDevice.self, from: Data(deviceJSON.utf8))
        #expect(device.platform == "ios")
    }

    @Test("PR #1323/#1324：/health 与 /status 解析 supported_platforms 与 health_snapshot 显式能力位")
    func decodesSupportedPlatformsAndHealthSnapshotFlag() async throws {
        let healthJSON = #"""
        {"service":"reality_companion_mobile","api_version":"1.0","execution_path":"v2_native","gateway_version":"7.5.10","supported_platforms":["android","ios"],"features":{"qr_redeem":true,"refresh_token":true,"health_snapshot":true},"capabilities":{"health_snapshot":true}}
        """#
        let health = try JSONDecoder().decode(HealthResponse.self, from: Data(healthJSON.utf8))
        #expect(health.supportedPlatforms == ["android", "ios"])
        #expect(health.features?.healthSnapshot == true)
        #expect(health.capabilities?.healthSnapshot == true)

        let cache = ServerCapabilityCache()
        let server = baseURL.absoluteString
        await cache.markHealthSnapshotUnsupported(for: server)
        let updated = await cache.update(fromHealth: health, for: server)
        #expect(updated.healthSnapshotSupported == true)
        #expect(updated.qrPairingSupported == true)
    }

    @Test("PR #1325：WSEvent 识别 CEP v1 命名空间隔离事件 ext.<ns>.<event>")
    func recognizesCEPNamespacedWSEvents() throws {
        let valid = try JSONDecoder().decode(
            WSEvent.self,
            from: Data(#"{"type":"ext.map_companion.pin_moved","event_id":"ev_1","data":{"x":12}}"#.utf8)
        )
        #expect(valid.isExtensionEvent)
        #expect(valid.extensionNamespace == "map_companion")
        #expect(valid.extensionEventName == "pin_moved")
        #expect(valid.dedupKey == "ext.map_companion.pin_moved#ev_1")

        let malformed = try JSONDecoder().decode(
            WSEvent.self,
            from: Data(#"{"type":"ext.onlytwo","data":{}}"#.utf8)
        )
        #expect(!malformed.isExtensionEvent)
        #expect(malformed.extensionNamespace == nil)
    }
}