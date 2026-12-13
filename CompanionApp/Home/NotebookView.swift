import Foundation
import Observation
import PhotosUI
import SwiftUI
import UIKit
import CompanionKit

/// 手记与瞬间状态机（对接本机 SQLite `diary_entries` 与 7.5.10 `POST /moment`）。
@MainActor
@Observable
final class NotebookModel {
    private(set) var entries: [DiaryEntry] = []
    private(set) var isLoading = false
    private(set) var isSyncing = false
    private(set) var statusBanner: String?
    var filter: NotebookPolicy.Filter = .all
    var searchText = ""

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let repository: (any DiaryEntryRepository)?
    private let client: GatewayClient

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        repository: (any DiaryEntryRepository)?
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.repository = repository
        let store = tokenStore
        self.client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
    }

    var visibleEntries: [DiaryEntry] {
        NotebookPolicy.filterAndSort(entries, filter: filter, query: searchText)
    }

    var syncedCount: Int { entries.filter { $0.syncedAt != nil }.count }
    var localOnlyCount: Int { entries.filter { $0.syncedAt == nil }.count }

    func load() async {
        guard let repository else {
            entries = []
            statusBanner = "本机数据库未就绪，手记暂不可用"
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await repository.all()
        } catch {
            statusBanner = "读取手记失败：\(error.localizedDescription)"
        }
    }

    /// 保存手记/瞬间（支持文字 / 图片 / CEP v2 语音直录）到本地 SQLite，并按选择同步至 `POST /moment`。
    func saveEntry(
        existing: DiaryEntry?,
        title: String,
        content: String,
        moodEmoji: String,
        tagsCSV: String,
        locationLabel: String,
        photoJPEG: Data?,
        voiceAudioM4A: Data? = nil,
        voiceDurationSec: Double? = nil,
        syncNow: Bool,
        pinToMap: Bool
    ) async {
        guard let repository else {
            statusBanner = "本机数据库未就绪，无法保存"
            return
        }
        let now = Date()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVoice = (voiceAudioM4A?.isEmpty == false)
        guard !cleanTitle.isEmpty || !cleanContent.isEmpty || hasVoice else {
            statusBanner = "请先写一点内容或录一段语音再保存"
            return
        }
        let voiceLabel = hasVoice ? "语音瞬间（\(Int(round(voiceDurationSec ?? 1)))秒）" : ""
        let finalTitle = !cleanTitle.isEmpty
            ? cleanTitle
            : (!cleanContent.isEmpty ? String(cleanContent.prefix(20)) : voiceLabel)
        let finalContent = !cleanContent.isEmpty ? cleanContent : voiceLabel
        let cleanLoc = locationLabel.trimmingCharacters(in: .whitespacesAndNewlines)

        var draft = existing ?? DiaryEntry(
            id: 0,
            title: finalTitle,
            content: finalContent,
            moodEmoji: moodEmoji,
            authorRole: "user",
            createdAt: now,
            updatedAt: now,
            tagsCSV: tagsCSV,
            weatherLabel: nil,
            locationLabel: cleanLoc.isEmpty ? nil : cleanLoc,
            imageURI: nil,
            audioURI: nil,
            isPinned: false,
            isDraft: !syncNow,
            syncedAt: nil,
            syncMomentID: nil
        )
        draft.title = finalTitle
        draft.content = finalContent
        draft.moodEmoji = moodEmoji
        draft.tagsCSV = tagsCSV
        draft.locationLabel = cleanLoc.isEmpty ? nil : cleanLoc
        draft.updatedAt = now

        do {
            var saved = try await repository.upsert(draft)
            if syncNow {
                saved = await syncToGateway(
                    saved,
                    photoJPEG: photoJPEG,
                    voiceAudioM4A: voiceAudioM4A,
                    voiceDurationSec: voiceDurationSec,
                    pinToMap: pinToMap
                )
            } else {
                statusBanner = "已保存为本机手记"
            }
            await load()
            _ = saved
        } catch {
            statusBanner = "保存失败：\(error.localizedDescription)"
        }
    }

    /// 手动把一条未同步手记推给网关 `POST /moment`。
    func syncEntry(_ entry: DiaryEntry) async {
        _ = await syncToGateway(entry, photoJPEG: nil, pinToMap: false)
        await load()
    }

    func togglePin(_ entry: DiaryEntry) async {
        guard let repository else { return }
        var updated = entry
        updated.isPinned.toggle()
        updated.updatedAt = Date()
        _ = try? await repository.upsert(updated)
        await load()
    }

    func delete(_ entry: DiaryEntry) async {
        guard let repository, entry.id > 0 else { return }
        do {
            try await repository.delete(id: entry.id)
            statusBanner = "已删除本机手记"
            await load()
        } catch {
            statusBanner = "删除失败：\(error.localizedDescription)"
        }
    }

    private func syncToGateway(
        _ entry: DiaryEntry,
        photoJPEG: Data?,
        voiceAudioM4A: Data? = nil,
        voiceDurationSec: Double? = nil,
        pinToMap: Bool
    ) async -> DiaryEntry {
        guard let repository else { return entry }
        isSyncing = true
        defer { isSyncing = false }

        var locPayload: MomentLocationPayload?
        if pinToMap, let fix = LocationShareController.shared.lastFix {
            locPayload = MomentLocationPayload(
                latitude: fix.latitude,
                longitude: fix.longitude,
                coordSystem: "wgs84",
                label: entry.locationLabel ?? ""
            )
        }
        let req = NotebookPolicy.makeMomentRequest(
            entry: entry,
            photoJPEG: photoJPEG,
            voiceAudioM4A: voiceAudioM4A,
            voiceDurationSec: voiceDurationSec,
            pinToMap: pinToMap,
            deliverToChat: true,
            location: locPayload
        )
        let key = "moment-\(entry.id)-\(Int(entry.updatedAt.timeIntervalSince1970))"
        do {
            let res = try await client.uploadMoment(req, idempotencyKey: key)
            let updated = NotebookPolicy.applyingSyncResult(res, to: entry, syncedAt: Date())
            if res.isSavedLocalOnly {
                statusBanner = "已保存在本机（服务端未开启 /moment，未同步）"
                return entry
            }
            let persisted = (try? await repository.upsert(updated)) ?? updated
            statusBanner = (res.pinnedToMap == true)
                ? "已同步给伙伴，并钉在陪伴地图上"
                : "已同步给伙伴"
            return persisted
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let p = GatewayErrorText.presentation(for: error, context: .status)
            statusBanner = "已存本机；同步失败（\(p.title)）"
            return entry
        }
    }
}

/// 手记与瞬间主页面（Android `NotebookScreen` + `MomentSnapSheet` 合并原生体验）。
struct NotebookView: View {
    @State private var model: NotebookModel
    @State private var showingEditor = false
    @State private var editingEntry: DiaryEntry?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        repository: (any DiaryEntryRepository)?
    ) {
        _model = State(initialValue: NotebookModel(
            config: config,
            tokenStore: tokenStore,
            repository: repository
        ))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summaryHeader
                Picker("筛选", selection: $model.filter) {
                    ForEach(NotebookPolicy.Filter.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if let banner = model.statusBanner, !banner.isEmpty {
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                if model.isLoading {
                    ProgressView("正在读取本机手记…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else if model.visibleEntries.isEmpty {
                    emptyState
                } else {
                    ForEach(model.visibleEntries, id: \.id) { entry in
                        entryCard(entry)
                    }
                }
            }
            .padding(16)
        }
        .searchable(text: $model.searchText, prompt: "搜索标题、正文、标签或地点")
        .navigationTitle("手记与瞬间")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingEntry = nil
                    showingEditor = true
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("写手记或瞬间")
            }
        }
        .task { await model.load() }
        .refreshable { await model.load() }
        .sheet(isPresented: $showingEditor) {
            NoteEditorSheet(existing: editingEntry, isSyncing: model.isSyncing) { title, content, mood, tags, loc, jpeg, voiceData, voiceDur, syncNow, pinToMap in
                Task {
                    await model.saveEntry(
                        existing: editingEntry,
                        title: title,
                        content: content,
                        moodEmoji: mood,
                        tagsCSV: tags,
                        locationLabel: loc,
                        photoJPEG: jpeg,
                        voiceAudioM4A: voiceData,
                        voiceDurationSec: voiceDur,
                        syncNow: syncNow,
                        pinToMap: pinToMap
                    )
                    showingEditor = false
                }
            }
        }
    }

    private var summaryHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("共 \(model.entries.count) 条记录")
                    .font(.headline)
                Text("已同步 \(model.syncedCount) 条 · 仅本机 \(model.localOnlyCount) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                editingEntry = nil
                showingEditor = true
            } label: {
                Label("记一笔", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "book.pages")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("还没有手记或瞬间")
                .font(.headline)
            Text("随手记下此刻的心情、照片或日常片段，可保存在本机并一键同步给伙伴。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func entryCard(_ entry: DiaryEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let mood = entry.moodEmoji, !mood.isEmpty {
                    Text(mood)
                }
                if entry.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
                Text(entry.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(entry.syncedAt != nil ? "已同步" : "仅本机")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (entry.syncedAt != nil ? Color.green.opacity(0.16) : Color(.tertiarySystemFill)),
                        in: Capsule()
                    )
                    .foregroundStyle(entry.syncedAt != nil ? Color.green : Color.secondary)
            }

            if !entry.content.isEmpty {
                Text(entry.content)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }

            HStack(spacing: 8) {
                Text(Self.dateText(entry.updatedAt > entry.createdAt ? entry.updatedAt : entry.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if let loc = entry.locationLabel, !loc.isEmpty {
                    Label(loc, systemImage: "mappin")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if entry.syncedAt == nil {
                    Button("同步给伙伴") {
                        Task { await model.syncEntry(entry) }
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .disabled(model.isSyncing)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            editingEntry = entry
            showingEditor = true
        }
        .contextMenu {
            Button(entry.isPinned ? "取消置顶" : "置顶") {
                Task { await model.togglePin(entry) }
            }
            if entry.syncedAt == nil {
                Button("同步到伙伴 (/moment)") {
                    Task { await model.syncEntry(entry) }
                }
            }
            Button("删除", role: .destructive) {
                Task { await model.delete(entry) }
            }
        }
    }

    private static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }
}

/// 新建 / 编辑手记与瞬间表单（支持系统 PhotosPicker 选图压缩 JPEG、心情与「钉在地图」）。
private struct NoteEditorSheet: View {
    let existing: DiaryEntry?
    let isSyncing: Bool
    let onSave: (String, String, String, String, String, Data?, Data?, Double?, Bool, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var content: String
    @State private var moodEmoji: String
    @State private var tagsCSV: String
    @State private var locationLabel: String
    @State private var syncNow = true
    @State private var pinToMap = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var photoJPEG: Data?
    @State private var voiceRecorder = MomentVoiceRecorder()

    init(
        existing: DiaryEntry?,
        isSyncing: Bool,
        onSave: @escaping (String, String, String, String, String, Data?, Data?, Double?, Bool, Bool) -> Void
    ) {
        self.existing = existing
        self.isSyncing = isSyncing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _content = State(initialValue: existing?.content ?? "")
        _moodEmoji = State(initialValue: existing?.moodEmoji ?? "🌿")
        _tagsCSV = State(initialValue: existing?.tagsCSV ?? "")
        _locationLabel = State(initialValue: existing?.locationLabel ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("心情") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(NotebookPolicy.moodOptions) { opt in
                                Button {
                                    moodEmoji = opt.emoji
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(opt.emoji)
                                        Text(opt.label).font(.caption)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        moodEmoji == opt.emoji ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("内容") {
                    TextField("标题（可选，留空自动取正文开头）", text: $title)
                    TextEditor(text: $content)
                        .frame(minHeight: 110)
                    TextField("地点备注（可选）", text: $locationLabel)
                    TextField("标签（逗号分隔，如 日常,散步）", text: $tagsCSV)
                }

                Section {
                    HStack(spacing: 12) {
                        Button {
                            Task { await voiceRecorder.toggleRecording() }
                        } label: {
                            Label(
                                voiceRecorder.isRecording
                                    ? "停止录制（\(Int(voiceRecorder.elapsedSeconds))s）"
                                    : (voiceRecorder.recordedData == nil ? "录制一段语音给她" : "重新录制"),
                                systemImage: voiceRecorder.isRecording ? "stop.circle.fill" : "mic.circle.fill"
                            )
                            .foregroundStyle(voiceRecorder.isRecording ? Color.red : Color.accentColor)
                        }
                        Spacer()
                        if voiceRecorder.recordedData != nil && !voiceRecorder.isRecording {
                            Button {
                                voiceRecorder.togglePlayback()
                            } label: {
                                Label(
                                    voiceRecorder.isPlaying ? "停止" : "试听 \(Int(round(voiceRecorder.recordedDurationSec)))s",
                                    systemImage: voiceRecorder.isPlaying ? "pause.fill" : "play.fill"
                                )
                                .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                voiceRecorder.clear()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除语音")
                        }
                    }
                    if let voiceErr = voiceRecorder.errorMessage, !voiceErr.isEmpty {
                        Text(voiceErr)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("语音瞬间（可选）")
                } footer: {
                    Text("录制的语音通过 CEP v2 直接发给伴侣，服务端自动转写并支持同步钉在陪伴地图上。")
                }

                Section("瞬间配图（可选）") {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label(photoJPEG == nil ? "从相册选一张照片" : "已选照片（点击更换）", systemImage: "photo")
                    }
                    if let photoJPEG, let uiImage = UIImage(data: photoJPEG) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Button("移除照片", role: .destructive) {
                            self.photoJPEG = nil
                            self.selectedPhotoItem = nil
                        }
                        .font(.caption)
                    }
                }

                Section("同步选项") {
                    Toggle("同时发给伙伴（POST /moment）", isOn: $syncNow)
                    if syncNow {
                        Toggle("在陪伴地图上钉一个瞬间标记", isOn: $pinToMap)
                    }
                }
            }
            .navigationTitle(existing == nil ? "记一笔手记 / 瞬间" : "编辑手记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        voiceRecorder.clear()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSyncing ? "保存中…" : "保存") {
                        voiceRecorder.stopRecording()
                        voiceRecorder.stopPlayback()
                        HapticEngine.shared.playSignature(.warmHeartbeat)
                        onSave(
                            title,
                            content,
                            moodEmoji,
                            tagsCSV,
                            locationLabel,
                            photoJPEG,
                            voiceRecorder.recordedData,
                            voiceRecorder.recordedData != nil ? voiceRecorder.recordedDurationSec : nil,
                            syncNow,
                            pinToMap
                        )
                    }
                    .disabled(
                        isSyncing || voiceRecorder.isRecording || (
                            title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && voiceRecorder.recordedData == nil
                        )
                    )
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let raw = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: raw) {
                        photoJPEG = Self.compressJPEG(image, maxDimension: 1080)
                    }
                }
            }
        }
    }

    private static func compressJPEG(_ image: UIImage, maxDimension: CGFloat) -> Data? {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.72)
    }
}
