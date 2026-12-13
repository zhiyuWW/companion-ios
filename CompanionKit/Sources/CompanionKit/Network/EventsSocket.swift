import Foundation

/// 实时事件长连（`GET /events/ws`，7.5.10+ V2 + PR #1325 CEP 命名空间事件）。
///
/// 纯 Foundation `URLSessionWebSocketTask`（R4）：
/// - 自动推导 `ws(s)://<host>/events/ws`，携带 `Authorization: Bearer` 与 `X-Companion-Mobile-Token`；
/// - 内置 `EventDeduplicator` 去重；
/// - 收到核心事件（如 `presence_update`）及外部插件事件（`ext.<namespace>.<event>`）统一回调上层。
public actor EventsSocket {
    public enum State: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
    }

    public enum Event: Sendable {
        case stateChanged(State)
        case received(WSEvent)
        case closed(reason: String?)
    }

    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var pingLoop: Task<Void, Never>?
    private var deduplicator = EventDeduplicator(capacity: 512)
    private var handler: (@Sendable (Event) -> Void)?
    public private(set) var state: State = .disconnected

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func setEventHandler(_ handler: (@Sendable (Event) -> Void)?) {
        self.handler = handler
    }

    /// 从网关 HTTP(S) 基址推导 `/events/ws` WebSocket URL。
    public static func deriveURL(baseURL: URL) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else { return nil }
        let scheme = (components.scheme ?? "http").lowercased()
        components.scheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path + Endpoints.eventsWebSocket.path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public func connect(baseURL: URL, sessionToken: String) {
        guard !sessionToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let wsURL = Self.deriveURL(baseURL: baseURL) else {
            disconnect()
            return
        }
        disconnect()
        updateState(.connecting)

        var request = URLRequest(url: wsURL)
        request.setValue("Bearer " + sessionToken, forHTTPHeaderField: "Authorization")
        request.setValue(sessionToken, forHTTPHeaderField: "X-Companion-Mobile-Token")

        let wsTask = session.webSocketTask(with: request)
        task = wsTask
        wsTask.resume()
        startReceiveLoop(task: wsTask)
        startPingLoop(task: wsTask)
    }

    /// 在已配对 `/events/ws` 上发送 CEP v1 双向扩展动作帧（上限 64 KiB，按 `request_id` 匹配 `ext_action_result`）。
    public func sendExtensionAction(
        requestID: String = UUID().uuidString,
        namespace: String,
        action: String,
        data: [String: JSONValue] = [:]
    ) async throws -> String {
        guard let task else {
            throw GatewayError.transport(.offline)
        }
        let frame = JSONValue.object([
            "type": .string("ext_action"),
            "request_id": .string(requestID),
            "namespace": .string(namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
            "action": .string(action.trimmingCharacters(in: .whitespacesAndNewlines)),
            "data": .object(data),
        ])
        let encoded = try JSONEncoder().encode(frame)
        guard let text = String(data: encoded, encoding: .utf8) else {
            throw GatewayError.decoding(DecodingFailure(type: "ext_action", path: "/events/ws", underlying: "UTF-8 编码失败"))
        }
        try await task.send(.string(text))
        return requestID
    }

    public func disconnect() {
        receiveLoop?.cancel()
        receiveLoop = nil
        pingLoop?.cancel()
        pingLoop = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        updateState(.disconnected)
    }

    private func updateState(_ next: State) {
        guard state != next else { return }
        state = next
        handler?(.stateChanged(next))
    }

    private func startReceiveLoop(task: URLSessionWebSocketTask) {
        receiveLoop?.cancel()
        receiveLoop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let raw): data = raw
                    @unknown default: continue
                    }
                    await self?.handleIncoming(data)
                } catch {
                    if !Task.isCancelled {
                        await self?.handleDrop(reason: String(describing: error))
                    }
                    return
                }
            }
        }
    }

    private func startPingLoop(task: URLSessionWebSocketTask) {
        pingLoop?.cancel()
        pingLoop = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled else { return }
                try? await task.send(.string(#"{"type":"ping"}"#))
            }
        }
    }

    private func handleIncoming(_ data: Data) {
        if state != .connected {
            updateState(.connected)
        }
        guard let event = try? JSONDecoder().decode(WSEvent.self, from: data) else { return }
        guard deduplicator.accept(event) else { return }
        handler?(.received(event))
    }

    private func handleDrop(reason: String) {
        task = nil
        receiveLoop = nil
        pingLoop?.cancel()
        pingLoop = nil
        updateState(.disconnected)
        handler?(.closed(reason: reason))
    }
}