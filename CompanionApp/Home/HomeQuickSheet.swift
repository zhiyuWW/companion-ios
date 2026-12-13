import SwiftUI
import CompanionKit

extension HomeQuickSignal: Identifiable {
    public var id: String { rawValue }
}

/// 首页快捷入口行（A6，上游 5 个 HomeQuickSignal 入口）。
///
/// 入口文案/检索词由 CompanionKit 的 HomeQuickRegistry 提供（逐条对应上游搜索注册表）；
/// 已接线的入口打开真实 sheet，未接入的入口打开明确说明页，不静默失败。
struct HomeQuickEntryRow: View {
    let entries: [HomeQuickEntry]
    let onSelect: (HomeQuickEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("快捷入口", systemImage: "bolt.fill")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(entries) { entry in
                        Button {
                            onSelect(entry)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: Self.iconName(for: entry.signal))
                                    .font(.title3)
                                    .foregroundStyle(isWired(entry) ? Color.accentColor : Color.secondary)
                                Text(entry.title)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 76)
                            .padding(.vertical, 10)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home-quick-" + entry.signal.rawValue)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private func isWired(_ entry: HomeQuickEntry) -> Bool {
        if case .wired = entry.availability { return true }
        return false
    }

    /// 上游注册表条目没有图标字段，iOS 按入口语义取 SF Symbol（App 层视觉映射）。
    static func iconName(for signal: HomeQuickSignal) -> String {
        switch signal {
        case .privacyPanel: return "eye.slash"
        case .savedPlaces: return "mappin.and.ellipse"
        case .travelPlan: return "airplane"
        case .healthQuick: return "heart.text.square"
        case .anniversaries: return "calendar"
        }
    }
}

/// 未接入入口的说明页（诚实降级：说明本阶段没做什么，不冒充面板）。
struct HomeNotWiredSheet: View {
    let entry: HomeQuickEntry
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Label(entry.title, systemImage: HomeQuickEntryRow.iconName(for: entry.signal))
                    .font(.headline)
                Text(entry.subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if case .notWired(let reason) = entry.availability {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Text("入口与文案已按上游注册表复刻；面板本体留待位置/出行批次。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding(20)
            .navigationTitle("暂未接入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 首页健康速览 sheet（A9，上游 HealthQuickSheet.kt:149-420）。
///
/// 数据来自 M23a 只读健康链路：HealthModel 读 HealthKit，纯逻辑 HealthQuickComposer
/// 合成 hero 文案 / 三列指标 / 运动行。无 entitlement 或无权限时显示既有中文降级，
/// 不崩溃、不显示假数据；完整摘要沿用同一模型，在当前导航栈打开。
struct HealthQuickSheetView: View {
    let model: HealthModel
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    heroCard
                    if !model.isLoading {
                        metricsRow
                        if let exercise = model.quickSummary.exerciseLine {
                            Label(exercise, systemImage: "figure.run")
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    actions
                }
                .padding(20)
            }
            .refreshable { await model.load() }
            .navigationTitle("健康作息摘要")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", action: onDismiss)
                }
            }
            .task { await model.load() }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("今日步数", systemImage: "figure.walk")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(model.availability.title)
                    .font(.caption)
                    .foregroundStyle(model.availability == .available ? Color.green : Color.orange)
            }
            Text(model.isLoading ? "正在读取健康数据…" : model.quickSummary.primaryLine)
                .font(.title2.weight(.bold))
            Text(model.isLoading ? "正在检查可读取的记录" : secondaryText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var secondaryText: String {
        var text = model.quickSummary.secondaryLine
        if let updated = model.quickSummary.lastUpdated {
            text += " · " + updated.formatted(date: .omitted, time: .shortened) + " 更新"
        }
        return text
    }

    private var metricsRow: some View {
        HStack(spacing: 10) {
            ForEach(model.quickSummary.metrics) { metric in
                VStack(spacing: 4) {
                    Text(metric.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(metric.value)
                        .font(.callout.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.availability == .notDetermined {
                Button {
                    Task { await model.load(requestAuthorizationIfNeeded: true) }
                } label: {
                    Text("授权读取健康数据（只读）")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isLoading)
            }
            NavigationLink {
                HealthSummaryView(uploadEnabled: SettingsStore().load().healthUploadEnabled, model: model)
            } label: {
                Label("查看完整健康页", systemImage: "arrow.right.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            if model.availability == .unsupportedCapability {
                Text("当前无法读取健康数据。你可以打开完整健康页查看原因。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 纪念日面板（P1 缺口收尾）：本机 `anniversaries` 表的唯一编辑入口。
///
/// 只读写本机 SQLite，**不联网、不同步服务端**（不宣称已同步）；日期按「每年同月日」
/// 倒数（2/29 非闰年回落 2/28），不做农历/复杂重复规则。库打不开时给中文降级说明，不崩溃。
/// 写库成功后把「下一次最近的纪念日」标题+日期同步进小组件快照（ADR-0005）。
struct AnniversaryPanelView: View {
    let repository: (any AnniversaryRepository)?
    let onDismiss: () -> Void

    @State private var items: [Anniversary] = []
    @State private var failure: String?
    @State private var isLoading = false
    @State private var newTitle = ""
    @State private var newEmoji = "✨"
    @State private var newDate = Date()
    @State private var formError: String?
    @State private var isSaving = false

    private static let emojiChoices = AnniversaryCountdownMath.emojiChoices

    var body: some View {
        NavigationStack {
            Group {
                if repository == nil {
                    unavailableView
                } else {
                    content
                }
            }
            .navigationTitle("纪念日与倒数日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", action: onDismiss)
                }
            }
            .task { await load() }
        }
        .presentationDetents([.large])
    }

    private var unavailableView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("本机纪念日库打不开", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text("本地数据库不可用，暂时无法保存或展示纪念日；不影响配对与其他功能。")
                .font(.footnote)
                .foregroundStyle(.orange)
            Spacer()
        }
        .padding(20)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                editor
                if let failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                list
                Text("仅保存在本机 SQLite，不上传服务端；日期按每年同月日倒数。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新增纪念日")
                .font(.subheadline.weight(.semibold))
            TextField("名称（如：相识纪念日）", text: $newTitle)
                .textFieldStyle(.roundedBorder)
            DatePicker("日期", selection: $newDate, displayedComponents: .date)
            HStack(spacing: 8) {
                ForEach(Self.emojiChoices, id: \.self) { emoji in
                    Button {
                        newEmoji = emoji
                    } label: {
                        Text(emoji)
                            .font(.title3)
                            .frame(width: 32, height: 32)
                            .background(
                                newEmoji == emoji ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            if let formError {
                Text(formError)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Button {
                Task { await save() }
            } label: {
                Label(isSaving ? "保存中…" : "保存纪念日", systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSaving)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private var list: some View {
        if isLoading && items.isEmpty {
            ProgressView("读取本机纪念日…")
        } else if items.isEmpty {
            Text("本机还没有纪念日。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                ForEach(items) { item in
                    row(item)
                }
            }
        }
    }

    private func row(_ item: Anniversary) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(item.emoji)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                Text(displayText(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(role: .destructive) {
                Task { await delete(item) }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
        }
        .padding(12)
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func displayText(_ item: Anniversary) -> String {
        let line = AnniversarySchedule.displayLine(title: item.title, targetDateISO: item.targetDateISO)
        if let line { return line + "（" + item.targetDateISO + "）" }
        return "日期无效（" + item.targetDateISO + "），请删除后重新添加"
    }

    private func load() async {
        guard let repository else { return }
        isLoading = true
        do {
            items = try await repository.all()
            failure = nil
        } catch {
            failure = "读取本机纪念日失败：" + Self.reason(from: error)
        }
        isLoading = false
        publishWidget()
    }

    private func save() async {
        guard let repository else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            formError = "请先填写纪念日名称。"
            return
        }
        let iso = Self.isoDateString(newDate)
        guard AnniversaryCountdownMath.isValidISODate(iso) else {
            formError = "日期格式无效（需要 YYYY-MM-DD）。"
            return
        }
        formError = nil
        isSaving = true
        do {
            _ = try await repository.upsert(Anniversary(title: trimmed, targetDateISO: iso, emoji: newEmoji))
            newTitle = ""
            newDate = Date()
            await load()
        } catch {
            failure = "保存纪念日失败：" + Self.reason(from: error)
        }
        isSaving = false
    }

    private func delete(_ item: Anniversary) async {
        guard let repository else { return }
        do {
            try await repository.delete(id: item.id)
            await load()
        } catch {
            failure = "删除纪念日失败：" + Self.reason(from: error)
        }
    }

    /// ADR-0005：写库/读库成功后把「下一次最近的纪念日」写进小组件快照（只写标题+日期）。
    private func publishWidget() {
        guard failure == nil else { return }
        let selection = WidgetAnniversarySelector.nextSelection(from: items)
        WidgetSharedStore.publishAnniversary(title: selection?.title, dateISO: selection?.targetDateISO)
    }

    private static func isoDateString(_ date: Date) -> String {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    private static func reason(from error: Error) -> String {
        (error as? StoreError)?.description ?? error.localizedDescription
    }
}
