import Foundation
import Testing
@testable import CompanionKit

/// 回归：首次建房「地址不可达」后，App 层用同一个 request_id 恰好自动再试一次
/// （依赖 vendor mobile_together.py:303-313 stable_retry 的幂等语义），而不是一次超时就报错。
@Suite("transportRetry")
struct TransportRetryTests {
    @Test("网关不可达：恰好重试一次，第二次成功即返回")
    func retriesExactlyOnceAndSucceeds() async throws {
        let attempts = Counter()
        let sleeps = Counter()
        let value = try await TransportRetry.run(delay: .milliseconds(1), sleep: { _ in
            _ = await sleeps.increment()
        }) {
            let attempt = await attempts.increment()
            if attempt == 1 { throw GatewayError.transport(.timeout) }
            return attempt
        }
        #expect(value == 2)
        let attemptCount = await attempts.value
        let sleepCount = await sleeps.value
        #expect(attemptCount == 2)
        #expect(sleepCount == 1)
    }

    @Test("第二次仍失败：原样抛出，绝不重试第三次")
    func propagatesSecondFailure() async throws {
        let attempts = Counter()
        do {
            _ = try await TransportRetry.run(delay: .milliseconds(1), sleep: { _ in }) {
                _ = await attempts.increment()
                throw GatewayError.transport(.connectionRefused)
            }
            Issue.record("两次都失败时应抛出")
        } catch let error as GatewayError {
            guard case .transport(let kind) = error else {
                Issue.record("应为 transport 错误，实际 \(error)")
                return
            }
            #expect(kind == .connectionRefused)
        }
        let attemptCount = await attempts.value
        #expect(attemptCount == 2)
    }

    @Test("HTTP 业务错误不自动重试")
    func doesNotRetryBusinessErrors() async throws {
        let attempts = Counter()
        do {
            _ = try await TransportRetry.run(delay: .milliseconds(1), sleep: { _ in }) {
                _ = await attempts.increment()
                throw GatewayError.httpStatus(code: 500, message: "boom")
            }
            Issue.record("应抛出 HTTP 错误")
        } catch let error as GatewayError {
            #expect(error.httpStatus == 500)
        }
        let attemptCount = await attempts.value
        #expect(attemptCount == 1)
    }

    @Test("只有网关不可达类传输错误可重试")
    func classifiesRetryableTransportErrors() {
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.timeout)))
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.connectionRefused)))
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.hostUnresolved)))
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.offline)))
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.unknown)) == false)
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.cancelled)) == false)
        #expect(TransportRetry.shouldRetry(GatewayError.transport(.tlsFailure)) == false)
        #expect(TransportRetry.shouldRetry(GatewayError.httpStatus(code: 503, message: nil)) == false)
    }
}
