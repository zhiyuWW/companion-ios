import SwiftUI
import CompanionKit
import UniformTypeIdentifiers

/// 一起读页：导入本地 txt / markdown / epub → 按章阅读 → 翻章/进度双向同步；远端翻章自动跟随。
///
/// 上游对应 ReadTogetherScreen.kt：章节正文区 + 上一章/下一章（:548/:562）+ 章节目录
/// （:1162「章节目录（共 N 章）」）+ 文件选择器（:201-205）。
/// M48 补齐阅读体验：字号/行距/字体/纸纹/护眼暖光/自动滚屏（取值域与持久化在
/// CompanionKit/Together/ReaderSettings.swift），设置入口挂在本页工具栏（上游 :339-346），
/// 与目录按钮同一条工具栏，不新开孤立设置页。
///
/// 视觉沿用现有页面口径：系统字体、圆角卡片、语义色；纸纹 5 色来自 Kit 的 ReaderPaperPalette，
/// 经 DesignTokens.color(SRGBAColor) 转 SwiftUI Color（视图层不写 hex，见 docs/03 §2.6）。
struct ReadTogetherView: View {
    @State private var model: ReadTogetherModel
    @State private var showingImporter = false
    @State private var showingTOC = false
    @State private var showingReaderSettings = false
    /// iOS 18 ScrollPosition：既负责段落进度上报（viewID），也负责远端跟随与自动滚屏。
    @State private var scrollPosition = ScrollPosition(idType: Int.self)
    /// 正文字区的实测行宽（pt），供自动滚屏估算每段推进时长。
    @State private var readingWidth: CGFloat = 320
    @ScaledMetric(relativeTo: .body) private var bodyScale: CGFloat = 1
    @Environment(\.dismiss) private var dismiss

    init(config: GatewayConfig, tokenStore: any TokenStore) {
        _model = State(initialValue: ReadTogetherModel(config: config, tokenStore: tokenStore))
    }

    private var reader: ReaderSettings { model.readerSettings }
    private var renderedFontSize: CGFloat { reader.fontSize * bodyScale }
    private var paper: ReaderPaperPalette { reader.palette }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider().overlay(DesignTokens.color(paper.border))
                content
                Divider().overlay(DesignTokens.color(paper.border))
                footer
            }
            .background(DesignTokens.color(paper.background).ignoresSafeArea())
            .overlay {
                // 上游 :604-611：整屏 0x22FFAC41 暖光覆盖，纯视觉、不拦截点击。
                if reader.eyeCareFilter {
                    DesignTokens.color(ReaderSettings.eyeCareOverlay)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .navigationTitle("一起读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DesignTokens.color(paper.background), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(reader.paperTheme.isDark ? .dark : .light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("离开") {
                        Task {
                            await model.leave()
                            dismiss()
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await model.refreshServerLibrary() }
                    } label: {
                        Label("刷新在线书库", systemImage: "arrow.clockwise")
                    }
                    .disabled(!model.isConnected)
                    Button {
                        showingReaderSettings = true
                    } label: {
                        Image(systemName: "textformat.size")
                    }
                    .disabled(!model.hasBook)
                    .accessibilityLabel("阅读排版与护眼设置")
                    Button {
                        showingImporter = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .accessibilityLabel("导入本机书籍")
                }
            }
        }
        .task { await model.start() }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: importTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await model.importBook(at: url) }
            case .failure(let error):
                model.reportImportFailure(error)
            }
        }
        .onChange(of: scrollPosition.viewID(type: Int.self)) { _, newValue in
            if let newValue { model.noteVisibleParagraph(newValue) }
        }
        .onChange(of: model.scrollGeneration) { _, _ in
            guard model.paragraphs.indices.contains(model.scrollTargetParagraph) else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                scrollPosition.scrollTo(id: model.scrollTargetParagraph, anchor: .top)
            }
        }
        .task(id: autoScrollToken) { await runAutoScroll() }
        .sheet(isPresented: $showingTOC) {
            tocSheet
        }
        .sheet(isPresented: $showingReaderSettings) {
            ReaderSettingsSheet(model: model)
        }
    }

    private var importTypes: [UTType] {
        [UTType.plainText,
         UTType(filenameExtension: "md") ?? .plainText,
         UTType(filenameExtension: "markdown") ?? .plainText,
         UTType.epub]
    }

    // MARK: - 自动滚屏

    /// 开关/遮罩/书页变化时重启滚动循环（任一变化都会先取消上一轮 Task）。
    private var autoScrollToken: String {
        "\(reader.autoScroll)|\(showingTOC)|\(showingReaderSettings)|\(model.chapterIndex)|\(model.paragraphs.count)|\(renderedFontSize)|\(readingWidth)"
    }

    /// 逐段线性推进：每段时长 = 上游等效速度（2.2pt/45ms ≈ 48.9pt/s）下该段的滚动耗时。
    ///
    /// 上游是 LazyListState.scrollBy 的像素级连续滚动（ReadTogetherScreen.kt:239-246）；
    /// SwiftUI 侧要同时保住 viewID 驱动的段落进度上报（翻章进度同步 / 远端跟随），
    /// 因此按段落推进而非直接写像素偏移，节奏与上游同口径（估算公式在 Kit 内单测）。
    private func runAutoScroll() async {
        let settings = model.readerSettings
        guard settings.autoScroll, !showingTOC, !showingReaderSettings else { return }
        var anchor = scrollPosition.viewID(type: Int.self) ?? 0
        while !Task.isCancelled {
            let next = anchor + 1
            guard model.paragraphs.indices.contains(next) else { return }
            let dwell = ReaderAutoScroll.dwellSeconds(
                text: model.paragraphs[next],
                fontSize: renderedFontSize,
                lineSpacing: settings.lineSpacing,
                lineWidthPoints: Double(readingWidth)
            )
            withAnimation(.linear(duration: dwell)) {
                scrollPosition.scrollTo(id: next, anchor: .top)
            }
            try? await Task.sleep(for: .seconds(dwell))
            guard !Task.isCancelled else { return }
            anchor = scrollPosition.viewID(type: Int.self) ?? next
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(model.bookTitle, systemImage: "book.fill")
                    .font(.headline)
                    .foregroundStyle(DesignTokens.color(paper.textPrimary))
                Spacer(minLength: 8)
                if !model.tocItems.isEmpty {
                    Button {
                        showingTOC = true
                    } label: {
                        Label("目录", systemImage: "list.bullet")
                    }
                    .font(.footnote)
                }
            }
            if model.hasBook {
                Text(model.chapterTitle + " · " + model.progressLabel)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.color(paper.textSecondary))
            }
            Text(model.statusNote)
                .font(.caption)
                .foregroundStyle(model.isConnected ? DesignTokens.color(paper.textSecondary) : Color.orange)
                .accessibilityIdentifier("read-sync-status")
            // 本机续读入口：只记位置、不保存书籍文件；不同书时如实提示先导入。
            if model.showsContinueReadingEntry, let resume = model.lastResume {
                Button {
                    Task { await model.continueLastReading() }
                } label: {
                    Label(
                        "继续上次阅读：\(resume.bookTitle) · \(resume.locationSummary)",
                        systemImage: "bookmark.circle"
                    )
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("read-continue-last")
            }
            if let error = model.errorText, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !model.savedShelfBooks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本机书架（点击直接续读）")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DesignTokens.color(paper.textSecondary))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.savedShelfBooks) { saved in
                                Button {
                                    Task { await model.openSavedLocalBook(saved) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(saved.title).font(.caption.weight(.medium)).lineLimit(1)
                                        Text("第 \(saved.chapterIndex + 1)/\(max(saved.chapterCount, 1)) 章")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("移出书架", role: .destructive) {
                                        Task { await model.deleteSavedLocalBook(saved) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if !model.serverBooks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.serverBooks) { book in
                            Button {
                                Task { await model.openServerBook(book) }
                            } label: {
                                Text(book.title)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - 正文

    private var content: some View {
        GeometryReader { proxy in
            readerBody
                .onAppear { readingWidth = max(proxy.size.width - 40, 120) }
                .onChange(of: proxy.size.width) { _, newWidth in
                    readingWidth = max(newWidth - 40, 120)
                }
        }
    }

    @ViewBuilder
    private var readerBody: some View {
        if model.paragraphs.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.system(size: 40))
                    .foregroundStyle(DesignTokens.color(paper.textSecondary))
                Text(model.hasBook ? "正在加载章节…" : "还没有共读的书")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignTokens.color(paper.textPrimary))
                Text("从本机导入 txt / markdown / epub；txt 支持 UTF-8、GB18030、UTF-16 编码，epub 按 OPF spine 切章。导入后翻章与段落进度会同步给对方。本机只记录上次读到的位置（重进同一本书自动续读），不保存书籍文件。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.color(paper.textSecondary))
                    .multilineTextAlignment(.center)
                Button {
                    showingImporter = true
                } label: {
                    Label("导入本书", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(model.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                        Text(paragraph)
                            .font(bodyFont)
                            .lineSpacing(reader.lineSpacingExtra * bodyScale)
                            .foregroundStyle(DesignTokens.color(paper.textPrimary))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .scrollTargetLayout()
            }
            .scrollPosition($scrollPosition, anchor: .top)
        }
    }

    /// 正文字体：字号来自设置（14…24），衬线族对应上游「宋体」，
    /// DEFAULT/SANS 都落系统无衬线（上游 FontFamily.Default 与 SansSerif 同族）。
    private var bodyFont: Font {
        .system(size: renderedFontSize, design: reader.fontChoice.isSerif ? .serif : .default)
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 16) {
            Button {
                Task { await model.previousChapter() }
            } label: {
                Label("上一章", systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .disabled(!model.hasBook || model.chapterIndex <= 0)

            Spacer()

            if model.isImporting {
                ProgressView()
            }

            Spacer()

            Button {
                Task { await model.nextChapter() }
            } label: {
                Label("下一章", systemImage: "chevron.right")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .disabled(!model.hasBook || model.chapterIndex >= max(model.chapterCount - 1, 0))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - 目录

    private var tocSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(model.tocItems.enumerated()), id: \.offset) { _, item in
                    Button {
                        showingTOC = false
                        Task { await model.goToChapter(item.index) }
                    } label: {
                        HStack {
                            Text(item.title)
                                .foregroundStyle(item.index == model.chapterIndex ? Color.accentColor : Color.primary)
                            Spacer()
                            if item.index == model.chapterIndex {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("章节目录（共 \(model.tocItems.count) 章）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showingTOC = false }
                }
            }
        }
    }
}
