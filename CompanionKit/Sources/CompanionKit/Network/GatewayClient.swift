import Foundation

/// `/pair` 的业务拒绝分支（docs/04-protocol.md §2.1 状态码表）。
///
/// **分支依据 = HTTP 状态码**；message/code 原样透传，客户端不猜测业务原因。
/// 404/405 仍走 `GatewayError.endpointUnavailable`，401 仍交给 `AuthCoordinator`。
public enum PairError: Error, Equatable, Sendable {
    /// 429：同 IP 60s 窗口内配对过于频繁。
    case rateLimited(message: String?, code: String?)
    /// 403：用户不符。
    case userMismatch(message: String?, code: String?)
    /// 400：未配目标用户。
    case missingTargetUser(message: String?, code: String?)
    /// 503：上下文校验失败。
    case contextValidationFailed(message: String?, code: String?)
    /// 401：配对令牌无效（实测 gateway 7.5.7：ok=false + message「配对令牌无效」，无 code 字段）。
    case invalidPairingToken(message: String?, code: String?)
}

/// 非 2xx 的内部载体：保留状态码 + 信封失败字段，供 `request`（映射 `GatewayError`）
/// 与 `pair`（映射 `PairError`）各自分类；不对外暴露。
struct GatewayHTTPFailure: Error, Sendable {
    let statusCode: Int
    let failure: GatewayFailure?
    let message: String?
    /// V1 端点换旧前缀后仍 404/405：配置错误（不是能力缺失）。
    let configurationMismatch: Bool
    let path: String?
}

/// HTTP 网关客户端：一次请求 + 分类，**不做重试**（重试归 `Outbox` 与上层状态机）。
///
/// 选择 `Sendable struct` 而非 actor：client 构造后无可变状态（baseURL / transport / tokenProvider
/// 全部只读注入），每次请求独立；调用方不需要 actor hop，测试可直接用脚本化 transport。
/// 需要串行化的可变状态（令牌单飞刷新）单独放在 `AuthCoordinator` actor 里。
///
/// 响应分类（R6：逐字 snake_case，由 `GatewayEnvelope` 保证）：
/// - 2xx 且 `ok=true`：返回 `data`；`ok=true` 但 data 缺失/解不出 → `GatewayError.decoding`（不吞成空数据）
/// - 2xx 且 `ok=false`：`GatewayError.envelope`（code/message/uncertain 原样透传）
/// - 409 且信封 `uncertain:true`：`GatewayError.uncertain`（必须原样重试同一 request_id）
/// - 404/405：`GatewayError.endpointUnavailable`（`isEndpointUnavailable`，静默降级）
/// - 401：`GatewayError.httpStatus(401)`（交给 `AuthCoordinator` 单飞刷新）
/// - 408/429/5xx：保留 `httpStatus`（`isRetryable` 依赖状态码；Outbox 据此退避）
/// - 其它 4xx：有失败信封时 `GatewayError.envelope`，否则 `httpStatus`
/// - 传输失败：`GatewayError.transport(...)`（连不上 ≠ 空数据）
public struct GatewayClient: Sendable {
    /// 网关基地址（含用户/二维码给的前缀；客户端不自己加 `/{plugin}/mobile`）。
    public let baseURL: URL
    /// 长请求超时（docs/04 §0：普通请求 10s，建房/LLM/上传 read **90s**）。
    /// `POST /room/create`、`POST /game/room/create` 是 90s 级长请求：网关首次建房要经
    /// ExternalToolInvocation 冷启动，实测会明显超过 10s。用默认 10s 会把「服务端还在建房」
    /// 误判成 `URLError.timedOut` → `GatewayError.transport(.timeout)` → UI「地址不可达：连接超时」
    /// （首次建房失败的根因；映射见 CompanionApp/Shared/GatewayErrorText.swift 的 transportPresentation）。
    public static let longRequestTimeout: TimeInterval = 90
    /// 传输注入点：生产用 `URLSessionTransport`，测试用脚本化实现。
    public let transport: any HTTPTransport
    /// 能力位缓存（M35）：V2-only 端点的 404/405 降级结果按 serverURL 缓存，避免重复打不存在的端点。
    /// `nil`（默认）= 不做能力位门控，保持既有调用点行为；App 层注入共享实例。
    public let capabilityCache: ServerCapabilityCache?
    /// 令牌提供者：返回 nil 表示未配对（请求带鉴权时直接判 401，不发空鉴权头）。
    public let tokenProvider: @Sendable () async throws -> String?

    public init(
        baseURL: URL,
        transport: any HTTPTransport = URLSessionTransport(),
        capabilityCache: ServerCapabilityCache? = nil,
        tokenProvider: @escaping @Sendable () async throws -> String? = { nil }
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.capabilityCache = capabilityCache
        self.tokenProvider = tokenProvider
    }

    // MARK: - 端点方法（一方法一端点，路径常量来自 Endpoints）

    /// `GET /health`：探活 + V1/V2 能力探测；不带令牌。
    public func health() async throws -> HealthResponse {
        try await request(HealthResponse.self, path: Endpoints.health.path, requiresAuth: false)
    }

    /// `POST /health/snapshot`：健康快照上报（docs/13 §3；端点为 V2-only）。
    /// 7.5.7 返回 404/405 → `GatewayError.endpointUnavailable`，调用方必须静默降级（不重试、不弹错）。
    public func healthSnapshot(_ body: HealthSnapshotRequest) async throws -> HealthSnapshotResponse {
        try await request(HealthSnapshotResponse.self, path: Endpoints.healthSnapshot.path, method: "POST", body: body)
    }

    /// `POST /pair`：v7.5.2 唯一可用的配对路径。默认不带令牌（P1 口径）；
    /// 若真实网关要求主 pairing_token，调用方显式传 `pairingToken` 注入双鉴权头。
    public func pair(_ body: PairRequest) async throws -> PairResponse {
        try await pair(body, token: nil)
    }

    /// 旧签名保留（兼容 app-m1 已写的调用；不传令牌时行为与 P1 相同）。
    public func pair(_ body: PairRequest, pairingToken: String? = nil) async throws -> PairResponse {
        try await pair(body, token: pairingToken)
    }

    /// 真实 v7.5.2 语义（04-protocol §2.1）：/pair 的鉴权 = 主 pairing_token（配对码即该令牌），
    /// 注入双鉴权头（Authorization: Bearer + X-Companion-Mobile-Token）。
    public func pair(_ body: PairRequest, pairingToken: String) async throws -> PairResponse {
        try await pair(body, token: pairingToken)
    }

    private func pair(_ body: PairRequest, token: String?) async throws -> PairResponse {
        let bodyData = try Self.encodeBody(body)
        do {
            return try await perform(
                PairResponse.self,
                path: Endpoints.pair.path,
                method: "POST",
                bodyData: bodyData,
                requiresAuth: false,
                overrideToken: token
            )
        } catch let failure as GatewayHTTPFailure {
            throw Self.pairError(from: failure)
        }
    }

    /// `POST /auth/qr-redeem`（7.5.10+ 一次性扫码配对，无鉴权头；旧版 7.5.2–7.5.9 返回 404/405）。
    /// 服务端校验 `code` 后签发 `session_token` 与 30 天 `refresh_token`，并记录 `platform`（PR #1323）。
    public func qrRedeem(_ body: QrRedeemRequest) async throws -> AuthSessionData {
        let bodyData = try Self.encodeBody(body)
        do {
            return try await perform(
                AuthSessionData.self,
                path: Endpoints.authQrRedeem.path,
                method: "POST",
                bodyData: bodyData,
                requiresAuth: false
            )
        } catch let failure as GatewayHTTPFailure {
            throw Self.pairError(from: failure)
        }
    }

    /// `POST /auth/refresh`（7.5.10+ V2 续签；beta.4 支持一次性 `retry_nonce` 防止切网重试误吊销整机）。
    public func refreshAuth(
        refreshToken: String,
        deviceID: String? = nil,
        deviceName: String? = nil,
        platform: String? = "ios",
        retryNonce: String? = nil
    ) async throws -> AuthSessionData {
        let body = RefreshRequest(
            refreshToken: refreshToken,
            deviceID: deviceID,
            deviceName: deviceName,
            platform: platform,
            retryNonce: retryNonce
        )
        return try await request(
            AuthSessionData.self,
            path: Endpoints.authRefresh.path,
            method: "POST",
            body: body,
            requiresAuth: false
        )
    }

    /// `GET /status`：iOS 主数据源；整包令牌。
    public func status() async throws -> StatusData {
        try await request(StatusData.self, path: Endpoints.status.path)
    }

    /// `GET /extensions`：7.6.0+ CEP v1 活跃生态扩展目录发现（无扩展时返回空目录，旧服务端 404 → `.endpointUnavailable`）。
    public func fetchExtensions() async throws -> CEPExtensionCatalog {
        try await request(CEPExtensionCatalog.self, path: Endpoints.extensions.path)
    }

    /// `POST /ext/{namespace}/{action}`：7.6.0+ CEP v1 生态插件移动端动作 RPC。
    public func invokeExtensionAction(
        namespace: String,
        action: String,
        payload: [String: JSONValue] = [:]
    ) async throws -> CEPActionResponse {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let act = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ns.isEmpty, !act.isEmpty else {
            throw GatewayError.decoding(DecodingFailure(
                type: "CEPActionResponse",
                path: Endpoints.extAction.path,
                underlying: "namespace 或 action 为空"
            ))
        }
        let path = "/ext/\(ns)/\(act)"
        return try await request(
            CEPActionResponse.self,
            path: path,
            method: "POST",
            body: JSONValue.object(payload),
            timeout: 30
        )
    }

    /// `POST /map/api/scene/chat`：地图场景快捷聊天（对齐 Android beta.6 GatewayApiClient.kt:1372-1414，走 90s 长超时）。
    /// 同时发送 `text` 与 `message` 字段兼容 map_companion 1.0.0 网关挂载路由。
    public func sendMapSceneChat(message: String) async throws -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let bodyData = try JSONSerialization.data(withJSONObject: [
            "text": trimmed,
            "message": trimmed,
        ])
        do {
            let data = try await executeRaw(
                path: Endpoints.mapSceneChat.path,
                method: "POST",
                bodyData: bodyData,
                requiresAuth: true,
                timeout: Self.longRequestTimeout
            )
            return Self.parseMapSceneChatReply(from: data) ?? "已收到你的话语。"
        } catch let failure as GatewayHTTPFailure {
            throw Self.gatewayError(from: failure)
        }
    }

    /// 解析 `/map/api/scene/chat` 回复文本（逐条对齐 Android GatewayApiClient.kt:1398-1410）。
    public static func parseMapSceneChatReply(from data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let replyMsgObj = dataObj["reply_message"] as? [String: Any]
        let snapObj = dataObj["scene_snapshot"] as? [String: Any]
        let candidates: [Any?] = [
            replyMsgObj?["text"],
            dataObj["reply"],
            dataObj["text"],
            dataObj["message"],
            dataObj["narrative"],
            snapObj?["status_line"],
            root["reply"],
            root["message"],
        ]
        for candidate in candidates {
            if let text = candidate as? String {
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { return clean }
            }
        }
        return nil
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let msg = root["message"] as? String, !msg.isEmpty { return msg }
        if let err = root["error"] as? String, !err.isEmpty { return err }
        return nil
    }

    // MARK: - 写路径（v7.5.7 原生端点；字段证据见 docs/12 §2 #7-#20、docs/04 §3.3）

    /// `POST /location`：上报位置快照（vendor M:2160-2221）。
    /// 成功 data = location 快照；`captured_at` 超出 ±10min 或坐标越界由服务端拒绝（400/409）。
    public func location(_ report: LocationReport) async throws -> LocationSnapshot {
        try await request(LocationSnapshot.self, path: Endpoints.location.path, method: "POST", body: report)
    }

    /// `POST /location/heartbeat`：位置心跳；失联时服务端 409 + `mobile_location_reacquire_required`
    /// （vendor M:2546-2566）。成功 data 与 `/location` 同构（location 快照）。
    public func locationHeartbeat(_ report: LocationHeartbeatReport) async throws -> LocationSnapshot {
        try await request(LocationSnapshot.self, path: Endpoints.locationHeartbeat.path, method: "POST", body: report)
    }

    /// `POST /location/revoke`：撤销位置共享，成功 data `{revoked: true}`（vendor M:2568-2582）。
    public func locationRevoke() async throws -> LocationRevokeResponse {
        try await request(LocationRevokeResponse.self, path: Endpoints.locationRevoke.path, method: "POST")
    }

    /// `POST /device/status`：上报设备状态，成功 data = device 快照（vendor M:2266-2295、M:1145-1157）。
    public func deviceStatus(_ report: DeviceStatusReport) async throws -> DeviceSnapshot {
        try await request(DeviceSnapshot.self, path: Endpoints.deviceStatus.path, method: "POST", body: report)
    }

    /// `POST /device/activity`：上报前台活动，成功 data = activity 快照（vendor M:2297-2346、M:969-990）。
    /// 请求体必须 `consent: true`（M:2308），否则服务端拒绝。
    public func deviceActivity(_ report: DeviceActivityReport) async throws -> ActivitySnapshot {
        try await request(ActivitySnapshot.self, path: Endpoints.deviceActivity.path, method: "POST", body: report)
    }

    /// `POST /telemetry`：上报结构化测量（上限 32 条），成功 data = telemetry 快照（vendor M:2511-2525、M:1159）。
    public func telemetry(_ report: TelemetryReport) async throws -> TelemetrySnapshot {
        try await request(TelemetrySnapshot.self, path: Endpoints.telemetry.path, method: "POST", body: report)
    }

    /// `POST /screen/heartbeat`：上报投屏心跳，成功 data = screen 状态（vendor M:2527-2544、M:1101-1114）。
    public func screenHeartbeat(_ report: ScreenHeartbeatReport) async throws -> ScreenStatusSnapshot {
        try await request(ScreenStatusSnapshot.self, path: Endpoints.screenHeartbeat.path, method: "POST", body: report)
    }

    /// `POST /session/close`：关闭当前会话，成功 data `{closed: true}`（vendor M:2584-2593）。
    /// 服务端**不读** `revoke_refresh`（7.5.7 无 refresh token），因此不发送请求体。
    public func sessionClose() async throws -> SessionCloseResponse {
        try await request(SessionCloseResponse.self, path: Endpoints.sessionClose.path, method: "POST")
    }

    /// `POST /room/prepare`：预热房间访问，成功 data `{ready: bool}`（vendor M:1871-1890）。
    /// 服务端**不读** request_id，因此本方法不带幂等键；该端点天然幂等（重复预热无副作用）。
    public func roomPrepare() async throws -> RoomPrepareResponse {
        try await request(RoomPrepareResponse.self, path: Endpoints.roomPrepare.path, method: "POST")
    }

    /// `POST /room/create`：建房。**幂等键 `request_id` 在请求体**（vendor T:260-313 的 stable_retry：
    /// 同 request_id + 同 arguments 复用同一 operation_id；`room/create` 允许 legacy 不传，客户端始终传）。
    /// 失败 409 可能带 `uncertain:true` → `GatewayError.uncertain`，必须原样重试同一 request_id。
    public func roomCreate(_ body: RoomCreateRequest) async throws -> RoomCreateResponse {
        try await request(
            RoomCreateResponse.self,
            path: Endpoints.roomCreate.path,
            method: "POST",
            body: body,
            timeout: Self.longRequestTimeout
        )
    }

    /// `POST /room/invite`：发邀请。request_id 必填且在请求体（vendor M:1615-1647、T:260-263）。
    public func roomInvite(_ body: RoomInviteRequest) async throws -> RoomInviteResponse {
        try await request(RoomInviteResponse.self, path: Endpoints.roomInvite.path, method: "POST", body: body)
    }

    /// `POST /room/join`：加入邀请。invitation_id + request_id 均在请求体（vendor M:1661-1704、T:260-263）。
    public func roomJoin(_ body: RoomJoinRequest) async throws -> RoomJoinResponse {
        try await request(RoomJoinResponse.self, path: Endpoints.roomJoin.path, method: "POST", body: body)
    }

    /// `POST /game/room/create`：创建游戏房间。request_id 必填且在请求体（vendor M:1761-1817、T:52/260-263）。
    /// 与 `roomCreate` 一样是 90s 级长请求（首次冷启动建房可能超过默认 10s，见 `longRequestTimeout`）。
    public func gameRoomCreate(_ body: GameRoomCreateRequest) async throws -> GameRoomCreateResponse {
        try await request(
            GameRoomCreateResponse.self,
            path: Endpoints.gameRoomCreate.path,
            method: "POST",
            body: body,
            timeout: Self.longRequestTimeout
        )
    }

    /// `POST /game/room/{room_id}/rematch`（V2-only；上游 `GatewayApiClient.kt:994-1018`，path :1014）。
    /// body = `game_type` + `request_id`，成功回 `RoomCreateResult`（`RoomCreateResponse`）。
    /// 404/405 冒泡为 `.endpointUnavailable`：调用方用 `GameRematchPolicy.shouldFallback` 回落
    /// `gameRoomCreate`，**不弹错、不阻塞**（docs/15 §5 降级矩阵）。
    /// 本方法与 `NativeGameRematch` 的 `POST /api/native/{ticket}/rematch` 是两条不同的链路。
    public func gameRoomRematch(roomID: String, request body: GameRoomRematchRequest) async throws -> RoomCreateResponse {
        guard let path = GameRematchPolicy.rematchPath(roomID: roomID) else {
            throw GatewayError.httpStatus(code: 400, message: "room_id 不合法")
        }
        return try await performMapped(
            RoomCreateResponse.self,
            path: path,
            method: "POST",
            bodyData: try Self.encodeBody(body),
            requiresAuth: true
        )
    }

    // MARK: - V2-only 端点（M35：能力位门控 + 404/405 静默降级；docs/15）

    /// 带错误映射的 perform：把内部 GatewayHTTPFailure 翻成公开 GatewayError
    /// （只有 request() 做过这层映射；V2-only 方法要自己走）。
    private func performMapped<T: Decodable>(
        _ type: T.Type, path: String, method: String, bodyData: Data?, requiresAuth: Bool
    ) async throws -> T {
        do {
            return try await perform(type, path: path, method: method, bodyData: bodyData, requiresAuth: requiresAuth)
        } catch let failure as GatewayHTTPFailure {
            throw Self.gatewayError(from: failure)
        }
    }

    /// 带错误映射的 executeRaw（DELETE 等只关心 2xx 的写操作）。
    @discardableResult
    private func executeRawMapped(path: String, method: String, bodyData: Data?, requiresAuth: Bool) async throws -> Data {
        do {
            return try await executeRaw(path: path, method: method, bodyData: bodyData, requiresAuth: requiresAuth)
        } catch let failure as GatewayHTTPFailure {
            throw Self.gatewayError(from: failure)
        }
    }

    /// 能力位查询：未注入缓存（nil）时一律视为「支持」，保持既有调用点行为。
    private func isCapabilityEnabled(_ keyPath: KeyPath<ServerCapabilities, Bool>) async -> Bool {
        guard let capabilityCache else { return true }
        return await capabilityCache.capabilities(for: baseURL.absoluteString)[keyPath: keyPath]
    }

    /// 写能力位（对 `mark*Supported/Unsupported` 的唯一调用点）。
    /// 写能力位（对 mark*Supported/Unsupported 的唯一调用点）。
    /// KeyPath 不是 Sendable，不能跨 actor 传：本地翻成 ServerCapabilityKind 再交给 cache。
    private func setCapability(_ keyPath: WritableKeyPath<ServerCapabilities, Bool>, _ value: Bool) async {
        guard let capabilityCache else { return }
        let kind: ServerCapabilityKind
        switch keyPath {
        case \ServerCapabilities.momentSupported: kind = .moment
        case \ServerCapabilities.travelEventsSupported: kind = .travelEvents
        case \ServerCapabilities.travelPlanSupported: kind = .travelPlan
        case \ServerCapabilities.presenceSupported: kind = .presence
        case \ServerCapabilities.lifeSignalsSupported: kind = .lifeSignals
        default: return
        }
        await capabilityCache.mark(kind, value, for: baseURL.absoluteString)
    }

    /// `GET /companion/presence`（V2-only）。能力位不支持或 404/405 ⇒ 返回 V1 合成形态
    /// （`source == "fallback"`），**不抛错**（Android `GatewayApiClient.kt:407-431`）。
    public func fetchCompanionPresence() async throws -> CompanionPresence {
        guard await isCapabilityEnabled(\.presenceSupported) else { return .fallback() }
        do {
            let presence = try await request(CompanionPresence.self, path: Endpoints.companionPresence.path)
            await setCapability(\.presenceSupported, true)
            return presence
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.presenceSupported, false)
            return .fallback()
        }
    }

    /// `POST /moment`（V2-only）。能力位不支持或 404/405 ⇒ `savedLocalOnly`（**仅本地留存 · 未同步**），
    /// 不抛错、不重试（Android `GatewayApiClient.kt:889-905`）。幂等键 `idempotency_key` 在请求体。
    public func uploadMoment(_ moment: MomentUploadRequest, idempotencyKey: String) async throws -> MomentUploadResult {
        guard await isCapabilityEnabled(\.momentSupported) else {
            return .makeSavedLocalOnly(kind: moment.kind)
        }
        do {
            let body = try Self.bodyAddingIdempotencyKey(
                idempotencyKey,
                path: Endpoints.moment.path,
                to: try Self.encodeBody(moment)
            )
            let result = try await performMapped(
                MomentUploadResult.self,
                path: Endpoints.moment.path,
                method: "POST",
                bodyData: body,
                requiresAuth: true
            )
            await setCapability(\.momentSupported, true)
            return result
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.momentSupported, false)
            return .makeSavedLocalOnly(kind: moment.kind)
        }
    }

    /// `POST /travel/event`（V2-only）。404/405 ⇒ `accepted=false` + `event_id` 回显，不抛错
    /// （Android `GatewayApiClient.kt:687-720`）。**幂等键 = `event_id` 字段本身**。
    public func sendTravelEvent(_ event: TravelEventRequest) async throws -> TravelEventResponse {
        let normalized = event.normalizedForWire()
        guard await isCapabilityEnabled(\.travelEventsSupported) else {
            return .unsupported(eventID: normalized.eventID)
        }
        do {
            let response = try await request(
                TravelEventResponse.self,
                path: Endpoints.travelEvent.path,
                method: "POST",
                body: normalized
            )
            await setCapability(\.travelEventsSupported, true)
            return response
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.travelEventsSupported, false)
            return .unsupported(eventID: normalized.eventID)
        }
    }

    /// `POST /travel/plan`（新建）。能力位不支持或 404/405 ⇒ **本地 plan 原样回显**（未同步）。
    public func createTravelPlan(_ plan: TripPlan, idempotencyKey: String) async throws -> TripPlan {
        try await postTravelPlan(plan, idempotencyKey: idempotencyKey)
    }

    /// `POST /travel/plan`（更新）。与新建同一路径（Android `saveTravelPlan` 同时承担新建/更新，
    /// 服务端按 `plan_id` 覆盖）；分开只为调用点语义清晰。
    public func updateTravelPlan(_ plan: TripPlan, idempotencyKey: String) async throws -> TripPlan {
        try await postTravelPlan(plan, idempotencyKey: idempotencyKey)
    }

    private func postTravelPlan(_ plan: TripPlan, idempotencyKey: String) async throws -> TripPlan {
        guard await isCapabilityEnabled(\.travelPlanSupported) else { return plan }
        do {
            let body = try Self.bodyAddingIdempotencyKey(
                idempotencyKey,
                path: Endpoints.travelPlan.path,
                to: try Self.encodeBody(plan)
            )
            let payload = try await performMapped(
                TravelPlanPayload.self,
                path: Endpoints.travelPlan.path,
                method: "POST",
                bodyData: body,
                requiresAuth: true
            )
            await setCapability(\.travelPlanSupported, true)
            return payload.plan ?? plan
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.travelPlanSupported, false)
            return plan
        }
    }

    /// `GET /travel/plan`（V2-only）。无计划、能力位不支持或 404/405 ⇒ `nil`，不抛错
    /// （Android `GatewayApiClient.kt:744-790`）。
    public func listTravelPlan() async throws -> TripPlan? {
        guard await isCapabilityEnabled(\.travelPlanSupported) else { return nil }
        do {
            let payload = try await request(TravelPlanPayload.self, path: Endpoints.travelPlan.path)
            await setCapability(\.travelPlanSupported, true)
            return payload.plan
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.travelPlanSupported, false)
            return nil
        }
    }

    /// `DELETE /travel/plan[?plan_id=...]`（V2-only）。2xx 即成功；404/405 ⇒ 同样 `true`
    /// （本地行程清空由调用方负责，Android `GatewayApiClient.kt:823-866`）。无请求体、无幂等键。
    public func deleteTravelPlan(planID: String? = nil) async throws -> Bool {
        guard await isCapabilityEnabled(\.travelPlanSupported) else { return true }
        var path = Endpoints.travelPlan.path
        let cleanID = (planID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanID.isEmpty {
            let encoded = cleanID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanID
            path += "?plan_id=\(encoded)"
        }
        do {
            _ = try await executeRawMapped(path: path, method: "DELETE", bodyData: nil, requiresAuth: true)
            await setCapability(\.travelPlanSupported, true)
            return true
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.travelPlanSupported, false)
            return true
        }
    }

    /// `POST /device/life-signals`（V2-only）。404/405 ⇒ `accepted=false, count=0`（**静默丢弃 · 未同步**），
    /// 不抛错（Android `GatewayApiClient.kt:615-640`）。无独立幂等字段（批量快照语义）。
    public func postDeviceLifeSignals(_ batch: LifeSignalBatchRequest) async throws -> LifeSignalPushResponse {
        guard await isCapabilityEnabled(\.lifeSignalsSupported) else { return .unsupported }
        do {
            let response = try await request(
                LifeSignalPushResponse.self,
                path: Endpoints.deviceLifeSignals.path,
                method: "POST",
                body: batch
            )
            await setCapability(\.lifeSignalsSupported, true)
            return response
        } catch let error as GatewayError where error.isEndpointUnavailable {
            await setCapability(\.lifeSignalsSupported, false)
            return .unsupported
        }
    }

    // MARK: - 泛型请求

    /// 核心泛型请求：`path` 必须来自 `Endpoints`（R1 先登记后实现）。
    /// `body` 会用 `JSONEncoder` 编码；不重试、不刷新令牌，失败按 doc comment 分类抛出。
    public func request<T: Decodable>(
        _ type: T.Type,
        path: String,
        method: String = "GET",
        body: (any Encodable)? = nil,
        requiresAuth: Bool = true,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        let bodyData = try Self.encodeBody(body)
        do {
            return try await perform(
                type,
                path: path,
                method: method,
                bodyData: bodyData,
                requiresAuth: requiresAuth,
                timeout: timeout
            )
        } catch let failure as GatewayHTTPFailure {
            throw Self.gatewayError(from: failure)
        }
    }

    /// 只关心「业务成功/失败」的写请求（Outbox 用）：2xx 且 `ok=true` 即成功，不返回 payload。
    public func send(
        path: String,
        method: String = "POST",
        body: Data? = nil,
        requiresAuth: Bool = true,
        idempotencyKey: String
    ) async throws {
        let bodyWithKey = try Self.bodyAddingIdempotencyKey(idempotencyKey, path: path, to: body)
        do {
            let data = try await executeRaw(
                path: path,
                method: method,
                bodyData: bodyWithKey,
                requiresAuth: requiresAuth
            )
            let envelope: GatewayEnvelope<JSONValue>
            do {
                envelope = try JSONDecoder().decode(GatewayEnvelope<JSONValue>.self, from: data)
            } catch {
                throw GatewayError.decoding(
                    DecodingFailure(type: "GatewayEnvelope<JSONValue>", path: path, underlying: "envelope decode failed")
                )
            }
            guard envelope.ok else {
                // ok:false + uncertain（真实形态，必随 HTTP 409）也在这里抛出：状态码由 transport 层分类。
                throw GatewayError.envelope(GatewayFailure(envelope: envelope))
            }
        } catch let failure as GatewayHTTPFailure {
            throw Self.gatewayError(from: failure)
        }
    }

    /// 把幂等键写进**请求体**的协议字段（Endpoints.idempotencyKeyField）；HTTP 头不作载体。
    static func bodyAddingIdempotencyKey(_ key: String, path: String, to body: Data?) throws -> Data {
        var object: [String: Any] = [:]
        if let body, !body.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: body), let dictionary = parsed as? [String: Any] else {
                throw GatewayError.decoding(
                    DecodingFailure(type: "requestBody", path: path, underlying: "body must be a JSON object")
                )
            }
            object = dictionary
        }
        object[Endpoints.idempotencyKeyField(forPath: path)] = key
        do {
            return try JSONSerialization.data(withJSONObject: object)
        } catch {
            throw GatewayError.decoding(DecodingFailure(type: "requestBody", path: path, underlying: "encode failed"))
        }
    }

    // MARK: - 内部：发送与分类

    private func perform<T: Decodable>(
        _ type: T.Type,
        path: String,
        method: String,
        bodyData: Data?,
        requiresAuth: Bool,
        overrideToken: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        let data = try await executeRaw(
            path: path,
            method: method,
            bodyData: bodyData,
            requiresAuth: requiresAuth,
            overrideToken: overrideToken,
            timeout: timeout
        )
        let envelope: GatewayEnvelope<T>
        do {
            envelope = try JSONDecoder().decode(GatewayEnvelope<T>.self, from: data)
        } catch {
            throw GatewayError.decoding(
                DecodingFailure(type: String(describing: T.self), path: path, underlying: "envelope decode failed")
            )
        }
        guard envelope.ok else {
            throw GatewayError.envelope(GatewayFailure(envelope: envelope))
        }
        guard let value = envelope.data else {
            // ok=true 但 data 缺失/类型漂移：必须报解码错误，不能当空数据成功。
            throw GatewayError.decoding(
                DecodingFailure(type: String(describing: T.self), path: path, underlying: "ok=true but data missing")
            )
        }
        // ok=true + uncertain=true 形态 7.5.7 从不出现（docs/12 §6），不再据此判失败；
        // 真实 uncertain 走 `ok:false + HTTP 409` → GatewayError.uncertain（executeRaw 分类）。
        return value
    }

    /// 发一次请求，只把 2xx 视为成功；非 2xx 抛内部 `GatewayHTTPFailure`（不在此分类）。
    private func executeRaw(
        path: String,
        method: String,
        bodyData: Data?,
        requiresAuth: Bool,
        overrideToken: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        var request = URLRequest(url: try makeURL(path: path))
        request.httpMethod = method
        // 每个请求可覆盖 URLSessionConfiguration 的 timeoutIntervalForRequest（长请求 90s，见 longRequestTimeout）。
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bodyData {
            request.httpBody = bodyData
        }
        if let overrideToken {
            let headers = AuthHeaders(token: overrideToken)
            guard headers.isValid else {
                throw GatewayError.httpStatus(code: 401, message: "invalid pairing token")
            }
            headers.apply(to: &request)
        } else if requiresAuth {
            guard let token = try await tokenProvider() else {
                throw GatewayError.httpStatus(code: 401, message: "missing access token")
            }
            let headers = AuthHeaders(token: token)
            guard headers.isValid else {
                throw GatewayError.httpStatus(code: 401, message: "missing access token")
            }
            headers.apply(to: &request)
        }

        let (data, response) = try await transport.send(request)
        if (200..<300).contains(response.statusCode) { return data }

        // 404/405 分层（04-protocol §1 拼接 / §3 降级）：
        // - V1 端点：先用旧前缀重试一次；仍 404/405 = 前缀配置错误（可弹错，不得静默丢弃）
        // - V2-only 端点：静默降级（endpointUnavailable）
        // - 未知路径：保守按能力缺失处理（调用方应只用 Endpoints 常量，见 request 的 doc comment）
        if isEndpointUnavailable(httpStatus: response.statusCode),
           let endpoint = Endpoints.endpoint(forPath: path),
           Endpoints.shouldRetryWithLegacyPrefix(endpoint) {
            request.url = try makeLegacyURL(path: path)
            let (legacyData, legacyResponse) = try await transport.send(request)
            if (200..<300).contains(legacyResponse.statusCode) { return legacyData }
            throw Self.makeHTTPFailure(
                status: legacyResponse.statusCode,
                data: legacyData,
                path: path,
                configurationMismatch: isEndpointUnavailable(httpStatus: legacyResponse.statusCode)
            )
        }
        throw Self.makeHTTPFailure(status: response.statusCode, data: data, path: path, configurationMismatch: false)
    }

    private func makeURL(path: String) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw GatewayError.transport(.unknown)
        }
        var pathPart = path
        var query: String?
        if let index = path.firstIndex(of: "?") {
            pathPart = String(path[..<index])
            query = String(path[path.index(after: index)...])
        }
        // 拼接唯一入口在 Endpoints.path：basePath 为空 = 裸路径（7.5.7 正式路径，docs/12 §1）。
        components.path = Endpoints.path(GatewayEndpoint(pathPart), basePath: components.path)
        if let query {
            components.percentEncodedQuery = query
        }
        guard let url = components.url else {
            throw GatewayError.transport(.unknown)
        }
        return url
    }

    /// 旧前缀 URL：base 已带 /.../mobile 时替换插件段，否则在 base 后追加旧前缀（04-protocol §1）。
    private func makeLegacyURL(path: String) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw GatewayError.transport(.unknown)
        }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let legacyParts = Endpoints.legacyPrefix.split(separator: "/").map(String.init)
        var baseParts: [String]
        if parts.count >= 2, parts[parts.count - 1] == "mobile" {
            baseParts = Array(parts.dropLast(2)) + legacyParts
        } else {
            baseParts = parts + legacyParts
        }
        var pathPart = path
        var query: String?
        if let index = path.firstIndex(of: "?") {
            pathPart = String(path[..<index])
            query = String(path[path.index(after: index)...])
        }
        let trimmedPath = pathPart.hasPrefix("/") ? String(pathPart.dropFirst()) : pathPart
        components.path = "/" + (baseParts + [trimmedPath]).joined(separator: "/")
        if let query { components.percentEncodedQuery = query }
        guard let url = components.url else {
            throw GatewayError.transport(.unknown)
        }
        return url
    }

    private static func makeHTTPFailure(
        status: Int,
        data: Data,
        path: String,
        configurationMismatch: Bool
    ) -> GatewayHTTPFailure {
        let envelope = try? JSONDecoder().decode(GatewayEnvelope<JSONValue>.self, from: data)
        let failure: GatewayFailure? = envelope.flatMap { $0.ok ? nil : GatewayFailure(envelope: $0) }
        return GatewayHTTPFailure(
            statusCode: status,
            failure: failure,
            message: envelope?.message,
            configurationMismatch: configurationMismatch,
            path: path
        )
    }

    private static func encodeBody(_ body: (any Encodable)?) throws -> Data? {
        guard let body else { return nil }
        do {
            return try JSONEncoder().encode(body)
        } catch {
            throw GatewayError.decoding(
                DecodingFailure(type: "requestBody", path: nil, underlying: "encode failed")
            )
        }
    }

    /// 非 2xx → `GatewayError`。401/408/429/5xx 保留状态码：
    /// 鉴权分支与重试分支只认状态码（信封 code 不驱动客户端行为）。
    static func gatewayError(from failure: GatewayHTTPFailure) -> GatewayError {
        let status = failure.statusCode
        if failure.configurationMismatch {
            return .configurationMismatch(path: failure.path ?? "")
        }
        if isEndpointUnavailable(httpStatus: status) {
            return .endpointUnavailable(httpStatus: status)
        }
        let message = failure.failure?.message ?? failure.message
        // 真实 uncertain：ok:false + HTTP 409（mobile_together_result_unknown），必须原样重试同一 request_id。
        if status == 409, let envelopeFailure = failure.failure, envelopeFailure.uncertain {
            return .uncertain(envelopeFailure)
        }
        if status == 401 || status == 408 || status == 429 || status >= 500 {
            if let envelopeFailure = failure.failure {
                return .httpFailure(httpStatus: status, failure: envelopeFailure)
            }
            return .httpStatus(code: status, message: message)
        }
        if let envelopeFailure = failure.failure {
            return .envelope(envelopeFailure)
        }
        return .httpStatus(code: status, message: message)
    }

    /// 非 2xx → `PairError`（§2.1 状态码表），其余状态回落通用分类。
    static func pairError(from failure: GatewayHTTPFailure) -> Error {
        let code = failure.failure?.code
        let message = failure.failure?.message ?? failure.message
        switch failure.statusCode {
        case 401:
            return PairError.invalidPairingToken(message: message, code: code)
        case 429:
            return PairError.rateLimited(message: message, code: code)
        case 403:
            return PairError.userMismatch(message: message, code: code)
        case 400:
            return PairError.missingTargetUser(message: message, code: code)
        case 503:
            return PairError.contextValidationFailed(message: message, code: code)
        default:
            return gatewayError(from: failure)
        }
    }
}

// MARK: - Outbox 发送适配

extension GatewayClient: OutboxSending {}
