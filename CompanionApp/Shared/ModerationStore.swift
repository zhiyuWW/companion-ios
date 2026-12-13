import Foundation
import Observation
import CompanionKit

/// UGC 治理的本机装配点（App Store Guideline 1.2 四件套）：举报记录、本机屏蔽名单、条款同意状态。
///
/// 落盘：全部 UserDefaults（非敏感、非令牌，R7 不适用；Required Reason 已有 CA92.1 声明覆盖）。
/// 不发起任何网络请求、不新增权限；服务端没有举报/屏蔽端点。
/// 语义边界（不得改写）：**本机处理，未接入服务端审核**，任何界面不得声称「已上报/已提交给平台」。
@MainActor
@Observable
final class ModerationStore {
    /// 全局装配点（与 LocationShareController.shared 同口径：App 级单例，UI 只读）。
    static let shared = ModerationStore()

    private enum Keys {
        static let acceptedGuidelinesVersion = "companion.moderation.guidelines.version"
        static let blockedIdentifiers = "companion.moderation.blockedIdentifiers"
        static let reports = "companion.moderation.reports"
    }

    private let defaults: UserDefaults
    /// 本机屏蔽名单（不是服务端封禁）。
    private(set) var blockList: BlockList
    /// 本机举报记录（去重、容量 50）。
    private(set) var reportLog: ContentReportLog
    /// 已同意的社区准则版本；nil = 未同意。
    private(set) var acceptedGuidelinesVersion: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.blockList = BlockList(
            identifiers: Set(defaults.stringArray(forKey: Keys.blockedIdentifiers) ?? [])
        )
        self.acceptedGuidelinesVersion = defaults.string(forKey: Keys.acceptedGuidelinesVersion)
        self.reportLog = Self.loadReportLog(defaults: defaults)
    }

    // MARK: - 条款同意前置

    /// 是否已同意当前版本的社区准则（旧版本不算已同意，需重新同意）。
    var hasAcceptedGuidelines: Bool {
        CommunityGuidelines.isAccepted(storedVersion: acceptedGuidelinesVersion)
    }

    /// 记录同意（版本取 CommunityGuidelines.version）。
    func acceptGuidelines() {
        acceptedGuidelinesVersion = CommunityGuidelines.version
        defaults.set(CommunityGuidelines.version, forKey: Keys.acceptedGuidelinesVersion)
    }

    // MARK: - 本机屏蔽

    /// 屏蔽人数。
    var blockedCount: Int { blockList.count }

    /// 本机只有一个陪伴对象（配对网关）：屏蔽名单非空即视作该对象被屏蔽，
    /// 用于本地通知过滤点；不是服务端封禁。
    var isCompanionBlocked: Bool { !blockList.isEmpty }

    /// 该标识是否已被本机屏蔽。
    func isBlocked(name: String) -> Bool { blockList.isBlocked(name) }

    /// 加入本机屏蔽名单；返回是否真的新增（幂等）。
    @discardableResult
    func block(name: String) -> Bool {
        let inserted = blockList.block(name)
        if inserted { persistBlockList() }
        return inserted
    }

    /// 移出本机屏蔽名单；返回是否真的移除。
    @discardableResult
    func unblock(name: String) -> Bool {
        let removed = blockList.unblock(name)
        if removed { persistBlockList() }
        return removed
    }

    // MARK: - 本机举报

    /// 本机举报记录条数。
    var reportCount: Int { reportLog.count }

    /// 最近一条本机举报记录。
    var latestReport: ContentReport? { reportLog.latest }

    /// 追加一条本机举报记录（同指纹幂等）；只落本机，不提交任何服务端。
    @discardableResult
    func recordReport(_ report: ContentReport) -> ContentReportLog.AppendOutcome {
        let outcome = reportLog.append(report)
        if outcome == .appended { persistReportLog() }
        return outcome
    }

    // MARK: - 持久化

    private func persistBlockList() {
        defaults.set(blockList.sortedIdentifiers, forKey: Keys.blockedIdentifiers)
    }

    private func persistReportLog() {
        guard let data = try? JSONEncoder().encode(reportLog.reports) else { return }
        defaults.set(data, forKey: Keys.reports)
    }

    private static func loadReportLog(defaults: UserDefaults) -> ContentReportLog {
        guard
            let data = defaults.data(forKey: Keys.reports),
            let reports = try? JSONDecoder().decode([ContentReport].self, from: data)
        else {
            return ContentReportLog()
        }
        return ContentReportLog(reports: reports)
    }
}
