import SwiftUI
import CompanionKit

/// 游戏大厅（M3 首条主链）：游戏清单 → 创建房间 → 展示房间码/邀请链接 → 用房间码恢复房间。
///
/// 对局推进依赖服务端的同源 HTTP 房间页（vendor game/server.py:97-98、:189-201），
/// iOS 原生轮询/操作未接（技术债见 docs/05）；本页只呈现大厅与房间生命周期状态，不伪造对局结果。
struct GameLobbyView: View {
    @State private var model: GameLobbyModel
    @State private var joinCode = ""
    @State private var copiedHint: String?
    /// M44 A1：应用内 WKWebView 对局页（系统浏览器 Link 保留为兜底）。
    @State private var inAppRoom: GameLobbyModel.RoomInfo?
    /// M41：秒搜输入（本地即时过滤，不发请求）。
    @State private var searchText = ""
    @State private var gameStats: [GameStatRecord] = []
    @State private var showingJoinSheet = false
    @State private var showingStatsSheet = false
    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    /// M43：房间深链预填并自动加入（复用既有 join(code:) —— 房间码/链接两种形态都走同一条路）。
    private let initialRoomLink: GameRoomLink?
    /// M43：自动加入成功后交给上层推棋盘页（deep-link 入口，lobby 为 nil）。
    private let onDeepLinkBoard: (@MainActor (GameRoomLink) -> Void)?

    init(
        config: GatewayConfig,
        tokenStore: any TokenStore,
        initialRoomLink: GameRoomLink? = nil,
        onDeepLinkBoard: (@MainActor (GameRoomLink) -> Void)? = nil
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.initialRoomLink = initialRoomLink
        self.onDeepLinkBoard = onDeepLinkBoard
        _model = State(initialValue: GameLobbyModel(config: config, tokenStore: tokenStore))
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let room = model.room {
                    roomCard(room)
                }
                searchField
                categoryFilterRow
                gamesGridSection
                diaryCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .refreshable {
            await model.loadGames()
            gameStats = await GameStatsSupport.loadAll()
        }
        .navigationTitle("游戏大厅")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !gameStats.isEmpty {
                    Button {
                        showingStatsSheet = true
                    } label: {
                        Image(systemName: "trophy")
                    }
                    .accessibilityLabel("对局战绩")
                }
                Button {
                    showingJoinSheet = true
                } label: {
                    Image(systemName: "number.square")
                }
                .accessibilityLabel("房间码加入")
            }
        }
        .sheet(isPresented: $showingJoinSheet) {
            NavigationStack {
                ScrollView {
                    joinCard
                        .padding(16)
                }
                .navigationTitle("加入房间")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showingJoinSheet = false }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showingStatsSheet) {
            NavigationStack {
                ScrollView {
                    statsCard
                        .padding(16)
                }
                .navigationTitle("对局战绩")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showingStatsSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $inAppRoom) { room in
            GameRoomWebView(room: room, config: config, tokenStore: tokenStore)
        }
        .onChange(of: model.room?.id) { _, newID in
            if newID != nil, let room = model.room, room.link?.route == .room {
                inAppRoom = room
            }
        }
        .task {
            if case .idle = model.phase {
                await model.loadGames()
            }
            gameStats = await GameStatsSupport.loadAll()
            openInitialRoomLinkIfNeeded()
        }
        .overlay(alignment: .bottom) {
            if let copiedHint {
                Text(copiedHint)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// M43：深链进大厅 = prefill + 自动加入；加入失败（如网关未配置）留在页内显示
    /// joinFailure 的中文原因，不伪造房间。加入成功才推棋盘页。
    private func openInitialRoomLinkIfNeeded() {
        guard let initialRoomLink else { return }
        model.join(code: initialRoomLink.url.absoluteString)
        guard let link = model.room?.link else { return }
        onDeepLinkBoard?(link)
    }

    // MARK: - 游戏清单

    private var gamesGridSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.isCreating {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在创建房间，马上进入…")
                        .font(.subheadline.weight(.medium))
                }
                .companionGlassCard(cornerRadius: 18, padding: 14)
            }

            if case .failure(let presentation) = model.createState {
                VStack(alignment: .leading, spacing: 8) {
                    notice(presentation, tint: .orange)
                    if model.canRetryCreate {
                        Button("重试创建") {
                            Task { await model.retryCreate() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .companionGlassCard(cornerRadius: 18, padding: 14)
            }

            switch model.phase {
            case .idle, .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载游戏目录…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 36)

            case .degraded(let presentation):
                VStack(alignment: .leading, spacing: 12) {
                    notice(presentation, tint: .secondary)
                    UnconnectedGuidanceView()
                }
                .companionGlassCard(cornerRadius: 22, padding: 16)

            case .failure(let presentation):
                VStack(alignment: .leading, spacing: 12) {
                    notice(presentation, tint: .orange)
                    UnconnectedGuidanceView()
                }
                .companionGlassCard(cornerRadius: 22, padding: 16)

            case .loaded(let games, _, let blocker):
                if let blocker, !blocker.isEmpty {
                    Text(blocker)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .companionGlassCard(cornerRadius: 16, padding: 12)
                }
                if games.isEmpty {
                    Text("当前没有已启用的游戏，请在电脑端开启星光游戏伴侣。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 36)
                } else if model.searchedGames.isEmpty {
                    Text(isSearching ? GameLobbySearch.emptyResultText : "该分类下暂无游戏。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 28)
                } else {
                    HStack {
                        Text(model.selectedCategory.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("共 \(model.searchedGames.count) 款")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                        ],
                        spacing: 12
                    ) {
                        ForEach(model.searchedGames) { game in
                            gameGridTile(game)
                        }
                    }
                }
            }
        }
    }

    /// 高性能游戏卡片：去除离屏毛玻璃与动态阴影，62 款游戏在 60/120Hz 屏下丝滑滚动不掉帧。
    private func gameGridTile(_ game: GameLobbyModel.GameItem) -> some View {
        Button {
            guard game.enabled else { return }
            HapticEngine.shared.performMapStyle("light")
            Task { await model.createRoom(for: game) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 6) {
                    GameEmblemBadge(gameKind: game.id, displayName: game.title, size: 42)
                    Spacer(minLength: 4)
                    Text(game.categoryTag)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(game.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let detail = game.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .padding(13)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
            )
            .opacity(game.enabled ? 1.0 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!game.enabled || model.isCreating)
    }

    /// M41：秒搜输入（中文 / 全拼 / 首字母）；只过滤当前清单，不补条目。
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(GameLobbySearch.placeholder, text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: searchText) { _, newValue in
                    model.updateSearch(newValue)
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    model.updateSearch("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 分类 pill 行（上游 GamesScreen.kt:169-175,503-541）：五枚等宽胶囊，选中 accentPrimary。
    private var categoryFilterRow: some View {
        HStack(spacing: 6) {
            ForEach(GameCategory.allCases, id: \.self) { category in
                let selected = model.selectedCategory == category
                Button {
                    model.selectCategory(category)
                } label: {
                    Text(category.label)
                        .font(.caption)
                        .fontWeight(selected ? .semibold : .medium)
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            selected ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                selected ? Color.accentColor : Color(uiColor: .separator),
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func gameRow(_ game: GameLobbyModel.GameItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            GameEmblemBadge(gameKind: game.id, displayName: game.title)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(game.title)
                        .font(.callout)
                    Text(game.categoryTag)
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Color.accentColor.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75)
                        )
                    // A1：中性徽标区分「本机可玩 / 网页房间」，只用既有能力字段推导。
                    playModeBadge(for: game)
                }
                if let detail = game.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(actionLabel(for: game))
                .font(.caption2)
                .foregroundStyle(game.enabled ? Color.accentColor : Color.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard game.enabled else { return }
            Task { await model.createRoom(for: game) }
        }
    }

    // MARK: - A1 棋种命名与「本机可玩 / 网页房间」判定

    /// NativeGameBoardView.swift:144-159 已接棋盘的 6 个原生棋种。
    /// 判定只读既有字段：/status 的 game_type 归一后是否命中 NativeGameKind（Kit 能力枚举），
    /// 不新增服务端能力断言；xiangqi 在枚举里但没有棋盘视图（.xiangqi / .none 走 EmptyView），
    /// 因此不算「本机可玩」，避免给用户假入口。
    private static let nativeBoardKinds: Set<NativeGameKind> = [
        .tictactoe, .gomoku, .pigDice, .blackjack, .turtleSoup, .drawGuess,
    ]

    private static func nativeKind(for gameType: String) -> NativeGameKind? {
        NativeGameKind(rawValue: GameLobbyCatalog.canonicalKind(gameType))
    }

    /// 棋种中文名：优先 Kit NativeGameKind.title，其次内置目录，最后才用服务端 label；
    /// 服务端只回了 game_type（label 为空或与 type 相同）时返回 nil，由调用方回落既有文案。
    private func displayName(for game: GameLobbyModel.GameItem) -> String? {
        if let kind = Self.nativeKind(for: game.id) { return kind.title }
        if let meta = GameLobbyCatalog.meta(forGameType: game.id) { return meta.title }
        let trimmed = game.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare(game.id) != .orderedSame else { return nil }
        return trimmed
    }

    /// 单行对局动作文案：本机有棋盘的棋种写「开始中国象棋」式，其余写「进入飞行棋房间」式。
    /// 未启用仍如实写「未启用」；无棋种名回落既有「创建房间」。
    private func actionLabel(for game: GameLobbyModel.GameItem) -> String {
        guard game.enabled else { return "未启用" }
        guard let name = displayName(for: game) else { return "创建房间" }
        if Self.nativeKind(for: game.id) != nil {
            return "开始" + name
        }
        return "进入" + name + "房间"
    }

    /// 中性徽标：本机可玩 / 网页房间 / 本机对局未接入。视觉沿用本页既有 chip 规格
    /// （caption2 + 圆角 7 + 系统语义色），不新增 hex 或字号（docs/03 §9）。
    private func playModeBadge(for game: GameLobbyModel.GameItem) -> some View {
        let text = playModeBadgeText(for: game)
        return Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                Color(uiColor: .tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.75)
            )
            .accessibilityLabel("玩法：" + text)
    }

    private func playModeBadgeText(for game: GameLobbyModel.GameItem) -> String {
        guard let kind = Self.nativeKind(for: game.id) else { return "网页房间" }
        return Self.nativeBoardKinds.contains(kind) ? "本机可玩" : "本机对局未接入"
    }

    /// 房间卡「进入原生对局」入口：按真实房间棋种命名，查不到棋种时回落通用文案。
    private func nativeEntryLabel(for gameType: String) -> String {
        guard let kind = Self.nativeKind(for: gameType) else { return "进入原生对局" }
        return "进入原生对局（" + kind.title + "）"
    }

    /// 建房中的普通加载态（转圈 + 文案；不做预热、不展示实测耗时）。
    private var creatingProgress: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("正在创建房间…")
                .font(.footnote)
        }
    }


    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("对局战绩", systemImage: "trophy.fill")
                    .font(.headline)
                Spacer()
                let total = gameStats.reduce(0) { $0 + $1.totalPlayed }
                let wins = gameStats.reduce(0) { $0 + $1.wins }
                Text("共 \(total) 局 · 胜 \(wins) 局")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(gameStats.prefix(6)) { rec in
                HStack(spacing: 8) {
                    Text(NativeGameKind(rawValue: rec.gameType)?.title ?? rec.gameType)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(rec.wins)胜 / \(rec.losses)负 / \(rec.draws)平")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("\(rec.winRatePercent)%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    // MARK: - 房间码加入

    private var joinCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("用房间码加入", systemImage: "number")
                .font(.headline)
            TextField("24–80 位房间码，或完整房间链接", text: $joinCode)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 10) {
                Button("加入房间") {
                    model.join(code: joinCode)
                }
                .buttonStyle(.borderedProminent)
                .disabled(joinCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let room = model.room, !room.urlString.isEmpty {
                    Button("复制当前房间链接") { copy(room.urlString) }
                        .buttonStyle(.bordered)
                }
            }
            if let joinFailure = model.joinFailure {
                Text(joinFailure)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .gameCard()
    }

    // MARK: - 房间

    private func roomCard(_ room: GameLobbyModel.RoomInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("当前房间", systemImage: "door.left.hand.open")
                    .font(.headline)
                Spacer(minLength: 8)
                Text(room.routeLabel == "native" ? "原生房间" : "网页房间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            infoRow("游戏", room.gameType)
            if let code = room.code {
                VStack(alignment: .leading, spacing: 4) {
                    Text("房间码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(code)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("房间链接")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(room.urlString)
                    .font(.caption)
                    .textSelection(.enabled)
            }
            if !room.requestId.isEmpty {
                infoRow("请求号（幂等键）", room.requestId)
            }
            infoRow("状态", "已创建 · " + Self.timeText(room.createdAt))
            Text("下一步：点『进入原生对局』开始对局，或把下方邀请发给对方。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if room.link != nil {
                Button {
                    inAppRoom = room
                } label: {
                    Label("进入对局", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            if let link = room.link, link.route == .native {
                NavigationLink {
                    NativeGameBoardView(link: link, lobby: model)
                } label: {
                    Label(nativeEntryLabel(for: room.gameType), systemImage: "square.grid.3x3.fill")
                }
                .font(.callout)
            }

            ShareLink(item: invitationText(room, code: room.code)) {
                Label("分享邀请（房间链接 + 房间码）", systemImage: "square.and.arrow.up")
            }
            .font(.callout)

            HStack(spacing: 10) {
                Button("复制邀请信息") { copy(invitationText(room, code: room.code)) }
                    .buttonStyle(.bordered)
                Button("关闭房间", role: .destructive) { model.closeRoom() }
                    .buttonStyle(.bordered)
            }

            Text("邀请伙伴可直接分享上方房间链接或房间码。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .gameCard()
    }

    /// M41：游戏手记草稿库入口（只存本机，0 网络）。
    private var diaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                GameDiaryDraftListView()
            } label: {
                Label(GameDiaryCopy.libraryEntryTitle, systemImage: "book.closed.fill")
            }
            .font(.callout)
            Text(GameDiaryCopy.localOnlyBadge + "：对局结束后可「存为手记草稿」，草稿只保存在本机。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .gameCard()
    }

    // MARK: - 小工具

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
        }
    }

    private func notice(_ presentation: GatewayErrorPresentation, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(presentation.title)
                .font(.footnote)
                .foregroundStyle(tint)
            if let detail = presentation.detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func invitationText(_ room: GameLobbyModel.RoomInfo, code: String?) -> String {
        var lines = ["一起玩「" + room.title + "」（" + room.gameType + "）", "房间链接：" + room.urlString]
        if let code { lines.append("房间码：" + code) }
        return lines.joined(separator: "\n")
    }

    private func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        copiedHint = "已复制"
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            copiedHint = nil
        }
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

private struct GameCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private extension View {
    func gameCard() -> some View { modifier(GameCardModifier()) }
}

extension GameLobbyModel.RoomInfo: Identifiable {
    /// 应用内对局页 fullScreenCover(item:) 的稳定标识：幂等请求号 + 房间链接。
    public var id: String { requestId + "|" + urlString }
}
