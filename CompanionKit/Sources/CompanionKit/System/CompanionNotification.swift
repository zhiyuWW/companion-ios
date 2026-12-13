import Foundation

/// 本地通知权限态：`UNUserNotificationCenter` 授权结果在 CompanionKit 的纯值投影。
///
/// 对齐 Android `LiveUpdateNotificationManager.kt:283 ensureChannels()` 的「能否投递」前置条件：
/// Android 靠 notification channel + `areNotificationsEnabled`，iOS 靠运行期授权，二者都决定能否调度。
public enum CompanionNotificationPermission: String, Sendable, Equatable {
    case notDetermined
    case denied
    case authorized
    case provisional

    /// 是否允许投递（provisional = 静默投递，也算允许）。
    public var allowsScheduling: Bool { self == .authorized || self == .provisional }
}

/// 通知深链目标（App 路由键）。
///
/// Android 在 `PendingIntent` 里带 `live_update_tag = categoryTag`（`LiveUpdateNotificationManager.kt:364-374`），
/// 但全仓只有写入、没有读取方（`grep live_update_tag` 仅 1 处）；iOS 等价物是写进 `userInfo`，
/// 由 App 层路由按需消费。**找不到路由实现时不得伪造跳转**，只如实携带目标键。
public enum CompanionNotificationTarget: String, Sendable, Equatable, CaseIterable {
    case home
    case call
    case watch
    case travel
    case games

    /// `UNMutableNotificationContent.userInfo` 的键名。
    public static let userInfoKey = "companion.notification.target"
}

/// 一条本地通知的内容（纯值）。`key` 同时是系统通知标识符：
/// 相同 key 再次投递会替换上一条，对齐 Android 按固定 id `notify(id, ...)` 覆盖的行为
/// （`LiveUpdateNotificationManager.kt:355`；调用侧 `CallViewModel.kt:147` 使用固定 `LIVE_UPDATE_CALL_ID`）。
public struct CompanionNotificationContent: Equatable, Sendable {
    public let key: String
    public let title: String
    public let body: String
    /// 深链目标（无路由目标时为 nil，与 Android 不读取 `live_update_tag` 的现状一致）。
    public let target: CompanionNotificationTarget?

    public init(key: String, title: String, body: String, target: CompanionNotificationTarget? = nil) {
        self.key = key
        self.title = title
        self.body = body
        self.target = target
    }
}

/// 调度被拒绝的原因（可判真假，便于 UI 展示与测试断言）。
public enum CompanionNotificationRejection: String, Sendable, Equatable {
    case notificationsDisabled
    case permissionNotDetermined
    case permissionDenied
    case emptyKey
    case emptyTitle
}

/// 一条已通过策略校验、延时已裁剪的投递计划。
public struct CompanionNotificationPlan: Equatable, Sendable {
    public let key: String
    public let title: String
    public let body: String
    /// 相对当前时刻的投递延时（秒），已裁剪到策略窗口内。
    public let delaySeconds: TimeInterval
    /// 深链目标（系统适配器写入 `userInfo`）。
    public let target: CompanionNotificationTarget?

    public init(
        key: String,
        title: String,
        body: String,
        delaySeconds: TimeInterval,
        target: CompanionNotificationTarget? = nil
    ) {
        self.key = key
        self.title = title
        self.body = body
        self.delaySeconds = delaySeconds
        self.target = target
    }
}

/// 调度决策：投递计划或拒绝原因。
public enum CompanionNotificationDecision: Equatable, Sendable {
    case schedule(CompanionNotificationPlan)
    case reject(CompanionNotificationRejection)

    public var rejection: CompanionNotificationRejection? {
        if case .reject(let reason) = self { return reason }
        return nil
    }
}

/// 通知策略：用户开关 + 权限态 → 能否调度；调度延时裁剪到 [minDelay, maxDelay]。
///
/// 裁剪口径：`UNTimeIntervalNotificationTrigger` 要求 timeInterval > 0（小于 1s 不安全），
/// 长延时对本地陪伴提醒无意义、且难以被系统稳定投递，因此窗口取 1s–1h（`standard`）。
public struct CompanionNotificationPolicy: Equatable, Sendable {
    public let minDelaySeconds: TimeInterval
    public let maxDelaySeconds: TimeInterval

    public static let standard = CompanionNotificationPolicy()

    public init(minDelaySeconds: TimeInterval = 1, maxDelaySeconds: TimeInterval = 3600) {
        let minimum = minDelaySeconds.isFinite ? max(minDelaySeconds, 1) : 1
        let maximum = maxDelaySeconds.isFinite ? max(maxDelaySeconds, minimum) : 3600
        self.minDelaySeconds = minimum
        self.maxDelaySeconds = maximum
    }

    /// 把任意延时裁剪到窗口内；NaN/inf 回落到下限。
    public func clipDelay(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return minDelaySeconds }
        return min(max(seconds, minDelaySeconds), maxDelaySeconds)
    }

    /// 纯决策：关闭 > 内容非法 > 权限不足 > 可调度。
    public func decide(
        enabled: Bool,
        permission: CompanionNotificationPermission,
        content: CompanionNotificationContent,
        delaySeconds: TimeInterval
    ) -> CompanionNotificationDecision {
        guard enabled else { return .reject(.notificationsDisabled) }
        let key = content.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .reject(.emptyKey) }
        let title = content.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .reject(.emptyTitle) }
        switch permission {
        case .notDetermined:
            return .reject(.permissionNotDetermined)
        case .denied:
            return .reject(.permissionDenied)
        case .authorized, .provisional:
            return .schedule(
                CompanionNotificationPlan(
                    key: key,
                    title: title,
                    body: content.body,
                    delaySeconds: clipDelay(delaySeconds),
                    target: content.target
                )
            )
        }
    }
}

/// 待投递通知的纯内存队列。
///
/// - 相同 key 替换旧计划（对齐 Android 固定 id 覆盖语义，`LiveUpdateNotificationManager.kt:355`）；
/// - 容量默认 64：iOS 对同一 App 的待处理通知上限是 64 条，超出按插入顺序淘汰最旧一条；
/// - 只负责「计划」不碰系统 API，App 层据 `pendingKeys` 调 `UNUserNotificationCenter`。
public struct CompanionNotificationQueue: Equatable, Sendable {
    public struct EnqueueResult: Equatable, Sendable {
        /// 是否替换了同 key 的旧计划。
        public let replaced: Bool
        /// 因容量上限被淘汰的最旧 key（没有则为 nil）。
        public let evictedKey: String?
    }

    public let capacity: Int
    private var plans: [CompanionNotificationPlan]

    public init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
        self.plans = []
    }

    public var pendingCount: Int { plans.count }
    public var pendingKeys: [String] { plans.map(\.key) }

    public func plan(forKey key: String) -> CompanionNotificationPlan? {
        plans.first { $0.key == key }
    }

    @discardableResult
    public mutating func enqueue(_ plan: CompanionNotificationPlan) -> EnqueueResult {
        var replaced = false
        if let index = plans.firstIndex(where: { $0.key == plan.key }) {
            plans[index] = plan
            replaced = true
        } else {
            plans.append(plan)
        }
        var evictedKey: String?
        if plans.count > capacity {
            evictedKey = plans.removeFirst().key
        }
        return EnqueueResult(replaced: replaced, evictedKey: evictedKey)
    }

    @discardableResult
    public mutating func remove(key: String) -> Bool {
        guard let index = plans.firstIndex(where: { $0.key == key }) else { return false }
        plans.remove(at: index)
        return true
    }

    public mutating func removeAll() {
        plans.removeAll()
    }
}

// MARK: - 业务事件 → 通知请求（纯映射，M16a）

/// 真实业务事件（只收录 iOS 侧**确实存在**的数据源所产生的事件）。
///
/// 上游触发源（D8 取证）：
/// - `.callConnected/.callEnded` ← Android `LiveUpdateNotificationManager` 的 3 个真实调用点之一：
///   `CallViewModel.kt:146-154`（connect 成功且 `liveUpdatesEnabled` → showActiveLiveUpdate，
///   title=`"正在与${roleName}通话"`、subtitle=`"全双工语音连线中 · 支持返回画中画"`、categoryTag="call"）、
///   `CallViewModel.kt:293`（hangUp）/ `:306`（onCleared）→ cancelLiveUpdate。
/// - `.gatewayConnected/.gatewayDisconnected` ← M13a 已有的首页 `/status` 连接状态桥（保留原文案，仅下沉到包里）。
///
/// **不在本枚举里的上游事件**（iOS 无数据源，禁止伪造）：出行旅途（`TravelCompanionCoordinator.kt:758`，
/// iOS 无旅途状态机）、位置共享前台服务通知（`LocationShareService.kt:386`，iOS 无常驻前台服务，D7 降级）。
///
/// **M25 补一起看**：接通/离开触发点已核实（`WatchTogetherViewModel.kt:257-264` 投递、`:424` 撤销），
/// 由 `CompanionApp/Together/WatchTogetherModel.swift` 在房间连接成功 / `leave()` 时发出。
public enum CompanionNotificationEvent: Equatable, Sendable {
    /// 通话握手成功（房间 WS `ready` → 已接通）。
    case callConnected(companionName: String)
    /// 通话结束（本端挂断 / 对端挂断 / 恢复失败）。
    case callEnded
    /// 网关连接恢复。
    case gatewayConnected
    /// 网关连接中断。
    case gatewayDisconnected
    /// 一起看房间接通（M25）：上游 `WatchTogetherViewModel.kt:257-264`——`duckingController.connect`
    /// 成功后，若 `liveUpdatesEnabled`（`PrivacySettings.kt:279`，iOS 由 `NotificationModel.enabled` +
    /// `CompanionNotificationPolicy.decide(enabled:)` 闸门）则投递：title=`"和${roleName}一起看"`、
    /// subtitle=`mediaTitle.ifBlank { "同步观影进行中" }`、`progressPercent = null`、categoryTag="watch"。
    case watchStarted(companionName: String, mediaTitle: String)
    /// 一起看离开房间（M25）：上游 `WatchTogetherViewModel.kt:424` `cancelLiveUpdate(LIVE_UPDATE_WATCH_ID)`
    /// （`leaveWatch()` 首行，`:438 onCleared()` 复用同一路径；固定 id = 4202，见 `:441`）。
    case watchEnded
    /// 纪念日提醒（来自本机 SQLite `anniversaries` 真实数据：当天或次日提醒一次）。
    case anniversaryReminder(title: String, daysRemaining: Int)
    /// 伙伴主动问候/消息提醒（陪伴体验核心通知）。
    case companionGreeting(companionName: String, message: String)
    /// 「我会牵起你的手」互动回复提醒（仅当用户离开互动界面后收到响应）。
    case touchInteractionReply(companionName: String, bodyPart: String, reply: String)
    /// 伙伴/生态扩展实时推送事件（来自 `/events/ws` 的真实事件载荷）。
    case companionEvent(key: String, title: String, body: String, target: CompanionNotificationTarget?)
}

/// 事件的处理指令：投递一条通知，或撤销指定 key 的待投递通知。
public enum CompanionNotificationDirective: Equatable, Sendable {
    case deliver(CompanionNotificationContent, delaySeconds: TimeInterval)
    case cancel(keys: [String])
}

/// 纯事件映射：事件 → 通知内容/文案/深链目标/撤销 key。
///
/// 文案口径与 Android 对齐（逐字取自 `CallViewModel.kt:149-150`）；不读服务端下发字段——
/// Android 的通话通知文案也是本地固定拼接（`"正在与${roleName}通话"`），不是服务端通知端点。
public enum CompanionNotificationEventMapper {
    /// Android `LIVE_UPDATE_CALL_ID`（固定 id，`CallViewModel.kt:147` 投递、`:293` 撤销）。
    public static let callActiveKey = "call-active"
    public static let gatewayReconnectedKey = "gateway-reconnected"
    public static let gatewayDisconnectedKey = "gateway-disconnected"
    /// Android `LIVE_UPDATE_WATCH_ID`（固定 id 4202，`WatchTogetherViewModel.kt:441`；
    /// 投递 `:258`、撤销 `:424`）。
    public static let watchActiveKey = "watch-active"
    public static let anniversaryKeyPrefix = "anniversary-"
    /// 通知识别名缺省值（Android `roleName` 为空时不会走到这里；iOS `CallModel.companionName` 默认即此值）。
    public static let defaultCompanionName = "陪伴伙伴"

    public static func directive(for event: CompanionNotificationEvent) -> CompanionNotificationDirective {
        switch event {
        case .callConnected(let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let companion = trimmed.isEmpty ? defaultCompanionName : trimmed
            return .deliver(
                CompanionNotificationContent(
                    key: callActiveKey,
                    title: "正在与\(companion)通话",
                    body: "全双工语音连线中 · 支持返回画中画",
                    target: .call
                ),
                delaySeconds: 1
            )
        case .callEnded:
            return .cancel(keys: [callActiveKey])
        case .watchStarted(let companionName, let mediaTitle):
            let trimmedName = companionName.trimmingCharacters(in: .whitespacesAndNewlines)
            let companion = trimmedName.isEmpty ? defaultCompanionName : trimmedName
            let trimmedTitle = mediaTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return .deliver(
                CompanionNotificationContent(
                    key: watchActiveKey,
                    title: "和\(companion)一起看",
                    body: trimmedTitle.isEmpty ? "同步观影进行中" : trimmedTitle,
                    target: .watch
                ),
                delaySeconds: 1
            )
        case .watchEnded:
            return .cancel(keys: [watchActiveKey])
        case .gatewayConnected:
            return .deliver(
                CompanionNotificationContent(
                    key: gatewayReconnectedKey,
                    title: "已重新连接陪伴网关",
                    body: "首页状态已恢复。",
                    target: .home
                ),
                delaySeconds: 1
            )
        case .gatewayDisconnected:
            return .deliver(
                CompanionNotificationContent(
                    key: gatewayDisconnectedKey,
                    title: "陪伴网关连接中断",
                    body: "首页状态刷新失败；回到 App 可查看诊断与重试。",
                    target: .home
                ),
                delaySeconds: 1
            )
        case .anniversaryReminder(let title, let daysRemaining):
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = cleanTitle.isEmpty ? "纪念日" : cleanTitle
            let body = daysRemaining <= 0
                ? "今天就是「\(label)」，记得和伙伴一起庆祝。"
                : "距离「\(label)」还有 \(daysRemaining) 天。"
            return .deliver(
                CompanionNotificationContent(
                    key: anniversaryKeyPrefix + label,
                    title: "纪念日提醒",
                    body: body,
                    target: .home
                ),
                delaySeconds: 1
            )
        case .companionGreeting(let companionName, let message):
            let cleanName = companionName.trimmingCharacters(in: .whitespacesAndNewlines)
            let companion = cleanName.isEmpty ? defaultCompanionName : cleanName
            let cleanBody = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return .deliver(
                CompanionNotificationContent(
                    key: "companion-greeting",
                    title: companion,
                    body: cleanBody.isEmpty ? "想和你聊两句。" : String(cleanBody.prefix(120)),
                    target: .call
                ),
                delaySeconds: 1
            )
        case .touchInteractionReply(let companionName, let bodyPart, let reply):
            let cleanName = companionName.trimmingCharacters(in: .whitespacesAndNewlines)
            let companion = cleanName.isEmpty ? defaultCompanionName : cleanName
            let part = bodyPart.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = cleanReply.isEmpty
                ? (part.isEmpty ? "刚刚回应了你的互动。" : "回应了你轻触「\(part)」的动作。")
                : String(cleanReply.prefix(120))
            return .deliver(
                CompanionNotificationContent(
                    key: "touch-companion-reply",
                    title: companion,
                    body: body,
                    target: .call
                ),
                delaySeconds: 1
            )
        case .companionEvent(let key, let title, let body, let target):
            return .deliver(
                CompanionNotificationContent(
                    key: key,
                    title: title,
                    body: body,
                    target: target
                ),
                delaySeconds: 1
            )
        }
    }

    /// 网关连接/断开属于底层网络抖动，不应用于面向用户的系统通知（避免频繁打扰）。
    public static func isGatewayNoise(_ event: CompanionNotificationEvent) -> Bool {
        switch event {
        case .gatewayConnected, .gatewayDisconnected:
            return true
        default:
            return false
        }
    }

    /// 面向用户的陪伴体验通知指令：自动静默过滤网关上下线抖动，仅放行陪伴关键信息。
    public static func companionshipDirective(for event: CompanionNotificationEvent) -> CompanionNotificationDirective? {
        guard !isGatewayNoise(event) else { return nil }
        return directive(for: event)
    }

    /// 事件是否需要撤销已投递通知；返回空数组表示只投递不撤销。
    public static func cancelKeys(for event: CompanionNotificationEvent) -> [String] {
        if case .cancel(let keys) = directive(for: event) { return keys }
        return []
    }
}

/// 去重/节流（纯内存，不碰系统 API）。
///
/// 两条规则（对齐 Android 固定 id「同 key 覆盖」之上，补 iOS 的重复投递抑制）：
/// 1. **同 key 最小间隔**：同一 key 在 `minimumInterval` 内只投递一次（连通重连不会刷屏）；
/// 2. **同内容跨 key 去重**：`fingerprint`（标题+正文）在 `duplicateWindow` 内只投递一次。
///
/// `now` 由调用方传入（便于测试）；生产用 `Date().timeIntervalSince1970`——墙钟跳变只会更保守地抑制。
public struct CompanionNotificationThrottle: Equatable, Sendable {
    public struct Rule: Equatable, Sendable {
        public let minimumInterval: TimeInterval
        public init(minimumInterval: TimeInterval = 30) {
            self.minimumInterval = max(0, minimumInterval.isFinite ? minimumInterval : 30)
        }
    }

    public let defaultRule: Rule
    public let duplicateWindow: TimeInterval
    public let rules: [String: Rule]
    private var lastKeyTimes: [String: TimeInterval]
    private var lastFingerprint: String?
    private var lastFingerprintAt: TimeInterval

    /// 生产默认：同 key 30s；通话胶囊 60s（通话建立/重连各只提醒一次）；同内容 30s 去重。
    public static let standard = CompanionNotificationThrottle(
        defaultRule: Rule(minimumInterval: 30),
        duplicateWindow: 30,
        rules: [CompanionNotificationEventMapper.callActiveKey: Rule(minimumInterval: 60)]
    )

    public init(
        defaultRule: Rule = Rule(),
        duplicateWindow: TimeInterval = 30,
        rules: [String: Rule] = [:]
    ) {
        self.defaultRule = defaultRule
        self.duplicateWindow = max(0, duplicateWindow.isFinite ? duplicateWindow : 30)
        self.rules = rules
        self.lastKeyTimes = [:]
        self.lastFingerprint = nil
        self.lastFingerprintAt = 0
    }

    public func interval(forKey key: String) -> TimeInterval {
        (rules[key] ?? defaultRule).minimumInterval
    }

    /// 允许投递则记录本次并返回 true；被节流/去重则返回 false 且不改变状态。
    public mutating func admit(key: String, fingerprint: String, now: TimeInterval) -> Bool {
        if let last = lastKeyTimes[key], now - last < interval(forKey: key) { return false }
        if let last = lastFingerprint, last == fingerprint, now - lastFingerprintAt < duplicateWindow {
            return false
        }
        lastKeyTimes[key] = now
        lastFingerprint = fingerprint
        lastFingerprintAt = now
        return true
    }

    public mutating func reset() {
        lastKeyTimes.removeAll()
        lastFingerprint = nil
        lastFingerprintAt = 0
    }
}
