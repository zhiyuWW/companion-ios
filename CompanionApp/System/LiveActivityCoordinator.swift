import ActivityKit
import Foundation
import os
import CompanionKit

/// iOS 独有能力：灵动岛与锁屏实时活动协调器（ActivityKit，零额外权限弹窗、本地驱动）。
///
/// 职责：
/// - 进入「与你」时自动启动实时活动，随语音/一起看/CUA 电脑操作实时刷新灵动岛；
/// - 点亮首页「此刻状态」时展示倒计时实时活动（若正在「与你」中则优先展示「与你」）；
/// - 离开房间或取消状态时立刻 `end(dismissalPolicy: .immediate)` 清理，绝不残留僵尸卡片。
@MainActor
final class LiveActivityCoordinator {
    static let shared = LiveActivityCoordinator()
    private let log = Logger(subsystem: "com.companion.space", category: "LiveActivity")

    private var withYouSnapshot: CompanionLiveActivitySnapshot?
    private var presenceSnapshot: CompanionLiveActivitySnapshot?
    private var lastApplied: CompanionLiveActivitySnapshot?

    private init() {}

    func updateWithYou(_ snapshot: CompanionLiveActivitySnapshot?) {
        withYouSnapshot = snapshot
        Task { await reconcile() }
    }

    func updateUserPresence(_ snapshot: CompanionLiveActivitySnapshot?) {
        presenceSnapshot = snapshot
        Task { await reconcile() }
    }

    func endAll() {
        withYouSnapshot = nil
        presenceSnapshot = nil
        lastApplied = nil
        Task { await endAllActivities() }
    }

    private func reconcile() async {
        guard #available(iOS 16.2, *) else { return }
        let target = withYouSnapshot ?? presenceSnapshot
        guard let target else {
            lastApplied = nil
            await endAllActivities()
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if lastApplied == target, !Activity<CompanionLiveActivityAttributes>.activities.isEmpty {
            return
        }
        lastApplied = target
        let state = CompanionLiveActivityAttributes.ContentState(from: target)
        let content = ActivityContent(state: state, staleDate: target.endsAt)

        let existing = Activity<CompanionLiveActivityAttributes>.activities
        if let first = existing.first {
            // 清理多余重复实例，确保系统中始终只有 1 条干净的实时活动
            for extra in existing.dropFirst() {
                await extra.end(nil, dismissalPolicy: .immediate)
            }
            await first.update(content)
            return
        }

        let attrs = CompanionLiveActivityAttributes(companionName: target.companionName)
        do {
            _ = try Activity<CompanionLiveActivityAttributes>.request(
                attributes: attrs,
                content: content,
                pushType: nil
            )
        } catch {
            log.debug("live activity start skipped: \(String(describing: error), privacy: .public)")
        }
    }

    @available(iOS 16.2, *)
    private func endAllActivities() async {
        for activity in Activity<CompanionLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
