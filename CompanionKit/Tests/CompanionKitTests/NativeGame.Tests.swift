import Foundation
import Testing
@testable import CompanionKit

@Suite("nativeGame")
struct NativeGameTests {
    /// 假房间 token：满足 [A-Za-z0-9_-]{24,80}（vendor game/server.py:22），非真实值。
    private let token = "fake-native-room-token-0123456789abcdef"

    private func makeLink(_ token: String) -> GameRoomLink {
        GameRoomLink(code: token, baseURL: URL(string: "http://demo-gateway:6322")!)!
    }

    private func okBody(status: String = "active", turn: Int = 1, human: Int = 1,
                        winner: Int = 0, draw: Bool = false) -> String {
        let bot = human == 1 ? 2 : 1
        return """
        {"status":"ok","data":{
          "game":{"game_id":"g1","game_type":"tictactoe","status":"\(status)",
            "state":{"board":[[1,0,0],[0,2,0],[0,0,0]],"turn":\(turn),"winner":\(winner),
                     "draw":\(draw),"human_mark":\(human),"bot_mark":\(bot),
                     "difficulty":"normal","move_count":2,"last_move":[1,1]},
            "moves":[[0,0,1],[1,1,2]],"interactions":[],"outcome":null,"result":null},
          "result":null,
          "partner":{"name":"小伴","avatar_url":""},
          "expires_at":1767225600.0}}
        """
    }

    @Test("state 按 vendor 契约解码并读 GET 路径")
    func nativeStateDecodesTicTacToeContract() async throws {
        let transport = ScriptedHTTPTransport([.json(200, okBody())])
        let snapshot = try await NativeGameClient(link: makeLink(token), transport: transport)!.fetchState()
        #expect(snapshot.isTicTacToe)
        #expect(snapshot.myMark == 1)
        #expect(snapshot.partnerMark == 2)
        #expect(snapshot.isMyTurn)
        #expect(snapshot.game?.state?.board == [[1, 0, 0], [0, 2, 0], [0, 0, 0]])
        #expect(snapshot.partner?.displayName == "小伴")
        let recorded = await transport.recordedRequests()
        #expect(recorded.count == 1)
        #expect(recorded[0].method == "GET")
        #expect(recorded[0].url == "http://demo-gateway:6322/api/native/\(token)/state")
        #expect(recorded[0].headers["Origin"] == "http://demo-gateway:6322")
    }

    @Test("落子 POST action，body 只有 action/row/column 三键")
    func nativeMovePostsExactActionBody() async throws {
        let transport = ScriptedHTTPTransport([.json(200, okBody(turn: 2))])
        let snapshot = try await NativeGameClient(link: makeLink(token), transport: transport)!.move(row: 1, column: 2)
        #expect(snapshot.game?.status == "active")
        let recorded = await transport.recordedRequests()
        #expect(recorded[0].method == "POST")
        #expect(recorded[0].url == "http://demo-gateway:6322/api/native/\(token)/action")
        #expect(recorded[0].headers["Content-Type"] == "application/json")
        let body = try #require(recorded[0].body)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["action", "row", "column"])
        #expect(object["action"] as? String == "move")
        #expect(object["row"] as? Int == 1)
        #expect(object["column"] as? Int == 2)
    }

    @Test("410 链接过期按 HTTP 状态透出，不吞成空局面")
    func nativeLinkExpiredSurfacesStatus() async throws {
        let transport = ScriptedHTTPTransport([.json(410, #"{"status":"error","message":"对局链接已失效"}"#)])
        do {
            _ = try await NativeGameClient(link: makeLink(token), transport: transport)!.fetchState()
            Issue.record("410 应抛错")
        } catch let error as GatewayError {
            #expect(error.httpStatus == 410)
            #expect(error.isRetryable == false)
        }
    }

    @Test("404/405 走既有 endpointUnavailable 分层")
    func native404UsesEndpointUnavailableLayering() async throws {
        let transport = ScriptedHTTPTransport([.json(404, #"{"status":"error","message":"对局链接无效"}"#)])
        do {
            _ = try await NativeGameClient(link: makeLink(token), transport: transport)!.fetchState()
            Issue.record("404 应抛错")
        } catch let error as GatewayError {
            #expect(error.isEndpointUnavailable)
            #expect(error.httpStatus == 404)
        }
    }

    @Test("棋盘结构漂移（2x3）解码即失败，不渲染脏棋盘")
    func nativeMalformedBoardFailsDecoding() async throws {
        let body = """
        {"status":"ok","data":{"game":{"game_id":"g1","game_type":"tictactoe","status":"active",
          "state":{"board":[[0,0,0],[0,0,0]],"turn":1,"winner":0,"draw":false,
                   "human_mark":1,"bot_mark":2,"difficulty":"normal","move_count":0},
          "moves":[],"interactions":[],"outcome":null,"result":null},
          "result":null,"partner":{"name":"","avatar_url":""},"expires_at":1.0}}
        """
        let transport = ScriptedHTTPTransport([.json(200, body)])
        do {
            _ = try await NativeGameClient(link: makeLink(token), transport: transport)!.fetchState()
            Issue.record("非法棋盘应抛 decoding")
        } catch let error as GatewayError {
            if case .decoding(let failure) = error {
                #expect(failure.path == "game.state.board")
            } else {
                Issue.record("期望 decoding，实际 \(error)")
            }
        }
    }

    @Test("终局快照识别胜负并给出结果文案")
    func nativeTerminalSnapshotReportsOutcome() async throws {
        let transport = ScriptedHTTPTransport([.json(200, okBody(status: "finished", turn: 2, winner: 1))])
        let snapshot = try await NativeGameClient(link: makeLink(token), transport: transport)!.fetchState()
        #expect(snapshot.isTerminal)
        #expect(snapshot.isMyTurn == false)
        #expect(snapshot.outcomeText == "你赢了")
    }

    @Test("partner.avatar_url 相对路径按房间 origin 解析为绝对 URL")
    func partnerAvatarRelativePathResolvesAgainstRoomOrigin() throws {
        // vendor: rooms_methods.py:69 生成 f"/api/native/{ticket}/avatar"（相对路径），
        // 网页端直接交给 <img src> 由浏览器按页面 origin 解析（native.js:214-224）。
        let client = try #require(NativeGameClient(link: makeLink(token)))
        let url = try #require(client.resolveAvatarURL("/api/native/\(token)/avatar"))
        #expect(url.absoluteString == "http://demo-gateway:6322/api/native/\(token)/avatar")
    }

    @Test("avatar_url 空值/绝对地址/协议相对地址一律拒绝，回退占位头像")
    func partnerAvatarRejectsNonOriginRelativeValues() throws {
        let client = try #require(NativeGameClient(link: makeLink(token)))
        #expect(client.resolveAvatarURL(nil) == nil)
        #expect(client.resolveAvatarURL("") == nil)
        #expect(client.resolveAvatarURL("   ") == nil)
        #expect(client.resolveAvatarURL("//evil.example/avatar.jpg") == nil)
        #expect(client.resolveAvatarURL("https://evil.example/avatar.jpg") == nil)
    }

    @Test("legacy room 路由不能构造原生客户端")
    func legacyRoomRouteIsRejected() {
        let link = GameRoomLink(code: token, baseURL: URL(string: "http://demo-gateway:6322")!, route: .room)!
        #expect(NativeGameClient(link: link) == nil)
    }
}
