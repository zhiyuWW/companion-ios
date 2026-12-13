import SwiftUI
import UIKit
import AVFoundation
import CompanionKit

/// 首页系统上下文信号读取（App 层胶水，M27/A7）。
///
/// 只读两类 iOS 真实可读信号：电量（UIDevice）与音频路由（AVAudioSession）。
/// Wi-Fi 锚点（缺 Access WiFi Information entitlement + 定位授权）、勿扰/专注状态、系统闹钟
/// 在 iOS 无公开读取 API，恒为空 —— 由 CompanionKit 的 SystemContextSnapshot 如实表达，不伪造。
@MainActor
enum HomeSystemSignals {
    static func snapshot() -> SystemContextSnapshot {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let level = device.batteryLevel
        let percent = level >= 0 ? Int((level * 100).rounded()) : nil
        let charging = device.batteryState == .charging || device.batteryState == .full
        let lowBattery = (percent ?? 100) <= 20 && !charging

        var audioRoute: String?
        var deviceName: String?
        if let output = AVAudioSession.sharedInstance().currentRoute.outputs.first {
            switch output.portType {
            case .carAudio:
                audioRoute = "car_audio"
                deviceName = output.portName
            case .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
                audioRoute = "headphones"
                deviceName = output.portName
            default:
                break
            }
        }

        return SystemContextSnapshot(
            wifiAnchor: nil,
            audioRoute: audioRoute,
            audioDeviceName: deviceName,
            drivingQuietShield: false,
            dndActive: false,
            nextAlarmHourBucket: nil,
            nextAlarmIsEarlyRise: false,
            batteryPercent: percent,
            lowBatteryAlert: lowBattery
        )
    }
}

/// 临场脉冲药丸（A8，上游 PresencePulsePill.kt:172-260 / HomeScreen.kt:903-913）。
///
/// 呼吸节奏取 CompanionKit 的 PresencePulseMotion（2200ms，1.0→1.6 往复）；
/// 文案由纯逻辑 AnniversaryCountdownMath 合成，本视图只做布局与动画。
struct PresencePulsePillView: View {
    let label: String
    let isOnline: Bool
    let isToday: Bool
    let action: () -> Void

    @State private var breathing = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    if isOnline {
                        Circle()
                            .stroke(dotColor.opacity(0.35), lineWidth: 1.5)
                            .frame(width: 14, height: 14)
                            .scaleEffect(breathing
                                ? PresencePulseMotion.haloTargetScale
                                : PresencePulseMotion.haloInitialScale)
                    }
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                }
                .frame(width: 22, height: 22)
                Text(label)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                (isToday ? Color.orange.opacity(0.18) : Color(.secondarySystemBackground)),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home-presence-pulse")
        .onAppear {
            guard isOnline else { return }
            withAnimation(
                .easeInOut(duration: Double(PresencePulseMotion.breathDurationMilliseconds) / 1000)
                    .repeatForever(autoreverses: true)
            ) {
                breathing = true
            }
        }
    }

    private var dotColor: Color {
        if isToday { return .orange }
        return isOnline ? .accentColor : Color.secondary.opacity(0.6)
    }
}

/// 今日节奏卡（A7，上游 TodayRhythmCard.kt:348-537 / HomeScreen.kt:330-343）。
///
/// 有可读信号时展开为条目列表（最多 4 条，可逐条关闭）；
/// 没有信号时折叠为单行三态文案（隐身 / 已配置 / 未配置，取自纯逻辑 collapsedCopy）。
struct TodayRhythmCardView: View {
    let items: [TodayRhythmItem]
    let signalsConfigured: Bool
    let onDismiss: (String) -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if items.isEmpty {
                Button(action: onOpenSettings) {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.secondary)
                        Text(TodayRhythmPlanner.collapsedCopy(
                            stealthActive: false,
                            signalsConfigured: signalsConfigured
                        ))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
            } else {
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Text(item.emoji)
                            .font(.title3)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(item.isWarmAccent ? Color.orange : Color.primary)
                            Text(item.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if item.isDismissible {
                            Button {
                                onDismiss(item.key)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭这条提醒")
                        }
                    }
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
        .accessibilityIdentifier("home-today-rhythm")
    }
}
