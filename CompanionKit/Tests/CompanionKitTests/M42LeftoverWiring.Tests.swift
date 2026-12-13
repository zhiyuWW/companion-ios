import Foundation
import Testing
@testable import CompanionKit

// M42 两处遗留接线：首页氛围条天气轮询（Home/AtmospherePolling.swift）+
// 深链进棋盘页按持久化 room_id 恢复网关「再来一局」（Games/GameRematchEntry.swift）。
// 只测纯逻辑；SwiftUI 视图生命周期（.task 取消）在 App 层，不进本测试目标（见回报「未验」）。

private func weather(_ json: String) throws -> CompanionWeather {
    try JSONDecoder().decode(CompanionWeather.self, from: Data(json.utf8))
}

private func memory(_ roomID: String, gameType: String? = "gomoku") -> GameRoomMemory? {
    GameRoomMemory.fromCreatedRoom(
        roomID: roomID, roomCode: nil, gameType: gameType,
        roomURL: "http://gateway.example.test/game/room", savedAt: Date(timeIntervalSince1970: 1_700_000_000))
}

// MARK: - 1. 首页氛围条轮询

@Suite("M42 首页氛围条轮询")
struct M42AtmospherePollingTests {
    @Test("默认 60s 间隔；无失败时按基础间隔等待")
    func defaultInterval() {
        let policy = AtmospherePollingPolicy.standard
        #expect(policy.interval == 60)
        #expect(policy.delay(consecutiveFailures: 0) == 60)
        #expect(AtmospherePollingPolicy(interval: 0).interval == 60)  // 非法值回落默认
    }

    @Test("连续失败逐步让步且封顶 300s（不缩短间隔 = 不重试风暴）")
    func failureBackoff() {
        let policy = AtmospherePollingPolicy(interval: 60)
        #expect(policy.delay(consecutiveFailures: 1) == 120)
        #expect(policy.delay(consecutiveFailures: 2) == 240)
        #expect(policy.delay(consecutiveFailures: 3) == 300)   // 480 被 300 封顶
        #expect(policy.delay(consecutiveFailures: 99) == 300)
        for failures in 0...20 {
            #expect(policy.delay(consecutiveFailures: failures) >= policy.interval)
        }
    }

    @Test("启动幂等、停止后可再启动（页面反复出现不叠任务）")
    func startStop() {
        var state = AtmospherePollState()
        let first = state.begin()
        #expect(first)
        #expect(state.isRunning)
        let second = state.begin()
        #expect(second == false)          // 已在轮询：调用方直接返回，不启动第二条
        state.end()
        #expect(state.isRunning == false)
        let restarted = state.begin()
        #expect(restarted)                // 页面再次可见可重启
        state.end()
    }

    @Test("失败保留上一次天气并静默，失败计数累加")
    func failureKeepsLastValue() throws {
        let rain = try weather(#"{"weather_code": 61}"#)
        var state = AtmospherePollState()
        state.apply(weather: rain)
        #expect(state.weather == rain)
        state.fail()
        state.fail()
        #expect(state.weather == rain)          // 旧值不被清空
        #expect(state.consecutiveFailures == 2)
        #expect(state.nextDelay() == 240)
    }

    @Test("成功回包但无天气（presence fallback）保留旧值，不清空氛围条")
    func successWithoutWeatherKeepsOldValue() throws {
        let clear = try weather(#"{"weather_code": 0}"#)
        var state = AtmospherePollState(weather: clear)
        state.apply(weather: nil)
        #expect(state.weather == clear)
        #expect(state.consecutiveFailures == 0)
    }

    @Test("成功后清零失败计数并替换天气（WMO 码优先，语义不变）")
    func successReplacesAndResets() throws {
        let clear = try weather(#"{"weather_code": 0}"#)
        let snow = try weather(#"{"weather_code": 71, "condition": "晴"}"#)
        var state = AtmospherePollState(weather: clear)
        state.fail()
        #expect(state.consecutiveFailures == 1)
        state.apply(weather: snow)
        #expect(state.weather == snow)
        #expect(state.weather?.resolvedConditionKind == .snow)  // 码优先于文本
        #expect(state.consecutiveFailures == 0)
        #expect(state.nextDelay() == 60)
    }
}

// MARK: - 2. 深链进棋盘页：再来一局

@Suite("M42 深链棋盘再来一局")
struct M42DeepLinkRematchTests {
    @Test("持久化键与大厅写入口径一致（companion.game.lastRoomMemory.v1）")
    func persistedKey() {
        #expect(GameDeepLinkRematch.persistedRoomMemoryKey == "companion.game.lastRoomMemory.v1")
    }

    @Test("深链 + 有持久化 room_id：按钮可用，走 rematch 端点且请求体 snake_case")
    func deepLinkWithRoomID() throws {
        let decision = GameDeepLinkRematch.decision(
            entry: .deepLink, memory: memory("room_abc123"), requestID: "ios-rematch-1")
        guard case .enabled(let prepared) = decision else {
            Issue.record("有 room_id 时必须可用")
            return
        }
        #expect(prepared.roomID == "room_abc123")
        #expect(prepared.request.requestId == "ios-rematch-1")
        #expect(prepared.request.gameType == "gomoku")
        let json = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(prepared.request)) as? [String: Any]
        #expect(json?["game_type"] as? String == "gomoku")
        #expect(json?["request_id"] as? String == "ios-rematch-1")
        #expect(json?["gameType"] == nil)  // 不得写成驼峰
    }

    @Test("深链 + 无持久化 room_id：如实禁用并给中文说明（不伪造可用）")
    func deepLinkWithoutRoomID() {
        let decision = GameDeepLinkRematch.decision(
            entry: .deepLink, memory: nil, requestID: "ios-rematch-2")
        #expect(decision.isEnabled == false)
        if case .disabled(let reason) = decision {
            #expect(reason == "本局不是从大厅进入，无法再来一局。")
        } else {
            Issue.record("无记忆必须禁用")
        }
        // 与大厅入口的旧文案区分：深链入口给本入口专属说明
        if case .disabled(let lobbyReason) = GameDeepLinkRematch.decision(
            entry: .lobby, memory: nil, requestID: "ios-rematch-2") {
            #expect(lobbyReason == GameRematchLaunch.disabledReason)
            #expect(lobbyReason != GameDeepLinkRematch.notFromLobbyReason)
        }
    }

    @Test("深链 + 非法 room_id（含 / 或 ?）：禁用，不拼出坏路径")
    func deepLinkWithUnsafeRoomID() {
        #expect(GameDeepLinkRematch.usablePersistedRoomID(memory("a/b")) == nil)
        #expect(GameDeepLinkRematch.usablePersistedRoomID(memory("a?b")) == nil)
        #expect(GameDeepLinkRematch.usablePersistedRoomID(memory("   ")) == nil)
        #expect(GameDeepLinkRematch.usablePersistedRoomID(memory("room_ok")) == "room_ok")
        #expect(GameDeepLinkRematch.decision(
            entry: .deepLink, memory: memory("a/b"), requestID: "r").isEnabled == false)
    }

    @Test("房间记忆缺 game_type 时用入口兜底棋种，不空字符串")
    func deepLinkFallbackGameType() {
        let decision = GameDeepLinkRematch.decision(
            entry: .deepLink, memory: memory("room_abc123", gameType: nil),
            requestID: "r3", fallbackGameType: "draw_guess")
        guard case .enabled(let prepared) = decision else {
            Issue.record("应可用"); return
        }
        #expect(prepared.request.gameType == "draw_guess")
    }

    @Test("404/405 回落仍生效：端点不可用/404/405 回落建房，500 与传输错误不外落")
    func fallbackStillWorks() {
        let fallbackErrors: [GatewayError] = [
            .endpointUnavailable(httpStatus: 404),
            .endpointUnavailable(httpStatus: 405),
            .httpStatus(code: 404, message: nil),
            .httpStatus(code: 405, message: nil),
        ]
        for error in fallbackErrors {
            guard case .fallbackCreate(let request) = GameDeepLinkRematch.failureHandling(
                for: error, gameType: "gomoku", requestID: "ios-rematch-9") else {
                Issue.record("404/405 必须回落建房: \(error)")
                continue
            }
            #expect(request.gameType == "gomoku")
            #expect(request.requestId == "ios-rematch-9")
        }
        let surfacedErrors: [GatewayError] = [
            .httpStatus(code: 500, message: nil),
            .transport(.offline),
            .configurationMismatch(path: "/game/room/x/rematch"),
        ]
        for error in surfacedErrors {
            #expect(GameDeepLinkRematch.failureHandling(
                for: error, gameType: "gomoku", requestID: "r") == .surfaced)
        }
    }

    @Test("大厅入口沿用 M41 决策（有记忆可用、无记忆用原文案），行为不回退")
    func lobbyEntryUnchanged() {
        #expect(GameDeepLinkRematch.decision(
            entry: .lobby, memory: memory("room_abc123"), requestID: "r").isEnabled)
        #expect(GameDeepLinkRematch.decision(
            entry: .lobby, memory: nil, requestID: "r").isEnabled == false)
    }
}
