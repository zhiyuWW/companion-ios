import SwiftUI
import UIKit
import CompanionKit

/// M23a 健康摘要页（入口：设置 → 生活与健康感知 → 健康数据（HealthKit））。
///
/// 只读 HealthKit、在本页展示；日聚合数据由 `HealthUploadService` 经 Outbox 上报到用户自建网关（本文件自身不发请求）。
/// 三态：未授权/被拒绝/不可用 → 说明 + 引导按钮；有数据 → 摘要卡片 + 每日明细 + 上次读取时间。
struct HealthSummaryView: View {
    let uploadEnabled: Bool
    @State private var model: HealthModel

    init(uploadEnabled: Bool, model: HealthModel? = nil) {
        self.uploadEnabled = uploadEnabled
        _model = State(initialValue: model ?? HealthModel())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                localOnlyBanner
                stateCard
                if model.availability == .available {
                    summaryCard
                    daysCard
                    lastReadCard
                }
                capabilityCard
            }
            .padding(18)
        }
        .navigationTitle("健康数据")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
    }

    // MARK: - 顶部诚实标注

    private var localOnlyBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "iphone")
                .foregroundStyle(.secondary)
            Text(uploadEnabled
                 ? "健康数据投递已开启。App 会尝试将每日摘要发送到你配对的网关；若网关不支持，摘要会留在本机待发。可在「生活与健康感知」中关闭投递。"
                 : "健康数据投递已关闭。你仍可在本机查看已允许读取的数据。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 三态状态卡

    private var stateCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("状态：\(model.availability.title)")
                    .font(.subheadline.weight(.semibold))
                if model.isLoading {
                    ProgressView()
                }
            }
            Text(model.availability.message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(model.statusText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            if uploadEnabled, let uploadText = model.uploadStatusText {
                Text(uploadText)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            switch model.availability {
            case .notDetermined:
                Button("授权读取健康数据") {
                    Task { await model.load(requestAuthorizationIfNeeded: true) }
                }
                .font(.caption.weight(.semibold))
                .disabled(model.isLoading)
            case .denied:
                Button("打开系统设置") { openSettings() }
                    .font(.caption.weight(.semibold))
                Button("重新检查") { Task { await model.load() } }
                    .font(.caption)
            case .unsupportedCapability:
                Text("当前无法访问 Apple 健康。你仍可使用其他功能。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .noData:
                Button("重新读取") { Task { await model.load() } }
                    .font(.caption.weight(.semibold))
                    .disabled(model.isLoading)
            case .available:
                Button("重新读取") { Task { await model.load() } }
                    .font(.caption.weight(.semibold))
                    .disabled(model.isLoading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 摘要卡片

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("健康摘要（近 7 天）").font(.subheadline.weight(.semibold))
            if model.summary.isEmpty {
                Text(HealthSummary.noDataText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.summary.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 每日明细

    private var daysCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("每日明细（最近 30 天）").font(.subheadline.weight(.semibold))
            ForEach(model.days.reversed(), id: \.date) { day in
                DisclosureGroup {
                    dayDetail(day)
                } label: {
                    HStack(spacing: 8) {
                        Text(day.date.formatted(.dateTime.month().day().weekday()))
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(dayHeadline(day))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func dayDetail(_ day: HealthDay) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let sleep = day.sleep {
                detailRow("睡眠", sleepText(sleep))
                if let bedtime = sleep.bedtime, let waketime = sleep.waketime {
                    detailRow("作息", "\(timeText(bedtime)) 入睡 · \(timeText(waketime)) 醒来")
                }
            }
            if let resting = day.restingHeartRate {
                detailRow("静息心率", "\(resting) 次/分")
            }
            if let hrv = day.hrvSdnnMillis {
                detailRow("HRV（SDNN）", "\(numberText(hrv)) 毫秒")
            }
            if let steps = day.steps {
                detailRow("步数", "\(steps) 步")
            }
            if let energy = day.activeEnergyKcal {
                detailRow("活动能量", "\(numberText(energy)) 千卡")
            }
            ForEach(Array(day.workouts.enumerated()), id: \.offset) { _, workout in
                detailRow(workout.kind.title, workoutText(workout))
            }
        }
        .font(.caption2)
        .padding(.top, 4)
    }

    private var lastReadCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let lastReadAt = model.lastReadAt {
                Text("上次读取：\(lastReadAt.formatted(date: .abbreviated, time: .standard))")
            } else {
                Text("上次读取：—")
            }
            Text("只读：不写入健康数据，不落盘原始样本，不会有后台常驻查询（M23a）。")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private var capabilityCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("关于健康数据").font(.headline)
            Text("你可以在 Apple 健康中选择允许读取的数据类型。App 不会写入或修改你的健康记录。")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    // MARK: - 文案

    private func dayHeadline(_ day: HealthDay) -> String {
        var parts: [String] = []
        if let sleep = day.sleep, sleep.asleepMinute > 0 {
            parts.append("睡 \(HealthSummaryComposer.durationText(sleep.asleepMinute))")
        }
        if let steps = day.steps { parts.append("\(steps) 步") }
        if !day.workouts.isEmpty { parts.append("运动 \(day.workouts.count) 次") }
        return parts.isEmpty ? "无摘要" : parts.joined(separator: " · ")
    }

    private func sleepText(_ sleep: HealthSleepSummary) -> String {
        var text = "卧床 \(HealthSummaryComposer.durationText(sleep.inBedMinute)) · 睡眠 \(HealthSummaryComposer.durationText(sleep.asleepMinute))"
        if sleep.deepMinute > 0 {
            text += " · 深睡 \(HealthSummaryComposer.durationText(sleep.deepMinute))"
        }
        if sleep.remMinute > 0 {
            text += " · REM \(HealthSummaryComposer.durationText(sleep.remMinute))"
        }
        if sleep.awakeCount > 0 {
            text += " · 醒来 \(sleep.awakeCount) 次"
        }
        return text
    }

    private func workoutText(_ workout: HealthWorkoutSummary) -> String {
        var text = HealthSummaryComposer.durationText(workout.durationMinute)
        if let distance = workout.distanceMeter {
            text += " · \(numberText(distance / 1000)) 公里"
        }
        if let energy = workout.energyKcal {
            text += " · \(numberText(energy)) 千卡"
        }
        return text
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
    }

    private func numberText(_ value: Double) -> String {
        if value.rounded() == value { return String(Int(value.rounded())) }
        return String(format: "%.1f", value)
    }

    private func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
