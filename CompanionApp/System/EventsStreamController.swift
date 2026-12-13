import Foundation
import Observation
import CompanionKit

/// App 层实时事件长连控制器（`GET /events/ws`，对接 7.5.10+ V2 与 PR #1325 CEP 命名空间事件）。
///
/// 职责：
/// - 已配对且在前台时按需建连 `/events/ws`，收到 `presence_update` 回写地图能力位；
/// - 收到 CEP 外部插件事件（`ext.<namespace>.<event>`）时广播本地通知供业务层订阅；
/// - 退后台或退出配对时主动断开，避免耗电与后台静默断连。
@MainActor
@Observable
final class EventsStreamController {
    static let shared = EventsStreamController()
    static let extensionEventNotification = Notification.Name("companion.events.extensionEvent")
    static let extensionActionResultNotification = Notification.Name("companion.events.extensionActionResult")

    private(set) var connectionState: EventsSocket.State = .disconnected
    private(set) var lastEventType: String?
    private(set) var receivedCount: Int = 0
    private(set) var recentEvents: [CEPLiveEventItem] = []

    private let socket = EventsSocket()
    private var reconnectTask: Task<Void, Never>?
    private weak var config: GatewayConfig?
    private var tokenStore: (any TokenStore)?
    private var isActive = false

    private init() {}

    func start(config: GatewayConfig, tokenStore: any TokenStore) {
        self.config = config
        self.tokenStore = tokenStore
        isActive = true
        reconnectTask?.cancel()
        Task { await connectOnce() }
    }

    func stop() {
        isActive = false
        reconnectTask?.cancel()
        reconnectTask = nil
        Task { await socket.disconnect() }
        connectionState = .disconnected
    }

    private func connectOnce() async {
        guard isActive, let config, let tokenStore else { return }
        let serverURL = config.baseURL
        let caps = await AppCapabilities.cache.capabilities(for: serverURL.absoluteString)
        // 若已探测且服务端明确不支持 events_ws，则不盲目建连。
        if caps.statusProbed && !caps.eventsWsSupported {
            connectionState = .disconnected
            return
        }
        guard let token = (await tokenStore.read()).accessToken,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            connectionState = .disconnected
            return
        }
        await socket.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event) }
        }
        await socket.connect(baseURL: serverURL, sessionToken: token)
    }

    private func handle(_ event: EventsSocket.Event) {
        switch event {
        case .stateChanged(let next):
            connectionState = next
        case .received(let wsEvent):
            lastEventType = wsEvent.type
            receivedCount += 1
            let evNS = wsEvent.extensionNamespace ?? (wsEvent.type.contains("location") ? "location" : "core")
            let evSummary = wsEvent.extensionEventName ?? wsEvent.type
            recentEvents = CEPExtensionHubPolicy.appendEvent(
                CEPLiveEventItem(type: wsEvent.type, namespace: evNS, summary: evSummary),
                to: recentEvents
            )
            if wsEvent.type == "presence_update",
               let baseURL = config?.baseURL.absoluteString,
               case .object(let dict)? = wsEvent.payload,
               case .bool(let mapReady)? = dict["map"] {
                CEPEcosystemStore.shared.applyPresenceUpdate(mapAvailable: mapReady, config: config)
                Task {
                    _ = await AppCapabilities.cache.applyPresenceUpdate(serverURL: baseURL, mapAvailable: mapReady)
                }
            } else if wsEvent.type == "location_enriched",
                      case .object(let dict)? = wsEvent.payload {
                // CEP v2 服务端高德逆地理补全回调：实时回写桌面/锁屏小组件地点，零客户端重复耗电定位
                let place: String? = {
                    if case .object(let amap)? = dict["amap"] {
                        if case .string(let poi)? = amap["poi"], !poi.isEmpty { return poi }
                        if case .string(let district)? = amap["district"], !district.isEmpty { return district }
                        if case .string(let city)? = amap["city"], !city.isEmpty { return city }
                    }
                    if case .string(let label)? = dict["place_name"], !label.isEmpty { return label }
                    if case .string(let city)? = dict["city"], !city.isEmpty { return city }
                    return nil
                }()
                if let place {
                    WidgetSharedStore.publishPlaceName(place)
                }
            } else if wsEvent.isExtensionActionResult {
                NotificationCenter.default.post(
                    name: Self.extensionActionResultNotification,
                    object: nil,
                    userInfo: [
                        "request_id": wsEvent.requestID ?? "",
                        "namespace": wsEvent.namespace ?? "",
                        "action": wsEvent.action ?? "",
                        "ok": wsEvent.ok ?? false,
                    ]
                )
            } else if wsEvent.isExtensionEvent {
                var info: [String: Any] = [
                    "type": wsEvent.type,
                    "namespace": wsEvent.extensionNamespace ?? "",
                    "event": wsEvent.extensionEventName ?? "",
                ]
                if let payload = wsEvent.payload {
                    info["payload"] = payload
                }
                NotificationCenter.default.post(
                    name: Self.extensionEventNotification,
                    object: nil,
                    userInfo: info
                )
                if case .object(let dict)? = wsEvent.payload,
                   case .string(let title)? = dict["title"], !title.isEmpty {
                    let body: String = {
                        if case .string(let b)? = dict["body"], !b.isEmpty { return b }
                        if case .string(let m)? = dict["message"], !m.isEmpty { return m }
                        return wsEvent.extensionNamespace ?? "生态扩展消息"
                    }()
                    CompanionNotificationHub.post(
                        .companionEvent(key: wsEvent.type, title: title, body: body, target: .home)
                    )
                }
            }
        case .closed:
            connectionState = .disconnected
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard isActive else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.connectOnce()
        }
    }
}