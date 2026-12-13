import SwiftUI
import CompanionKit

/// 原生对局页（M7 → M55 高保真复刻网页 native.html/native.js）：
/// - 进入即轮询（1.8s，对齐网页 native.js:1377），退出即向服务端发送 close 关闭房间；
/// - 完整还原网页端信息面板：伙伴在场状态胶囊 + 本局状态双栏卡 + 6 种棋游高保真盘面 + 结算反应台词 + 最近行动列表。
struct NativeGameBoardView: View {
    @State private var model: NativeGameBoardModel
    @State private var guessText = ""
    @State private var localStrokes: [NativeDrawStroke] = []
    @State private var draftPoints: [[Double]] = []
    @State private var syncedRevision = -1
    @State private var savedDraftHint: String?
    /// 你画我猜：画笔颜色与粗细（对齐网页 native.js 色板与笔宽）及隐藏题词开关。
    @State private var selectedPenHex = "#202522"
    @State private var selectedPenWidth: Double = 5
    @State private var hidePromptWord = false
    @State private var isActivelyDrawing = false
    @Environment(\.dismiss) private var dismiss

    private let lobby: GameLobbyModel?
    @State private var deepLinkLobby: GameLobbyModel?
    private let canvasHeight: CGFloat = 380

    private static let drawPalette: [(label: String, hex: String, color: Color)] = [
        ("墨黑", "#202522", Color(red: 0.125, green: 0.145, blue: 0.133)),
        ("森林绿", "#1E6B4B", Color(red: 0.118, green: 0.42, blue: 0.294)),
        ("朱红", "#D9483B", Color(red: 0.85, green: 0.28, blue: 0.23)),
        ("暖橙", "#E68A2E", Color(red: 0.90, green: 0.54, blue: 0.18)),
        ("鹅黄", "#E5C13A", Color(red: 0.90, green: 0.76, blue: 0.23)),
        ("天蓝", "#2B7CD3", Color(red: 0.17, green: 0.49, blue: 0.83)),
        ("紫罗兰", "#7B52AB", Color(red: 0.48, green: 0.32, blue: 0.67)),
        ("白色橡皮", "#FFFFFF", .white),
    ]
    private static let drawWidths: [(label: String, width: Double)] = [
        ("细", 3), ("中", 6), ("粗", 12)
    ]

    init(
        link: GameRoomLink,
        lobby: GameLobbyModel? = nil,
        config: GatewayConfig? = nil,
        tokenStore: (any TokenStore)? = nil
    ) {
        self.lobby = lobby
        if lobby == nil, let config, let tokenStore {
            _deepLinkLobby = State(initialValue: GameLobbyModel(config: config, tokenStore: tokenStore))
        } else {
            _deepLinkLobby = State(initialValue: nil)
        }
        _model = State(initialValue: NativeGameBoardModel(link: link))
    }

    // MARK: - 来源入口

    private var rematchEntry: GameRematchEntry { lobby == nil ? .deepLink : .lobby }
    private var rematchModel: GameLobbyModel? { lobby ?? deepLinkLobby }
    private var rematchDecision: GameRematchLaunch.Decision {
        GameDeepLinkRematch.decision(
            entry: rematchEntry,
            memory: rematchModel?.roomMemory,
            requestID: "peek",
            fallbackGameType: rematchModel?.roomMemory?.gameType ?? "gomoku"
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                presenceHeaderCard
                if case .finished(let snapshot) = model.phase {
                    resultCard(snapshot)
                }
                gameContent
                if let snapshot = model.snapshot {
                    summaryCard(snapshot)
                }
                if !model.recentHistory.isEmpty {
                    historyCard
                }
                if case .failure(let title, let detail) = model.phase {
                    failureCard(title: title, detail: detail)
                }
                if case .unsupported(_, let reason) = model.phase {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .gameBoardCard()
                }
                if let notice = model.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }
                footerCard
            }
            .padding(16)
        }
        .scrollDisabled(isActivelyDrawing)
        .navigationTitle(model.gameTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("结束退出") {
                    model.closeRoomOnExit()
                    dismiss()
                }
                .font(.subheadline)
                .foregroundStyle(.red)
            }
        }
        .task { await model.run() }
        .onDisappear { model.closeRoomOnExit() }
        .onChange(of: model.gameGeneration) { _, _ in resetLocalInput() }
        .onChange(of: model.snapshot?.game?.drawGuess?.revision) { _, revision in
            syncStrokesFromServer(revision)
        }
    }

    // MARK: - 伙伴在场胶囊与轮次状态（对齐 native.js renderCompanionPresence）

    private var presenceHeaderCard: some View {
        let isThinking: Bool = {
            guard case .playing(let snap) = model.phase else { return false }
            return model.isSubmitting || !snap.isMyTurn
        }()
        let presenceSubtitle: String = {
            switch model.phase {
            case .loading: return "正在载入对局…"
            case .finished: return "与\(model.partnerName)本局结束"
            case .unsupported: return "当前棋种暂不支持"
            case .failure: return "连接异常"
            case .playing(let snap):
                if isThinking {
                    switch snap.kind {
                    case .drawGuess: return "\(model.partnerName)正在看画…"
                    case .pigDice: return "\(model.partnerName)正在掷骰…"
                    case .blackjack: return "\(model.partnerName)正在补牌…"
                    default: return "\(model.partnerName)思考中…"
                    }
                }
                return "与\(model.partnerName)对弈中"
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                partnerAvatar
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.partnerName)
                            .font(.headline)
                        Text(presenceSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(model.statusText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(model.canPlay ? Color.accentColor : Color.secondary)
                }
                Spacer(minLength: 0)
                if isThinking {
                    ProgressView().controlSize(.small)
                } else if let snapshot = model.snapshot {
                    Text(snapshot.isTerminal ? "已结束" : (snapshot.isMyTurn ? "你的回合" : "等待中"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            (snapshot.isMyTurn && !snapshot.isTerminal ? Color.accentColor.opacity(0.16) : Color(uiColor: .tertiarySystemFill)),
                            in: Capsule()
                        )
                        .foregroundStyle(snapshot.isMyTurn && !snapshot.isTerminal ? Color.accentColor : Color.secondary)
                }
            }
        }
        .gameBoardCard()
    }

    private var partnerAvatar: some View {
        let side: CGFloat = 46
        return ZStack {
            Circle().fill(Color(uiColor: .tertiarySystemFill))
            if let url = model.avatarURL {
                AuthedAvatarView(url: url) { partnerMonogram }
                    .frame(width: side, height: side)
            } else {
                partnerMonogram
            }
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var partnerMonogram: some View {
        Text(String(model.partnerName.prefix(1)))
            .font(.system(size: 18, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
    }

    // MARK: - 按棋种分发

    @ViewBuilder
    private var gameContent: some View {
        switch model.kind {
        case .tictactoe:
            ticTacToeBoard
        case .gomoku:
            gomokuBoard
        case .pigDice:
            pigDicePanel
        case .blackjack:
            blackjackPanel
        case .turtleSoup:
            turtlePanel
        case .drawGuess:
            drawGuessPanel
        case .xiangqi, .none:
            EmptyView()
        }
    }

    // MARK: - 井字棋（高亮最新落子 + 执子徽章）

    private var ticTacToeBoard: some View {
        let state = model.snapshot?.game?.state
        let board = state?.board ?? [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
        let lastMove = state?.lastMove
        let myMark = state?.humanMark ?? 1
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("你执 \(myMark == 1 ? "X" : "O")", systemImage: "person.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Label("\(model.partnerName)执 \(myMark == 1 ? "O" : "X")", systemImage: "sparkles")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }
            VStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { column in
                            let mark = cellValue(board, row: row, column: column)
                            let isLast = (lastMove?.count == 2 && lastMove?[0] == row && lastMove?[1] == column)
                            Button {
                                Task { await model.play(row: row, column: column) }
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .fill(mark == 0 ? Color(uiColor: .tertiarySystemFill) : Color(uiColor: .systemBackground))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                .stroke(isLast ? Color.accentColor : Color.secondary.opacity(0.18), lineWidth: isLast ? 2.5 : 1)
                                        )
                                    if mark != 0 {
                                        Text(mark == 1 ? "X" : "O")
                                            .font(.system(size: 46, weight: .bold, design: .rounded))
                                            .foregroundStyle(mark == myMark ? Color.accentColor : Color.orange)
                                    }
                                }
                                .frame(height: 98)
                            }
                            .buttonStyle(.plain)
                            .disabled(!model.canPlay || mark != 0)
                            .accessibilityLabel("第 \(row + 1) 行第 \(column + 1) 列" + (mark == 0 ? "，空" : (mark == 1 ? "，X" : "，O")))
                        }
                    }
                }
            }
        }
        .gameBoardCard()
    }

    // MARK: - 五子棋（真木纹 15×15 交点棋盘 + 5 星位 + A-O/1-15 坐标 + 立体棋子 + 最后一手红点）

    private var gomokuBoard: some View {
        let state = model.snapshot?.game?.gomoku
        let board = state?.board ?? []
        let mine = state?.humanColor ?? 1
        let lastMove = state?.lastMove
        let cols = Array("ABCDEFGHIJKLMNO")

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(mine == 1 ? Color.black : Color.white)
                        .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                        .frame(width: 14, height: 14)
                    Text("你执\(colorText(mine))")
                        .font(.caption.weight(.semibold))
                }
                Spacer()
                if let lm = lastMove, lm.count == 2, lm[1] >= 0, lm[1] < cols.count {
                    Text("最后一手：\(cols[lm[1]])\(lm[0] + 1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(mine == 1 ? Color.white : Color.black)
                        .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                        .frame(width: 14, height: 14)
                    Text("\(model.partnerName)执\(colorText(mine == 1 ? 2 : 1))")
                        .font(.caption.weight(.semibold))
                }
            }

            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let pad: CGFloat = 20
                let gridSpan = max(side - pad * 2, 1)
                let step = gridSpan / 14.0

                Canvas { ctx, size in
                    let boardRect = CGRect(x: 0, y: 0, width: side, height: side)
                    ctx.fill(
                        Path(roundedRect: boardRect, cornerRadius: 14),
                        with: .linearGradient(
                            Gradient(colors: [
                                Color(red: 0.90, green: 0.78, blue: 0.56),
                                Color(red: 0.83, green: 0.68, blue: 0.45),
                            ]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: side, y: side)
                        )
                    )

                    // 15×15 网格线
                    var gridPath = Path()
                    for i in 0..<15 {
                        let offset = pad + CGFloat(i) * step
                        gridPath.move(to: CGPoint(x: pad, y: offset))
                        gridPath.addLine(to: CGPoint(x: pad + gridSpan, y: offset))
                        gridPath.move(to: CGPoint(x: offset, y: pad))
                        gridPath.addLine(to: CGPoint(x: offset, y: pad + gridSpan))
                    }
                    ctx.stroke(gridPath, with: .color(Color(red: 0.34, green: 0.24, blue: 0.13).opacity(0.75)), lineWidth: 0.85)

                    // 5 个星位（3,3 / 3,11 / 7,7 / 11,3 / 11,11）
                    let stars = [(3, 3), (3, 11), (7, 7), (11, 3), (11, 11)]
                    for (sr, sc) in stars {
                        let pt = CGPoint(x: pad + CGFloat(sc) * step, y: pad + CGFloat(sr) * step)
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)),
                                 with: .color(Color(red: 0.28, green: 0.19, blue: 0.10)))
                    }

                    // 坐标标注（顶边 A-O，左边 1-15）
                    for i in 0..<15 {
                        let x = pad + CGFloat(i) * step
                        let colText = Text(String(cols[i])).font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundColor(Color(red: 0.36, green: 0.25, blue: 0.14))
                        ctx.draw(colText, at: CGPoint(x: x, y: 9), anchor: .center)
                        let y = pad + CGFloat(i) * step
                        let rowText = Text("\(i + 1)").font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundColor(Color(red: 0.36, green: 0.25, blue: 0.14))
                        ctx.draw(rowText, at: CGPoint(x: 9, y: y), anchor: .center)
                    }

                    // 绘制落子与最后一手高亮红点
                    let stoneRadius = max(step * 0.43, 5)
                    for r in 0..<min(board.count, 15) {
                        for c in 0..<min(board[r].count, 15) {
                            let mark = board[r][c]
                            guard mark == 1 || mark == 2 else { continue }
                            let center = CGPoint(x: pad + CGFloat(c) * step, y: pad + CGFloat(r) * step)
                            let stoneRect = CGRect(x: center.x - stoneRadius, y: center.y - stoneRadius, width: stoneRadius * 2, height: stoneRadius * 2)
                            let shadowRect = stoneRect.offsetBy(dx: 1, dy: 1.5)
                            ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(0.24)))
                            if mark == 1 {
                                ctx.fill(
                                    Path(ellipseIn: stoneRect),
                                    with: .radialGradient(
                                        Gradient(colors: [Color(white: 0.36), Color(white: 0.06)]),
                                        center: CGPoint(x: center.x - stoneRadius * 0.3, y: center.y - stoneRadius * 0.3),
                                        startRadius: 1,
                                        endRadius: stoneRadius * 1.4
                                    )
                                )
                            } else {
                                ctx.fill(
                                    Path(ellipseIn: stoneRect),
                                    with: .radialGradient(
                                        Gradient(colors: [.white, Color(white: 0.84)]),
                                        center: CGPoint(x: center.x - stoneRadius * 0.3, y: center.y - stoneRadius * 0.3),
                                        startRadius: 1,
                                        endRadius: stoneRadius * 1.4
                                    )
                                )
                                ctx.stroke(Path(ellipseIn: stoneRect), with: .color(Color.black.opacity(0.22)), lineWidth: 0.6)
                            }
                            if let lm = lastMove, lm.count == 2, lm[0] == r, lm[1] == c {
                                let dotR: CGFloat = max(stoneRadius * 0.28, 2.5)
                                ctx.fill(
                                    Path(ellipseIn: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)),
                                    with: .color(Color(red: 0.92, green: 0.26, blue: 0.22))
                                )
                            }
                        }
                    }
                }
                .frame(width: side, height: side)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard model.canPlay else { return }
                    let col = Int(round((location.x - pad) / step))
                    let row = Int(round((location.y - pad) / step))
                    guard (0..<15).contains(row), (0..<15).contains(col) else { return }
                    Task { await model.play(row: row, column: col) }
                }
                .frame(maxWidth: .infinity)
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .gameBoardCard()
    }

    private func cellValue(_ board: [[Int]], row: Int, column: Int) -> Int {
        guard row < board.count, column < board[row].count else { return 0 }
        return board[row][column]
    }

    private func colorText(_ color: Int?) -> String {
        switch color {
        case 1: return "黑棋"
        case 2: return "白棋"
        default: return "?"
        }
    }

    // MARK: - 掷骰竞分（可视化骰面 + 目标进度条 + 本轮掷出徽章）

    private var pigDicePanel: some View {
        let state = model.snapshot?.game?.pigDice
        let target = max(state?.targetScore ?? 50, 1)
        let myScore = state?.humanScore ?? 0
        let botScore = state?.botScore ?? 0
        let lastRoll = state?.lastRoll ?? 0
        let turnTotal = state?.turnTotal ?? 0

        return VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 8) {
                scoreProgressRow(name: "你", score: myScore, target: target, tint: .accentColor)
                scoreProgressRow(name: model.partnerName, score: botScore, target: target, tint: .orange)
            }

            HStack(spacing: 14) {
                Text(diceFace(lastRoll))
                    .font(.system(size: 56))
                    .frame(width: 68, height: 68)
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                VStack(alignment: .leading, spacing: 4) {
                    Text("本轮暂存：\(turnTotal) 分")
                        .font(.headline)
                    Text("最近掷出：\(lastRoll > 0 ? "\(lastRoll) 点" : "尚未掷骰") · 先到 \(target) 分获胜")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let rolls = state?.turnRolls, !rolls.isEmpty {
                        Text("本轮序列：" + rolls.map { diceFace($0) + " \($0)" }.joined(separator: "  "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await model.pigDiceRoll(method: nil) }
                } label: {
                    Label("掷骰", systemImage: "die.face.5.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canPlay)

                Button("沿骰盅掷") { Task { await model.pigDiceRoll(method: "cup") } }
                    .buttonStyle(.bordered)
                    .disabled(!model.canPlay)

                Button("存分") { Task { await model.pigDiceHold() } }
                    .buttonStyle(.bordered)
                    .disabled(!model.canPlay || turnTotal == 0)
            }
        }
        .gameBoardCard()
    }

    private func scoreProgressRow(name: String, score: Int, target: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(score) / \(target)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: min(Double(score) / Double(target), 1.0))
                .tint(tint)
        }
    }

    private func diceFace(_ value: Int) -> String {
        switch value {
        case 1: return "⚀"
        case 2: return "⚁"
        case 3: return "⚂"
        case 4: return "⚃"
        case 5: return "⚄"
        case 6: return "⚅"
        default: return "🎲"
        }
    }

    // MARK: - 21 点（实体扑克牌面 + 红黑花色 + 暗牌卡背 + 状态标签）

    private var blackjackPanel: some View {
        let state = model.snapshot?.game?.blackjack
        let hand = state?.hands?["1"]
        return VStack(alignment: .leading, spacing: 14) {
            cardRow(
                title: "庄家（\(model.partnerName)）",
                badge: state?.dealerHidden == true ? "暗牌" : "\(state?.dealerTotal ?? 0) 点" + (state?.dealerBlackjack == true ? " · BJ" : ""),
                cards: state?.dealerCards ?? [],
                hidden: state?.dealerHidden == true
            )
            Divider()
            cardRow(
                title: "你的手牌",
                badge: "\(hand?.value ?? 0) 点" + (hand?.bust == true ? " · 爆牌" : (hand?.blackjack == true ? " · BJ" : (hand?.soft == true ? " · 软牌" : ""))),
                cards: hand?.cards ?? [],
                hidden: false
            )
            if let results = state?.results, let result = results["1"] {
                Text("本手结果：\(blackjackResultLabel(result))")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
            HStack(spacing: 10) {
                Button {
                    Task { await model.blackjackHit() }
                } label: {
                    Label("要牌", systemImage: "plus.rectangle.on.rectangle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canPlay)

                Button {
                    Task { await model.blackjackStand() }
                } label: {
                    Label("停牌", systemImage: "hand.raised.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!model.canPlay)
            }
        }
        .gameBoardCard()
    }

    private func blackjackResultLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "win": return "你赢了"
        case "blackjack_win": return "黑杰克大胜"
        case "lose", "bust": return "庄家胜"
        case "push", "draw": return "平局"
        default: return raw
        }
    }

    private func cardRow(title: String, badge: String, cards: [NativePlayingCard], hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(cards.indices, id: \.self) { index in
                        playingCardView(cards[index])
                    }
                    if hidden {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(red: 0.12, green: 0.36, blue: 0.25))
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .padding(4)
                            Text("?").font(.title3.weight(.bold)).foregroundStyle(.white)
                        }
                        .frame(width: 54, height: 76)
                        .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
                    }
                }
            }
        }
    }

    private func playingCardView(_ card: NativePlayingCard) -> some View {
        let suitSymbol: String = {
            switch card.suit {
            case "hearts", "♥": return "♥"
            case "diamonds", "♦": return "♦"
            case "spades", "♠": return "♠"
            case "clubs", "♣": return "♣"
            default: return card.suit ?? ""
            }
        }()
        let isRed = suitSymbol == "♥" || suitSymbol == "♦"
        return VStack(spacing: 2) {
            Text(card.rank ?? "?")
                .font(.headline.weight(.bold))
                .foregroundStyle(isRed ? Color.red : Color.primary)
            Text(suitSymbol)
                .font(.title3)
                .foregroundStyle(isRed ? Color.red : Color.primary)
        }
        .frame(width: 54, height: 76)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
    }

    // MARK: - 海龟汤（题面卡 + 汤底揭晓框 + 完整推理记录徽章）

    private var turtlePanel: some View {
        let state = model.snapshot?.game?.turtleSoup
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(state?.puzzle?.title.map { "题面 · \($0)" } ?? "海龟汤题面")
                    .font(.headline)
                Text(state?.puzzle?.surface ?? "题面暂不可用")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let solution = state?.puzzle?.solution, !solution.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("汤底揭晓", systemImage: "lightbulb.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(solution)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if let entries = state?.entries, !entries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("提示与推理记录").font(.subheadline.weight(.semibold))
                    ForEach(Array(entries.suffix(12).enumerated()), id: \.offset) { idx, entry in
                        let kindLabel: String = {
                            switch entry.kind {
                            case "hint": return "提示"
                            case "question": return "提问"
                            case "answer": return "完整推理"
                            case "reverse": return "反猜回合"
                            default: return "记录"
                            }
                        }()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(kindLabel)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(entry.kind == "hint" ? Color.orange.opacity(0.18) : Color.accentColor.opacity(0.16), in: Capsule())
                                Spacer()
                                Text(entry.kind == "question" ? (entry.response ?? "") : "#\(idx + 1)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if entry.kind == "hint" {
                                Text(entry.response ?? "提示暂不可用").font(.footnote)
                            } else {
                                if let prompt = entry.prompt, !prompt.isEmpty {
                                    Text(prompt).font(.footnote)
                                }
                                if entry.kind != "question", let resp = entry.response, !resp.isEmpty {
                                    Text(resp).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            } else {
                Text("还没有提示或提问记录；可点击下方获取提示，或在聊天中向\(model.partnerName)提问。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let failure = state?.failureReason, !failure.isEmpty {
                Text(failure).font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: 10) {
                Button("要提示") { Task { await model.turtleHint() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canPlay)
                Button("放弃并看汤底") { Task { await model.turtleGiveUp() } }
                    .buttonStyle(.bordered)
                    .disabled(!model.canPlay)
            }
        }
        .gameBoardCard()
    }

    // MARK: - 你画我猜（题词显隐卡 + 8 色色板 + 3 档笔宽 + 倒计时 + 猜测列表）

    private var drawGuessPanel: some View {
        let state = model.snapshot?.game?.drawGuess
        let isDrawer = state?.isDrawer == true
        let isActive = model.snapshot?.isTerminal == false

        return VStack(alignment: .leading, spacing: 12) {
            // 题词卡（对齐 native.js:745-778）
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if !isActive, let ans = state?.answer, !ans.isEmpty {
                        Text("本轮答案").font(.caption2).foregroundStyle(.secondary)
                        Text(ans).font(.title3.weight(.bold))
                    } else if isDrawer {
                        Text("本题题词（仅作画方可见）").font(.caption2).foregroundStyle(.secondary)
                        Text(hidePromptWord ? "已隐藏（点右侧显示）" : (state?.answer ?? "题词加载中"))
                            .font(.title3.weight(.bold))
                        Text("\(model.partnerName)看不到题词，画好后点「让搭档猜」。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("你是猜测方").font(.caption2).foregroundStyle(.secondary)
                        Text("观察画布上的作品，在下方输入你的猜测")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if isDrawer && isActive {
                    Button(hidePromptWord ? "显示题词" : "隐藏题词") {
                        hidePromptWord.toggle()
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                }
            }
            .padding(12)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if isDrawer {
                // 色板与笔宽工具栏
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.drawPalette, id: \.hex) { swatch in
                                Button {
                                    selectedPenHex = swatch.hex
                                } label: {
                                    Circle()
                                        .fill(swatch.color)
                                        .frame(width: 26, height: 26)
                                        .overlay(
                                            Circle().stroke(
                                                selectedPenHex == swatch.hex ? Color.accentColor : Color.secondary.opacity(0.35),
                                                lineWidth: selectedPenHex == swatch.hex ? 3 : 1
                                            )
                                        )
                                }
                                .accessibilityLabel(swatch.label)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    HStack(spacing: 8) {
                        ForEach(Self.drawWidths, id: \.label) { w in
                            Button(w.label) { selectedPenWidth = w.width }
                                .buttonStyle(.bordered)
                                .tint(selectedPenWidth == w.width ? .accentColor : .secondary)
                                .font(.caption)
                        }
                        Spacer()
                        if state?.paused == true || state?.processing == true || model.isSubmitting {
                            Label("已暂停倒计时 · \(model.partnerName)猜画中", systemImage: "pause.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                        } else {
                            Text("剩余 \(state?.remainingSeconds ?? 0)s")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                drawingCanvas

                HStack(spacing: 8) {
                    Button("撤销") { localStrokes = Array(localStrokes.dropLast()); Task { await model.drawUndo() } }
                        .buttonStyle(.bordered)
                        .disabled(!model.canPlay || localStrokes.isEmpty)
                    Button("清空") { localStrokes = []; Task { await model.drawClear() } }
                        .buttonStyle(.bordered)
                        .disabled(!model.canPlay || localStrokes.isEmpty)
                    Button("让\(model.partnerName)猜") { Task { await sendBotGuess() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canPlay || localStrokes.isEmpty)
                    Button("放弃") { Task { await model.drawGiveUp() } }
                        .buttonStyle(.bordered)
                        .disabled(!model.canPlay)
                }
                .font(.caption)
            } else {
                strokeCanvas(strokes: state?.strokes ?? [])
                HStack(spacing: 8) {
                    TextField("输入你的猜测", text: $guessText)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!model.canPlay)
                    Button("提交") {
                        let value = guessText
                        guessText = ""
                        Task { await model.drawGuess(value) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canPlay || guessText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("放弃") { Task { await model.drawGiveUp() } }
                        .buttonStyle(.bordered)
                        .disabled(!model.canPlay)
                }
            }
            guessList(state?.guesses ?? [])
        }
        .gameBoardCard()
    }

    private var drawingCanvas: some View {
        GeometryReader { geo in
            Canvas { context, size in
                strokeCanvasPath(context: context, size: size, strokes: localStrokes, draft: draftPoints)
            }
            .background(Color.white)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard model.canPlay else { return }
                        if !isActivelyDrawing { isActivelyDrawing = true }
                        let x = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        let y = min(max(value.location.y / max(geo.size.height, 1), 0), 1)
                        draftPoints.append([Double(x), Double(y)])
                    }
                    .onEnded { _ in
                        isActivelyDrawing = false
                        guard !draftPoints.isEmpty else { return }
                        localStrokes.append(NativeDrawStroke(color: selectedPenHex, width: selectedPenWidth, points: draftPoints))
                        draftPoints = []
                        let snapshot = localStrokes
                        Task { await model.drawStrokes(snapshot) }
                    }
            )
        }
        .frame(height: canvasHeight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.secondary.opacity(0.3)))
    }

    private func strokeCanvas(strokes: [NativeDrawStroke]) -> some View {
        Canvas { context, size in
            strokeCanvasPath(context: context, size: size, strokes: strokes, draft: [])
        }
        .frame(height: canvasHeight)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.secondary.opacity(0.3)))
    }

    private func strokeCanvasPath(context: GraphicsContext, size: CGSize, strokes: [NativeDrawStroke], draft: [[Double]]) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
        for stroke in strokes {
            context.stroke(
                strokePath(stroke.points, size: size),
                with: .color(strokeColor(stroke.color)),
                style: StrokeStyle(lineWidth: CGFloat(stroke.width), lineCap: .round, lineJoin: .round)
            )
        }
        if !draft.isEmpty {
            context.stroke(
                strokePath(draft, size: size),
                with: .color(strokeColor(selectedPenHex)),
                style: StrokeStyle(lineWidth: CGFloat(selectedPenWidth), lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func strokePath(_ points: [[Double]], size: CGSize) -> Path {
        var path = Path()
        for (index, point) in points.enumerated() {
            guard point.count == 2 else { continue }
            let target = CGPoint(x: point[0] * size.width, y: point[1] * size.height)
            if index == 0 { path.move(to: target) } else { path.addLine(to: target) }
        }
        return path
    }

    private func strokeColor(_ hex: String) -> Color {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let number = UInt32(value, radix: 16) else { return .black }
        return Color(red: Double((number >> 16) & 0xFF) / 255,
                     green: Double((number >> 8) & 0xFF) / 255,
                     blue: Double(number & 0xFF) / 255)
    }

    private func guessList(_ guesses: [NativeDrawGuessEntry]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let recentGuesses = Array(guesses.suffix(8))
            ForEach(recentGuesses.indices, id: \.self) { index in
                let entry = recentGuesses[index]
                Text((entry.correct == true ? "✅ " : "· ") + (entry.guess ?? ""))
                    .font(.footnote)
            }
        }
    }

    @MainActor
    private func sendBotGuess() async {
        let preview = strokeCanvas(strokes: localStrokes)
            .frame(width: 640, height: 420)
            .background(Color.white)
        let renderer = ImageRenderer(content: preview)
        renderer.scale = 1
        guard let image = renderer.uiImage, let data = image.pngData() else {
            return
        }
        await model.drawBotGuess(imageDataUrl: "data:image/png;base64," + data.base64EncodedString())
    }

    // MARK: - 本局状态摘要卡 & 最近行动（对齐 native.html game-rail）

    private func summaryCard(_ snapshot: NativeGameSnapshot) -> some View {
        let pair: (leftLabel: String, leftValue: String, rightLabel: String, rightValue: String, note: String) = {
            switch snapshot.kind {
            case .tictactoe:
                let s = snapshot.game?.state
                return ("你", s?.humanMark == 2 ? "○" : "×", model.partnerName, s?.humanMark == 2 ? "×" : "○", "已落子 \(s?.moveCount ?? 0) 手")
            case .gomoku:
                let g = snapshot.game?.gomoku
                return ("你", colorText(g?.humanColor), model.partnerName, colorText(g?.botColor), "已落子 \(g?.moveCount ?? 0) 手")
            case .pigDice:
                let p = snapshot.game?.pigDice
                return ("你", "\(p?.humanScore ?? 0) 分", model.partnerName, "\(p?.botScore ?? 0) 分", "本轮暂存 \(p?.turnTotal ?? 0) 分 · 目标 \(p?.targetScore ?? 50) 分")
            case .blackjack:
                let b = snapshot.game?.blackjack
                let hand = b?.hands?["1"]
                return ("你的点数", "\(hand?.value ?? 0)", "\(model.partnerName)点数", b?.dealerHidden == true ? "暗牌" : "\(b?.dealerTotal ?? 0)", b?.dealerHidden == true ? "\(model.partnerName)底牌暂时盖住" : "无下注单人对局")
            case .turtleSoup:
                let t = snapshot.game?.turtleSoup
                return ("已提问", "\(t?.questionCount ?? 0)", "关键事实", "\(t?.discoveredFactCount ?? 0)/\(t?.keyFactCount ?? 0)", "提示 \(t?.hintsUsed ?? 0)/\(t?.hintLimit ?? 0)")
            case .drawGuess:
                let d = snapshot.game?.drawGuess
                let left = max(0, (d?.maxGuesses ?? 5) - (d?.guessCount ?? 0))
                return ("已猜次数", "\(d?.guessCount ?? 0)", "还可猜", "\(left)", "\(d?.isDrawer == true ? "作画方" : "猜测方") · 剩余 \(d?.remainingSeconds ?? 0) 秒")
            default:
                return ("状态", snapshot.game?.status ?? "-", "对手", model.partnerName, "")
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            Text("本局状态")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                summaryPill(title: pair.leftLabel, value: pair.leftValue, tint: .accentColor)
                summaryPill(title: pair.rightLabel, value: pair.rightValue, tint: .orange)
            }
            if !pair.note.isEmpty {
                Text(pair.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .gameBoardCard()
    }

    private func summaryPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.bold)).foregroundStyle(tint)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("最近行动").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(model.recentHistory.count) 条").font(.caption2).foregroundStyle(.tertiary)
            }
            ForEach(model.recentHistory) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let step = item.step {
                        Text("#\(step)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 24, alignment: .leading)
                    }
                    Text(item.actor)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(item.actor == "你" ? Color.accentColor : Color.primary)
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
        }
        .gameBoardCard()
    }

    // MARK: - 结算 / 失败 / 页脚

    private func resultCard(_ snapshot: NativeGameSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.resultBanner ?? "对局已结束")
                .font(.headline)
            if let reaction = model.companionReactionLine {
                Text(reaction)
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
            }
            if let summary = snapshot.game?.result?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            let decision = rematchDecision
            if let rematch = rematchModel {
                Button {
                    Task {
                        model.skipCloseOnDisappear = true
                        if await rematch.rematchRoom() { dismiss() } else { model.skipCloseOnDisappear = false }
                    }
                } label: {
                    if rematch.rematchState == .creating {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("🔄 再来一局")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!decision.isEnabled || rematch.rematchState == .creating)
                if case .disabled(let reason) = decision {
                    Text(reason).font(.caption2).foregroundStyle(.secondary)
                }
                if case .failure(let text) = rematch.rematchState {
                    Text(text).font(.caption2).foregroundStyle(.red)
                }
            } else {
                Button("🔄 再来一局") {}
                    .buttonStyle(.borderedProminent)
                    .disabled(true)
                Text(GameDeepLinkRematch.notFromLobbyReason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await model.rematch() }
                } label: {
                    if model.isRematching {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("同房间重开")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(model.isRematching)

                Button(GameDiaryCopy.saveButtonTitle) {
                    saveDiaryDraft(snapshot)
                }
                .buttonStyle(.bordered)
            }

            if let savedDraftHint {
                Text(savedDraftHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .gameBoardCard()
    }

    private func saveDiaryDraft(_ snapshot: NativeGameSnapshot) {
        let outcome = GameDiaryOutcome.fromOutcomeText(model.resultBanner ?? "")
        let draft = GameDiaryDraftBuilder.build(
            gameType: model.kind?.rawValue ?? "native_v2",
            gameTitle: model.gameTitle,
            outcome: outcome,
            partnerName: model.partnerName,
            moves: nil,
            endedAt: Date(),
            draftID: GameDiarySupport.makeDraftID()
        )
        Task {
            do {
                _ = try await GameDiarySupport.save(draft)
                savedDraftHint = GameDiaryCopy.savedNotice
            } catch {
                savedDraftHint = "手记草稿保存失败：" + error.localizedDescription
            }
        }
    }

    private func failureCard(title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Button("重试") {
                Task { await model.refreshOnce() }
            }
            .buttonStyle(.bordered)
            .font(.footnote)
        }
        .gameBoardCard()
    }

    private var footerCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("房间码 " + model.link.code)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("退出本页时将自动向服务端关闭当前对局房间。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .gameBoardCard()
    }

    // MARK: - 本地状态同步

    private func resetLocalInput() {
        guessText = ""
        localStrokes = []
        draftPoints = []
        syncedRevision = -1
        hidePromptWord = false
    }

    private func syncStrokesFromServer(_ revision: Int?) {
        guard model.isDrawer, let revision, revision != syncedRevision else { return }
        syncedRevision = revision
        localStrokes = model.snapshot?.game?.drawGuess?.strokes ?? []
    }
}

private struct GameBoardCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private extension View {
    func gameBoardCard() -> some View { modifier(GameBoardCardModifier()) }
}

/// App 层手记草稿装配（M41）：数据落本机 SQLite 的 `diary_entries` 表（v4 迁移），0 网络。
/// 落盘读写由 CompanionKit 的 `GameDiaryDraftStore` 负责（actor 串行写 DAO）；
/// Application Support/GameDiary 只剩旧 `game-diary-drafts.json`（首次读时导入并改名备份）。
enum GameDiarySupport {
    /// 本机主库（`RootModel.bootstrap` 注入同一个 `AppDatabase` 的 database）。
    /// nil 时 `GameDiaryDraftStore` 在 directory 下自建库（仅测试/降级路径）。
    private static let databaseBox = DiaryDatabaseBox()

    static var database: SQLiteDatabase? {
        get { databaseBox.value }
        set { databaseBox.set(newValue) }
    }

    static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("GameDiary", isDirectory: true)
    }

    static func store() -> GameDiaryDraftStore {
        GameDiaryDraftStore(directory: directory(), database: database)
    }

    /// 读取草稿并按新到旧排序；读取失败等同空库（不伪造条目）。
    static func loadDrafts() async -> [GameDiaryDraft] {
        let drafts = (try? await store().drafts()) ?? []
        return drafts.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    static func save(_ draft: GameDiaryDraft) async throws -> URL {
        try await store().save(draft)
    }

    static func makeDraftID() -> String {
        "diary-" + UUID().uuidString.lowercased()
    }
}

/// 主库注入的线程安全小盒子（`static var` 不能直接存非 Sendable 值；只在 bootstrap 写一次、读取无锁竞争）。
private final class DiaryDatabaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SQLiteDatabase?

    var value: SQLiteDatabase? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ value: SQLiteDatabase?) {
        lock.lock()
        defer { lock.unlock() }
        stored = value
    }
}


/// 手记草稿库（M41）：只读本机文件，不发任何网络请求；文案只表达本机保存。
struct GameDiaryDraftListView: View {
    @State private var drafts: [GameDiaryDraft] = []
    @State private var loadFailure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let loadFailure {
                    Text(loadFailure)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if drafts.isEmpty {
                    Text(GameDiaryCopy.emptyLibraryText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    ForEach(drafts) { draft in
                        NavigationLink {
                            GameDiaryDraftDetailView(draft: draft)
                        } label: {
                            draftRow(draft)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text(GameDiaryCopy.detailFooter)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .navigationTitle(GameDiaryCopy.libraryTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func draftRow(_ draft: GameDiaryDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(draft.title)
                    .font(.callout.weight(.medium))
                Spacer(minLength: 8)
                Text(GameDiaryCopy.localOnlyBadge)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            }
            Text(draft.body)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(Self.timeText(draft.createdAt))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func reload() async {
        drafts = await GameDiarySupport.loadDrafts()
        loadFailure = nil
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

private struct GameDiaryDraftDetailView: View {
    let draft: GameDiaryDraft

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(draft.title)
                    .font(.title3.weight(.semibold))
                Text(draft.body)
                    .font(.callout)
                Text(GameDiaryCopy.detailFooter)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .navigationTitle(GameDiaryCopy.libraryTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}
