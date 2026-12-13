import Foundation
@testable import CompanionKit

// 测试辅助：仓库根定位（fixtures 唯一真源在 docs/fixtures/）。
let testRepoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

/// 读取 docs/fixtures 下的脱敏样本。
func loadFixture(_ name: String) throws -> Data {
    try Data(contentsOf: testRepoRoot.appendingPathComponent("docs/fixtures").appendingPathComponent(name))
}

func jsonData(_ json: String) -> Data { Data(json.utf8) }

/// 脚本化 HTTPTransport 记录的一次请求（只取断言需要的字段，避免跨 actor 传 URLRequest）。
struct RecordedRequest: Equatable, Sendable {
    let url: String
    let method: String
    let headers: [String: String]
    let body: Data?
    /// 每次请求实际设置的超时（URLRequest 默认 60；长请求应等于 `GatewayClient.longRequestTimeout`）。
    let timeoutInterval: TimeInterval

    init(_ request: URLRequest) {
        self.url = request.url?.absoluteString ?? ""
        self.method = request.httpMethod ?? ""
        self.headers = request.allHTTPHeaderFields ?? [:]
        self.body = request.httpBody
        self.timeoutInterval = request.timeoutInterval
    }
}

/// 脚本步骤：返回固定响应或抛传输错误。
enum ScriptedStep: Sendable {
    case respond(status: Int, body: Data)
    case fail(GatewayError)

    static func json(_ status: Int = 200, _ json: String) -> ScriptedStep {
        .respond(status: status, body: Data(json.utf8))
    }
}

/// 确定性假 transport：按顺序消费脚本，记录每次请求。GatewayClient 测试的主力注入点。
actor ScriptedHTTPTransport: HTTPTransport {
    private var steps: [ScriptedStep]
    private var requests: [RecordedRequest] = []

    init(_ steps: [ScriptedStep]) { self.steps = steps }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(RecordedRequest(request))
        guard !steps.isEmpty else { throw GatewayError.transport(.unknown) }
        switch steps.removeFirst() {
        case .respond(let status, let body):
            let url = request.url ?? URL(string: "http://demo-gateway:6322")!
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ) else {
                throw GatewayError.transport(.unknown)
            }
            return (body, response)
        case .fail(let error):
            throw error
        }
    }

    func recordedRequests() -> [RecordedRequest] { requests }
}

/// URLProtocol 子类：只用于证明 URLSessionTransport 真能跑通（冒烟），不做业务断言。
final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = MockURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// 并发计数（断言「刷新恰好 1 次」/「操作重试次数」）。
actor Counter {
    private(set) var value = 0
    @discardableResult func increment() -> Int {
        value += 1
        return value
    }
}

/// 测试闸门：让刷新闭包挂起，保证两个 401 都进入同一 in-flight Task 后再放行。
actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

struct OutboxCall: Equatable, Sendable {
    let path: String
    let method: String
    let body: Data?
    let requiresAuth: Bool
    let idempotencyKey: String
}

enum OutboxStep: Sendable {
    case success
    case failure(GatewayError)
}

/// 确定性假 sender：按顺序返回成功/失败，记录每次调用（用于 Outbox 测试）。
actor ScriptedOutboxSender: OutboxSending {
    private var steps: [OutboxStep]
    private var calls: [OutboxCall] = []

    init(_ steps: [OutboxStep]) { self.steps = steps }

    func send(path: String, method: String, body: Data?, requiresAuth: Bool, idempotencyKey: String) async throws {
        calls.append(OutboxCall(path: path, method: method, body: body, requiresAuth: requiresAuth, idempotencyKey: idempotencyKey))
        guard !steps.isEmpty else { return }
        switch steps.removeFirst() {
        case .success: return
        case .failure(let error): throw error
        }
    }

    func recordedCalls() -> [OutboxCall] { calls }
}

/// 可注入时钟（测试推进时间，不真 sleep）。
final class MutableClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(_ interval: TimeInterval) { now = now.addingTimeInterval(interval) }
}

/// 有界轮询等待：超时即抛错（替代无超时的 while + Task.yield）。
struct WaitTimeout: Error {}
func waitUntil(
    timeout: Duration = .seconds(2),
    _ condition: @escaping @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while await !condition() {
        if ContinuousClock.now > deadline { throw WaitTimeout() }
        try await Task.sleep(for: .milliseconds(1))
    }
}

/// 首调用挂起直到 gate 打开的 sender（验证 drain 重入保护）。
actor GatedOutboxSender: OutboxSending {
    private var keys: [String] = []
    private let gate: Gate
    init(gate: Gate) { self.gate = gate }
    func send(path: String, method: String, body: Data?, requiresAuth: Bool, idempotencyKey: String) async throws {
        keys.append(idempotencyKey)
        await gate.wait()
    }
    func recordedKeys() -> [String] { keys }
}
