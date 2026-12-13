import Testing
import Foundation
@testable import CompanionKit

@Suite("UserFacingError")
struct UserFacingErrorTests {

    private func map(_ error: Error, pairing: Bool = false) -> UserFacingError {
        UserFacingErrorMapper.map(error, context: pairing ? .pairing : .general)
    }

    private func hasIPv4(_ text: String) -> Bool {
        text.range(of: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, options: .regularExpression) != nil
    }

    private func hasUUID(_ text: String) -> Bool {
        text.range(of: #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, options: .regularExpression) != nil
    }

    @Test("401 需要重新配对、不可重试")
    func unauthorizedNeedsRePair() {
        let error = map(GatewayError.httpStatus(code: 401, message: "unauthorized"))
        #expect(error.category == .needsRePair)
        #expect(error.action == .rePair)
        #expect(error.isRetryable == false)
        #expect(error.title.contains("失效") || error.title.contains("配对"))
        #expect(error.message.contains("重新配对"))
    }

    @Test("403 同样归入需要重新配对")
    func forbiddenNeedsRePair() {
        let error = map(GatewayError.httpStatus(code: 403, message: nil))
        #expect(error.category == .needsRePair)
        #expect(error.action == .rePair)
        #expect(error.isRetryable == false)
    }

    @Test("配对页 401 说明配对码错误")
    func pairingUnauthorizedIsPairingCodeError() {
        let error = map(GatewayError.httpStatus(code: 401, message: nil), pairing: true)
        #expect(error.category == .needsRePair)
        #expect(error.title.contains("配对码"))
        #expect(error.actionHint.contains("配对"))
    }

    @Test("超时可重试且给出 90 秒长请求说明")
    func timeoutIsRetryable() {
        let error = map(GatewayError.transport(.timeout))
        #expect(error.category == .retryable)
        #expect(error.isRetryable == true)
        #expect(error.action == .retry)
        #expect(error.message.contains("90 秒"))
        #expect(error.message.contains("重试"))
    }

    @Test("离线与 DNS 失败可重试")
    func offlineAndDNSAreRetryable() {
        let offline = map(GatewayError.transport(.offline))
        #expect(offline.category == .offline)
        #expect(offline.isRetryable)
        #expect(offline.action == .checkNetwork)

        let dns = map(GatewayError.transport(.hostUnresolved))
        #expect(dns.isRetryable)
        #expect(dns.action == .checkNetwork)

        let refused = map(GatewayError.transport(.connectionRefused))
        #expect(refused.isRetryable)
        #expect(refused.action == .retry)
    }

    @Test("ok:false 信封透传 message 但脱敏令牌与内网 IP")
    func serverFailureIsSanitized() {
        let failure = GatewayFailure(
            message: "房间已过期；session_token=abc123def456456；地址 192.168.1.23 不可达",
            code: "room_expired",
            uncertain: false
        )
        let error = map(GatewayError.envelope(failure))
        #expect(error.category == .notRetryable)
        #expect(error.isRetryable == false)
        #expect(error.action == .checkInput)
        #expect(error.message.contains("房间已过期"))
        #expect(error.message.contains("room_expired"))
        #expect(!error.message.contains("abc123def456456"))
        #expect(!error.message.contains("session_token="))
        #expect(!hasIPv4(error.displayText))
    }

    @Test("uncertain 可重试但要求原样重试、不得当成功")
    func uncertainRequiresSameRequestRetry() {
        let error = map(GatewayError.uncertain(GatewayFailure(message: "结果未知", code: nil, uncertain: true)))
        #expect(error.category == .uncertain)
        #expect(error.isRetryable)
        #expect(error.action == .retry)
        #expect(error.message.contains("原样重试") || error.message.contains("同一请求标识"))
    }

    @Test("未知错误兜底不显示内部类型名")
    func unknownErrorFallsBack() {
        struct SomeInternalError: Error {}
        let error = map(SomeInternalError())
        #expect(error.category == .unknown)
        #expect(error.isRetryable)
        #expect(error.title == "出了点问题")
        #expect(!error.message.contains("SomeInternalError"))
        #expect(!error.displayText.contains("Error"))
    }

    @Test("解码失败不泄露底层说明")
    func decodingDoesNotLeakUnderlying() {
        let failure = DecodingFailure(type: "StatusData", path: "data.games[0]", underlying: "keyNotFound(...)")
        let error = map(GatewayError.decoding(failure))
        #expect(error.category == .notRetryable)
        #expect(error.isRetryable == false)
        #expect(!error.displayText.contains("StatusData"))
        #expect(!error.displayText.contains("keyNotFound"))
        #expect(error.action == .checkServerAddress)
    }

    @Test("404/405 静默降级：不支持、不重试")
    func endpointUnavailableIsSilentDegrade() {
        let error = map(GatewayError.endpointUnavailable(httpStatus: 404))
        #expect(error.category == .unsupported)
        #expect(error.isRetryable == false)
        #expect(error.action == .none)
        #expect(!error.message.contains("404"))
    }

    @Test("5xx 与 429 可重试，429 提示稍后再试")
    func serverErrorsAreRetryable() {
        let server = map(GatewayError.httpStatus(code: 503, message: nil))
        #expect(server.category == .retryable)
        #expect(server.isRetryable)

        let limited = map(GatewayError.httpStatus(code: 429, message: nil))
        #expect(limited.isRetryable)
        #expect(limited.action == .waitAndRetry)
        #expect(limited.title.contains("频繁"))
    }

    @Test("服务端 message 是原始 JSON 时不进 UI")
    func rawJSONIsNotShown() {
        let failure = GatewayFailure(message: "{\"ok\":false,\"code\":\"bad\",\"message\":\"boom\"}", code: "bad", uncertain: false)
        let error = map(GatewayError.httpFailure(httpStatus: 500, failure: failure))
        #expect(!error.message.contains("{"))
        #expect(!error.message.contains("ok"))
        #expect(error.message.contains("详细错误信息") || error.message.contains("稍后重试"))
        #expect(!hasUUID(error.displayText))
    }

    @Test("所有映射结果都有中文标题与正文，且不含 IP/UUID 形态")
    func allMappingsAreUserFacing() {
        let samples: [Error] = [
            GatewayError.transport(.timeout),
            GatewayError.transport(.offline),
            GatewayError.transport(.hostUnresolved),
            GatewayError.transport(.connectionRefused),
            GatewayError.transport(.tlsFailure),
            GatewayError.transport(.cancelled),
            GatewayError.transport(.unknown),
            GatewayError.httpStatus(code: 401, message: nil),
            GatewayError.httpStatus(code: 500, message: nil),
            GatewayError.envelope(GatewayFailure(message: "拒绝", code: "denied", uncertain: false)),
            GatewayError.uncertain(GatewayFailure(message: nil, code: nil, uncertain: true)),
            GatewayError.decoding(DecodingFailure(type: "T", path: nil, underlying: "x")),
            GatewayError.endpointUnavailable(httpStatus: 405),
            GatewayError.configurationMismatch(path: "/api/v1/status")
        ]
        for sample in samples {
            let mapped = UserFacingErrorMapper.map(sample)
            #expect(!mapped.title.isEmpty)
            #expect(!mapped.message.isEmpty)
            #expect(!mapped.actionHint.isEmpty)
            #expect(!hasIPv4(mapped.displayText))
            #expect(!hasUUID(mapped.displayText))
        }
    }

    @Test("配置错误不可重试且不暴露内部路径")
    func configurationMismatchIsNotRetryable() {
        let error = map(GatewayError.configurationMismatch(path: "/api/v1/secret-status"))
        #expect(error.category == .notRetryable)
        #expect(error.isRetryable == false)
        #expect(error.action == .checkServerAddress)
        #expect(!error.displayText.contains("/api/v1/secret-status"))
    }

    @Test("400 业务拒绝带服务端可读信息且不可重试")
    func badRequestKeepsReadableMessage() {
        let failure = GatewayFailure(message: "目标用户不存在", code: "missing_target_user", uncertain: false)
        let error = map(GatewayError.httpFailure(httpStatus: 400, failure: failure))
        #expect(error.category == .notRetryable)
        #expect(error.action == .checkInput)
        #expect(error.message.contains("目标用户不存在"))
        #expect(error.message.contains("missing_target_user"))
    }
}
