import CompanionKit
import SwiftUI

/// A10 App 层：常用地点面板（上游 feature/map/PlacesSheet.kt:63-462）。
/// 本机常用地点数据源 = CompanionKit 的 SQLite saved_places（ADR-0002 的 GRDB 选型在
/// ADR-0003 记录为系统 SQLite3 降级）；库打不开时展示中文降级说明，不静默空白、不谎称已同步。
///
/// 批次③ P1 起面板可增删改：新增/编辑走系统 sheet + Form，删除走滑动 + 二次确认；
/// 写失败/校验失败都有可见反馈（表单内联文案 / alert），DB 为 nil 时保持中文不可用态、不崩溃。
/// 所有仓储调用沿用 Kit 的 async API（SQLite 实现内部 Task.detached，主线程不做同步 IO）。
struct SavedPlacesPanelView: View {
    /// nil = 装配缺失（AppDatabase 打不开时的降级态）。
    var repository: (any SavedPlaceRepository)?
    var currentLocation: SavedPlacesPanel.CurrentLocation?

    @State private var model = SavedPlacesPanelModel()
    @State private var geocoder = SystemReverseGeocoder()

    /// 编辑表单状态：新增（预填当前定位）或编辑（beginEditing 预填现值）。
    @State private var form = SavedPlaceForm()
    @State private var isEditorPresented = false
    /// 待删除条目与二次确认开关。
    @State private var pendingDeletion: SavedPlaceItem?
    @State private var isDeleteConfirmationPresented = false
    /// 删除失败的中文提示（alert，禁止静默失败）。
    @State private var deleteError: String?

    private var state: SavedPlacesPanelState {
        if let failure = model.failure {
            return .unavailable(reason: failure)
        }
        return SavedPlacesPanel.state(
            items: model.items,
            current: currentLocation,
            isLoading: model.isLoading,
            dataSourceAvailable: model.dataSourceAvailable
        )
    }

    var body: some View {
        List {
            Section {
                Text(SavedPlacesPanel.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("当前位置（A18 三级反地理编码）") {
                if let result = geocoder.result {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.displayLabel)
                        Text("来源：" + result.tier.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(geocoder.isResolving ? SavedPlacesPanel.resolvingLabel : SavedPlacesPanel.noFixLabel)
                        .foregroundStyle(.secondary)
                }
            }

            switch state {
            case .loading:
                Section { ProgressView() }
            case .unavailable(let reason):
                Section("常用地点") {
                    Label("本机常用地点库不可用", systemImage: "exclamationmark.triangle")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("数据只保存在本机；库恢复前不会显示或伪造成「已同步」。新增/编辑/删除在本机库不可用时不可用。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            case .empty:
                Section("常用地点") {
                    Text(SavedPlacesPanel.emptyLabel)
                        .foregroundStyle(.secondary)
                    if repository != nil {
                        Text("点右上角「+」添加第一个常用地点；数据只保存在本机。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            case .loaded(let rows):
                Section("常用地点") {
                    ForEach(rows) { row in
                        SavedPlaceRowView(row: row)
                            .contentShape(Rectangle())
                            .onTapGesture { presentEditor(editing: row.item) }
                            .accessibilityHint("轻点编辑")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    requestDelete(row.item)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button {
                                    presentEditor(editing: row.item)
                                } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                .tint(Color.accentColor)
                            }
                    }
                }
            }

            Section {
                Text("条目只保存在本机 SQLite（Application Support/Companion/companion.sqlite），不上传服务端；新增、编辑、删除即时落库，删空后回到空态。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(SavedPlacesPanel.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if repository != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        presentEditor(editing: nil)
                    } label: {
                        Label("添加常用地点", systemImage: "plus")
                    }
                    .disabled(model.failure != nil)
                }
            }
        }
        .task {
            await model.load(repository)
            guard let currentLocation else { return }
            await geocoder.resolve(
                latitude: currentLocation.latitude,
                longitude: currentLocation.longitude
            )
        }
        .refreshable {
            await model.reload()
        }
        .sheet(isPresented: $isEditorPresented) {
            SavedPlaceEditorView(form: $form, model: model) {
                isEditorPresented = false
            }
        }
        .confirmationDialog(
            "删除这个常用地点？",
            isPresented: $isDeleteConfirmationPresented,
            presenting: pendingDeletion
        ) { item in
            Button("删除「" + item.name + "」", role: .destructive) {
                Task { await delete(item) }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将从本机删除「" + item.name + "」，不可恢复；只影响本机，不会同步到其他设备。")
        }
        .alert(
            "删除失败",
            isPresented: Binding(
                get: { deleteError != nil },
                set: { if !$0 { deleteError = nil } }
            )
        ) {
            Button("好", role: .cancel) { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    /// 打开表单：nil = 新增（预填当前定位），否则预填该条目现值。
    private func presentEditor(editing item: SavedPlaceItem?) {
        var next = SavedPlaceForm()
        if let item {
            next.beginEditing(item)
        } else {
            next.reset(current: currentLocation)
        }
        form = next
        isEditorPresented = true
    }

    private func requestDelete(_ item: SavedPlaceItem) {
        pendingDeletion = item
        isDeleteConfirmationPresented = true
    }

    /// 二次确认后执行删除；失败在面板 alert 中给出中文原因，成功则列表/空态随 reload 刷新。
    private func delete(_ item: SavedPlaceItem) async {
        let failure = await model.delete(id: item.id)
        pendingDeletion = nil
        if let failure {
            deleteError = failure
        }
    }
}

/// 新增/编辑表单（系统 sheet + Form）。校验走 Kit 纯函数 SavedPlaceValidation；
/// 保存成功才关闭，保存失败在表单内 alert 且不关闭表单（禁止静默失败）。
private struct SavedPlaceEditorView: View {
    @Binding var form: SavedPlaceForm
    let model: SavedPlacesPanelModel
    /// 关闭表单（取消或保存成功后由父视图收起 sheet）。
    let onClose: () -> Void

    @State private var isSaving = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $form.kind) {
                        ForEach(SavedPlaceKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField(SavedPlaceForm.nameLabel, text: $form.name)
                    TextField(SavedPlaceForm.parentNameLabel, text: $form.parentName)
                } header: {
                    Text("基本信息")
                }

                Section {
                    TextField(SavedPlaceForm.latitudeLabel, text: $form.latitudeText)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    TextField(SavedPlaceForm.longitudeLabel, text: $form.longitudeText)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    Slider(
                        value: $form.radiusMeters,
                        in: SavedPlaceForm.radiusRange,
                        step: 50
                    )
                    Text(SavedPlaceForm.radiusCaption(form.radiusMeters))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(SavedPlaceForm.aliasesLabel, text: $form.aliasesText)
                } header: {
                    Text("坐标与范围")
                } footer: {
                    Text("纬度范围 -90～90，经度范围 -180～180；开启定位后新增会预填当前位置。")
                }

                if let validationError = form.validationError {
                    Section {
                        Label(validationError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(form.sectionTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onClose() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(form.saveButtonTitle) { save() }
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .alert(
                "保存失败",
                isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )
            ) {
                Button("好", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func save() {
        // 校验失败：form.validationError 已设置，表单内内联展示（不弹 alert、不落库）。
        guard let item = form.submit() else { return }
        isSaving = true
        Task {
            let failure = await model.save(item)
            isSaving = false
            if let failure {
                saveError = failure
            } else {
                onClose()
            }
        }
    }
}

/// 面板数据状态机：加载本机 SQLite saved_places，三态（空 / 有数据 / 打不开）；批次③ P1 起提供写路径。
@MainActor
@Observable
final class SavedPlacesPanelModel {
    private(set) var items: [SavedPlaceItem] = []
    private(set) var isLoading = false
    private(set) var failure: String?
    private(set) var dataSourceAvailable = false

    private var repository: (any SavedPlaceRepository)?
    /// 编辑时保留原 created_at（id → 库模型）。
    private var placesByID: [Int64: SavedPlace] = [:]

    func load(_ repository: (any SavedPlaceRepository)?) async {
        self.repository = repository
        guard let repository else {
            failure = "本机常用地点库未装配：AppDatabase 打开失败或尚未初始化。"
            dataSourceAvailable = false
            items = []
            placesByID = [:]
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let places = try await repository.all()
            placesByID = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            items = places.map { $0.item }
            dataSourceAvailable = true
            failure = nil
        } catch {
            failure = (error as? StoreError)?.description ?? error.localizedDescription
            dataSourceAvailable = false
            items = []
            placesByID = [:]
        }
    }

    func reload() async {
        await load(repository)
    }

    /// 保存新增（id == 0 → INSERT）或编辑（id > 0 → 按 id upsert，不产生重复行）。
    /// 成功返回 nil 并刷新列表；失败返回中文原因（调用方负责展示，禁止静默失败）。
    func save(_ item: SavedPlaceItem) async -> String? {
        guard let repository else {
            return "本机常用地点库未装配，无法保存：AppDatabase 打开失败或尚未初始化。"
        }
        // 写库口径：表单坐标按 WGS84 解释——新增预填来自 CLLocation（WGS84），编辑预填来自
        // `SavedPlace.item` 的读路径归一；与上游 PlacesSheet.kt:432 固定 coordSystem="wgs84" 一致。
        // 仍统一过换算入口（当前源系统恒为 wgs84，故恒等），coord_system 恒落 wgs84：
        // 让「库里只有 WGS84」由代码保证，而不是靠调用方注释。
        let sourceSystem: CoordSystem = .wgs84
        let canonical = CoordinateTransform.canonicalWgs84(
            point: CoordinateTransform.GeoPoint(latitude: item.latitude, longitude: item.longitude),
            from: sourceSystem
        )
        var normalized = item
        normalized.latitude = canonical.latitude
        normalized.longitude = canonical.longitude
        let now = Date()
        let createdAt = item.id > 0 ? (placesByID[item.id]?.createdAt ?? now) : now
        let place = SavedPlace(item: normalized, createdAt: createdAt, updatedAt: now, coordSystem: .wgs84)
        do {
            _ = try await repository.upsert(place)
            await load(repository)
            publishWidgetPlaceName()
            return nil
        } catch {
            return "保存常用地点失败：" + Self.reason(from: error)
        }
    }

    /// 删除并刷新列表（删空后由 reload 回到空态）。成功返回 nil，失败返回中文原因。
    func delete(id: Int64) async -> String? {
        guard let repository else {
            return "本机常用地点库未装配，无法删除：AppDatabase 打开失败或尚未初始化。"
        }
        do {
            try await repository.delete(id: id)
            await load(repository)
            publishWidgetPlaceName()
            return nil
        } catch {
            return "删除常用地点失败：" + Self.reason(from: error)
        }
    }

    /// ADR-0005（2026-12-10 修订）：常用地点写库成功后把「最近更新的一条」同步进小组件快照。
    ///
    /// 只写 name、不写坐标；reload 失败（`failure != nil`）时保留旧值，
    /// 不把「读不到」写成「没有地点」。
    private func publishWidgetPlaceName() {
        guard failure == nil else { return }
        WidgetSharedStore.publishPlaceName(
            WidgetPlaceSelector.mostRecentPlaceName(from: Array(placesByID.values))
        )
    }

    private static func reason(from error: Error) -> String {
        (error as? StoreError)?.description ?? error.localizedDescription
    }
}

/// 单行投影（PlacesSheet.kt:156-287）。
private struct SavedPlaceRowView: View {
    let row: SavedPlaceRow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: row.item.kind.symbolName)
                .foregroundStyle(.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.item.name)
                        .font(.subheadline.weight(.semibold))
                    if let parentSuffix = row.parentSuffix {
                        Text(parentSuffix)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let distanceText = row.distanceText {
                    HStack(spacing: 6) {
                        Text(distanceText)
                            .font(.caption2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(row.isInside ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12), in: Capsule())
                        Text(row.radiusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if let coordinateText = row.coordinateText {
                    Text(coordinateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
