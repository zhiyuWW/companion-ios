import Foundation
import Testing
@testable import CompanionKit

// M41 App 层接线（4 项）：原生棋盘页再来一局 / 对局手记入口 / 大厅搜索框 / weather_code 氛围输入。
// 只测可测纯逻辑；纯 SwiftUI 布局无法在 CompanionKit 单测（见回报「未验」）。

// MARK: - 1. 再来一局房间记忆

@Suite("M41 再来一局房间记忆")
struct M41GameRoomMemoryTests {
    @Test("房间记忆编解码往返，保留 room_id / game_type / URL")
    func roundTrip() throws {
        let memory = try #require(GameRoomMemory.fromCreatedRoom(
            roomID: "room_abc123", roomCode: "code_x", gameType: "gomoku",
            roomURL: "http://gateway.example.test/game/room_abc123",
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        let decoded = try #require(GameRoomMemory.decode(try memory.encoded()))
        #expect(decoded == memory)
        #expect(decoded.roomID == "room_abc123")
        #expect(decoded.canRematch)
    }

    @Test("room_id 缺失时回落房间码；两者都缺失返回 nil")
    func fallbackToRoomCode() {
        let byCode = GameRoomMemory.fromCreatedRoom(
            roomID: "  ", roomCode: "abc123", gameType: "gomoku", roomURL: nil, savedAt: Date())
        #expect(byCode?.roomID == "abc123")
        #expect(GameRoomMemory.fromCreatedRoom(
            roomID: nil, roomCode: nil, gameType: "gomoku", roomURL: nil, savedAt: Date()) == nil)
    }

    @Test("非法 room_id（含 / 或 ?）不记为可再来一局")
    func rejectsUnsafeRoomID() {
        #expect(GameRoomMemory.fromCreatedRoom(
            roomID: "a/b", roomCode: nil, gameType: nil, roomURL: nil, savedAt: Date()) == nil)
        #expect(GameRoomMemory.fromCreatedRoom(
            roomID: "a?b", roomCode: nil, gameType: nil, roomURL: nil, savedAt: Date()) == nil)
    }

    @Test("用房间码加入成功：房间码写为 room_id")
    func joinedCode() {
        let memory = GameRoomMemory.fromJoinedCode(
            "join_code_001", gameType: "gomoku",
            roomURL: "http://gateway.example.test/native/join_code_001", savedAt: Date())
        #expect(memory?.roomID == "join_code_001")
        #expect(memory?.canRematch == true)
    }

    @Test("rematch 回包：room_id 优先，缺失时用链接房间码")
    func fromRematchResponse() throws {
        let json = """
        {"url": "", "room_url": "http://gateway.example.test/native/tok_9", "room_id": "r9",
         "game_type": "gomoku", "reused_room": false}
        """
        let data = try #require(json.data(using: .utf8))
        let response = try JSONDecoder().decode(RoomCreateResponse.self, from: data)
        let memory = try #require(GameRoomMemory.fromRematchResponse(response, gameType: "gomoku", savedAt: Date()))
        #expect(memory.roomID == "r9")
        #expect(memory.gameType == "gomoku")
    }
}

// MARK: - 1b. rematch 启动 / 回落

@Suite("M41 rematch 启动与回落语义")
struct M41GameRematchLaunchTests {
    @Test("无房间记忆时按钮禁用并给中文原因")
    func disabledWithoutMemory() {
        let decision = GameRematchLaunch.decision(memory: nil, requestID: "req-1")
        #expect(!decision.isEnabled)
        #expect(decision == .disabled(reason: GameRematchLaunch.disabledReason))
        #expect(GameRematchLaunch.disabledReason.contains("房间号"))
    }

    @Test("有房间记忆时生成 rematch 请求（room_id / game_type / request_id）")
    func enabledWithMemory() throws {
        let memory = try #require(GameRoomMemory(
            roomID: "r1", gameType: "gomoku", roomURL: nil, savedAt: Date()))
        let decision = GameRematchLaunch.decision(memory: memory, requestID: "req-2")
        guard case .enabled(let prepared) = decision else {
            Issue.record("应可用"); return
        }
        #expect(prepared.roomID == "r1")
        #expect(prepared.request.gameType == "gomoku")
        #expect(prepared.request.requestId == "req-2")
    }

    @Test("404/405 回落建房：game_type 不变、request_id 为新值")
    func fallbackOn404And405() {
        let notFound = GatewayError.httpStatus(code: 404, message: nil)
        guard case .fallbackCreate(let request) = GameRematchLaunch.failureHandling(
            for: notFound, gameType: "tictactoe", requestID: "req-3") else {
            Issue.record("404 应回落建房"); return
        }
        #expect(request.gameType == "tictactoe")
        #expect(request.requestId == "req-3")

        let notAllowed = GatewayError.httpStatus(code: 405, message: nil)
        guard case .fallbackCreate = GameRematchLaunch.failureHandling(
            for: notAllowed, gameType: "gomoku", requestID: "req-4") else {
            Issue.record("405 应回落建房"); return
        }
    }

    @Test("500 / 传输错误不回落，交给上层中文文案")
    func surfacedForRealErrors() {
        #expect(GameRematchLaunch.failureHandling(
            for: GatewayError.httpStatus(code: 500, message: nil),
            gameType: "gomoku", requestID: "req-5") == .surfaced)
        #expect(GameRematchLaunch.failureHandling(
            for: GatewayError.transport(.timeout),
            gameType: "gomoku", requestID: "req-6") == .surfaced)
    }
}

// MARK: - 2. 对局手记（0 网络文案）

@Suite("M41 手记草稿文案与终局映射")
struct M41GameDiaryCopyTests {
    @Test("可见文案不出现「已同步 / 已上传 / 已发送到服务端」")
    func noSyncWording() {
        let corpus = [
            GameDiaryCopy.saveButtonTitle, GameDiaryCopy.savedNotice, GameDiaryCopy.libraryTitle,
            GameDiaryCopy.libraryEntryTitle, GameDiaryCopy.emptyLibraryText,
            GameDiaryCopy.localOnlyBadge, GameDiaryCopy.detailFooter,
        ].joined(separator: "\n")
        for phrase in GameDiaryCopy.forbiddenMarketingPhrases { #expect(!corpus.contains(phrase)) }
        #expect(corpus.contains("本机"))
    }

    @Test("终局文本映射：你赢了 / 对方赢了 / 平局 / 合作猜中")
    func outcomeMapping() {
        #expect(GameDiaryOutcome.fromOutcomeText("你赢了") == .win)
        #expect(GameDiaryOutcome.fromOutcomeText("对方赢了") == .loss)
        #expect(GameDiaryOutcome.fromOutcomeText("平局") == .draw)
        #expect(GameDiaryOutcome.fromOutcomeText("合作猜中了") == .win)
        #expect(GameDiaryOutcome.fromOutcomeText(nil) == nil)
        #expect(GameDiaryOutcome.fromOutcomeText("未知结果") == nil)
    }

    @Test("保存提示只表达本机保存，不出现网络动作")
    func savedNoticeLocalOnly() {
        #expect(GameDiaryCopy.savedNotice.contains("本机"))
        #expect(!GameDiaryCopy.savedNotice.contains("同步"))
        #expect(GameDiaryCopy.localOnlyBadge == "仅本机")
        #expect(!GameDiaryCopy.detailFooter.contains("上传"))
    }

    @Test("空态文案给出下一步入口")
    func emptyState() {
        #expect(GameDiaryCopy.emptyLibraryText.contains("存为手记草稿"))
        #expect(GameDiaryCopy.emptyLibraryText.contains("这里"))
    }
}

// MARK: - 3. 大厅搜索框

@Suite("M41 大厅搜索接线")
struct M41GameLobbySearchTests {
    private func matcher() -> GamePinyinMatcher {
        GameLobbySearch.defaultPinyin()
    }

    @Test("拼音转写确定性（五子棋 → wuziqi / wzq）")
    func transliteration() {
        let (full, initials) = GamePinyinText.syllables("五子棋")
        #expect(full == "wuziqi")
        #expect(initials == "wzq")
    }

    @Test("中文标题命中")
    func hanzi() {
        #expect(GameLobbySearch.matches(query: "五子", title: "五子棋", id: "gomoku"))
    }

    @Test("全拼命中（wuziqi → 五子棋）")
    func fullPinyin() {
        #expect(GameLobbySearch.matches(query: "wuziqi", title: "五子棋", id: "gomoku", pinyin: matcher()))
    }

    @Test("首字母命中（wzq → 五子棋）")
    func initials() {
        #expect(GameLobbySearch.matches(query: "wzq", title: "五子棋", id: "gomoku", pinyin: matcher()))
    }

    @Test("空查询保留全部条目且保持顺序（空列表仍是空列表）")
    func emptyQuery() {
        let items = ["gomoku", "tictactoe"]
        #expect(GameLobbySearch.filter(items, query: "  ", title: { $0 }, id: { $0 }) == items)
        #expect(GameLobbySearch.filter([String](), query: "", title: { $0 }, id: { $0 }).isEmpty)
    }

    @Test("无命中返回空列表，空态文案为中文且不伪造条目")
    func noMatch() {
        let result = GameLobbySearch.filter(
            ["gomoku"], query: "xiangqi", title: { $0 }, id: { $0 }, pinyin: matcher())
        #expect(result.isEmpty)
        #expect(GameLobbySearch.emptyResultText.contains("没有找到"))
        #expect(GameLobbySearch.emptyCatalogText.contains("服务端"))
    }

    @Test("服务端无游戏时列表为空，不把内置目录变成可玩条目")
    func emptyCatalogStayEmpty() {
        let empty: [String] = []
        #expect(GameLobbySearch.filter(empty, query: "", title: { $0 }, id: { $0 }).isEmpty)
        #expect(GameLobbySearch.filter(empty, query: "gomoku", title: { $0 }, id: { $0 }).isEmpty)
    }
}

// MARK: - 4. weather_code 渲染输入（App 层映射表的输入契约）

@Suite("M41 weather_code 渲染输入")
struct M41WeatherRenderInputTests {
    private func decode(_ json: String) throws -> CompanionWeather {
        try JSONDecoder().decode(CompanionWeather.self, from: Data(json.utf8))
    }

    @Test("有可识别天气码时来源为 wmo_code，即使文本写晴")
    func codeWins() throws {
        let weather = try decode(#"{"weather_code": 61, "condition": "晴"}"#)
        #expect(weather.conditionSource == "wmo_code")
        #expect(weather.resolvedConditionKind == .rain)
    }

    @Test("无天气码时回落文本天气，来源标 text")
    func textFallback() throws {
        let weather = try decode(#"{"condition": "小雪"}"#)
        #expect(weather.conditionSource == "text")
        #expect(weather.resolvedConditionKind == .snow)
        #expect(weather.resolvedConditionLabel == "雪")
    }

    @Test("码与文本都缺失时为未知，不臆测晴雨（氛围层不渲染）")
    func unknown() throws {
        let weather = try decode("{}")
        #expect(weather.conditionSource == "unknown")
        #expect(weather.resolvedConditionKind == .unknown)
        #expect(weather.resolvedConditionLabel == "未知")
        #expect(WMOWeatherCode.kind(for: nil) == .unknown)
        #expect(WMOWeatherCode.kind(for: 999) == .unknown)
    }
}
