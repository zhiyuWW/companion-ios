import Foundation
import Testing
@testable import CompanionKit

/// 回归：建房/游戏建房是文档规定的 90s 级长请求（docs/04-protocol.md:29「长请求（建房/LLM/上传）read 90s」；
/// docs/spec/01-protocol-and-data.md:65,267 同为 90s），不能按普通请求的 10s 发出——
/// 首次冷启动建房超过 10s 会被 `URLError.timedOut` 收敛成「地址不可达：连接超时」（用户报的首建失败根因）。
@Suite("longRequest")
struct LongRequestTests {
    private func makeClient(_ transport: ScriptedHTTPTransport) -> GatewayClient {
        GatewayClient(
            baseURL: URL(string: "http://demo-gateway:6322")!,
            transport: transport,
            tokenProvider: { "sess_demo" }
        )
    }

    @Test("建房与游戏建房按 90s 发出；普通写请求仍走默认超时")
    func createEndpointsUseLongTimeout() async throws {
        let transport = ScriptedHTTPTransport(Array(repeating: .json(200, #"{"ok":true,"data":{}}"#), count: 3))
        let client = makeClient(transport)
        _ = try await client.roomCreate(RoomCreateRequest(mode: "call", client: "ios_native", requestId: "req-create"))
        _ = try await client.gameRoomCreate(GameRoomCreateRequest(requestId: "req-game", gameType: "tictactoe"))
        _ = try await client.roomInvite(RoomInviteRequest(requestId: "req-invite", expiresInSeconds: 600))

        let recorded = await transport.recordedRequests()
        #expect(recorded.count == 3)
        // 首次请求必须是完整绝对地址（不是空 URL / 相对路径）。
        #expect(recorded[0].url.hasPrefix("http://demo-gateway:6322/"))
        #expect(recorded[0].timeoutInterval == GatewayClient.longRequestTimeout)
        #expect(recorded[1].timeoutInterval == GatewayClient.longRequestTimeout)
        // 普通写请求不应被一起放大到 90s（URLRequest 默认值）。
        #expect(recorded[2].timeoutInterval != GatewayClient.longRequestTimeout)
    }

    @Test("长请求超时常量对齐文档的 90s")
    func longRequestTimeoutMatchesDocumentedContract() {
        #expect(GatewayClient.longRequestTimeout == 90)
    }
}
