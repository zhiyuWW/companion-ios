import SwiftUI
import UIKit
import CompanionKit

/// M17 位置共享页（入口在设置页 APPEARANCE 分区）。
///
/// D7 口径：1:1 复刻 Android 的前台共享行为；后台按 iOS 能力如实降级（见页内「后台说明」）。
/// 决策逻辑全部在 CompanionKit（LocationSharePolicy.swift，纯逻辑 + 单测），本页只做绑定与展示。
/// 上游：LocationShareService.kt（前台服务开关/停止条件/常驻通知文案）、
/// AdaptiveLocationEngine.kt:353-370（三档采样）、vendor mobile_gateway.py:2160-2221（POST /location）。
struct LocationSettingsView: View {
    @State private var controller = LocationShareController.shared
    @State private var showRevokeConfirmation = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                permissionCard
                sharingCard
                statusCard
                revokeCard
                backgroundCard
                if let error = controller.lastErrorText {
                    errorCard(error)
                }
                upstreamCard
            }
            .padding(18)
        }
        .navigationTitle("位置共享")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { controller.refresh() }
        .onChange(of: scenePhase) { _, phase in
            controller.handleScenePhase(phase)
        }
    }

    // MARK: - 权限三态（未决 / 拒绝 / 已授权）

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("权限状态：\(statusTitle)").font(.subheadline.weight(.semibold))
            Text(controller.authorization.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(CompanionLocationAuthorization.usageScopeNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if controller.authorization.needsSettingsRedirect {
                Button("去系统设置开启定位") { openSettings() }
                    .font(.caption.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 开关

    private var sharingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { controller.wantsSharing },
                set: { controller.setSharing($0) }
            )) {
                Text("共享我的位置").font(.subheadline.weight(.semibold))
            }
            Text(controller.mode.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let reason = controller.stopReason {
                Text(reason.message)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 运行状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("共享状态").font(.caption).foregroundStyle(.secondary)
            row("采样档位", controller.powerMode.statusText)
            row("运行模式", modeTitle)
            row("已上报次数", "\(controller.uploadCount) 次")
            if let uploadedAt = controller.lastUploadAt {
                row("最近上报", uploadedAt.formatted(date: .omitted, time: .standard))
            }
            if let fix = controller.lastFix {
                Text(String(format: "%.5f, %.5f", fix.latitude, fix.longitude))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("水平精度 \(Int(fix.horizontalAccuracy.rounded())) 米")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let status = controller.lastStatusText {
                Text(status).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 清空云端位置（破坏性动作，二次确认）

    /// 只做「撤销云端位置」这一个动作的入口，不新造页面：复用既有位置共享页与既有停止路径。
    /// 文案纪律：本机停止 != 云端已清空；结果卡的云端结论来自服务端回执（Kit LocationRevokePolicy）。
    private var revokeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("清空云端位置").font(.subheadline.weight(.semibold))
            Text("从服务端删除已保存的位置轨迹，并同时停止本机继续上报。本机停止 != 云端已清空：是否真的清空以服务端回执为准。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                showRevokeConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    if controller.isRevokingCloudLocation {
                        ProgressView().controlSize(.small)
                    }
                    Text("清空云端位置（隐藏行踪）")
                        .font(.callout.weight(.semibold))
                }
            }
            .disabled(controller.isRevokingCloudLocation)
            .accessibilityHint("先二次确认，再请求服务端清空位置并停止本机上报")
            if let result = controller.lastRevokeResult {
                Text(result.message)
                    .font(.caption)
                    .foregroundStyle(revokeColor(result.kind))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .confirmationDialog("确认清空云端位置？", isPresented: $showRevokeConfirmation, titleVisibility: .visible) {
            Button("清空并停止上报", role: .destructive) {
                Task { await controller.revokeCloudLocation() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从服务端删除已保存的位置，并停止本机的位置共享与上报。此操作不可撤销；已发出、仍在途的单帧上报可能晚于本次请求到达服务端。")
        }
    }

    private func revokeColor(_ kind: LocationShareController.LocationRevokeResult.Kind) -> Color {
        switch kind {
        case .cleared: return .green
        case .notCleared: return .orange
        case .failed: return .red
        }
    }

    // MARK: - 后台说明（降级口径）

    private var backgroundCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("后台说明").font(.caption).foregroundStyle(.secondary)
            if controller.backgroundAvailable {
                Text("已声明后台定位能力：切到后台会继续共享，系统顶部显示蓝色定位指示条；回到前台自动恢复，开关关闭即停止。")
            } else {
                Text("后台使用「200 米动态离境围栏 + 显著位置变化 + 停留事件 + 零 GPS 轻量心跳」，静止零耗电、出门秒唤醒。")
            }
            Text("停止条件：关闭开关 / 退到后台（未声明后台能力时）/ 退出配对（会话结束）/ 定位权限被关闭。")
            Text("不做：Doze 心跳、开机自启、地理位置围栏与运动唤醒（iOS 无等价 API，docs/02 §1.7 已定删除）。")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func errorCard(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var upstreamCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("上游对照").font(.caption).foregroundStyle(.secondary)
            Text("采样 15s/10m · 60s/35m · 600s/150m（AdaptiveLocationEngine.kt:353-370）；上传闸门 首帧/位移≥35m 且冷却≥15s/间隔≥120s/档位变化（MotionGeofenceEngine.kt:487-493）；重复帧去抖 2s/2m/精度改善≥5m（LocationShareService.kt:442-483）；上报 POST /location（mobile_gateway.py:2160-2221）。")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption.weight(.medium))
        }
    }

    private var statusTitle: String {
        switch controller.authorization {
        case .notDetermined: return "未请求"
        case .denied: return "已拒绝"
        case .restricted: return "受限"
        case .authorizedWhenInUse: return "使用期间"
        case .authorizedAlways: return "始终"
        case .unknown: return "未知"
        }
    }

    private var modeTitle: String {
        switch controller.mode {
        case .off: return "已停止"
        case .foreground: return "前台共享"
        case .backgroundLimited: return "前台 + 有限后台"
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
