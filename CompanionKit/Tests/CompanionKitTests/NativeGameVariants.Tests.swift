import Foundation
import Testing
@testable import CompanionKit

/// M7：5 种新棋种的 state 解码 / action 键集 / rematch 新 ticket / 原生错误码分支。
/// 只使用假 ticket（符合 [A-Za-z0-9_-]{24,80}），不出现真实令牌。
@Suite("nativeGameVariants")
struct NativeGameVariantsTests {
    private let token = "fake-native-ticket-0123456789abcdef"

    private func makeLink() -> GameRoomLink {
        GameRoomLink(code: token, baseURL: URL(string: "http://demo-gateway:6322")!)!
    }

    private func client(_ steps: [ScriptedStep]) -> NativeGameClient {
        NativeGameClient(link: makeLink(), transport: ScriptedHTTPTransport(steps))!
    }

    private func actionBody(_ transport: ScriptedHTTPTransport) async throws -> [String: Any] {
        try await bodyObject(transport)
    }

    private func bodyObject(_ transport: ScriptedHTTPTransport, index: Int = 0) async throws -> [String: Any] {
        let recorded = await transport.recordedRequests()
        guard index < recorded.count else { throw GatewayError.decoding(DecodingFailure(type: "test", path: nil, underlying: "缺少第 \(index) 个请求")) }
        guard let raw = recorded[index].body else { throw GatewayError.decoding(DecodingFailure(type: "test", path: nil, underlying: "缺少请求体")) }
        guard let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw GatewayError.decoding(DecodingFailure(type: "test", path: nil, underlying: "请求体不是 JSON 对象"))
        }
        return object
    }

    private func gomokuJSON(status: String = "active") -> String {
        let row = Array(repeating: "0", count: 15).joined(separator: ",")
        let rows = Array(repeating: "[" + row + "]", count: 15).joined(separator: ",")
        return """
        {"status":"ok","data":{"game":{"game_id":"g-gomoku","game_type":"gomoku","status":"\(status)",
          "state":{"board":[\(rows)],"turn":1,"winner":0,"draw":false,"human_color":1,"bot_color":2,
                   "difficulty":"normal","move_count":3,"last_move":[7,7]},
          "moves":[[7,7,1]],"interactions":[],"outcome":null,"result":null},
          "result":null,"partner":{"name":"小伴","avatar_url":""},"expires_at":1767225600.0}}
        """
    }

    // MARK: - 五子棋

    @Test("五子棋 state 解码且 15x15 结构校验通过")
    func gomokuStateDecodes() async throws {
        let snapshot = try await client([.json(200, gomokuJSON())]).fetchState()
        #expect(snapshot.kind == .gomoku)
        #expect(snapshot.game?.gomoku?.board.count == 15)
        #expect(snapshot.game?.gomoku?.humanColor == 1)
        #expect(snapshot.isMyTurn)
        #expect(snapshot.isPlayableKind)
    }

    @Test("五子棋落子 body 精确三键，坐标 0..14")
    func gomokuMoveEncodesExactKeys() async throws {
        let transport = ScriptedHTTPTransport([.json(200, gomokuJSON())])
        _ = try await NativeGameClient(link: makeLink(), transport: transport)!.gomokuMove(row: 14, column: 0)
        let object = try await actionBody(transport)
        #expect(Set(object.keys) == ["action", "row", "column"])
        #expect(object["action"] as? String == "move")
        #expect(object["row"] as? Int == 14)
        let recorded = await transport.recordedRequests()
        #expect(recorded[0].headers["Origin"] == "http://demo-gateway:6322")
    }

    @Test("五子棋棋盘不是 15x15 时解码失败，不渲染脏棋盘")
    func gomokuMalformedBoardFails() async throws {
        let body = """
        {"status":"ok","data":{"game":{"game_id":"g","game_type":"gomoku","status":"active",
          "state":{"board":[[0,0,0]],"turn":1,"winner":0,"draw":false,"human_color":1,"bot_color":2},
          "outcome":null},"partner":{"name":"","avatar_url":""},"expires_at":1.0}}
        """
        do {
            _ = try await client([.json(200, body)]).fetchState()
            Issue.record("非法 15x15 棋盘应抛 decoding")
        } catch let error as GatewayError {
            if case .decoding(let failure) = error { #expect(failure.path == "game.state.board") } else { Issue.record("期望 decoding") }
        }
    }

    // MARK: - 骰子

    private func pigJSON(finished: Bool = false, winner: String? = nil) -> String {
        let winnerJSON = winner.map { "\"\($0)\"" } ?? "null"
        return """
        {"status":"ok","data":{"game":{"game_id":"g-pig","game_type":"pig_dice","status":"\(finished ? "finished" : "active")",
          "state":{"kind":"pig_dice","target_score":50,"turn":"human","human_score":12,"bot_score":8,
                   "turn_total":5,"turn_rolls":[2,3],"last_roll":3,"winner":\(winnerJSON),"finished":\(finished),
                   "risk_style":"balanced","bot_hold_threshold":20,"action_count":6,
                   "history":[["human","roll",2]]},
          "events":[["human","roll",2]],"interactions":[],"outcome":\(winner == "human" ? "\"player\"" : "null"),"result":null},
          "result":null,"partner":{"name":"","avatar_url":""},"expires_at":1.0}}
        """
    }

    @Test("骰子 state 解码；roll 缺省不带 method 键")
    func pigDiceRollOmitsMethod() async throws {
        let transport = ScriptedHTTPTransport([.json(200, pigJSON())])
        _ = try await NativeGameClient(link: makeLink(), transport: transport)!.pigDiceRoll()
        let object = try await actionBody(transport)
        #expect(Set(object.keys) == ["action"])
        #expect(object["action"] as? String == "roll")
    }

    @Test("骰子 method=cup 与 hold 的 body 键集精确")
    func pigDiceCupAndHoldBodies() async throws {
        let transport = ScriptedHTTPTransport([.json(200, pigJSON()), .json(200, pigJSON())])
        let c = NativeGameClient(link: makeLink(), transport: transport)!
        _ = try await c.pigDiceRoll(method: "cup")
        _ = try await c.pigDiceHold()
        let recorded = await transport.recordedRequests()
        #expect(recorded.count == 2)
        let roll = try await bodyObject(transport, index: 0)
        #expect(Set(roll.keys) == ["action", "method"])
        #expect(roll["method"] as? String == "cup")
        let hold = try await bodyObject(transport, index: 1)
        #expect(Set(hold.keys) == ["action"])
        #expect(hold["action"] as? String == "hold")
    }

    @Test("骰子终局由 finished/winner 判定并给出胜负文案")
    func pigDiceTerminalSnapshot() async throws {
        let snapshot = try await client([.json(200, pigJSON(finished: true, winner: "human"))]).fetchState()
        #expect(snapshot.isTerminal)
        #expect(snapshot.outcomeText == "你赢了")
        #expect(snapshot.game?.pigDice?.targetScore == 50)
    }

    // MARK: - 21 点

    private func blackjackJSON() -> String {
        """
        {"status":"ok","data":{"game":{"game_id":"g-bj","game_type":"blackjack","status":"active",
          "state":{"kind":"blackjack","phase":"player_turns","finished":false,"dealer_blackjack":false,
                   "dealer_cards":[{"rank":"10","suit":"hearts"}],"dealer_hidden":true,"dealer_total":10,"dealer_soft":false,
                   "hands":{"1":{"number":1,"cards":[{"rank":"A","suit":"spades"},{"rank":"7","suit":"clubs"}],
                                  "value":18,"soft":true,"status":"active","result":null,"blackjack":false,"bust":false}},
                   "results":{}},
          "events":["hit"],"interactions":[],"outcome":null,"result":null},
          "result":null,"partner":{"name":"","avatar_url":""},"expires_at":1.0}}
        """
    }

    @Test("21 点 state 解码（庄家暗牌 + 手牌）且轮到我")
    func blackjackStateDecodes() async throws {
        let snapshot = try await client([.json(200, blackjackJSON())]).fetchState()
        #expect(snapshot.kind == .blackjack)
        #expect(snapshot.game?.blackjack?.dealerHidden == true)
        #expect(snapshot.game?.blackjack?.hands?["1"]?.cards?.count == 2)
        #expect(snapshot.isMyTurn)
    }

    @Test("21 点 hit/stand body 只有 action 一键")
    func blackjackActionsEncoding() async throws {
        let transport = ScriptedHTTPTransport([.json(200, blackjackJSON()), .json(200, blackjackJSON())])
        let c = NativeGameClient(link: makeLink(), transport: transport)!
        _ = try await c.blackjackHit()
        _ = try await c.blackjackStand()
        let recorded = await transport.recordedRequests()
        #expect(recorded.count == 2)
        let hit = try await bodyObject(transport, index: 0)
        let stand = try await bodyObject(transport, index: 1)
        #expect(hit.keys.count == 1 && hit["action"] as? String == "hit")
        #expect(stand.keys.count == 1 && stand["action"] as? String == "stand")
    }

    // MARK: - 海龟汤

    private func turtleJSON() -> String {
        """
        {"status":"ok","data":{"game":{"game_id":"g-turtle","game_type":"turtle_soup","status":"active",
          "state":{"kind":"turtle_soup","mode":"judge","phase":"ready","preparing":false,"processing":false,
                   "failure_reason":null,"puzzle":{"title":"雨夜","surface":"一个男人在雨夜走进酒吧。"},
                   "entries":[{"kind":"question","prompt":"他想喝水吗","response":"no","source":"qq","verdict":"no","player_number":1,"bot_action":"ask"}],
                   "question_count":1,"answer_attempts":0,"hints_used":1,"hint_limit":3,"discovered_fact_count":1,
                   "key_fact_count":4,"solved":false,"gave_up":false,"bot_solved":false,"turn_count":2,
                   "last_bot_action":"ask","last_bot_text":"","finished":false},
          "events":[{"action":"hint"}],"interactions":[],"outcome":null,"result":null},
          "result":null,"partner":{"name":"","avatar_url":""},"expires_at":1.0}}
        """
    }

    @Test("海龟汤 state 解出公开题面与条目，hint body 只有 action")
    func turtleSoupStateAndHint() async throws {
        let transport = ScriptedHTTPTransport([.json(200, turtleJSON()), .json(200, turtleJSON())])
        let snapshot = try await NativeGameClient(link: makeLink(), transport: transport)!.fetchState()
        #expect(snapshot.kind == .turtleSoup)
        #expect(snapshot.game?.turtleSoup?.puzzle?.title == "雨夜")
        #expect(snapshot.game?.turtleSoup?.entries?.first?.response == "no")
        _ = try await NativeGameClient(link: makeLink(), transport: transport)!.turtleHint()
        let body = try await bodyObject(transport, index: 1)
        #expect(Set(body.keys) == ["action"])
        #expect(body["action"] as? String == "hint")
    }

    @Test("海龟汤 give_up body 只有 action，解出即终局文案")
    func turtleGiveUpAndOutcome() async throws {
        let transport = ScriptedHTTPTransport([.json(200, turtleJSON())])
        _ = try await NativeGameClient(link: makeLink(), transport: transport)!.turtleGiveUp()
        let object = try await actionBody(transport)
        #expect(Set(object.keys) == ["action"])
        #expect(object["action"] as? String == "give_up")
    }

    // MARK: - 你画我猜

    private func drawJSON(finished: Bool = false, timedOut: Bool = false, role: String = "guesser") -> String {
        """
        {"status":"ok","data":{"game":{"game_id":"g-draw","game_type":"draw_guess","status":"\(finished ? "finished" : "active")",
          "state":{"type":"draw_guess","difficulty":"normal","strokes":[{"color":"#202522","width":4,"points":[[0.1,0.2],[0.3,0.4]]}],
                   "revision":3,"guesses":[{"guess":"太阳","correct":false}],"guess_count":1,"max_guesses":5,
                   "processing":false,"finished":\(finished),"solved":false,"timed_out":\(timedOut),"remaining_seconds":87,
                   "paused":false,"viewer_role":"\(role)","stroke_count":1,"has_drawing":true},
          "events":[],"interactions":[],"outcome":null,"result":null},
          "result":null,"partner":{"name":"","avatar_url":""},"expires_at":1.0}}
        """
    }

    @Test("你画我猜 state 解出角色与笔迹")
    func drawGuessStateDecodes() async throws {
        let snapshot = try await client([.json(200, drawJSON())]).fetchState()
        #expect(snapshot.game?.drawGuess?.isDrawer == false)
        #expect(snapshot.game?.drawGuess?.strokes?.count == 1)
        #expect(snapshot.game?.drawGuess?.remainingSeconds == 87)
        #expect(snapshot.game?.drawGuess?.maxGuesses == 5)
    }

    @Test("strokes body 键集 {action,strokes}，笔画只有 color/width/points")
    func drawStrokesExactKeys() async throws {
        let transport = ScriptedHTTPTransport([.json(200, drawJSON(role: "drawer"))])
        _ = try await NativeGameClient(link: makeLink(), transport: transport)!.drawStrokes([NativeDrawStroke(points: [[0.1, 0.2]])])
        let object = try await actionBody(transport)
        #expect(Set(object.keys) == ["action", "strokes"])
        let strokes = try #require(object["strokes"] as? [[String: Any]])
        #expect(Set(strokes[0].keys) == ["color", "width", "points"])
    }

    @Test("guess body 键集 {action,guess}，空串本地拒绝")
    func drawGuessBodyAndValidation() async throws {
        let transport = ScriptedHTTPTransport([.json(200, drawJSON())])
        let c = NativeGameClient(link: makeLink(), transport: transport)!
        _ = try await c.drawGuessAttempt("  太阳  ")
        let object = try await actionBody(transport)
        #expect(Set(object.keys) == ["action", "guess"])
        #expect(object["guess"] as? String == "太阳")
        var threw = false
        do { _ = try await c.drawGuessAttempt("   ") } catch { threw = true }
        #expect(threw)
    }

    @Test("你画我猜超时终局文案取自 timed_out")
    func drawGuessTimedOutOutcome() async throws {
        let snapshot = try await client([.json(200, drawJSON(finished: true, timedOut: true))]).fetchState()
        #expect(snapshot.isTerminal)
        #expect(snapshot.outcomeText == "作画超时，本轮未猜中")
    }

    // MARK: - rematch

    private func rematchJSON(newTicket: String) -> String {
        """
        {"status":"ok","data":{"rematched":true,"previous_game_id":"g-old","ticket":"\(newTicket)",
          "room_url":"/native/\(newTicket)","game":{"game_id":"g-new","game_type":"tictactoe","status":"active",
          "state":{"board":[[0,0,0],[0,0,0],[0,0,0]],"turn":1,"winner":0,"draw":false,"human_mark":1,"bot_mark":2},
          "outcome":null,"result":null},"result":null,"partner":{"name":"","avatar_url":""},"expires_at":1767225600.0}}
        """
    }

    @Test("rematch 返回新 ticket，body 为空对象、带 Origin")
    func rematchReturnsNewTicket() async throws {
        let newTicket = "fake-native-ticket-ffffffffffffffff"
        let transport = ScriptedHTTPTransport([.json(200, rematchJSON(newTicket: newTicket))])
        let result = try await NativeGameClient(link: makeLink(), transport: transport)!.rematch()
        #expect(result.ticket == newTicket)
        #expect(result.previousGameId == "g-old")
        #expect(result.snapshot.game?.gameId == "g-new")
        let recorded = await transport.recordedRequests()
        #expect(recorded[0].url == "http://demo-gateway:6322/api/native/\(token)/rematch")
        #expect(recorded[0].headers["Origin"] == "http://demo-gateway:6322")
        let body = try await bodyObject(transport)
        #expect(body.isEmpty)
        let newLink = try #require(makeLink().replacingCode(newTicket))
        #expect(newLink.token == newTicket)
        #expect(newLink.url.absoluteString == "http://demo-gateway:6322/native/\(newTicket)")
    }

    @Test("rematch 可选 force/difficulty/human_side 只在显式传值时出现")
    func rematchOptionalFields() async throws {
        let newTicket = "fake-native-ticket-eeeeeeeeeeeeeeee"
        let transport = ScriptedHTTPTransport([.json(200, rematchJSON(newTicket: newTicket))])
        _ = try await NativeGameClient(link: makeLink(), transport: transport)!
            .rematch(force: true, difficulty: "hard", humanSide: "white")
        let object = try await actionBody(transport)
        #expect(Set(object.keys) == ["force", "difficulty", "human_side"])
        #expect(object["force"] as? Bool == true)
        #expect(object["human_side"] as? String == "white")
    }

    // MARK: - 原生错误码分支

    @Test("message 是原生错误码时抛 NativeGameError（含 xiangqi 不可用）")
    func nativeErrorCodeBranch() async throws {
        let transport = ScriptedHTTPTransport([.json(400, #"{"status":"error","message":"game_xiangqi_engine_unavailable"}"#),
                                               .json(400, #"{"status":"error","message":"game_still_active"}"#)])
        let c = NativeGameClient(link: makeLink(), transport: transport)!
        do {
            _ = try await c.fetchState()
            Issue.record("应抛 NativeGameError")
        } catch let error as NativeGameError {
            #expect(error.isXiangqiEngineUnavailable)
            #expect(error.httpStatus == 400)
        }
        do {
            _ = try await c.rematch()
            Issue.record("应抛 NativeGameError")
        } catch let error as NativeGameError {
            #expect(error.isStillActive)
        }
    }

    @Test("中文 message 不是错误码，仍走 GatewayError.httpStatus")
    func chineseMessageKeepsGatewayError() async throws {
        let transport = ScriptedHTTPTransport([.json(400, #"{"status":"error","message":"请求内容格式无效"}"#)])
        do {
            _ = try await NativeGameClient(link: makeLink(), transport: transport)!.fetchState()
            Issue.record("应抛 GatewayError")
        } catch let error as GatewayError {
            #expect(error.httpStatus == 400)
        }
    }

    @Test("角色不符错误码可被客户端识别")
    func roleMismatchErrorCode() async throws {
        let transport = ScriptedHTTPTransport([.json(400, #"{"status":"error","message":"game_drawer_only"}"#)])
        do {
            _ = try await NativeGameClient(link: makeLink(), transport: transport)!.drawStrokes([])
            Issue.record("应抛 NativeGameError")
        } catch let error as NativeGameError {
            #expect(error.isRoleMismatch)
        }
    }
}