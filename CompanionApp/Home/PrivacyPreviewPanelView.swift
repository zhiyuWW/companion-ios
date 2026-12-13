import SwiftUI
import CompanionKit

/// 首页快捷入口「位置隐私透明预览面板」（M49）。
///
/// 上游：Android feature/map/PrivacyPreviewPanel.kt（873 行）—— 一屏看清「共享开关 / 模式 /
/// 定位权限 / 最近定位 / 谁能看到什么」。上游面板里的「1 小时限时隐身」本机没有（LocationShareController
/// 只有共享开关与三档采样），产物里如实写明缺这一项，不用文案暗示可用。
/// iOS 口径（诚实降级，ADR-0004 §4 第 6 条）：
/// - 数据源只有本机：既有 M17 位置共享运行态（LocationShareController，App 级单例，不新建状态源）、
///   系统定位权限三态、Info.plist UIBackgroundModes 后台定位声明；
/// - 字段投影是纯逻辑，放在 CompanionKit/Home/PrivacyPreviewPanel.swift（R4，可单测）；
/// - 拿不到的「谁正在查看 / 查看历史」如实写「未接入」并注明缺哪个服务端字段，不编造；
/// - 不联网、不读 /map/api/state 的隐私字段（那份只读数据在地图隐私子面板展示）。
struct PrivacyPreviewPanelView: View {
    /// /status.paired：决定「谁能看到」（未配对时位置不上传）。
    let isPaired: Bool
    let onDismiss: () -> Void

    /// 复用既有位置共享控制器单例：开关/模式/权限/最近定位都从它读，不另存一份状态。
    @State private var controller = LocationShareController.shared

    private var input: PrivacyPreviewInput {
        PrivacyPreviewInput(
            isPaired: isPaired,
            sharingEnabled: controller.wantsSharing,
            mode: controller.mode,
            authorization: controller.authorization,
            backgroundAvailable: controller.backgroundAvailable,
            lastFix: controller.lastFix,
            lastUploadAt: controller.lastUploadAt,
            uploadCount: controller.uploadCount,
            stopReason: controller.stopReason,
            now: Date()
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headlineCard
                    sharingCard
                    rowsCard
                    visibilityCard
                    actionsCard
                    footer
                }
                .padding(18)
            }
            .navigationTitle("位置隐私")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", action: onDismiss)
                }
            }
            .onAppear {
                // 进入面板时刷新一次权限与持久化开关（与位置共享页同一入口，只读刷新）。
                controller.refresh()
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - 顶部结论

    private var headlineCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: controller.wantsSharing ? "location.fill" : "location.slash")
                    .foregroundStyle(controller.wantsSharing ? Color.green : Color.secondary)
                Text(PrivacyPreviewPanel.headline(input))
                    .font(.subheadline.weight(.semibold))
            }
            Text("本面板只读本机状态，不联网。数据源：位置共享运行态 + 系统定位权限 + Info.plist 后台模式声明。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let error = controller.lastErrorText {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - 共享开关（复用既有控制器，不新建状态源）

    private var sharingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { controller.wantsSharing },
                set: { controller.setSharing($0) }
            )) {
                Text("共享我的位置").font(.subheadline.weight(.semibold))
            }
            .accessibilityIdentifier("privacy-panel-sharing-toggle")
            Text(controller.mode.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let status = controller.lastStatusText {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - 本机可读字段（Kit 投影，顺序与上游面板一致）

    private var rowsCard: some View {
        let rows = PrivacyPreviewPanel.rows(input)
        return VStack(alignment: .leading, spacing: 10) {
            Text("本机实际状态").font(.subheadline.weight(.semibold))
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        if row.state == .notAvailable {
                            Text("未接入")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.orange.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(row.value)
                        .font(.footnote)
                        .foregroundStyle(row.state == .notAvailable ? Color.secondary : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if row.id != rows.last?.id {
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - 谁能看到什么（如实说明）

    private var visibilityCard: some View {
        let notes = PrivacyPreviewPanel.visibilityNotes(input)
        return VStack(alignment: .leading, spacing: 8) {
            Label("谁能看到什么", systemImage: "eye")
                .font(.subheadline.weight(.semibold))
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                HStack(alignment: .top, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - 去完整位置共享页（共享开关/三档采样/清空云端位置在那一页，不在这里重复造开关）

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                LocationSettingsView()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("打开完整位置共享设置").font(.subheadline.weight(.medium))
                        Text("三档采样 / 清空云端位置（隐藏行踪）/ 后台说明")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("privacy-panel-open-location-settings")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var footer: some View {
        Text("数据全部来自本机：位置共享运行态（M17）+ 系统定位权限 + Info.plist 后台模式声明。面板不联网，也不展示服务端保留的轨迹内容（那部分在地图隐私子面板只读展示）。")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
