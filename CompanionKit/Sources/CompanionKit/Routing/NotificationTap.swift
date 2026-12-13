import Foundation

/// 通知点击路由的纯逻辑（M43；M50 补 call/watch 的可执行动作）。
///
/// 背景：通知发出侧从 M13a 起就把 `CompanionNotificationTarget.userInfoKey` 写进 `userInfo`
/// （唯一写入点 `CompanionApp/System/NotificationCenterAdapter.swift:55`），此前只解析目标、不做动作
/// （上游 Android 的 `live_update_tag` 同样只写不读）。本类型负责把 `userInfo` 解析成
/// 可路由的目标 + 点按动作——不伪造跳转，也不抛弃通知。
///
/// **payload 真实形状（2026-12-10 只读核对，全仓唯一写入点）**：`userInfo` 只有
/// `companion.notification.target` 一个键（5 个枚举值），**没有** room_id / room_url / 会话 id /
/// 对方昵称等任何房间标识。因此：
/// - target 能确定**房间类型**（call / watch）→ 足以复用首页既有入口的新建房间主链
///   （`CallModel.start` / `WatchTogetherModel.start` 的 `POST /room/create`）；
/// - 但不足以回到**原房间** → 语义只能是「发起新房间」，任何文案不得写成「重连 / 回到原通话」。
public enum CompanionNotificationTap {
    /// 解析结果。
    public struct Outcome: Equatable, Sendable {
        /// 识别出的目标；未识别为 nil。
        public let target: CompanionNotificationTarget?
        /// userInfo 里的原始字符串（用于诊断/测试断言，未识别时原样保留）。
        public let rawTarget: String?
        /// 未识别时的中文提示（可识别时为 nil）；App 层用它留在首页并给出说明。
        public let notice: String?

        public init(target: CompanionNotificationTarget?, rawTarget: String?, notice: String?) {
            self.target = target
            self.rawTarget = rawTarget
            self.notice = notice
        }

        public var isRecognized: Bool { target != nil }
    }

    /// 点按后 App 应执行的动作（纯值；判定见 `action(for:isPaired:)`）。
    public enum Action: Equatable, Sendable {
        /// 回首页（home 目标）。
        case openHome
        /// 回首页并打开游戏大厅（games 目标，复用既有 `AppRouter.openGameLobby`）。
        case openGameLobby
        /// 回首页并复用既有房间入口自动发起对应类型房间（仅 call / watch）。
        case startRoom(CompanionNotificationTarget)
        /// 回首页 + 可执行中文说明（未配对 / 旅途未落地 / 未识别目标）。
        case showNotice(String)

        /// 需要发起的房间类型；非 `startRoom` 为 nil（App 层据此设置待处理入口）。
        public var roomTarget: CompanionNotificationTarget? {
            guard case .startRoom(let target) = self else { return nil }
            return target
        }

        /// 需要展示的中文说明；非 `showNotice` 为 nil。
        public var notice: String? {
            guard case .showNotice(let text) = self else { return nil }
            return text
        }
    }

    /// 从通知 `userInfo` 解析目标。空值 / 非字符串 / 未知枚举值都不崩溃，只返回中文提示。
    public static func parse(userInfo: [AnyHashable: Any]) -> Outcome {
        parse(rawTarget: userInfo[CompanionNotificationTarget.userInfoKey] as? String)
    }

    /// 从原始 target 字符串解析（大小写与首尾空白容错）。
    public static func parse(rawTarget raw: String?) -> Outcome {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else {
            return Outcome(
                target: nil,
                rawTarget: raw,
                notice: "通知没有可识别的跳转目标，已留在首页。")
        }
        guard let target = CompanionNotificationTarget(rawValue: trimmed.lowercased()) else {
            return Outcome(
                target: nil,
                rawTarget: raw,
                notice: "未识别的通知目标「" + trimmed + "」，已留在首页。")
        }
        return Outcome(target: target, rawTarget: raw, notice: nil)
    }

    /// 点按动作判定（App 层只做路由，不复制房间发起逻辑）。
    ///
    /// 规则（按顺序）：
    /// 1. 未识别目标 → `.showNotice`（保留 parse 的原有中文提示，不崩溃）；
    /// 2. home → `.openHome`；games → `.openGameLobby`（既有行为）；
    /// 3. call / watch + 已配对 → `.startRoom`：复用首页同一房间入口（同一 `CallView` / `WatchTogetherView`
    ///    与其 `.task` 里的建房主链），不写第二套建房代码；
    /// 4. call / watch + 未配对 → `.showNotice`：没令牌必然建房失败，不弹错误页，给可执行指引；
    /// 5. travel → `.showNotice`：iOS 无旅途状态机/页面，如实说明缺什么，不假装打开。
    public static func action(for outcome: Outcome, isPaired: Bool) -> Action {
        guard let target = outcome.target else {
            return .showNotice(outcome.notice ?? "通知没有可识别的跳转目标，已留在首页。")
        }
        switch target {
        case .home:
            return .openHome
        case .games:
            return .openGameLobby
        case .call, .watch:
            guard isPaired else {
                return .showNotice(unpairedLaunchNotice(for: target))
            }
            return .startRoom(target)
        case .travel:
            return .showNotice(travelUnavailableNotice)
        }
    }

    /// 未配对时点按 call/watch 的可执行指引：给出真实入口名，不留死句。
    public static func unpairedLaunchNotice(for target: CompanionNotificationTarget) -> String {
        switch target {
        case .call:
            return "本机尚未配对，完成配对后可点首页「语音通话」卡片发起通话。"
        case .watch:
            return "本机尚未配对，完成配对后可点首页「一起看」卡片发起一起看。"
        case .home, .games, .travel:
            return "本机尚未配对，完成配对后才能进入该页面。"
        }
    }

    /// 旅途目标的说明：缺的是 iOS 侧旅途状态机与页面（协议/端点未按本机能力新增）。
    public static let travelUnavailableNotice =
        "旅途功能在 iOS 端尚未落地（缺少旅途状态机与页面），已回到首页。"
}
