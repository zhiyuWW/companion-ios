import SwiftUI
import UIKit
import Photos
import CompanionKit

// M12b 地图原生子面板 / 快捷聊天参数 / 明信片分享的 App 层容器。
// 纯逻辑（target 白名单、data URL 解码、文件名、context 解析）在 CompanionKit/Map/MapNativePanels.swift；
// 本文件只放 UIKit/Photos 与视图。上游证据见 docs/04-protocol.md §4.2 与
// .dsh-switchman/research/m12-map-contracts.md §6。

/// 地图页弹出的面板（子面板容器 / 快捷聊天参数 / 明信片分享）。
enum MapSheet: Identifiable {
    case subPanel(MapSubViewTarget)
    case quickChat(MapQuickChatContext)
    case postcard(MapPostcardShare)

    var id: String {
        switch self {
        case .subPanel(let target):
            return "sub-" + target.rawValue
        case .quickChat(let context):
            return "chat-" + context.rawJSON
        case .postcard(let share):
            return "postcard-" + share.fileURL.path
        }
    }
}

/// 明信片分享载荷：临时文件 URL + 文件名标题。
/// Android 用 ACTION_SEND + EXTRA_STREAM（内容 URI）+ EXTRA_TITLE（CompanionAndroidBridge.kt:333-347）。
struct MapPostcardShare: Identifiable {
    let fileURL: URL
    let title: String
    var id: String { fileURL.path }
}

/// 明信片导出：相册写入（iOS 14+ PHPhotoLibrary add-only）+ 系统分享用临时文件。
/// Android 对应：MediaStore 写 Pictures/CompanionSpace + cache 分享 URI（CompanionAndroidBridge.kt:317-348, 429-468）。
enum MapPostcardExporter {
    /// Android 相簿名；iOS 只有 add-only 权限，不创建自定义相簿（差异如实登记在 04-protocol §4.2）。
    static let androidAlbumName = "CompanionSpace"
    /// 临时分享文件只保留最近 4 个（Android writeCacheShareUri 同样只留 4 个，CompanionAndroidBridge.kt:455-459）。
    static let maxShareFiles = 4

    /// 写入系统相册；返回是否成功。权限被拒/存储失败返回 false（不抛错）。
    static func saveToPhotoLibrary(_ payload: MapPostcardPayload) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: payload.bytes, options: nil)
            }
            return true
        } catch {
            return false
        }
    }

    /// 把图片写成临时文件供 UIActivityViewController 分享（保留 Android 文件名规则）。
    static func writeShareFile(_ payload: MapPostcardPayload, fileName: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("postcards", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        trimOldShareFiles(in: directory)
        let url = directory.appendingPathComponent(fileName)
        try payload.bytes.write(to: url, options: .atomic)
        return url
    }

    private static func trimOldShareFiles(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let sorted = files.sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left > right
        }
        for url in sorted.dropFirst(maxShareFiles) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// 子面板容器（M12b；M18 + M49 接真实数据）：按 Android 的 target 路由打开
/// 隐私/雷达/足迹/室内四个面板。数据源 = 本机 M17 位置共享运行态 + bootstrap/state 的
/// sync_fields.nodes / presence / user_live_context / indoor_spaces；无数据一律中文空态，
/// 不用脱敏 fixture 或假数据填充。
struct MapSubPanelView: View {
    let target: MapSubViewTarget
    /// M18：三块只读面板的真实数据源（bootstrap/state 的 sync_fields.nodes / presence /
    /// user_live_context.user_trail / .privacy）；空 = 中文空态，不伪造数据。
    let model: MapStageModel
    /// P1：常用地点仓储（nil = 本机库不可用）。
    var savedPlacesRepository: (any SavedPlaceRepository)?
    @Environment(\.dismiss) private var dismiss
    @State private var radarRange: MapRadarRangeOption = .defaultOption
    /// UGC 治理（Guideline 1.2）：举报入口 + 本机记录状态。
    @State private var moderation = ModerationStore.shared
    @State private var showingReportDialog = false
    @State private var receipt: String?

    /// UGC 治理（Guideline 1.2）：举报入口 + 本机记录结果；不声称服务端处理。
    private var safetySection: some View {
        Section {
            Button {
                showingReportDialog = true
            } label: {
                Label("举报此内容", systemImage: "flag")
            }
            .accessibilityIdentifier("map-panel-report")
            if let receipt {
                Text(receipt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("安全与治理")
        } footer: {
            Text(ContentReport.boundaryNote + "屏蔽入口在会话/通话界面；屏蔽只在本机生效，不是封禁账号。")
        }
    }

    /// 写入本机举报记录（同指纹幂等）；回执只写本机记录。
    private func submitReport(_ reason: ContentReportReason) {
        guard let report = ContentReport(
            targetKind: .mapPanel,
            targetLabel: title,
            reason: reason
        ) else {
            receipt = "无法记录举报：对象为空"
            return
        }
        switch moderation.recordReport(report) {
        case .appended:
            receipt = ContentReport.receiptText
        case .duplicate:
            receipt = "这条举报已在本机记录过（未接入服务端审核）"
        }
    }

    private var title: String {
        switch target {
        case .privacyPlaces: return "位置隐私与常用地点"
        case .indoorStage: return "室内空间"
        case .localRadar: return "附近地点雷达"
        case .todayTrail: return "今日足迹与进出记录"
        }
    }

    /// 室内空态说明：数据源与 2D 画布同一份（bootstrap/state 的 indoor_spaces），
    /// 拿不到就是空态；脱敏 fixture 只用于单测/调试，不驱动 UI（docs/05 §1 #8 同口径）。
    private var indoorEmptyNote: String {
        "还没有室内数据：数据来自电脑端地图插件的 bootstrap/state（indoor_spaces）。/map/ 插件未启用、未布置房间，或网关未返回 indoor_spaces 时，这里与 2D 画布都显示空态；不展示脱敏 fixture，也不伪造房间。"
    }

    /// 真实数据源：M17 位置共享控制器的运行态（等价 Android state.settings /
    /// isLocationSharingActive / hasLocationPermission / locationTelemetry）。
    @State private var controller = LocationShareController.shared

    private var inventory: MapPanelSourceInventory {
        MapPanelSourceInventory(
            locationFixAvailable: controller.lastFix != nil,
            savedPlaceCount: 0,
            trailPointCount: 0,
            privacyPreferencesAvailable: true,
            syncNodeCount: MapRadarLiveSource.drawableNodes(from: model.syncNodes).count,
            presenceAvailable: model.presence?.hasValidPosition == true
                || model.userLiveContext?.location?.hasValidCoordinate == true,
            liveTrailPointCount: model.todayTrailPoints.count,
            livePrivacyAvailable: model.userLiveContext?.privacy != nil,
            indoorSpaceCount: model.indoorSpaces.count
        )
    }

    private var state: MapPanelLoadState {
        MapPanelAvailability.state(for: target, inventory: inventory)
    }

    private var privacyRows: [MapPrivacyRow] {
        let age = controller.lastFix.map { Int(Date().timeIntervalSince($0.timestamp)) }
        return MapPrivacyPanel.rows(
            sharingEnabled: controller.mode.isSharing,
            mode: controller.mode,
            authorization: controller.authorization,
            lastFixAgeSeconds: age,
            savedPlaceCount: 0,
            trailPointCount: 0
        )
    }

    private var stateNote: String {
        if let reason = state.reason { return reason }
        switch target {
        case .privacyPlaces:
            return "已接入：共享开关 / 模式 / 权限 / 最近定位来自本机 M17 位置共享运行态（Android 对应 PrivacySettings + LocationLiveTelemetry，MapStageScreen.kt:783-813）。"
        case .localRadar:
            return "已接入：数据 = bootstrap/state 的 sync_fields.nodes（state_snapshot.py:344-463）+ presence 中心（world_models.py:1276-1277）；几何/量程仍用 MapRadarMath（LocalCompanionRadarCard.kt:207-264 复刻）。"
        case .todayTrail:
            return "已接入：数据 = state 的 user_live_context.user_trail（owner-private ≤120 点，user_device_sync.py:1212/665），按 ts 升序保留最近 120 点后走当日 0 点归一。"
        case .indoorStage:
            return "已接入：空间/楼层/房间来自 /map/api/bootstrap|state 的 indoor_spaces（与 2D 画布同一数据源）；无数据时中文空态，不用 fixture 冒充。"
        }
    }

    /// 室内空间面板（M49）：与 2D 画布同源的真实空间/楼层/房间列表；
    /// 点空间调用 model.openIndoorStage()（与桥 openNativeSubView(indoor) 同一路由）进画布。
    @ViewBuilder
    private var indoorSections: some View {
        if model.indoorDataState == .loading && model.indoorSpaces.isEmpty {
            Section {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取室内数据…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else if model.indoorSpaces.isEmpty {
            Section {
                Label("还没有室内数据", systemImage: "square.dashed")
                    .foregroundStyle(.secondary)
                Text(indoorEmptyNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } footer: {
                Text("数据源：GET /map/api/bootstrap 与 GET /map/api/state 的 indoor_spaces；不展示脱敏 fixture。")
            }
        } else {
            ForEach(model.indoorSpaces) { space in
                Section {
                    row("空间标识", space.id)
                    row("楼层", "\(space.effectiveFloors.count) 层")
                    row("房间", "\(roomCount(in: space)) 间")
                    ForEach(space.effectiveFloors, id: \.floorId) { floor in
                        row(floor.label, roomNames(floor))
                    }
                    Button {
                        model.openIndoorStage()
                        dismiss()
                    } label: {
                        Label("在 2D 平面图中查看", systemImage: "square.grid.3x3")
                    }
                    .accessibilityIdentifier("map-indoor-open-canvas")
                } header: {
                    Text(space.name)
                }
            }
            Section {
                Text("点任一空间进入 2D 平面图画布（与顶部「室内」段同一视图）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(state.title, systemImage: state.isReady ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(state.isReady ? Color.green : Color.secondary)
                } footer: {
                    Text(stateNote)
                }
                safetySection
                if target == .privacyPlaces {
                    Section {
                        // A10 常用地点面板入口（上游 MapStageScreen.kt:898-905 / HomeScreen.kt:523-529）。
                        NavigationLink("常用地点管理") {
                            SavedPlacesPanelView(
                                repository: savedPlacesRepository,
                                // CLLocation 的 coordinate 是系统 GNSS 直出的 WGS84（CoreLocation 不套国内偏移），
                                // lastFix 已是 canonical WGS84，这里不换算；换算只发生在 SavedPlace 读路径。
                                currentLocation: controller.lastFix.map {
                                    SavedPlacesPanel.CurrentLocation(latitude: $0.latitude, longitude: $0.longitude)
                                }
                            )
                        }
                    } footer: {
                        Text("条目结构/距离胶囊/图标/四档类型按 PlacesSheet.kt:156-323 复刻；列表来自本机 SQLite saved_places，可新增/编辑/滑动删除（删除需二次确认）；空库显示「还没有常用地点」，库打不开显示中文降级说明。")
                    }
                    Section {
                        if model.privacyLiveRows.isEmpty {
                            Label(MapPrivacyLiveSource.emptyText, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(model.privacyLiveRows, id: \.label) { row in
                                HStack(alignment: .top) {
                                    Text(row.label)
                                    Spacer(minLength: 12)
                                    Text(row.value)
                                        .font(.caption)
                                        .multilineTextAlignment(.trailing)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("服务端只读隐私设置")
                    } footer: {
                        Text(MapPrivacyLiveSource.readOnlyNote)
                    }
                    Section("本机运行态（M17 位置共享）") {
                        ForEach(privacyRows.filter { $0.state == .live }, id: \.label) { row in
                            HStack(alignment: .top) {
                                Text(row.label)
                                Spacer(minLength: 12)
                                Text(row.value)
                                    .font(.caption)
                                    .multilineTextAlignment(.trailing)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section {
                        ForEach(privacyRows.filter { $0.state == .notIntegrated }, id: \.label) { row in
                            HStack {
                                Text(row.label)
                                Spacer()
                                Text(row.value)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Android 有、iOS 暂未接入")
                    } footer: {
                        Text("未接入项不展示伪造数据；上游出处见 docs/02-code-map.md §1.11 与 docs/05 §1 #7。")
                    }
                } else if target == .localRadar {
                    Section {
                        Picker("量程", selection: $radarRange) {
                            ForEach(MapRadarRangeOption.allCases, id: \.self) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if let snapshot = model.radarSnapshot(range: radarRange) {
                        Section("雷达（真实点）") {
                            MapRadarCanvas(snapshot: snapshot)
                                .listRowInsets(EdgeInsets())
                                .padding(.vertical, 8)
                            row("中心", snapshot.center.source)
                            row("可绘制地点", "\(snapshot.drawableNodeCount) 个（丢弃 \(snapshot.droppedNodeCount) 个无坐标）")
                            row("量程内", "\(snapshot.blips.count) 个")
                            ForEach(snapshot.blips, id: \.place.id) { blip in
                                HStack {
                                    Text(blip.place.name)
                                    Spacer()
                                    Text("\(Int(blip.distanceMeters.rounded())) m · \(Int(blip.bearingDegrees.rounded()))°")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Section {
                            Text("刻度 \(Int(snapshot.scaleMeters.rounded())) m。上游 nodes 无半径字段，故不显示「在范围内」徽标；点位置全部来自 sync_fields.nodes，不画假点。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Section {
                            Label("无数据", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                            Text(MapRadarLiveSource.emptyText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if target == .todayTrail {
                    Section {
                        let points = model.todayTrailPoints
                        if points.isEmpty {
                            Label("无数据", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                            Text(MapTrailLiveSource.emptyText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            MapTrailPolyline(points: points)
                                .listRowInsets(EdgeInsets())
                                .padding(.vertical, 8)
                            row("今日点数", "\(points.count) 个")
                            row("最早", timeText(points.first))
                            row("最近", timeText(points.last))
                        }
                    } footer: {
                        Text(MapTrailLiveSource.samplingPolicyText)
                    }
                } else {
                    indoorSections
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .confirmationDialog(
            "举报此内容",
            isPresented: $showingReportDialog,
            titleVisibility: .visible
        ) {
            ForEach(ContentReportReason.allCases, id: \.self) { reason in
                Button(reason.title) { submitReport(reason) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(ContentReport.boundaryNote)
        }
    }
}

extension MapSubPanelView {
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
            Spacer(minLength: 12)
            Text(value)
                .font(.caption)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
        }
    }

    private func timeText(_ point: MapTrailPoint?) -> String {
        guard let point else { return "—" }
        return Date(timeIntervalSince1970: Double(point.recordedAtMillis) / 1_000)
            .formatted(date: .omitted, time: .shortened)
    }

    private func roomCount(in space: IndoorSpace) -> Int {
        space.effectiveFloors.reduce(0) { $0 + $1.rooms.count }
    }

    /// 房间名列表：名称 + 非默认类型（kind）如实标出；楼层无房间时写「无房间」。
    private func roomNames(_ floor: IndoorFloor) -> String {
        guard !floor.rooms.isEmpty else { return "无房间" }
        return floor.rooms.map { room in
            room.kind.isEmpty || room.kind == "room" ? room.name : room.name + "（" + room.kind + "）"
        }.joined(separator: "、")
    }
}

/// 雷达 Canvas：只用既有 MapRadarMath 的距离/方位/刻度，把真实 blip 画到圆盘上。
private struct MapRadarCanvas: View {
    let snapshot: MapRadarLiveSnapshot

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 12
            for ring in 1...4 {
                let r = radius * CGFloat(ring) / 4
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(Path(ellipseIn: rect), with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)
            }
            var cross = Path()
            cross.move(to: CGPoint(x: center.x - radius, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - radius))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.stroke(cross, with: .color(.secondary.opacity(0.2)), lineWidth: 0.5)
            for blip in snapshot.blips {
                let fraction = min(1, blip.distanceMeters / max(1, snapshot.scaleMeters))
                let angle = blip.bearingDegrees * .pi / 180
                let x = center.x + sin(angle) * radius * CGFloat(fraction)
                let y = center.y - cos(angle) * radius * CGFloat(fraction)
                let dot = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                context.fill(Path(ellipseIn: dot), with: .color(.accentColor))
            }
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)),
                with: .color(.primary)
            )
        }
        .frame(height: 240)
        .accessibilityLabel("雷达：量程内 \(snapshot.blips.count) 个地点")
    }
}

/// 今日足迹折线：MapTrailPlot 归一化后的点投影到画布（不伪造轨迹，缺数据不画）。
private struct MapTrailPolyline: View {
    let points: [MapTrailPoint]

    var body: some View {
        let plot = MapTrailPlot.normalized(points)
        Canvas { context, size in
            guard !plot.isEmpty else { return }
            var path = Path()
            for (index, point) in plot.enumerated() {
                let cg = CGPoint(x: point.x * size.width, y: point.y * size.height)
                if index == 0 { path.move(to: cg) } else { path.addLine(to: cg) }
            }
            if plot.count > 1 {
                context.stroke(path, with: .color(.accentColor), lineWidth: 2)
            }
            for point in plot {
                let cg = CGPoint(x: point.x * size.width, y: point.y * size.height)
                context.fill(Path(ellipseIn: CGRect(x: cg.x - 2.5, y: cg.y - 2.5, width: 5, height: 5)), with: .color(.accentColor))
            }
        }
        .frame(height: 180)
        .accessibilityLabel("今日足迹折线：\(points.count) 个点")
    }
}

/// 地图场景快捷轻聊（对接 map_companion 1.0.0 `POST /map/api/scene/chat`，对齐 Android beta.6 MapStageChatComponents）。
struct MapQuickChatView: View {
    struct MessageItem: Identifiable, Equatable {
        let id = UUID()
        let isUser: Bool
        let text: String
    }

    let context: MapQuickChatContext
    let model: MapStageModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var messages: [MessageItem] = []
    @State private var isSending = false
    @State private var errorMessage: String?

    private var title: String {
        context.placeName.isEmpty ? "场景轻聊" : context.placeName
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !context.promptHint.isEmpty {
                            Text(context.promptHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        if messages.isEmpty {
                            Text("在当前地图场景里轻声对伙伴说句话吧。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
                                .frame(maxWidth: .infinity, alignment: .center)
                        } else {
                            ForEach(messages) { item in
                                HStack {
                                    if item.isUser { Spacer(minLength: 36) }
                                    Text(item.text)
                                        .font(.subheadline)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(
                                            item.isUser ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        )
                                    if !item.isUser { Spacer(minLength: 36) }
                                }
                            }
                        }
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(16)
                }

                Divider()
                HStack(spacing: 8) {
                    TextField("在场景里轻声说…", text: $draft, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        Task { await send() }
                    } label: {
                        if isSending {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "paperplane.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("发送场景轻聊")
                }
                .padding(12)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        draft = ""
        errorMessage = nil
        messages.append(MessageItem(isUser: true, text: text))
        isSending = true
        defer { isSending = false }
        do {
            let reply = try await model.sendSceneChat(message: text)
            messages.append(MessageItem(isUser: false, text: reply))
        } catch let err as GatewayError where err.isEndpointUnavailable {
            errorMessage = "当前服务端尚未开启 /map/api/scene/chat 场景轻聊接口。"
        } catch {
            errorMessage = "发送失败：\(error.localizedDescription)"
        }
    }
}

/// 系统分享面板（UIActivityViewController）；与 Android ACTION_SEND chooser 对应。
/// Android 的 EXTRA_TITLE 在 iOS 无公开等价物（UIActivityViewController 没有 subject 公开 API），故不传标题。
struct MapPostcardShareView: UIViewControllerRepresentable {
    let share: MapPostcardShare

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [share.fileURL], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
