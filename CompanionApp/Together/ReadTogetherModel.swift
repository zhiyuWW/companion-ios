import Foundation
import Observation
import CompanionKit

/// 一起读 App 层状态机（@Observable @MainActor）：建房 → 房间 WS → 本地 txt/markdown/epub 共读 + 双向同步。
///
/// 上游序列（D8）：
/// 1. 建房：Android `ReadTogetherViewModel.kt:260` `createTogetherRoom("novel")`；失败时仍允许读本机电子书
///    （`ReadTogetherViewModel.kt:262-266` 文案「仍可阅读本机电子书」）。
/// 2. 本地导入：`ReadTogetherScreen.kt:201-205` documentPicker（`ActivityResultContracts.OpenDocument`）→
///    `LocalBookImporter` 解码/切章；iOS 用 SwiftUI `.fileImporter`（底层 `UIDocumentPicker`）+
///    `TogetherBookImporter.importBook`（Kit 内按扩展名分派：txt/markdown 切章、epub 走零依赖 EPUB 读取器）。
/// 3. 上行：翻章 `novel_chapter_request`（`TogetherSocketClient.kt:470-484`）、进度 `novel_progress`
///    （`:486-501`，上游按 800ms 去抖并在可见段落变化时发，`ReadTogetherViewModel.kt:643-668`）。
/// 4. 下行：`novel_library` / `novel_chapter` / `novel_state`（`NovelProtocolModels.kt:36-120`、
///    `ReadTogetherViewModel.kt:353-385`）；远端翻章用 `ReadSyncMachine` 跟随。
///
/// 帧编解码、章节切分/EPUB 解析全部在 CompanionKit（纯逻辑），本 Model 只做状态与 IO。
/// EPUB 的导入在 Kit 层映射成同一 `ImportedChapter` 章节模型（见 `TogetherBookImporter`）。
@MainActor
@Observable
final class ReadTogetherModel {
    /// 页面阶段。
    enum Phase: Equatable {
        case idle
        case creatingRoom
        case connecting
        case reading
        case failed(String)
    }

    /// 进度上行去抖（毫秒），对齐上游 `PROGRESS_SYNC_DEBOUNCE_MS = 800`。
    static let progressDebounce: UInt64 = 800_000_000

    private(set) var phase: Phase = .idle
    private(set) var companionName = "陪伴伙伴"
    private(set) var localBook: ImportedBook?
    private(set) var serverBooks: [TogetherNovelBook] = []
    private(set) var activeServerBook: TogetherNovelBook?
    private(set) var serverChapter: TogetherNovelChapter?
    private(set) var chapterIndex = 0
    private(set) var isConnected = false
    private(set) var isImporting = false
    private(set) var statusNote = "正在创建一起读房间…"
    private(set) var errorText: String?
    /// 远端要求滚动到的段落 + 递增令牌（View 监听令牌做一次滚动）。
    private(set) var scrollTargetParagraph = 0
    private(set) var scrollGeneration = 0

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let client: GatewayClient
    private let socket = TogetherSocket()
    private var machine: ReadSyncMachine
    private var roomURL: String?
    private var resumeToken: String?
    private var started = false
    private var progressTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var progressSequence = 0
    private var navigationSequence = 0
    /// 一起读阅读体验设置（字号/行距/字体/纸纹/护眼/滚屏），本机 UserDefaults 持久化（M48）。
    private(set) var readerSettings: ReaderSettings
    private let readerSettingsStore: ReaderSettingsStore
    /// 本机续读记录（最近优先，最多 5 本；只写 UserDefaults，不进 SQLite、不动迁移）。
    private(set) var recentResumes: [ReadResumeEntry]
    /// SQLite v6 本机持久书架（导入过的 txt/md/epub 直接一键打开续读）。
    private(set) var savedShelfBooks: [LocalBookRecord] = []
    private var activeLocalBookID: String?
    private let resumeStore: ReadResumeStore
    private var resumeTask: Task<Void, Never>?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        readerSettingsStore: ReaderSettingsStore = ReaderSettingsStore(),
        resumeStore: ReadResumeStore = ReadResumeStore()
    ) {
        self.config = config
        self.tokenStore = tokenStore
        let store = tokenStore
        self.client = GatewayClient(baseURL: config.baseURL, tokenProvider: { await store.read().accessToken })
        self.machine = ReadSyncMachine()
        self.readerSettingsStore = readerSettingsStore
        self.readerSettings = readerSettingsStore.load()
        self.resumeStore = resumeStore
        self.recentResumes = resumeStore.load()
        Task { @MainActor [weak self] in await self?.reloadLocalShelf() }
    }

    // MARK: - 阅读体验设置（M48；上游 ReadTogetherScreen.kt:1201-1335 的排版/护眼 sheet）

    func saveReaderSettings(_ settings: ReaderSettings) {
        let updated = settings.sanitized()
        guard updated != readerSettings else { return }
        readerSettings = updated
        readerSettingsStore.save(updated)
    }

    // MARK: - 展示投影

    var bookTitle: String {
        activeServerBook?.title ?? localBook?.title ?? "未导入书籍"
    }

    var chapterTitle: String {
        if let serverChapter { return serverChapter.chapterTitle }
        if let localBook, localBook.chapters.indices.contains(chapterIndex) {
            return localBook.chapters[chapterIndex].title
        }
        return "未选择章节"
    }

    var paragraphs: [String] {
        if let serverChapter { return serverChapter.paragraphs }
        if let localBook, localBook.chapters.indices.contains(chapterIndex) {
            return localBook.chapters[chapterIndex].paragraphs
        }
        return []
    }

    var chapterCount: Int {
        if let serverChapter { return max(serverChapter.chapterCount, activeServerBook?.chapterCount ?? 0) }
        return localBook?.chapters.count ?? 0
    }

    var hasBook: Bool { localBook != nil || activeServerBook != nil }

    var tocItems: [TogetherNovelTOCItem] {
        if let serverChapter { return serverChapter.chapters }
        return localBook?.chapters.enumerated().map {
            TogetherNovelTOCItem(index: $0.offset, title: $0.element.title)
        } ?? []
    }

    var progressLabel: String {
        guard chapterCount > 0 else { return "" }
        return "第 \(chapterIndex + 1) / \(chapterCount) 章"
    }

    // MARK: - 本机续读（只写 UserDefaults；恢复失败静默回退默认位置）

    /// 最近一条续读记录（跨书，供「继续上次阅读」入口）。
    var lastResume: ReadResumeEntry? { recentResumes.first }

    /// 当前书有可续读位置、且与当前位置不同（入口才显示）。
    var resumableProgress: ReadResumeEntry? {
        guard let entry = recentResumes.first(where: { $0.bookKey == bookID }) else { return nil }
        guard entry.chapterIndex != chapterIndex || entry.paragraphIndex != machine.paragraphIndex else { return nil }
        return entry
    }

    /// 是否显示「继续上次阅读」入口：有记录，且（有可续读位置 或 尚未载入任何书）。
    var showsContinueReadingEntry: Bool {
        guard lastResume != nil else { return false }
        return resumableProgress != nil || !hasBook
    }

    /// 继续上次阅读：同书跳转；不同书/章节越界如实说明并静默回退，不崩溃。
    func continueLastReading() async {
        guard let entry = lastResume else {
            statusNote = "本机还没有续读记录"
            return
        }
        guard hasBook, entry.bookKey == bookID else {
            statusNote = "上次读到《\(entry.bookTitle)》\(entry.locationSummary)；本机只记位置、不保存书籍文件，请先导入同一本书再继续"
            return
        }
        guard let chapter = ReadResumePolicy.resolvedChapter(entry, chapterCount: chapterCount) else {
            statusNote = "续读位置已超出当前书目章节，已停在默认位置"
            return
        }
        if chapter != chapterIndex {
            await goToChapter(chapter)
            guard chapterIndex == chapter else { return }
        }
        let paragraph = ReadResumePolicy.clampedParagraph(entry.paragraphIndex, paragraphCount: paragraphs.count)
        machine.noteLocal(chapter: chapter, paragraph: paragraph)
        nudgeScroll(to: paragraph)
        persistResume(chapter: chapter, paragraph: paragraph)
        statusNote = "已继续上次阅读：第 \(chapter + 1) 章"
        if isConnected {
            await sendProgress()
        }
    }

    // MARK: - 生命周期

    /// 建房 + 建连。失败不阻塞本地阅读（上游同行为）。
    func start() async {
        guard !started else { return }
        started = true
        errorText = nil
        phase = .creatingRoom
        statusNote = "正在创建一起读房间…"
        do {
            let request = RoomCreateRequest(
                mode: TogetherMode.novel.rawValue,
                client: "ios_native",
                requestId: WatchTogetherModel.makeRequestID()
            )
            let response = try await client.roomCreate(request)
            guard let url = response.url, !url.isEmpty else { throw ReadTogetherError.missingRoomURL }
            roomURL = url
            phase = .connecting
            statusNote = "正在连接房间…"
            await connect()
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let message = Self.message(for: error)
            isConnected = false
            phase = .reading
            statusNote = "在线共读未就绪（\(message)），仍可阅读本机电子书"
            errorText = nil
        }
    }

    private func connect() async {
        guard let roomURL else { return }
        await socket.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in await self?.handle(event) }
        }
        do {
            let token = try await tokenStore.read().accessToken
            let ready = try await socket.connect(roomURL: roomURL, sessionToken: token, resumeToken: resumeToken)
            if let name = ready.companionName, !name.isEmpty { companionName = name }
            if let resume = ready.resumeToken, !resume.isEmpty { resumeToken = resume }
            isConnected = true
            phase = .reading
            statusNote = hasBook
                ? "房间已连接 · 翻章与段落进度会同步给对方"
                : "房间已连接 · 导入本机 txt/markdown/epub 或选择对方书库开始共读"
            await refreshServerLibrary()
        } catch {
            isConnected = false
            phase = .reading
            statusNote = "房间连接失败（\(Self.message(for: error))）· 仍可阅读本机电子书"
        }
    }

    /// 离开房间：停止去抖、关 WS。
    func leave() async {
        resumeTask?.cancel()
        resumeTask = nil
        if hasBook {
            persistResume(chapter: chapterIndex, paragraph: machine.paragraphIndex)
        }
        progressTask?.cancel()
        progressTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        await socket.close()
        isConnected = false
        started = false
        phase = .idle
    }

    // MARK: - 本地导入

    /// 导入本地 txt / markdown / epub；读完即释放 security-scoped 资源。
    /// 解析失败时展示 `EPUBError.userMessage`（中文文案），不暴露英文 case 名。
    func importBook(at url: URL) async {
        isImporting = true
        defer { isImporting = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let book = try TogetherBookImporter.importBook(data: data, fileName: url.lastPathComponent)
            if let savedRecord = await PersistenceTrioSupport.persistLocalBook(data: data, originalFileName: url.lastPathComponent, book: book) {
                activeLocalBookID = savedRecord.id
                await reloadLocalShelf()
            }
            flushPendingResume()
            localBook = book
            activeServerBook = nil
            serverChapter = nil
            chapterIndex = 0
            errorText = nil
            // 重进同一本书时自动恢复上次位置；越界/无记录一律静默回落默认位置。
            let restored = restoreResumeIfAvailable()
            statusNote = restored
                ? "已导入《\(book.title)》· 已继续上次阅读（第 \(chapterIndex + 1) 章）"
                : "已导入《\(book.title)》· 共 \(book.chapters.count) 章"
            if !restored {
                nudgeScroll(to: 0)
                machine.noteLocal(chapter: 0, paragraph: 0)
            }
            if isConnected { await sendProgress() }
        } catch {
            errorText = Self.message(forImport: error)
        }
    }


    func reloadLocalShelf() async {
        savedShelfBooks = await PersistenceTrioSupport.loadLocalBooks()
    }

    /// 直接从本机 SQLite 书架打开已存书目并自动恢复到上次章节/段落。
    func openSavedLocalBook(_ record: LocalBookRecord) async {
        guard let data = PersistenceTrioSupport.readStoredBookData(record) else {
            errorText = "本机书架文件已丢失，请重新导入《\(record.title)》"
            return
        }
        isImporting = true
        defer { isImporting = false }
        do {
            let book = try TogetherBookImporter.importBook(data: data, fileName: record.fileName)
            flushPendingResume()
            localBook = book
            activeLocalBookID = record.id
            activeServerBook = nil
            serverChapter = nil
            chapterIndex = min(max(0, record.chapterIndex), max(0, book.chapters.count - 1))
            errorText = nil
            statusNote = "已从本机书架打开《\(book.title)》· 第 \(chapterIndex + 1) 章"
            nudgeScroll(to: record.paragraphIndex)
            machine.noteLocal(chapter: chapterIndex, paragraph: record.paragraphIndex)
            if isConnected { await sendProgress() }
        } catch {
            errorText = Self.message(forImport: error)
        }
    }

    func deleteSavedLocalBook(_ record: LocalBookRecord) async {
        await PersistenceTrioSupport.deleteLocalBook(record)
        await reloadLocalShelf()
    }

    /// 文件选择器失败（不是解码错误）。
    func reportImportFailure(_ error: Error) {
        let text = (error as NSError).localizedDescription
        errorText = text.isEmpty ? "文件导入失败" : "文件导入失败：\(text)"
    }

    // MARK: - 翻章 / 进度

    func nextChapter() async { await goToChapter(chapterIndex + 1) }
    func previousChapter() async { await goToChapter(chapterIndex - 1) }

    /// 翻章：本地书直接换章；在线书先请求 `novel_chapter_request`。两端都上行进度。
    func goToChapter(_ index: Int) async {
        guard chapterCount > 0 else { return }
        let target = min(max(0, index), chapterCount - 1)
        guard target != chapterIndex else { return }
        guard activeServerBook == nil || isConnected else {
            statusNote = "房间未连接，无法加载其他章节；仍可阅读当前章节"
            return
        }
        chapterIndex = target
        if let id = activeLocalBookID { PersistenceTrioSupport.updateLocalBookProgress(id: id, chapterIndex: target, paragraphIndex: 0) }
        serverChapter = nil
        machine.noteLocal(chapter: target, paragraph: 0)
        nudgeScroll(to: 0)
        if activeServerBook != nil, isConnected {
            navigationSequence += 1
            try? await socket.send(.novelChapterRequest(
                bookID: bookID, chapterIndex: target, navigationSequence: navigationSequence))
            statusNote = "正在请求第 \(target + 1) 章…"
        } else {
            statusNote = "第 \(target + 1) / \(chapterCount) 章"
        }
        persistResume(chapter: target, paragraph: 0)
        if isConnected { await sendProgress() }
    }

    /// 可见段落变化（View 的 scrollPosition 回调）：800ms 去抖后上行 `novel_progress`。
    func noteVisibleParagraph(_ index: Int) {
        guard index >= 0, index < paragraphs.count else { return }
        guard index != machine.paragraphIndex || machine.chapterIndex != chapterIndex else { return }
        machine.noteLocal(chapter: chapterIndex, paragraph: index)
        scheduleResumeSave(chapter: chapterIndex, paragraph: index)
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: ReadTogetherModel.progressDebounce)
            guard !Task.isCancelled else { return }
            await self?.sendProgress()
        }
    }

    func refreshServerLibrary() async {
        guard isConnected else { return }
        do {
            try await socket.send(.novelLibraryRequest)
        } catch {
            if isConnected { statusNote = "未能请求在线书库，请重试" }
        }
    }

    /// 打开对方书库里的在线书（第 0 章）。
    func openServerBook(_ book: TogetherNovelBook) async {
        guard isConnected else {
            statusNote = "房间未连接，无法打开在线书；请连接后重试"
            return
        }
        flushPendingResume()
        localBook = nil
        errorText = nil
        activeServerBook = book
        serverChapter = nil
        // 本机续读：同一本在线书有记录则从上次章节开始（章节上限已知时做越界校验）。
        var resumedChapter = 0
        if let entry = recentResumes.first(where: { $0.bookKey == book.id }) {
            if book.chapterCount > 0 {
                resumedChapter = ReadResumePolicy.resolvedChapter(entry, chapterCount: book.chapterCount) ?? 0
            } else {
                resumedChapter = max(0, entry.chapterIndex)
            }
        }
        chapterIndex = resumedChapter
        nudgeScroll(to: 0)
        statusNote = "正在请求《\(book.title)》第 \(resumedChapter + 1) 章…"
        navigationSequence += 1
        do {
            try await socket.send(.novelOpen(bookID: book.id, chapterIndex: resumedChapter, navigationSequence: navigationSequence))
        } catch {
            guard activeServerBook?.id == book.id else { return }
            statusNote = "未能发送开书请求，请重新选择书籍"
        }
    }

    // MARK: - 下行事件

    private func handle(_ event: TogetherSocket.Event) async {
        switch event {
        case .closed:
            handleConnectionLost()
        case .server(let serverEvent):
            switch serverEvent {
            case .ready(let frame):
                if let name = frame.companionName, !name.isEmpty { companionName = name }
                if let resume = frame.resumeToken, !resume.isEmpty { resumeToken = resume }
            case .mediaReady:
                // 一起读房间不使用一起看的 media_ready（R6：未知/跨界帧静默忽略，不伪造行为）。
                break
            case .novelLibrary(let books):
                serverBooks = books
                if books.isEmpty {
                    statusNote = "在线书库暂时没有书籍，可导入本机书籍阅读"
                } else {
                    statusNote = "对方书库有 \(books.count) 本书 · 点选即可在线共读"
                }
            case .novelChapter(let chapter):
                applyServerChapter(chapter)
            case .novelState(let progress):
                await applyRemoteProgress(progress)
            case .notice(let notice):
                statusNote = notice.message
            case .error(let notice):
                errorText = notice.message
            case .hangup:
                isConnected = false
                statusNote = "对方已离开房间 · 仍可阅读本机电子书"
            case .playbackSync, .watchComment, .commentaryAudio, .ttsFallback, .stopAudio, .companionSpeaking, .modeChanged, .pong, .unknown:
                // 一起读房间不使用这些事件：静默忽略（R6）。
                break
            }
        }
    }

    private func applyServerChapter(_ chapter: TogetherNovelChapter) {
        if activeServerBook == nil, !chapter.bookID.isEmpty {
            activeServerBook = serverBooks.first(where: { $0.id == chapter.bookID })
                ?? TogetherNovelBook(id: chapter.bookID, title: chapter.bookTitle)
        }
        serverChapter = chapter
        chapterIndex = chapter.chapterIndex
        machine.noteLocal(chapter: chapter.chapterIndex, paragraph: chapter.paragraphIndex)
        nudgeScroll(to: chapter.paragraphIndex)
        persistResume(chapter: chapter.chapterIndex, paragraph: chapter.paragraphIndex)
        statusNote = "已同步《\(chapter.bookTitle)》· \(chapter.chapterTitle)"
    }

    /// 远端进度：`ReadSyncMachine` 裁决；章节变化 → 在线书请求新章，本地书按索引跟随。
    private func applyRemoteProgress(_ progress: TogetherNovelProgress) async {
        guard hasBook else { return }
        if activeServerBook == nil, let localBook,
           !localBook.chapters.indices.contains(progress.chapterIndex) {
            statusNote = "对方的章节不在本机书目中，已保留当前阅读位置"
            return
        }
        let chapterChanged = machine.applyRemote(progress)
        chapterIndex = progress.chapterIndex
        if chapterChanged {
            if activeServerBook != nil {
                serverChapter = nil
                if isConnected {
                    navigationSequence += 1
                    try? await socket.send(.novelChapterRequest(
                        bookID: bookID, chapterIndex: progress.chapterIndex, navigationSequence: navigationSequence))
                }
            } else {
                serverChapter = nil
                statusNote = "已跟随对方翻到第 \(progress.chapterIndex + 1) 章"
            }
        }
        nudgeScroll(to: progress.paragraphIndex)
    }

    private func handleConnectionLost() {
        guard isConnected, phase == .reading else { return }
        isConnected = false
        statusNote = "房间连接中断 · 正在尝试恢复（本机阅读不受影响）"
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let backoff = ReconnectBackoff()
            var attempt = 1
            while !Task.isCancelled, attempt <= 5 {
                let delay = backoff.delay(attempt: attempt, jitterFraction: 0)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { return }
                do {
                    let token = try await self.tokenStore.read().accessToken
                    let ready = try await self.socket.connect(
                        roomURL: self.roomURL ?? "", sessionToken: token, resumeToken: self.resumeToken)
                    self.resumeToken = ready.resumeToken ?? self.resumeToken
                    self.isConnected = true
                    self.statusNote = "已重新连接房间"
                    await self.refreshServerLibrary()
                    return
                } catch {
                    attempt += 1
                }
            }
            if !Task.isCancelled { self.statusNote = "房间连接未能恢复 · 仍可阅读本机电子书" }
        }
    }

    // MARK: - 上行

    private var bookID: String {
        if let activeServerBook { return activeServerBook.id }
        if let localBook { return "local:" + localBook.title }
        return ""
    }

    private func sendProgress() async {
        guard isConnected, !bookID.isEmpty else { return }
        progressSequence += 1
        let progress = TogetherNovelProgress(
            bookID: bookID, chapterIndex: chapterIndex, paragraphIndex: machine.paragraphIndex)
        try? await socket.send(.novelProgress(progress, sequence: progressSequence))
    }

    /// 恢复上次位置：命中当前书且章节合法才恢复；任何越界/缺失返回 false（调用方用默认位置）。
    private func restoreResumeIfAvailable() -> Bool {
        guard let entry = recentResumes.first(where: { $0.bookKey == bookID }),
              let chapter = ReadResumePolicy.resolvedChapter(entry, chapterCount: chapterCount) else {
            return false
        }
        chapterIndex = chapter
        let paragraph = ReadResumePolicy.clampedParagraph(entry.paragraphIndex, paragraphCount: paragraphs.count)
        machine.noteLocal(chapter: chapter, paragraph: paragraph)
        nudgeScroll(to: paragraph)
        return true
    }

    private func flushPendingResume() {
        guard resumeTask != nil else { return }
        persistResume(chapter: chapterIndex, paragraph: machine.paragraphIndex)
    }

    /// 立即落盘续读位置（同书替换、最多 5 本；非敏感偏好，不含令牌）。
    private func persistResume(chapter: Int, paragraph: Int) {
        resumeTask?.cancel()
        resumeTask = nil
        guard hasBook, !bookID.isEmpty else { return }
        let entry = ReadResumeEntry(
            bookKey: bookID,
            bookTitle: bookTitle,
            chapterIndex: chapter,
            paragraphIndex: paragraph,
            updatedAt: Date().timeIntervalSince1970
        )
        recentResumes = ReadResumePolicy.recording(entry, into: recentResumes)
        resumeStore.save(recentResumes)
    }

    /// 段落滚动变化去抖 1s 再落盘（避免每段都写 UserDefaults）。
    private func scheduleResumeSave(chapter: Int, paragraph: Int) {
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.persistResume(chapter: chapter, paragraph: paragraph)
        }
    }

    private func nudgeScroll(to paragraph: Int) {
        scrollTargetParagraph = max(0, paragraph)
        scrollGeneration += 1
    }

    // MARK: - 文案

    static func makeRequestID() -> String { WatchTogetherModel.makeRequestID() }

    private static func message(for error: Error) -> String {
        if let error = error as? TogetherSocket.SocketError {
            switch error {
            case .handshakeTimeout: return "房间连接超时"
            case .handshakeRejected(let reason): return reason.isEmpty ? "房间握手被拒绝" : "房间握手被拒绝：\(reason)"
            case .invalidRoomURL, .invalidOrigin: return "房间地址无效"
            case .notConnected: return "房间连接已断开"
            case .sendFailed(let detail): return "发送失败：\(detail)"
            }
        }
        if let error = error as? ReadTogetherError {
            switch error {
            case .missingRoomURL: return "服务端未返回房间地址"
            }
        }
        if let gw = error as? GatewayError {
            switch gw {
            case .envelope(let f), .httpFailure(_, let f), .uncertain(let f):
                if let msg = f.message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty { return msg }
            case .httpStatus(_, let msg):
                if let msg = msg?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty { return msg }
            default: break
            }
        }
        let presentation = GatewayErrorText.presentation(for: error, context: .status)
        if let detail = presentation.detail, !detail.isEmpty {
            if detail.hasPrefix(presentation.title) { return detail }
            return presentation.title + "：" + detail
        }
        return presentation.title
    }

    private static func message(forImport error: Error) -> String {
        if let error = error as? EPUBError {
            return error.userMessage
        }
        if let error = error as? BookImportError {
            switch error {
            case .unsupportedEncoding: return "无法识别文件编码（支持 UTF-8 / GB18030 / UTF-16）"
            case .empty: return "文件没有可读正文"
            case .unreadable: return "文件读取失败"
            }
        }
        let text = (error as NSError).localizedDescription
        return text.isEmpty ? "导入失败" : "导入失败：\(text)"
    }
}

/// 一起读本地错误（不来自网关）。
enum ReadTogetherError: Error, Equatable {
    case missingRoomURL
}
