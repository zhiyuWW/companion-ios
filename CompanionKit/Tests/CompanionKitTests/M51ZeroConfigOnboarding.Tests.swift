import Foundation
import Testing
@testable import CompanionKit

@Suite("M51 一键配置链接解析（SetupLinkPayload）")
struct SetupLinkPayloadTests {
    @Test func parsesDualRouteAndPairingCodeFromShareText() {
        let text = "电脑端一键配对链接：companion://setup?lan=http://192.168.1.20:16322&remote=https://companion.example.test&pair_code=abc12345 请在手机 App 粘贴或扫码"
        let result = SetupLinkPayload.parse(text)
        guard case .valid(let payload) = result else {
            Issue.record("应解析成功，实际: \(result)")
            return
        }
        #expect(payload.lanBaseURL?.absoluteString == "http://192.168.1.20:16322")
        #expect(payload.remoteBaseURL?.absoluteString == "https://companion.example.test")
        #expect(payload.pairingCode == "abc12345")
        #expect(payload.primaryAddress?.absoluteString == "http://192.168.1.20:16322")
    }

    @Test func rejectsPlainHTTPForRemoteToPreserveATS() {
        let result = SetupLinkPayload.parse("companion://setup?remote=http://companion.example.test")
        if case .invalid(let reason) = result {
            #expect(reason.contains("https://"))
        } else {
            Issue.record("公网明文 remote 必须被拒绝")
        }
    }

    @Test func roundTripsBuiltURL() throws {
        let original = SetupLinkPayload(
            lanBaseURL: URL(string: "http://192.168.1.8:16322"),
            remoteBaseURL: URL(string: "https://companion.example.test"),
            mapStandaloneURL: URL(string: "https://map.example.test"),
            pairingCode: "code999"
        )
        let url = try #require(original.buildURL())
        #expect(SetupLinkPayload.parse(url.absoluteString) == .valid(original))
    }

    @Test func acceptsCloudflareTailscaleAndCustomPortHTTPSRoutesInPairQR() {
        let samples: [(label: String, remote: String)] = [
            ("Cloudflare Tunnel", "https://companion-demo.trycloudflare.com"),
            ("Tailscale HTTPS", "https://my-mac.tail12345.ts.net"),
            ("SakuraFrp / Custom Port HTTPS", "https://lt.frp.example.test:49000"),
        ]
        for sample in samples {
            let encodedLan = "http://192.168.1.20:6322".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
            let encodedRemote = sample.remote.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
            let qr = "companion://pair?url=\(encodedLan)&code=otp_abc&v=2&urls=\(encodedLan),\(encodedRemote)"
            guard case .valid(let payload) = SetupLinkPayload.parse(qr) else {
                Issue.record("\(sample.label) 应解析成功")
                continue
            }
            #expect(payload.lanBaseURL?.absoluteString == "http://192.168.1.20:6322")
            #expect(payload.remoteBaseURL?.absoluteString == sample.remote)
            #expect(payload.candidateURLs.count == 2)
        }
    }

    @Test func rejectsMissingBothLanAndRemote() {
        if case .invalid = SetupLinkPayload.parse("companion://setup?pair_code=onlycode") {
            // ok
        } else {
            Issue.record("无任何地址的配置链接必须被拒绝")
        }
    }
}

@Suite("M51 一键连接体检（ConnectionPreflight）")
struct ConnectionPreflightTests {
    @Test func diagnosesFrpLocalHttpsMisconfiguration() {
        let items = ConnectionPreflight.evaluate(
            gatewayOutcome: .ok(httpStatus: 200),
            mapOutcome: .httpStatus(404),
            remoteOutcome: .httpStatus(502),
            usingRemoteAsPrimary: false,
            hasStandaloneMap: false
        )
        let mapItem = items.first { $0.id == "map" }
        let remoteItem = items.first { $0.id == "remote" }
        #expect(mapItem?.severity == .warn)
        #expect(mapItem?.suggestion?.contains("16322") == true)
        #expect(remoteItem?.severity == .fail)
        #expect(remoteItem?.suggestion?.contains("反代至 HTTPS") == true)
    }

    @Test func separatesUntrustedTLSCertificateFrom502UpstreamFailure() {
        let items = ConnectionPreflight.evaluate(
            gatewayOutcome: .ok(httpStatus: 200),
            mapOutcome: .ok(httpStatus: 200),
            remoteOutcome: .tlsError,
            usingRemoteAsPrimary: false,
            hasStandaloneMap: false
        )
        let remoteItem = items.first { $0.id == "remote" }
        #expect(remoteItem?.severity == .fail)
        #expect(remoteItem?.summary.contains("不受 iOS 信任") == true)
        #expect(remoteItem?.suggestion?.contains("自签证书") == true)
    }

    @Test func reportsAllPassWhenHealthy() {
        let items = ConnectionPreflight.evaluate(
            gatewayOutcome: .ok(httpStatus: 200),
            mapOutcome: .ok(httpStatus: 200),
            remoteOutcome: .ok(httpStatus: 200),
            usingRemoteAsPrimary: true,
            hasStandaloneMap: false
        )
        #expect(items.allSatisfy { $0.severity == .pass })
    }
}
