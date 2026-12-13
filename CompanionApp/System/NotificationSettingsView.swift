import SwiftUI
import UserNotifications
import CompanionKit

/// 本地通知设置分区（M13-②）。
///
/// 上游：Android 设置页通知项 + `feature/settings/LocalNotificationLabSheet.kt`（454 行本地通知调试页）。
/// 拒绝态提供「前往系统设置」出口；不接入任何 Android 侧 Live Update 提升形态。
struct NotificationSettingsView: View {
    @Bindable var model: NotificationModel
    @State private var showingOnboarding = false
    @State private var showingLab = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $model.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地通知")
                        .font(.subheadline.weight(.semibold))
                    Text("仅推送陪伴体验中的关键提醒，不推送网关上下线打扰通知")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings-notifications-toggle")

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: permissionIcon)
                    .foregroundStyle(permissionColor)
                Text(permissionText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if model.permission == .notDetermined {
                    Button("申请通知权限") {
                        Task { await model.requestAuthorization() }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("settings-notifications-request")
                }
                if model.permission == .denied {
                    Button("前往系统设置") {
                        model.openSystemSettings()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("通知权限引导") {
                    showingOnboarding = true
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("settings-notifications-onboarding")
                Button("发送测试通知") {
                    Task { await model.scheduleSelfTest() }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("settings-notifications-selftest")
                Button("本地通知实验室") {
                    showingLab = true
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("settings-notifications-lab")
            }
            .font(.callout)

            if let message = model.lastMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("通知仅传递陪伴体验中的关键信息：① 语音通话与一起看进行中提醒；② 重要纪念日倒数提醒；③ 伙伴问候与 CEP 生态互动回复。网关重连/网络抖动仅在界面内柔和提示，不再弹出打扰通知。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .task { await model.refreshPermission() }
        .sheet(isPresented: $showingOnboarding) {
            NotificationOnboardingSheet(permission: model.permission) { model.openSystemSettings() }
        }
        .sheet(isPresented: $showingLab) {
            LocalNotificationLabSheet()
        }
    }

    private var permissionIcon: String {
        switch model.permission {
        case .notDetermined: return "questionmark.circle"
        case .denied: return "xmark.octagon"
        case .authorized: return "checkmark.circle.fill"
        case .provisional: return "bell.badge"
        }
    }

    private var permissionColor: Color {
        switch model.permission {
        case .notDetermined: return .secondary
        case .denied: return .orange
        case .authorized: return .green
        case .provisional: return .blue
        }
    }

    private var permissionText: String {
        switch model.permission {
        case .notDetermined: return "通知权限尚未申请"
        case .denied: return "通知权限被拒绝（可前往系统设置开启）"
        case .authorized: return "通知权限已授予"
        case .provisional: return "通知权限为静默投递（provisional）"
        }
    }
}

// MARK: - M28 A11 通知权限引导 + A12 本地通知实验室
// 上游：NotificationAccessOnboardingSheet.kt:92 / SettingsScreen.kt:2124；LocalNotificationLabSheet.kt:73 / SettingsScreen.kt:2134。
// iOS 平台差异见 CompanionKit 同名纯逻辑文件头注释（无通知监听、无受限设置；本地通知，不造 Live Activity）。

private extension NotificationOnboardingPermission {
    init(_ permission: CompanionNotificationPermission) {
        switch permission {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .authorized: self = .authorized
        case .provisional: self = .provisional
        }
    }
}

struct NotificationOnboardingSheet: View {
    let permission: CompanionNotificationPermission
    let onOpenSettings: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                let state = NotificationOnboardingState(permission: NotificationOnboardingPermission(permission))
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(NotificationOnboardingState.headerTitle).font(.headline)
                            Text(NotificationOnboardingState.headerSubtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(NotificationOnboardingState.closeTitle) { dismiss() }.font(.caption)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: state.isReady ? "checkmark.circle.fill" : "bell.badge")
                            .foregroundStyle(state.isReady ? Color.green : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.statusTitle).font(.subheadline.weight(.semibold))
                            Text(state.statusDetail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    ForEach(state.steps) { step in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(step.title).font(.subheadline.weight(.semibold))
                            Text(step.detail).font(.caption).foregroundStyle(.secondary)
                            Button(step.actionLabel) {
                                if step.id == "done" { dismiss() } else { onOpenSettings() }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .padding(20)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}

struct LocalNotificationLabSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var buffer = NotificationLabBuffer()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(NotificationLabCopy.headerTitle).font(.headline)
                    Text(NotificationLabCopy.subtitle(count: buffer.entries.count)).font(.caption).foregroundStyle(.secondary)
                    Text(NotificationLabCopy.simulatorTitle).font(.subheadline.weight(.semibold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(NotificationLabCatalog.samples) { sample in
                                Button(sample.chipLabel) { send(sample) }.buttonStyle(.bordered).font(.caption)
                            }
                        }
                    }
                    if buffer.entries.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(NotificationLabCopy.emptyTitle).font(.subheadline.weight(.semibold))
                            Text("保持本窗口打开时，点击上方模拟卡片会立即投递一条普通本地通知，并在此显示结构与长度。").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        ForEach(buffer.entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(entry.chipLabel)（离线模拟）").font(.subheadline.weight(.semibold))
                                Text("\(entry.sampleID) · \(entry.capturedAt.formatted(date: .omitted, time: .standard))").font(.caption2).foregroundStyle(.secondary)
                                Text("titleLen=\(entry.title.count), bodyLen=\(entry.bodyLength)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    HStack(spacing: 10) {
                        Button(NotificationLabCopy.copyReportButton) {
                            UIPasteboard.general.string = buffer.schemaOnlyReport()
                            copied = true
                        }
                        .buttonStyle(.borderedProminent).font(.caption)
                        Button(NotificationLabCopy.clearButton) { buffer.clear(); copied = false }.buttonStyle(.bordered).font(.caption)
                    }
                    if copied { Text(NotificationLabCopy.copiedNotice).font(.caption).foregroundStyle(.green) }
                }
                .padding(20)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(NotificationLabCopy.closeTitle) { buffer.clear(); dismiss() }.font(.caption)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { buffer.clear() }
    }

    /// 普通 UNUserNotificationCenter 本地通知（D7：不造 Live Activity）。
    private func send(_ sample: NotificationLabSample) {
        let content = UNMutableNotificationContent()
        content.title = sample.title
        content.body = sample.body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(sample.delaySeconds, 1), repeats: false)
        let request = UNNotificationRequest(identifier: "lab-\(sample.id)-\(UUID().uuidString)", content: content, trigger: trigger)
        Task {
            try? await UNUserNotificationCenter.current().add(request)
            buffer.record(sample: sample)
        }
    }
}
