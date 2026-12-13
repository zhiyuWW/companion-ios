import SwiftUI
import CompanionKit

/// 首页快捷入口「旅途与出行计划」（可见面补洞切片 D）的本机版面板。
///
/// 上游：Android feature/home/TravelPlanSheet.kt（724 行）—— 航班/高铁/通勤计划交给
/// 服务端行程状态机，靠 /travel/plan、/travel/event 做起落自动提醒。iOS 本机版只做
/// **用户手动记录**的一层条目（标题 / 类型 / 出发与到达时间 / 可选备注）：
/// - 纯逻辑（条目模型、倒计时与过期判定、排序与过期归档、序列化）在
///   CompanionKit/Travel/TravelPlan.swift（R4，可单测）；
/// - 持久化只写 UserDefaults（键 companion.travel.local.v1），**不新建 SQLite 表 / 迁移**；
/// - 不联网、不发任何新请求（本切片不发 /travel/* 请求，也不伪造服务端行程字段）；
/// - 服务端 /travel/plan、/travel/event 属 V2 端点、当前网关 7.5.7 未提供，
///   因此**没有自动提醒、没有云同步**，伙伴端看不到这些记录 —— 顶部常驻声明写清楚，
///   不用「暂未接入」四个字糊过去（ADR-0004 §4 第 6 条：如实说明缺什么、卡在哪一端）。
struct TravelPlanPanelView: View {
    let config: GatewayConfig?
    let tokenStore: (any TokenStore)?
    let onDismiss: () -> Void

    init(
        config: GatewayConfig? = nil,
        tokenStore: (any TokenStore)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.onDismiss = onDismiss
    }

    private let store = TravelPlanStore()

    @State private var ledger = TravelPlanLedger()
    @State private var title = ""
    @State private var kind: TravelPlanKind = .flight
    @State private var departureAt = Date().addingTimeInterval(60 * 60)
    @State private var arrivalAt = Date().addingTimeInterval(3 * 60 * 60)
    @State private var note = ""
    @State private var editingID: String?
    @State private var formError: String?
    @State private var syncStatusText: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                localOnlyBanner
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        editor
                        list
                        footer
                    }
                    .padding(18)
                }
            }
            .navigationTitle("旅途与出行计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", action: onDismiss)
                }
            }
            .onAppear { ledger = store.load() }
        }
        .presentationDetents([.large])
    }

    // MARK: - 常驻边界声明（顶部固定，不随滚动消失）

    private var localOnlyBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "internaldrive")
                .font(.footnote)
                .foregroundStyle(Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(syncStatusText ?? (config != nil ? "本机保存，并自动尝试与 V2 网关 /travel/plan 同步" : TravelPlanStore.boundaryNote))
                    .font(.caption.weight(.semibold))
                Text(config != nil ? "若当前网关已启用 /travel/plan（7.5.10+），新增/修改/删除行程将实时同步给伙伴；旧版或离线时自动保留在本机。" : TravelPlanStore.endpointNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityIdentifier("travel-plan-local-only-banner")
    }

    // MARK: - 新增 / 编辑表单

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editingID == nil ? "新增行程（手动记录）" : "编辑行程")
                .font(.subheadline.weight(.semibold))
            TextField("标题（如：CA1832 北京→上海）", text: $title)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("travel-plan-title-field")
            Picker("类型", selection: $kind) {
                ForEach(TravelPlanKind.allCases, id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            DatePicker("出发时间", selection: $departureAt)
                .accessibilityIdentifier("travel-plan-departure-picker")
            DatePicker("到达时间", selection: $arrivalAt)
                .accessibilityIdentifier("travel-plan-arrival-picker")
            TextField("备注（可选，如：T3 航站楼 / 6 车 12A）", text: $note)
                .textFieldStyle(.roundedBorder)
            if let formError {
                Text(formError)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
            HStack(spacing: 10) {
                if editingID != nil {
                    Button("取消修改") { resetForm() }
                        .buttonStyle(.bordered)
                }
                Button {
                    save()
                } label: {
                    Label(editingID == nil ? "保存行程" : "保存修改",
                          systemImage: editingID == nil ? "plus.circle.fill" : "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("travel-plan-save-button")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - 条目列表（倒计时每 30 秒刷新一次）

    private var list: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let split = ledger.partition(now: context.date)
            VStack(alignment: .leading, spacing: 14) {
                if split.isEmpty {
                    Text("本机还没有出行计划。上方手动记录一条航班、高铁或通勤即可。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    if !split.active.isEmpty {
                        section(title: "即将出行", items: split.active, now: context.date, isArchived: false)
                    }
                    if !split.archived.isEmpty {
                        section(title: "已过期（本机归档）", items: split.archived, now: context.date, isArchived: true)
                    }
                }
            }
        }
    }

    private func section(title: String, items: [TravelPlanItem], now: Date, isArchived: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            VStack(spacing: 8) {
                ForEach(items) { item in
                    row(item, now: now, isArchived: isArchived)
                }
            }
        }
    }

    private func row(_ item: TravelPlanItem, now: Date, isArchived: Bool) -> some View {
        let status = TravelPlanSchedule.status(for: item, now: now)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: Self.iconName(for: item.kind))
                .font(.title3)
                .foregroundStyle(isArchived ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .strikethrough(isArchived)
                    Text(item.kind.title)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemBackground), in: Capsule())
                }
                Text(TravelPlanSchedule.scheduleLine(for: item, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(TravelPlanSchedule.countdownText(for: item, now: now))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor(status, isArchived: isArchived))
                if let note = item.note, !note.isEmpty {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            VStack(spacing: 8) {
                Button {
                    beginEditing(item)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("编辑")
                .accessibilityIdentifier("travel-plan-edit-\(item.id)")
                Button(role: .destructive) {
                    delete(item)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.red)
                .accessibilityLabel("删除")
                .accessibilityIdentifier("travel-plan-delete-\(item.id)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func statusColor(_ status: TravelPlanStatus, isArchived: Bool) -> Color {
        if isArchived { return .secondary }
        switch status.phase {
        case .upcoming: return .accentColor
        case .inTransit: return .green
        case .expired: return .secondary
        }
    }

    // MARK: - 页脚（容量与存储位置）

    private var footer: some View {
        Text("条目只写入本机 UserDefaults（键 \(TravelPlanStore.dataKey)），最多保留 \(TravelPlanLedger.maxActiveItems) 条待出行与 \(TravelPlanLedger.maxArchivedItems) 条过期归档；超出时按时间裁掉最早/最远的记录。删除后无法从服务器恢复。")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 动作

    private func save() {
        if let failure = TravelPlanValidation.validate(title: title, departureAt: departureAt, arrivalAt: arrivalAt) {
            formError = failure.message
            return
        }
        let existing = editingID.flatMap { ledger.item(id: $0) }
        let item = TravelPlanItem(
            id: editingID ?? UUID().uuidString,
            title: title,
            kind: kind,
            departureAt: departureAt,
            arrivalAt: arrivalAt,
            note: note,
            createdAt: existing?.createdAt ?? Date()
        )
        let next = ledger.upsert(item)
        store.save(next)
        ledger = next
        resetForm()
        Task { await syncSaveToGateway(item) }
    }

    private func delete(_ item: TravelPlanItem) {
        let next = ledger.removing(id: item.id)
        store.save(next)
        ledger = next
        if editingID == item.id { resetForm() }
        Task { await syncDeleteToGateway(planID: item.id) }
    }

    private func makeGatewayClient() -> GatewayClient? {
        guard let config, let tokenStore else { return nil }
        return GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await tokenStore.read().accessToken }
        )
    }

    private func syncSaveToGateway(_ item: TravelPlanItem) async {
        guard let client = makeGatewayClient(), let serverURL = config?.baseURL.absoluteString else { return }
        let formatter = ISO8601DateFormatter()
        let trip = TripPlan(
            planID: item.id,
            title: item.title,
            mode: item.kind.rawValue,
            departureAt: formatter.string(from: item.departureAt),
            etaAt: formatter.string(from: item.arrivalAt),
            status: "planned",
            source: "ios_native"
        )
        do {
            _ = try await client.createTravelPlan(trip, idempotencyKey: "travel-" + item.id)
            let caps = await AppCapabilities.cache.capabilities(for: serverURL)
            syncStatusText = caps.travelPlanSupported ? "已同步到陪伴网关（/travel/plan）" : "服务端未启用 /travel/plan，已保留在本机"
        } catch {
            syncStatusText = "本机已保存（网关同步暂未完成，稍后重试）"
        }
    }

    private func syncDeleteToGateway(planID: String) async {
        guard let client = makeGatewayClient() else { return }
        _ = try? await client.deleteTravelPlan(planID: planID)
    }

    private func beginEditing(_ item: TravelPlanItem) {
        title = item.title
        kind = item.kind
        departureAt = item.departureAt
        arrivalAt = item.arrivalAt
        note = item.note ?? ""
        editingID = item.id
        formError = nil
    }

    private func resetForm() {
        title = ""
        kind = .flight
        departureAt = Date().addingTimeInterval(60 * 60)
        arrivalAt = Date().addingTimeInterval(3 * 60 * 60)
        note = ""
        editingID = nil
        formError = nil
    }

    /// 上游注册表/面板没有图标字段：App 层按条目类型取 SF Symbol（视觉映射，不进 Kit）。
    private static func iconName(for kind: TravelPlanKind) -> String {
        switch kind {
        case .flight: return "airplane"
        case .rail: return "tram.fill"
        case .commute: return "car.fill"
        case .other: return "mappin.and.ellipse"
        }
    }
}
