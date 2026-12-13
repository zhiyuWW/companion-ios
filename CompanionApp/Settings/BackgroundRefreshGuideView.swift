import SwiftUI
import UIKit
import CompanionKit

/// 后台刷新引导页（iOS 等效替代 Android 后台常驻引导）。
///
/// 如实说明 iOS 后台调度机制（BGAppRefreshTask + 可选后台定位），
/// 展示三项系统实时状态并提供一键跳系统设置与手动测试排程。
struct BackgroundRefreshGuideView: View {
    @State private var coordinator = BackgroundRefreshCoordinator.shared
    @State private var scheduleFeedback: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("iOS 不允许第三方 App 像 Android 那样常驻前台保活，但提供合规的「后台 App 刷新（BGAppRefreshTask）」。")
                        .font(.footnote)
                    Text("开启后，系统会按你的使用节奏在后台静默唤醒，自动同步状态、排空离线队列、按节流上报健康快照并更新桌面小组件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Text("iOS 后台刷新机制")
            }

            Section("本机检查清单") {
                ForEach(coordinator.checklistItems) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: item.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(item.passed ? .green : .orange)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                            Text(item.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(item.actionHint)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }

            Section("最近一次后台刷新") {
                LabeledContent("上次触发") {
                    if let last = coordinator.lastRunAt {
                        Text(last, style: .relative)
                    } else {
                        Text("尚未触发")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("结果", value: coordinator.lastResultSummary)
            }

            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("前往系统设置检查权限", systemImage: "gear")
                }

                Button {
                    let ok = coordinator.scheduleNextRefresh()
                    scheduleFeedback = ok
                        ? "已向系统提交下一次后台刷新任务（最早约 30 分钟后由 iOS 调度）。"
                        : "当前环境暂无法提交后台任务（请确认已开启系统「后台 App 刷新」且未在模拟器中受限）。"
                } label: {
                    Label("立即向系统排程一次后台刷新", systemImage: "arrow.clockwise.circle")
                }

                if let scheduleFeedback {
                    Text(scheduleFeedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("后台刷新引导")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { coordinator.refreshSystemChecklist() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { coordinator.refreshSystemChecklist() }
        }
    }
}