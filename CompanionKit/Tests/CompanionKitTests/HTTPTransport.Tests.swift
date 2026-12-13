import Foundation
import Testing
@testable import CompanionKit

/// 冒烟：证明 URLSessionTransport 真的能经 URLSession + URLProtocol 收发（不依赖网络）。
///
/// 两个断言合在同一条测试里：`MockURLProtocol.handler` 是进程级静态状态，
/// 拆成两条并行测试会互相踩（实测出现过 200 被另一条的连接拒绝覆盖）。
@Test func urlSessionTransportSmokeAndConnectionFailureMapping() async throws {
    let configuration = URLSessionTransport.defaultConfiguration()
    #expect(configuration.timeoutIntervalForRequest == 10)
    // 资源超时是整条请求的独立上限，必须覆盖 90s 长请求，否则长请求会被它先掐断。
    #expect(configuration.timeoutIntervalForResource >= GatewayClient.longRequestTimeout)
    configuration.protocolClasses = [MockURLProtocol.self]
    let transport = URLSessionTransport(configuration: configuration)
    let request = URLRequest(url: URL(string: "http://demo-gateway:6322/health")!)
    defer { MockURLProtocol.handler = nil }

    // 1) 正常 200：data + HTTPURLResponse 原样返回。
    MockURLProtocol.handler = { request in
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, jsonData(#"{"ok":true,"data":{"api_version":"1.0"}}"#))
    }
    let (data, response) = try await transport.send(request)
    #expect(response.statusCode == 200)
    let envelope = try JSONDecoder().decode(GatewayEnvelope<HealthResponse>.self, from: data)
    #expect(envelope.isSuccess)
    #expect(envelope.data?.apiVersion == "1.0")

    // 2) 连接被拒 → 可区分的网关不可达错误，不吞成空数据。
    MockURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
    do {
        _ = try await transport.send(request)
        Issue.record("连接被拒不应返回成功/空数据")
    } catch let error as GatewayError {
        guard case .transport(let kind) = error else {
            Issue.record("应为 transport 错误，实际 \(error)")
            return
        }
        #expect(kind == .connectionRefused)
        #expect(kind.isGatewayUnreachable)
    }
}
