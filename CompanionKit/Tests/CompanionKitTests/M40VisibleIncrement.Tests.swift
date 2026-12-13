import Foundation
import Testing
@testable import CompanionKit

// M40 用户可见增量（8 项）：游戏入口三态 / 动态目录 / rematch 回落 / 手记草稿 / 能力雷达 /
// WMO weather_code / error_code 优先 / 圆角 8-12-16-20-24。全部走真实数据或显式降级，不伪造。

// MARK: - 1. 游戏入口三态（AUTO / HIDDEN / ENABLED）

@Suite("M40 游戏入口三态门控")
struct M40GameFeatureGateTests {
    private func caps(probed: Bool, games: Bool) -> ServerCapabilities {
        ServerCapabilities(serverURL: "http://10.0.0.2:6322", gamesAvailable: games, statusProbed: probed)
    }

    @Test("默认 AUTO：未探测前隐藏入口且说明原因")
    func autoHiddenBeforeProbe() {
        let d = GameFeatureGate.decision(mode: .fallback, capabilities: nil)
        #expect(!d.isVisible)
        #expect(d.hiddenReason == "尚未探测到服务端游戏能力")
    }

    @Test("AUTO：探测到服务端游戏才显示，且标记 serverBacked")
    func autoVisibleWhenServerBacked() {
        let d = GameFeatureGate.decision(mode: .auto, capabilities: caps(probed: true, games: true))
        #expect(d.isVisible)
        #expect(d.isServerBacked)
    }

    @Test("AUTO：探测过但没有游戏就隐藏，不给假入口")
    func autoHiddenWhenProbedWithoutGames() {
        let d = GameFeatureGate.decision(mode: .auto, capabilities: caps(probed: true, games: false))
        #expect(d.hiddenReason == "服务端未提供游戏大厅")
    }

    @Test("HIDDEN 永不显示；ENABLED 总是显示但如实标记未接入")
    func hiddenAndEnabled() {
        #expect(GameFeatureGate.decision(mode: .hidden, capabilities: caps(probed: true, games: true)).isVisible == false)
        let enabled = GameFeatureGate.decision(mode: .enabled, capabilities: nil)
        #expect(enabled.isVisible)
        #expect(enabled.isServerBacked == false)
    }

    @Test("serverReportedGames 覆盖缓存判定（大厅已拿到真实条目）")
    func serverReportedGamesOverridesCache() {
        let d = GameFeatureGate.decision(mode: .auto, capabilities: caps(probed: true, games: false), serverReportedGames: true)
        #expect(d.isVisible)
        #expect(d.isServerBacked)
    }

    @Test("模式解析容忍大小写与空白，未知值回落 AUTO")
    func modeParsing() {
        #expect(GameFeatureMode.parse("AUTO") == .auto)
        #expect(GameFeatureMode.parse(" enabled ") == .enabled)
        #expect(GameFeatureMode.parse("garbage") == .auto)
        #expect(GameFeatureMode.parse(nil) == .auto)
        #expect(GameFeatureMode.hidden.label == "隐藏入口")
    }
}

// MARK: - 2. 动态服务器目录（服务端优先 / 19 条内置兜底 / 拼音钩子）

@Suite("M40 动态游戏目录")
struct M40GameCatalogTests {
    private func descriptor(_ id: String, _ title: String, category: String? = nil,
                            tags: [String]? = nil, engine: String? = nil,
                            icon: String? = nil, enabled: Bool? = true) -> GameDescriptor {
        GameDescriptor(gameType: id, label: title, enabled: enabled, icon: icon,
                       category: category, tags: tags, engine: engine)
    }

    @Test("服务端目录优先：保序、来源标记 server、元数据直读")
    func serverCatalogWins() {
        let items = GameCatalog.resolve(descriptors: [
            descriptor("gomoku", "五子棋", category: "board", tags: ["棋"], engine: "native", icon: "⚫"),
            descriptor("werewolf", "狼人杀", category: "deduction"),
        ])
        #expect(items.count == 2)
        #expect(items[0].id == "gomoku")
        #expect(items[0].source == .server)
        #expect(items[0].category == .board)
        #expect(items[0].engine == "native")
        #expect(items[0].tags == ["棋"])
        #expect(items[0].emoji == "⚫")
        #expect(items[1].category == .deduction)
    }

    @Test("服务端分类接受中文标签；未知分类回落内置目录分类")
    func serverCategoryFallbacks() {
        let items = GameCatalog.resolve(descriptors: [
            descriptor("gomoku", "五子棋", category: "棋类"),
            descriptor("werewolf", "狼人杀", category: "unknown-x"),
        ])
        #expect(items[0].category == .board)
        #expect(items[1].category == GameLobbyCatalog.category(forGameType: "werewolf"))
        #expect(GameCatalog.category(fromServer: "策略") == .strategy)
        #expect(GameCatalog.category(fromServer: "nope") == nil)
    }

    @Test("按 canonicalKind 去重（native:gomoku 与 Gomoku 合成一条）")
    func dedupesCanonicalKind() {
        let items = GameCatalog.resolve(descriptors: [
            descriptor("native:gomoku", "五子棋"),
            descriptor("Gomoku", "五子棋"),
        ])
        #expect(items.count == 1)
    }

    @Test("跳过 enabled:false 与空 id，不把禁用项塞进大厅")
    func skipsDisabledAndEmpty() {
        let items = GameCatalog.resolve(descriptors: [
            descriptor("gomoku", "五子棋", enabled: false),
            GameDescriptor(gameType: "   ", label: "无名"),
            descriptor("werewolf", "狼人杀"),
        ])
        #expect(items.map(\.id) == ["werewolf"])
    }

    @Test("服务端无条目时回落内置 19 条，且来源标记 builtIn")
    func fallsBackToBuiltIn19() {
        let items = GameCatalog.resolve(descriptors: [])
        #expect(items.count == GameLobbyCatalog.all.count)
        #expect(items.count == 19)
        #expect(items.allSatisfy { $0.source == .builtIn })
        #expect(items.contains { $0.id == "gomoku" })
    }

    @Test("秒搜：标题 / id / tags 命中，拼音走注入匹配器")
    func searchByTextTagsAndPinyin() {
        let items = GameCatalog.resolve(descriptors: [
            descriptor("gomoku", "五子棋", tags: ["棋"]),
            descriptor("werewolf", "狼人杀", tags: ["推理"]),
        ])
        #expect(GameCatalog.search("五子", in: items).map(\.id) == ["gomoku"])
        #expect(GameCatalog.search("gomoku", in: items).map(\.id) == ["gomoku"])
        #expect(GameCatalog.search("推理", in: items).map(\.id) == ["werewolf"])
        let pinyin: GamePinyinMatcher = { q, candidate in q == "wuziqi" && candidate == "五子棋" }
        #expect(GameCatalog.search("wuziqi", in: items, pinyin: pinyin).map(\.id) == ["gomoku"])
        #expect(GameCatalog.search("x", in: items).isEmpty)
        #expect(GameCatalog.search("  ", in: items, limit: 1).count == 1)
    }
}

// MARK: - 3. 原生 rematch（POST /game/room/{room_id}/rematch）与 404/405 回落

@Suite("M40 再来一局 rematch")
struct M40RematchTests {
    @Test("路径由 room_id 拼出，且做最小 URL 安全校验")
    func pathBuilding() {
        #expect(GameRematchPolicy.rematchPath(roomID: "r-1") == "/game/room/r-1/rematch")
        #expect(GameRematchPolicy.rematchPath(roomID: " r-1 ") == "/game/room/r-1/rematch")
        #expect(GameRematchPolicy.rematchPath(roomID: "") == nil)
        #expect(GameRematchPolicy.rematchPath(roomID: "a/b") == nil)
        #expect(GameRematchPolicy.rematchPath(roomID: "a?b") == nil)
    }

    @Test("端点常量已登记为 V2-only，且不混进静态 all 清单")
    func endpointRegistration() {
        #expect(Endpoints.gameRoomRematch.path == "/game/room/{room_id}/rematch")
        #expect(Endpoints.gameRoomRematch.isV2Only)
        #expect(Endpoints.dynamicEndpoints.contains(Endpoints.gameRoomRematch))
        #expect(!Endpoints.all.contains(Endpoints.gameRoomRematch))
        #expect(Endpoints.all.count == 39)
    }

    @Test("404/405 与 endpointUnavailable 回落 createGameRoom")
    func fallbackOn404And405() {
        #expect(GameRematchPolicy.shouldFallback(after: GatewayError.endpointUnavailable(httpStatus: 404)))
        #expect(GameRematchPolicy.shouldFallback(after: GatewayError.httpStatus(code: 405, message: nil)))
        #expect(GameRematchPolicy.shouldFallback(after: GatewayError.httpFailure(
            httpStatus: 404, failure: GatewayFailure(message: nil, code: nil, uncertain: false))))
    }

    @Test("500 / 传输错误 / 业务信封不回落（必须让上层看见真实失败）")
    func noFallbackForRealErrors() {
        #expect(!GameRematchPolicy.shouldFallback(after: GatewayError.httpStatus(code: 500, message: nil)))
        #expect(!GameRematchPolicy.shouldFallback(after: GatewayError.transport(.timeout)))
        #expect(!GameRematchPolicy.shouldFallback(after: GatewayError.envelope(
            GatewayFailure(message: "违规", code: "forbidden", uncertain: false))))
    }

    @Test("回落建房请求保留 game_type，request_id 为新一次操作")
    func fallbackCreateRequest() throws {
        let req = GameRematchPolicy.fallbackCreateRequest(gameType: "gomoku", requestID: "req-2")
        let data = try JSONEncoder().encode(req)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"game_type\":\"gomoku\""))
        #expect(json.contains("\"request_id\":\"req-2\""))
    }

    @Test("rematch 成功回 RoomCreateResult（room_id / room_url 都可用）")
    func decodesRoomCreateResult() throws {
        let json = """
        {"url": "", "room_url": "http://gw/game/r1", "room_id": "r1",
         "game_type": "gomoku", "engine": "native", "reused_room": true}
        """
        let data = try #require(json.data(using: .utf8))
        let result = try JSONDecoder().decode(RoomCreateResponse.self, from: data)
        #expect(result.roomID == "r1")
        #expect(result.resolvedUrl == "http://gw/game/r1")
        #expect(result.reusedRoom == true)
    }
}

// MARK: - 4. 一键存手记草稿（0 网络）

@Suite("M40 对局手记草稿")
struct M40DiaryDraftTests {
    @Test("带对手与步数的胜利草稿文案")
    func buildsWinDraft() {
        let draft = GameDiaryDraftBuilder.build(
            gameType: "gomoku", gameTitle: "五子棋", outcome: .win,
            partnerName: "小满", moves: 42,
            endedAt: Date(timeIntervalSince1970: 1_700_000_000), draftID: "d1")
        #expect(draft.title == "五子棋 · 赢了")
        #expect(draft.body.contains("和小满玩了一局五子棋"))
        #expect(draft.body.contains("结果：赢了"))
        #expect(draft.body.contains("共走了 42 步"))
        #expect(draft.outcome == .win)
    }

    @Test("无对手 / 无步数的失败草稿不拼接空串")
    func buildsLossDraftWithoutPartner() {
        let draft = GameDiaryDraftBuilder.build(
            gameType: "werewolf", gameTitle: "狼人杀", outcome: .loss,
            partnerName: "  ", moves: nil, endedAt: Date(), draftID: "d2")
        #expect(draft.body.hasPrefix("玩了一局狼人杀"))
        #expect(!draft.body.contains("和小满"))
        #expect(!draft.body.contains("步"))
        #expect(draft.body.contains("结果：输了"))
        #expect(GameDiaryOutcome.draw.label == "和棋")
    }

    @Test("草稿永不联网：requiresNetworkSync 恒为 false")
    func draftNeverSyncs() {
        let draft = GameDiaryDraftBuilder.build(
            gameType: "gomoku", gameTitle: "五子棋", outcome: .draw,
            partnerName: nil, moves: nil, endedAt: Date(), draftID: "d3")
        #expect(draft.requiresNetworkSync == false)
        #expect(draft.outcome == .draw)
    }

    @Test("本地草稿库：追加落盘、同 id 覆盖、可重复读")
    func storeRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("m40-diary-" + UUID().uuidString)
        let store = GameDiaryDraftStore(directory: dir)
        let a = GameDiaryDraftBuilder.build(gameType: "gomoku", gameTitle: "五子棋", outcome: .win,
                                           partnerName: "小满", moves: 3, endedAt: Date(), draftID: "a")
        var b = GameDiaryDraftBuilder.build(gameType: "gomoku", gameTitle: "五子棋", outcome: .loss,
                                            partnerName: nil, moves: 1, endedAt: Date(), draftID: "b")
        try await store.save(a)
        try await store.save(b)
        #expect(try await store.count() == 2)
        b = GameDiaryDraftBuilder.build(gameType: "gomoku", gameTitle: "五子棋", outcome: .draw,
                                        partnerName: nil, moves: nil, endedAt: Date(), draftID: "b")
        try await store.save(b)
        let all = try await store.drafts()
        #expect(all.count == 2)
        #expect(all.last?.outcome == .draw) // 同 id 覆盖而非重复追加
        try? FileManager.default.removeItem(at: dir)
    }

    @Test("损坏的本地草稿文件按空库处理，不崩溃、不猜数据")
    func corruptFileDegrades() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("m40-diary-corrupt-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: dir.appendingPathComponent(GameDiaryDraftStore.fileName))
        let store = GameDiaryDraftStore(directory: dir)
        #expect(try await store.drafts().isEmpty)
        try? FileManager.default.removeItem(at: dir)
    }
}

// MARK: - 5. 连接诊断能力雷达（6 项）

@Suite("M40 能力雷达 6 项")
struct M40CapabilityRadarTests {
    @Test("固定 6 项，顺序为 网关/实时事件/语音/游戏/此刻/地图")
    func sixRowsInOrder() {
        let rows = ServerCapabilityRadar.build(capabilities: nil)
        #expect(rows.count == ServerCapabilityRadar.itemCount)
        #expect(rows.map(\.id) == ["gateway", "events", "voice", "games", "moment", "map"])
    }

    @Test("未探测时全部标「未接入（未探测）」，不谎称可用")
    func unknownBeforeProbe() {
        let rows = ServerCapabilityRadar.build(capabilities: nil)
        #expect(rows.allSatisfy { $0.status == .unknown })
        #expect(rows.allSatisfy { $0.statusText == "未接入（未探测）" })
    }

    @Test("探测后按能力位逐项给出已接入 / 未接入")
    func reflectsCapabilityBits() {
        let caps = ServerCapabilities(serverURL: "http://10.0.0.2:6322", mapAvailable: true,
                                      gamesAvailable: true, momentSupported: false, statusProbed: true)
        let rows = ServerCapabilityRadar.build(capabilities: caps)
        #expect(rows.first { $0.id == "gateway" }?.statusText == "已接入")
        #expect(rows.first { $0.id == "voice" }?.statusText == "已接入")
        #expect(rows.first { $0.id == "games" }?.statusText == "已接入")
        #expect(rows.first { $0.id == "moment" }?.statusText == "未接入")
        #expect(rows.first { $0.id == "map" }?.statusText == "已接入")
    }

    @Test("实时事件没有能力位，即使探测过也如实标未接入")
    func eventsNeverFaked() {
        let caps = ServerCapabilities(serverURL: "http://10.0.0.2:6322", statusProbed: true)
        #expect(ServerCapabilityRadar.build(capabilities: caps).first { $0.id == "events" }?.statusText == "未接入")
    }
}

// MARK: - 6. WMO weather_code 优先

@Suite("M40 WMO weather_code 优先")
struct M40WeatherCodeTests {
    private func decode(_ json: String) throws -> CompanionWeather {
        try JSONDecoder().decode(CompanionWeather.self, from: Data(json.utf8))
    }

    @Test("天气码优先于文本：weather_code=61 判雨，即便文本写晴")
    func codeBeatsText() throws {
        let w = try decode("{\"weather_code\": 61, \"condition\": \"晴\", \"label\": \"晴\"}")
        #expect(w.weatherCode == 61)
        #expect(w.resolvedConditionKind == .rain)
        #expect(w.resolvedConditionLabel == "雨")
        #expect(w.conditionSource == "wmo_code")
    }

    @Test("9 段 WMO 映射逐族命中，未知码不臆测")
    func wmoFamilies() {
        #expect(WMOWeatherCode.kind(for: 0) == .clear)
        #expect(WMOWeatherCode.kind(for: 2) == .partlyCloudy)
        #expect(WMOWeatherCode.kind(for: 3) == .cloudy)
        #expect(WMOWeatherCode.kind(for: 48) == .fog)
        #expect(WMOWeatherCode.kind(for: 53) == .drizzle)
        #expect(WMOWeatherCode.kind(for: 65) == .rain)
        #expect(WMOWeatherCode.kind(for: 75) == .snow)
        #expect(WMOWeatherCode.kind(for: 81) == .showers)
        #expect(WMOWeatherCode.kind(for: 96) == .thunderstorm)
        #expect(WMOWeatherCode.kind(for: 999) == .unknown)
        #expect(WMOWeatherCode.kind(for: nil) == .unknown)
        #expect(WeatherConditionKind.allCases.count == 10)
    }

    @Test("无可用天气码时回落文本映射（雷 → 雪 → 雨 顺序正确）")
    func textFallback() throws {
        #expect(try decode("{\"condition\": \"雷阵雨\"}").resolvedConditionKind == .thunderstorm)
        #expect(try decode("{\"condition\": \"小雪\"}").resolvedConditionKind == .snow)
        #expect(try decode("{\"label\": \"多云\"}").resolvedConditionKind == .partlyCloudy)
        #expect(try decode("{\"condition\": \"雾\"}").resolvedConditionKind == .fog)
        #expect(try decode("{\"condition\": \"未知天气\"}").resolvedConditionLabel == "未知天气")
    }

    @Test("未知天气码 + 已知文本：按文本归类并标记来源 text")
    func unknownCodeFallsBackToText() throws {
        let w = try decode("{\"weather_code\": 999, \"condition\": \"晴\"}")
        #expect(w.resolvedConditionKind == .clear)
        #expect(w.conditionSource == "text")
    }

    @Test("没有任何天气信息：不猜晴雨，标签保留服务端原文")
    func noDataIsUnknown() throws {
        let w = try decode("{}")
        #expect(w.resolvedConditionKind == .unknown)
        #expect(w.conditionSource == "unknown")
        #expect(w.resolvedConditionLabel == "未知")
    }

    @Test("weather_code 缺失不破坏原有字段解码（temperature_c / is_night 保留）")
    func decodesLegacyFields() throws {
        let w = try decode("{\"condition\": \"小雨\", \"temperature_c\": 18.5, \"is_night\": true}")
        #expect(w.weatherCode == nil)
        #expect(w.temperatureC == 18.5)
        #expect(w.isNight == true)
        #expect(w.resolvedConditionKind == .rain)
    }
}

// MARK: - 7. error_code 优先、关键词兜底

@Suite("M40 业务错误码优先")
struct M40ErrorCodeTests {
    private func map(_ code: String?, _ message: String?, status: Int = 400) -> UserFacingError {
        UserFacingErrorMapper.map(GatewayError.httpFailure(
            httpStatus: status,
            failure: GatewayFailure(message: message, code: code, uncertain: false)))
    }

    @Test("限流/忙家族 → 可重试且要求稍后再试")
    func rateLimitFamily() {
        let error = map("rate_limited", "服务端限流")
        #expect(error.category == .retryable)
        #expect(error.isRetryable)
        #expect(error.action == .waitAndRetry)
    }

    @Test("鉴权家族 → 需要重新配对，不当可重试")
    func authFamily() {
        let error = map("auth_token_expired", "token invalid")
        #expect(error.category == .needsRePair)
        #expect(error.isRetryable == false)
        #expect(error.action == .rePair)
    }

    @Test("不支持家族 → 能力降级文案，不重试")
    func unsupportedFamily() {
        let error = map("feature_unsupported", "no such feature")
        #expect(error.category == .unsupported)
        #expect(error.action == .none)
    }

    @Test("参数家族 → 引导改输入")
    func invalidFamily() {
        let error = map("invalid_args", "bad payload")
        #expect(error.category == .notRetryable)
        #expect(error.action == .checkInput)
        #expect(error.title.contains("参数"))
    }

    @Test("服务端没给码时按 message 关键词兜底")
    func keywordFallback() {
        let error = map(nil, "操作频繁，请稍后再试")
        #expect(error.category == .retryable)
        #expect(error.action == .waitAndRetry)
        #expect(map(nil, "该能力未开放").category == .unsupported)
    }

    @Test("陌生码与陌生文案都走通用「请求未被接受」，保持 M14 行为")
    func unknownStaysGeneric() {
        let error = map("room_expired", "房间已过期")
        #expect(error.category == .notRetryable)
        #expect(error.action == .checkInput)
        #expect(error.message.contains("房间已过期"))
        #expect(UserFacingErrorMapper.businessFailure(
            GatewayFailure(message: "房间已过期", code: "room_expired", uncertain: false)) == nil)
    }

    @Test("已知码仍保留服务端可读信息（M14 不回退）")
    func keepsServerDetail() {
        let error = map("missing_target_user", "目标用户不存在")
        #expect(error.action == .checkInput)
        #expect(error.message.contains("目标用户不存在"))
        #expect(error.message.contains("missing_target_user"))
    }
}

// MARK: - 8. 圆角 8/12/16/20/24

@Suite("M40 圆角 token 谐波")
struct M40RadiusTokenTests {
    @Test("5 档圆角逐字对齐上游 beta.3：8/12/16/20/24")
    func radiusScale() {
        #expect(CornerRadiusToken.allCases.map(\.points) == [8, 12, 16, 20, 24])
        #expect(CompanionDesignTokens.cornerRadiusCount == 5)
    }

    @Test("档位单调递增，且最大档不再溢出到 30")
    func monotonicAndBounded() {
        let points = CornerRadiusToken.allCases.map(\.points)
        #expect(points == points.sorted())
        #expect(points.last == 24)
    }

    @Test("业务半径保持上游出处：导航岛 30 / 胶囊 22（同心差 8）")
    func businessRadiusUnchanged() {
        #expect(BusinessRadius.navIsland == 30)
        #expect(BusinessRadius.tabCapsule == 22)
        #expect(BusinessRadius.navIsland - BusinessRadius.tabCapsule == 8)
    }
}
