import Foundation
import Testing

@testable import CompanionKit

/// 测试用的最小响应信封（只关心 data）。
private struct M38Envelope<T: Decodable>: Decodable { let data: T? }

/// M38：协议与能力位对齐的回归测试。
///
/// 覆盖四组契约：
/// 1. /status 顶层 features 11 键（与 /health 同类型同字段）与 games.providers；
/// 2. GameDescriptor 目录元数据 8 键；
/// 3. RoomCreateResult 7 键（room_url/room_id/game_type/engine/reused_room/switched_game/uncertain）；
/// 4. MomentUploadResult 的 @JsonNames 别名（pinned / pin_id）；
/// 5. **v1-pure blanket 删除后的行为反转**：api_version=1.x 不再一次性关掉 V2 能力位。
@Suite("M38 协议与能力位对齐")
struct M38ProtocolAlignmentTests {

    private let base = "http://m38.example.test:6322"

    private func status(_ json: String) throws -> StatusData {
        try JSONDecoder().decode(StatusData.self, from: Data(json.utf8))
    }

    private func health(_ json: String) throws -> HealthResponse {
        try JSONDecoder().decode(HealthResponse.self, from: Data(json.utf8))
    }

    /// ① /status 顶层 features 11 键逐字解码（GatewayModels.kt:47-60），与 /health 是同一类型。
    @Test func statusTopLevelFeaturesDecodeAllElevenKeys() throws {
        let json = #"{"api_version":"2.0","features":{"presence":true,"refresh_token":true,"qr_redeem":true,"qr_pairing":true,"map_proxy":true,"moment":true,"life_signals":true,"travel":true,"location_preview":true,"activity_v2":true,"events_ws":true}}"#
        let data = try status(json)
        let f = try #require(data.features)
        #expect(f.presence == true)
        #expect(f.refreshToken == true)
        #expect(f.qrRedeem == true)
        #expect(f.qrPairing == true)
        #expect(f.mapProxy == true)
        #expect(f.moment == true)
        #expect(f.lifeSignals == true)
        #expect(f.travel == true)
        #expect(f.locationPreview == true)
        #expect(f.activityV2 == true)
        #expect(f.eventsWs == true)

        // 同一个类型：/status 的 features 可以直接赋给 /health 的 features 变量（无第二真源）。
        let same: GatewayFeatures = f
        #expect(same == f)
    }

    /// ② /status 缺失 features 段 ⇒ nil（旧网关），不崩、不影响 capabilities。
    @Test func statusWithoutFeaturesDecodesNil() throws {
        let data = try status(#"{"api_version":"1.0","capabilities":{"room":true}}"#)
        #expect(data.features == nil)
    }

    /// ③ games.providers 与 GameDescriptor 目录元数据 8 键（GatewayModels.kt:186,191-209）。
    @Test func gameDescriptorDecodesDirectoryMetadata() throws {
        let json = #"{"games":{"ready":true,"available":true,"providers":["engine_a"],"games":[{"game_type":"native_v2:chess","label":"象棋","enabled":true,"icon":"chess.png","category":"board","tags":["classic","two-player"],"engine":"native_v2:chess_engine","source":"server","min_players":2,"max_players":2,"supports_lite_ui":true}]}}"#
        let data = try status(json)
        let games = try #require(data.games)
        #expect(games.providers == ["engine_a"])
        let game = try #require(games.games?.first)
        #expect(game.icon == "chess.png")
        #expect(game.category == "board")
        #expect(game.tags == ["classic", "two-player"])
        #expect(game.engine == "native_v2:chess_engine")
        #expect(game.source == "server")
        #expect(game.minPlayers == 2)
        #expect(game.maxPlayers == 2)
        #expect(game.supportsLiteUI == true)
        #expect(game.resolvedID == "native_v2:chess")
        #expect(game.resolvedTitle == "象棋")
    }

    /// ④ GameDescriptor 旧 5 键样本仍可解码（新字段全 nil），身份别名 type/id 参与 resolvedID。
    @Test func gameDescriptorLegacyShapeStillDecodes() throws {
        let json = #"{"games":{"games":[{"game_type":"tictactoe","label":"井字棋"}]}}"#
        let data = try status(json)
        let game = try #require(data.games?.games?.first)
        #expect(game.category == nil)
        #expect(game.minPlayers == nil)
        #expect(game.supportsLiteUI == nil)
        #expect(game.resolvedID == "tictactoe")
        let alias = try JSONDecoder().decode(GameDescriptor.self, from: Data(#"{"type":"native_v2:go","name":"围棋"}"#.utf8))
        #expect(alias.resolvedID == "native_v2:go")
        #expect(alias.resolvedTitle == "围棋")
    }

    /// ⑤ RoomCreateResult 7 个新键 + resolvedUrl 兼容 url/room_url（GatewayModels.kt:723-738）。
    @Test func roomCreateResultDecodesSevenNewFields() throws {
        let json = #"{"ok":true,"data":{"room_url":"https://room.example/abc","room_id":"room-9","game_type":"native_v2:chess","engine":"native_v2","reused_room":true,"switched_game":true,"uncertain":false,"expires_at":1700000000,"request_id":"req-1"}}"#
        let envelope = try JSONDecoder().decode(M38Envelope<RoomCreateResponse>.self, from: Data(json.utf8))
        let result = try #require(envelope.data)
        #expect(result.roomUrl == "https://room.example/abc")
        #expect(result.roomID == "room-9")
        #expect(result.gameType == "native_v2:chess")
        #expect(result.engine == "native_v2")
        #expect(result.reusedRoom == true)
        #expect(result.switchedGame == true)
        #expect(result.uncertain == false)
        #expect(result.resolvedUrl == "https://room.example/abc")
    }

    /// ⑥ 旧网关只发 url 时，新字段为 nil（不等于 false）、resolvedUrl 回落 url。
    @Test func roomCreateResultLegacyShapeKeepsNil() throws {
        let json = #"{"ok":true,"data":{"url":"https://room.example/legacy","mode":"call"}}"#
        let envelope = try JSONDecoder().decode(M38Envelope<RoomCreateResponse>.self, from: Data(json.utf8))
        let result = try #require(envelope.data)
        #expect(result.reusedRoom == nil)
        #expect(result.switchedGame == nil)
        #expect(result.uncertain == nil)
        #expect(result.roomID == nil)
        #expect(result.resolvedUrl == "https://room.example/legacy")
    }

    /// ⑦ MomentUploadResult 接受 @JsonNames 旧别名 pinned / pin_id（GatewayModels.kt:684-689）。
    @Test func momentResultAcceptsAliases() throws {
        let alias = try JSONDecoder().decode(MomentUploadResult.self, from: Data(#"{"moment_id":"m1","pinned":true,"pin_id":"pin-1"}"#.utf8))
        #expect(alias.pinnedToMap == true)
        #expect(alias.mapPinID == "pin-1")

        let contract = try JSONDecoder().decode(MomentUploadResult.self, from: Data(#"{"moment_id":"m2","pinned_to_map":true,"map_pin_id":"pin-2"}"#.utf8))
        #expect(contract.pinnedToMap == true)
        #expect(contract.mapPinID == "pin-2")

        // 契约键优先于别名。
        let both = try JSONDecoder().decode(MomentUploadResult.self, from: Data(#"{"pinned_to_map":false,"pinned":true,"map_pin_id":"a","pin_id":"b"}"#.utf8))
        #expect(both.pinnedToMap == false)
        #expect(both.mapPinID == "a")
    }

    /// ⑧ **行为反转**：/health 的 api_version=1.x 且无 features ⇒ 不再一次关掉 V2 位（M38 核心回归）。
    /// 上游 ServerCapabilities.kt:118-135 已删除 blanket；7.5.7 样本（1.0 / v2_native / 无 features）
    /// 在旧实现里六位全 false，新口径必须保持乐观默认 true，等运行时 404/405 再降级。
    @Test func v1ApiVersionNoLongerBlanketDisablesV2Bits() async throws {
        let cache = ServerCapabilityCache()
        let legacy = try health(#"{"service":"companion-reality","api_version":"1.0","execution_path":"v2_native","gateway_version":"7.5.7"}"#)
        let caps = await cache.update(fromHealth: legacy, for: base)
        #expect(caps.momentSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.presenceSupported)
        #expect(caps.qrPairingSupported)
        #expect(caps.mapAvailable == false)

        // 显式 false（/health 不发 false，但 /status 会）仍然可以降级。
        let status = try status(#"{"api_version":"1.0","capabilities":{"life_signals":false}}"#)
        let after = await cache.update(fromStatus: StatusCapabilityFlags(status: status), for: base)
        #expect(after.lifeSignalsSupported == false)
        #expect(after.statusProbed)
    }

    /// ⑨ **行为反转**：/status 的 api_version=1.x 且无 V2 键 ⇒ 不再全关；显式 false 仍覆盖。
    @Test func statusV1NoLongerBlanketDisablesV2Bits() async throws {
        let cache = ServerCapabilityCache()
        let v1 = try status(#"{"api_version":"1.0","capabilities":{"room":true,"call":true}}"#)
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: v1), for: base)
        #expect(caps.momentSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.presenceSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.qrPairingSupported)
        #expect(caps.statusProbed)

        // 显式 false 覆盖（missing vs false 的区分保留）。
        let partial = try status(#"{"api_version":"1.0","capabilities":{"life_signals":false,"travel":false}}"#)
        let after = await cache.update(fromStatus: StatusCapabilityFlags(status: partial), for: base)
        #expect(after.lifeSignalsSupported == false)
        #expect(after.travelEventsSupported == false)
        #expect(after.travelPlanSupported == false)
        #expect(after.momentSupported) // 缺键保留旧值
    }

    /// ⑩ /status 顶层 features 也驱动能力位（与 capabilities 合并，不再只认 capabilities）。
    @Test func statusFeaturesDriveCapabilityBits() async throws {
        let cache = ServerCapabilityCache()
        let withFeatures = try status(#"{"api_version":"2.0","features":{"moment":true,"presence":true,"life_signals":true,"travel":true,"qr_pairing":true,"map_proxy":true}}"#)
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: withFeatures), for: base)
        #expect(caps.momentSupported)
        #expect(caps.presenceSupported)
        #expect(caps.lifeSignalsSupported)
        #expect(caps.travelEventsSupported)
        #expect(caps.travelPlanSupported)
        #expect(caps.qrPairingSupported)
        #expect(caps.mapAvailable)
    }

    /// ⑪ games 三流推断：providers 声明 + engine → native_v2 → external_plugin；
    /// gamesAvailable 需要 (ready || available) 且至少一个 enabled 且 resolvedID 非空的条目。
    @Test func gamesThreeStreamsInference() async throws {
        let cache = ServerCapabilityCache()
        let json = #"{"api_version":"2.0","games":{"ready":true,"providers":["declared"],"games":[{"game_type":"native_v2:chess","enabled":true,"engine":"engine_a"},{"game_type":"native_v2:go","enabled":true},{"game_type":"plain_game","enabled":true},{"game_type":"","enabled":true}]}}"#
        let data = try status(json)
        let caps = await cache.update(fromStatus: StatusCapabilityFlags(status: data), for: base)
        #expect(caps.gamesAvailable)
        #expect(caps.gameProviders == ["declared", "engine_a", "native_v2", "external_plugin"])
        #expect(caps.availableGames.count == 3) // 空 id 的条目被过滤

        // ready=false 且 available 缺省 ⇒ gamesAvailable=false，但目录仍保留。
        let notReady = try status(#"{"games":{"games":[{"game_type":"native_v2:chess"}]}}"#)
        let caps2 = await cache.update(fromStatus: StatusCapabilityFlags(status: notReady), for: base)
        #expect(caps2.gamesAvailable == false)
        #expect(caps2.availableGames.count == 1)
    }

    /// ⑫ 健康快照位不再由 /health 或 /status 推断：只由运行时探测改写。
    @Test func healthSnapshotOnlyChangesByRuntimeProbe() async throws {
        let cache = ServerCapabilityCache()
        await cache.markHealthSnapshotUnsupported(for: base)
        let legacy = try health(#"{"api_version":"1.0","execution_path":"v2_native"}"#)
        _ = await cache.update(fromHealth: legacy, for: base)
        var caps = await cache.capabilities(for: base)
        #expect(caps.healthSnapshotSupported == false) // 未被乐观默认值翻回 true

        let v1Status = try status(#"{"api_version":"1.0"}"#)
        _ = await cache.update(fromStatus: StatusCapabilityFlags(status: v1Status), for: base)
        caps = await cache.capabilities(for: base)
        #expect(caps.healthSnapshotSupported == false)
    }
}
