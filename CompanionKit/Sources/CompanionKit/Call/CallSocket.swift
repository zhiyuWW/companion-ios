import Foundation

/// 房间 WS 客户端（`URLSessionWebSocketTask`，Foundation 自带，无第三方、无 WebRTC）。
///
/// 一条通话一条连接：`connect` 建连 → 等 `ready`（10s）→ 返回握手帧并启动收帧循环 + 25s 业务 ping；
/// 断线由上层状态机重建（`resume` 续接），本类不无限排队。
/// 帧编解码是纯函数（`CallClientFrame`/`CallServerEvent`），可脱离网络单测。
public actor CallSocket {
    /// 客户端可观察事件：ready 只由 `connect` 返回；server 是后续所有下行帧。
    public enum Event: Sendable {
        case server(CallServerEvent)
        case closed(reason: String?)
    }

    /// 连接/握手错误（中文文案由 App 层映射）。
    public enum SocketError: Error, Equatable, Sendable {
        case invalidRoomURL
        case invalidOrigin
        case handshakeTimeout
        case handshakeRejected(String)
        case notConnected
        case sendFailed(String)
        case closed
    }

    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var heartbeatLoop: Task<Void, Never>?
    private var handler: (@Sendable (Event) -> Void)?
    private var queue: [CallClientFrame] = []

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// 注册下行事件回调（`connect` 前设置）。
    public func setEventHandler(_ handler: (@Sendable (Event) -> Void)?) {
        self.handler = handler
    }

    /// 建连并等待 `ready` 首帧。
    ///
    /// - Parameters:
    ///   - roomURL: `POST /room/create` 返回的 room url。
    ///   - sessionToken: 网关会话令牌（移动网关不校验 WS 令牌，但 Android 仍双发，保持同构）。
    ///   - resumeToken: 上次 `ready` 返回的 `resume_token`（断线续接）。
    public func connect(roomURL: String, sessionToken: String?, resumeToken: String? = nil) async throws -> CallReadyFrame {
        guard let derived = CallSocketURL.derive(roomURL: roomURL, resumeToken: resumeToken) else {
            throw SocketError.invalidRoomURL
        }
        guard let origin = derived.origin else { throw SocketError.invalidOrigin }

        closeSocket()

        var request = URLRequest(url: derived.url)
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(CallTiming.nativeClientValue, forHTTPHeaderField: CallTiming.nativeClientHeader)
        if let sessionToken, !sessionToken.isEmpty {
            request.setValue("Bearer " + sessionToken, forHTTPHeaderField: "Authorization")
            request.setValue(sessionToken, forHTTPHeaderField: "X-Companion-Mobile-Token")
        }

        let wsTask = session.webSocketTask(with: request)
        task = wsTask
        queue = []
        wsTask.resume()

        let ready = try await awaitReady(task: wsTask)
        startReceiveLoop(task: wsTask)
        startHeartbeat(task: wsTask)
        return ready
    }

    /// 发一帧；未连接直接报错（上层按状态机决定是否重建）。
    public func send(_ frame: CallClientFrame) async throws {
        guard let task, let data = frame.encode(), let text = String(data: data, encoding: .utf8) else {
            throw SocketError.notConnected
        }
        do {
            try await task.send(.string(text))
        } catch {
            throw SocketError.sendFailed(String(describing: error))
        }
    }

    /// 主动关闭（挂断）；不触发 resume。
    public func close() {
        closeSocket()
    }

    // MARK: - 内部

    private func awaitReady(task: URLSessionWebSocketTask) async throws -> CallReadyFrame {
        try await withThrowingTaskGroup(of: CallReadyFrame.self) { group in
            group.addTask {
                while true {
                    let message = try await task.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let raw): data = raw
                    @unknown default: continue
                    }
                    switch CallServerEvent.decode(data) {
                    case .ready(let frame):
                        if frame.resumeToken?.isEmpty ?? true, frame.roomID?.isEmpty ?? true {
                            throw SocketError.handshakeRejected("ready 缺少房间身份")
                        }
                        return frame
                    case .hangup:
                        throw SocketError.handshakeRejected("房间已关闭")
                    default:
                        continue
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(CallTiming.handshakeTimeout * 1_000_000_000))
                throw SocketError.handshakeTimeout
            }
            let first = try await group.next()
            group.cancelAll()
            guard let first else { throw SocketError.handshakeTimeout }
            return first
        }
    }

    private func startReceiveLoop(task: URLSessionWebSocketTask) {
        receiveLoop?.cancel()
        let handler = self.handler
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
                    guard let event = CallServerEvent.decode(data) else { continue }
                    handler?(.server(event))
                    if case .hangup = event { break }
                } catch {
                    if !Task.isCancelled { handler?(.closed(reason: String(describing: error))) }
                    await self?.handleClosed()
                    return
                }
            }
        }
    }

    private func startHeartbeat(task: URLSessionWebSocketTask) {
        heartbeatLoop?.cancel()
        heartbeatLoop = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(CallTiming.heartbeatInterval * 1_000_000_000))
                guard !Task.isCancelled, let data = CallClientFrame.ping.encode(),
                      let text = String(data: data, encoding: .utf8) else { continue }
                try? await task.send(.string(text))
            }
        }
    }

    private func handleClosed() {
        task = nil
        receiveLoop = nil
        heartbeatLoop?.cancel()
        heartbeatLoop = nil
    }

    private func closeSocket() {
        receiveLoop?.cancel()
        receiveLoop = nil
        heartbeatLoop?.cancel()
        heartbeatLoop = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        queue = []
    }
}
