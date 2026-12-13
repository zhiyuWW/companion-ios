import SwiftUI
import CompanionKit

/// 关于页（M13-⑤）：版本/build 取自 Bundle、更新检查（源显式未配置）、上游署名与许可、本地通知分区。
///
/// 上游：Android `feature/settings/AboutScreen.kt`（`:108 formatVersionBadge` / `:144 checkForUpdates` /
/// `:168` 组合根）；更新检查走 GitHub Releases API（`core/network/AppUpdateChecker.kt:35-37`），
/// 不是陪伴网关端点。降级：只查版本 + 跳发布页，应用内下载安装不做（审核禁止）。
struct AboutView: View {
    let notificationModel: NotificationModel

    @Environment(\.dismiss) private var dismiss
    @State private var updateMessage: String?
    /// UGC 治理（Guideline 1.2）：本机举报记录 / 屏蔽名单 / 条款同意状态。
    @State private var moderation = ModerationStore.shared

    /// 本仓库尚未发布（零 commit、无远端）：更新源显式未配置，不指向 Android 的 APK 仓库。
    private let updateSource: AppUpdateSource = .unconfigured

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                versionCard
                updateCard
                governanceCard
                notificationCard
                attributionCard
                privacyCard
            }
            .padding(20)
        }
        .navigationTitle("关于陪伴空间")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }

    // MARK: - 取自 Bundle 的版本

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    private var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("陪伴空间")
                .font(.title2.weight(.semibold))
            Text("原生 iOS 陪伴客户端，安全连接你的个人陪伴空间。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    private var versionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("版本", systemImage: "info.circle")
                .font(.headline)
            Text("v\(currentVersion)（Build \(currentBuild)）")
                .font(.callout)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    private var updateCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
            Text("更新源未配置（待发布后填写）")
                .font(.footnote)
                .foregroundStyle(.orange)
            Text("机制已就绪：GitHub Releases 响应解码（tag_name/html_url/prerelease/draft）+ 语义化版本比较 + 远端更新判定；本仓库尚未发布，因此不会发起任何网络请求。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("检查更新") {
                let result = AppUpdateChecker.evaluate(
                    currentVersion: currentVersion,
                    releases: [],
                    source: updateSource
                )
                switch result {
                case .notConfigured:
                    updateMessage = "更新源未配置（待发布后填写）：未发起网络请求。"
                case .invalidCurrentVersion:
                    updateMessage = "无法解析当前版本号：\(currentVersion)"
                case .upToDate(let current):
                    updateMessage = "当前已是最新版本（v\(current)）"
                case .updateAvailable(let current, let latest, _, let url):
                    updateMessage = "发现新版本 v\(latest)（当前 v\(current)）：\(url)"
                }
            }
            .buttonStyle(.bordered)
            if let updateMessage {
                Text(updateMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    private var notificationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("通知", systemImage: "bell")
                .font(.headline)
            NotificationSettingsView(model: notificationModel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    private var attributionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("开源与许可", systemImage: "doc.text")
                .font(.headline)
            attributionRow(
                title: "Android 客户端",
                detail: "上游 companion_android，MIT License。"
            )
            attributionRow(
                title: "服务端插件",
                detail: "AGPL-3.0-only；本仓库只读参考、不分发服务端代码（vendor/ 不进版本库）。"
            )
            attributionRow(
                title: "第三方依赖",
                detail: "零：CompanionKit 只使用系统框架（Foundation/Compression/GRDB/CryptoKit 均为系统或未引入），因此没有第三方许可清单。"
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    private var privacyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("隐私", systemImage: "lock.shield")
                .font(.headline)
            Text("不收集账号与使用数据；配对令牌只存本机 Keychain（AfterFirstUnlockThisDeviceOnly），不写日志、不进 iCloud。通知全部为本地投递，不经服务端推送。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    /// UGC 治理声明（Guideline 1.2）：如实写内容来源、举报/屏蔽如何生效、本机处理边界。
    /// 服务端没有举报/屏蔽端点 —— 不得出现「已上报/已提交给平台」。
    private var governanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("内容治理（UGC）", systemImage: "shield.lefthalf.filled")
                .font(.headline)
            Text("本 App 的陪伴内容由模型生成，可能出错、过时或与事实不符；重要信息请自行核实。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("举报：入口在会话/通话界面与地图子面板，记录只保存在本机。屏蔽：在通话界面选择「屏蔽该用户」后，本机不再显示其字幕与本地通知（列表非空期间同样抑制其本地通知）。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("\(CommunityGuidelines.acknowledgement)：服务端没有举报/屏蔽端点，记录不会提交给平台或人工审核，屏蔽也不是封禁账号。")
                .font(.footnote)
                .foregroundStyle(.orange)
            HStack(spacing: 16) {
                Text("本机举报记录 \(moderation.reportCount) 条")
                Text("本机屏蔽 \(moderation.blockedCount) 人")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if moderation.hasAcceptedGuidelines {
                Text("已同意《\(CommunityGuidelines.title)》（版本 \(moderation.acceptedGuidelinesVersion ?? CommunityGuidelines.version)）")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text("尚未同意《\(CommunityGuidelines.title)》；配对前会要求同意后才进入主流程。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SystemCard())
    }

    private func attributionRow(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 系统页卡片外观（与首页 HomeCard 同口径：圆角 22 + 二级背景）。
private struct SystemCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}
