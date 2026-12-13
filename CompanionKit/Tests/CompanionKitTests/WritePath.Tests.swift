import Foundation
import Testing
@testable import CompanionKit

/// 写路径测试用的固定时钟基准（Outbox.Tests.swift 的同名常量是 fileprivate，这里另起一个）。
private let writePathEpoch = Date(timeIntervalSince1970: 1_800_000_000)

// MARK: - 1. 13 个写路径方法：方法/路径/请求体逐字对齐 vendor 契约

/// vendor 证据：手机网关路由表 M:2684（13 条全部在 canonical_routes 里注册，全部 POST）；
/// 幂等键来源 T:260-263（request_id 必填）+ T:303-313（同 request_id 复用同一 operation_id）。
@Test func writePathMethodsUseVendorPathsAndRequestBodies() async throws {
    let transport = ScriptedHTTPTransport(Array(repeating: .json(200, #"{"ok":true,"data":{}}"#), count: 13))
    let client = GatewayClient(
        baseURL: URL(string: "http://demo-gateway:6322")!,
        transport: transport,
        tokenProvider: { "sess_demo" }
    )

    _ = try await client.location(
        LocationReport(
            latitude: 31.2,
            longitude: 121.4,
            capturedAt: 1_800_000_000,
            accuracyM: 8,
            place: PlacePayload(matched: true, name: "家")
        )
    )
    _ = try await client.locationHeartbeat(LocationHeartbeatReport(latitude: 31.2, longitude: 121.4))
    _ = try await client.locationRevoke()
    _ = try await client.deviceStatus(
        DeviceStatusReport(
            deviceName: "iPhone",
            platform: "ios",
            appState: "foreground",
            batteryPercent: 88,
            charging: true,
            capturedAt: 1_800_000_000
        )
    )
    _ = try await client.deviceActivity(
        DeviceActivityReport(consent: true, appId: "com.demo.app", appLabel: "Demo", privacyMode: true)
    )
    _ = try await client.telemetry(
        TelemetryReport(
            capturedAt: 1_800_000_000,
            measurements: [TelemetryMeasurement(type: "heart_rate", value: 72, unit: "bpm")],
            source: "healthkit"
        )
    )
    _ = try await client.screenHeartbeat(ScreenHeartbeatReport(streaming: true, clientId: "screen-1"))
    _ = try await client.sessionClose()
    _ = try await client.roomPrepare()
    _ = try await client.roomCreate(RoomCreateRequest(mode: "call", client: "android_native", requestId: "req-create"))
    _ = try await client.roomInvite(RoomInviteRequest(requestId: "req-invite", expiresInSeconds: 600))
    _ = try await client.roomJoin(RoomJoinRequest(invitationId: "inv-1", requestId: "req-join"))
    _ = try await client.gameRoomCreate(GameRoomCreateRequest(requestId: "req-game", gameType: "xiangqi"))

    let requests = await transport.recordedRequests()
    let expected: [GatewayEndpoint] = [
        Endpoints.location, Endpoints.locationHeartbeat, Endpoints.locationRevoke,
        Endpoints.deviceStatus, Endpoints.deviceActivity, Endpoints.telemetry,
        Endpoints.screenHeartbeat, Endpoints.sessionClose, Endpoints.roomPrepare,
        Endpoints.roomCreate, Endpoints.roomInvite, Endpoints.roomJoin, Endpoints.gameRoomCreate,
    ]
    #expect(requests.count == 13)
    #expect(requests.map(\.method) == Array(repeating: "POST", count: 13))
    #expect(requests.map { URL(string: $0.url)?.path } == expected.map(\.path))

    func bodyObject(_ index: Int) throws -> [String: Any] {
        let body = try #require(requests[index].body)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    // snake_case 逐字（R6）：location 的 captured_at/accuracy_m 必须原样出现，未传的可选键不出现。
    let locationBody = try bodyObject(0)
    #expect(locationBody["captured_at"] as? Double == 1_800_000_000)
    #expect(locationBody["accuracy_m"] as? Double == 8)
    #expect(locationBody["altitude_m"] == nil)
    #expect(locationBody["place"] != nil)

    // 幂等键必须进请求体：room/* 与 game/room/* 是 request_id（vendor T:260-263）。
    #expect(try bodyObject(9)["request_id"] as? String == "req-create")
    #expect(try bodyObject(10)["request_id"] as? String == "req-invite")
    #expect(try bodyObject(10)["expires_in_seconds"] as? Int == 600)
    #expect(try bodyObject(11)["invitation_id"] as? String == "inv-1")
    #expect(try bodyObject(11)["request_id"] as? String == "req-join")
    #expect(try bodyObject(12)["request_id"] as? String == "req-game")
    #expect(try bodyObject(12)["game_type"] as? String == "xiangqi")

    // 非房间写路径不带 request_id（vendor 不读；幂等由上层 outbox 的字段映射决定）。
    #expect(try bodyObject(3)["device_name"] as? String == "iPhone")
    #expect(try bodyObject(4)["consent"] as? Bool == true)
    #expect(try bodyObject(6)["client_id"] as? String == "screen-1")
    // 明确不需要请求体的三个端点（revoke/close/prepare）不发送 body。
    #expect(requests[2].body == nil)
    #expect(requests[7].body == nil)
    #expect(requests[8].body == nil)
}

// MARK: - 2. 新增 DTO：缺失字段不崩 + 未知字段忽略（表驱动）

/// R6 容错口径：响应 DTO 的所有字段都可选；空 data 解出全 nil 而不是抛错。
@Test func writePathDTOsTolerateMissingAndUnknownFields() throws {
    let decoder = JSONDecoder()

    // 2a. 空对象 → 全 nil，不崩（覆盖本轮全部响应 DTO）。
    let missingFieldChecks: [(String, () throws -> Bool)] = [
        ("LocationSnapshot", { try decoder.decode(LocationSnapshot.self, from: jsonData("{}")).available == nil }),
        ("LocationRevokeResponse", { try decoder.decode(LocationRevokeResponse.self, from: jsonData("{}")).revoked == nil }),
        ("DeviceSnapshot", { try decoder.decode(DeviceSnapshot.self, from: jsonData("{}")).deviceName == nil }),
        ("ActivitySnapshot", { try decoder.decode(ActivitySnapshot.self, from: jsonData("{}")).music == nil }),
        ("TelemetrySnapshot", { try decoder.decode(TelemetrySnapshot.self, from: jsonData("{}")).measurements == nil }),
        ("ScreenStatusSnapshot", { try decoder.decode(ScreenStatusSnapshot.self, from: jsonData("{}")).streaming == nil }),
        ("SessionCloseResponse", { try decoder.decode(SessionCloseResponse.self, from: jsonData("{}")).closed == nil }),
        ("RoomPrepareResponse", { try decoder.decode(RoomPrepareResponse.self, from: jsonData("{}")).ready == nil }),
        ("RoomCreateResponse", { try decoder.decode(RoomCreateResponse.self, from: jsonData("{}")).url == nil }),
        ("RoomInviteResponse", { try decoder.decode(RoomInviteResponse.self, from: jsonData("{}")).requestId == nil }),
        ("RoomJoinResponse", { try decoder.decode(RoomJoinResponse.self, from: jsonData("{}")).joinUrl == nil }),
        ("GameRoomCreateResponse", { try decoder.decode(GameRoomCreateResponse.self, from: jsonData("{}")).url == nil }),
    ]
    for (name, check) in missingFieldChecks {
        #expect(try check(), "缺失字段不得抛错: \(name)")
    }

    // 2b. 未知字段忽略 + 已知字段逐字 snake_case（location 快照，M:933-954）。
    let locationJSON = #"""
    {"available":true,"latitude":31.25,"longitude":121.5,"accuracy_m":6.5,
     "captured_at":1800000000,"received_at":1800000001,"age_seconds":3,
     "place":{"matched":true,"distance_m":12.5,"unknown_place_key":"x"},
     "future_field":{"nested":[1,2,3]},"activity_note":"在家"}
    """#
    let location = try decoder.decode(LocationSnapshot.self, from: jsonData(locationJSON))
    #expect(location.available == true)
    #expect(location.latitude == 31.25)
    #expect(location.accuracyM == 6.5)
    #expect(location.capturedAt == 1_800_000_000)
    #expect(location.receivedAt == 1_800_000_001)
    #expect(location.ageSeconds == 3)
    #expect(location.place?.distanceM == 12.5)
    #expect(location.activityNote == "在家")

    // 2c. room/create 响应：operation_id/receipt_ref（409 失败体也带，M:1523）可解。
    let roomJSON = #"""
    {"url":"https://demo/room/1","mode":"call","expires_at":1800003600,
     "request_id":"req-1","execution_path":"v2_native","capability":"together.room.create",
     "state":"succeeded","effect":{"kind":"native"},"operation_id":"op-1",
     "receipt_ref":{"id":"r1"},"future_key":42}
    """#
    let room = try decoder.decode(RoomCreateResponse.self, from: jsonData(roomJSON))
    #expect(room.mode == "call")
    #expect(room.expiresAt == 1_800_003_600)
    #expect(room.executionPath == "v2_native")
    #expect(room.operationId == "op-1")
    #expect(room.receiptRef?.objectValue?["id"]?.stringValue == "r1")
    #expect(room.effect?.objectValue?["kind"]?.stringValue == "native")

    // 2d. 透传型响应：已核对键强类型，未知键原样保留在 payload（不丢）。
    let invite = try decoder.decode(
        RoomInviteResponse.self,
        from: jsonData(#"{"request_id":"req-i","invitation_id":"inv-9","expires_at":1800003600,"extra":{"deep":true}}"#)
    )
    #expect(invite.requestId == "req-i")
    #expect(invite.payload["invitation_id"]?.stringValue == "inv-9")
    #expect(invite.payload["extra"]?.objectValue?["deep"]?.boolValue == true)

    let game = try decoder.decode(GameRoomCreateResponse.self, from: jsonData(#"{"url":"https://demo/game/1","room_id":"r-1"}"#))
    #expect(game.url == "https://demo/game/1")
    #expect(game.payload["room_id"]?.stringValue == "r-1")
}

// MARK: - 3. Outbox 端到端：离线积压 20 条 → 恢复在线 → 按序发出且每条恰好一次

/// 先离线后恢复的 sender：离线阶段全部抛传输错误，在线阶段走真实 GatewayClient.send
/// （因此幂等键会被写进请求体的协议字段，可在 transport 侧断言）。
private actor TogglingOutboxSender: OutboxSending {
    private var online = false
    private var attemptedKeys: [String] = []
    private let client: GatewayClient

    init(client: GatewayClient) { self.client = client }

    func goOnline() { online = true }

    func send(path: String, method: String, body: Data?, requiresAuth: Bool, idempotencyKey: String) async throws {
        attemptedKeys.append(idempotencyKey)
        guard online else { throw GatewayError.transport(.offline) }
        try await client.send(
            path: path,
            method: method,
            body: body,
            requiresAuth: requiresAuth,
            idempotencyKey: idempotencyKey
        )
    }

    func sentKeys() -> [String] { attemptedKeys }
}

@Test func offlineBacklogOfTwentyWritesDrainsInOrderExactlyOnce() async throws {
    let clock = MutableClock(writePathEpoch)
    let transport = ScriptedHTTPTransport(Array(repeating: .json(200, #"{"ok":true}"#), count: 20))
    let client = GatewayClient(
        baseURL: URL(string: "http://demo-gateway:6322")!,
        transport: transport,
        tokenProvider: { "sess_demo" }
    )
    let sender = TogglingOutboxSender(client: client)
    let outbox = Outbox(
        storage: InMemoryOutboxStorage(),
        sender: sender,
        clock: { clock.now },
        jitter: { 0.5 }
    )

    var expected: [(path: String, key: String, seq: Int)] = []
    for seq in 0..<20 {
        let path = seq.isMultiple(of: 2) ? Endpoints.roomCreate.path : Endpoints.location.path
        let key = "req-offline-\(seq)"
        await outbox.enqueue(path: path, body: jsonData("{\"seq\":\(seq)}"), idempotencyKey: key)
        expected.append((path, key, seq))
    }

    // 离线：20 条全部失败，但一条都不许丢。
    let offline = await outbox.drain()
    #expect(offline.sent == 0)
    #expect(offline.retried == 20)
    #expect(offline.failed == 0)
    #expect(offline.unsupported == 0)
    let kept = await outbox.items()
    #expect(kept.count == 20, "离线 drain 后 20 条必须全部保留")
    #expect(kept.allSatisfy { $0.state == .pending && $0.attempts == 1 })
    #expect(kept.map(\.idempotencyKey) == expected.map(\.key), "入队顺序与幂等键必须保留")
    #expect((await sender.sentKeys()).count == 20)

    // 未到退避时间：一条都不重发（不重复、不丢失）。
    let skipped = await outbox.drain()
    #expect(skipped.skipped == 20)
    #expect((await sender.sentKeys()).count == 20)

    // 恢复在线：推进虚拟时钟到退避到期，一次性 drain 清空。
    await sender.goOnline()
    clock.advance(Outbox.defaultBaseDelay)
    let online = await outbox.drain()
    #expect(online.sent == 20)
    #expect(online.retried == 0)
    #expect((await outbox.items()).isEmpty)

    // 每条恰好一次、按入队顺序、幂等键稳定不变。
    let attempted = await sender.sentKeys()
    #expect(attempted.count == 40, "20 次离线尝试 + 20 次成功发送")
    #expect(Array(attempted.suffix(20)) == expected.map(\.key))
    let requests = await transport.recordedRequests()
    #expect(requests.count == 20)
    #expect(requests.map { URL(string: $0.url)?.path } == expected.map(\.path))
    for (index, request) in requests.enumerated() {
        let body = try #require(request.body)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["seq"] as? Int == expected[index].seq)
        // 幂等键在请求体的协议字段里（room/create → request_id，location → idempotency_key），且与入队键一致。
        let field = Endpoints.idempotencyKeyField(forPath: expected[index].path)
        #expect(object[field] as? String == expected[index].key)
    }
}
