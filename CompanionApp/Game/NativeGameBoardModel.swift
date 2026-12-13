import Foundation
import Observation
import CompanionKit

/// 原生对局状态机（M4 井字棋 → M7 扩到服务端可用的 6 种棋 + rematch）。
///
/// 契约证据（vendor 7.5.7，见 NativeGameModels/NativeGameClient 注释与 docs/04）：
/// - 轮询不是 WS；服务端在 action 响应里就返回 Bot 应手后的最新局面（provider.py:1910-2001）。
/// - 轮询节奏 1.8s（网页 native.js:1377）；终局/离开即停（draw_guess 超时靠 /state 懒结算，
///   provider.py:1754-1769，因此必须继续轮询到 finished）。
/// - rematch 是同步端点，返回新 ticket（game/server.py:203-219、provider.py:2023-2170）。
@MainActor
@Observable
public final class NativeGameBoardModel {
    public enum Phase: Equatable {
        case loading
        case playing(NativeGameSnapshot)
        case finished(NativeGameSnapshot)
        /// 未知棋种或服务端不可用棋种（xiangqi：game_xiangqi_engine_unavailable）。
        case unsupported(NativeGameSnapshot, reason: String)
        case failure(title: String, detail: String?)
    }

    public private(set) var link: GameRoomLink
    public private(set) var phase: Phase = .loading
    public private(set) var isSubmitting = false
    public private(set) var isRematching = false
    public private(set) var notice: String?

    /// 每次换局（rematch）/棋局 id 变化时 +1，View 用它重置本地输入（猜测框、草稿笔迹）。
    public private(set) var gameGeneration = 0

    private var client: NativeGameClient?
    private let interval: Duration
    private var isRunning = false
    private var didRequestClose = false
    /// 网关「再来一局」切换新房间前设为 true，防止 onDisappear 重复关闭。
    public var skipCloseOnDisappear = false

    public init(link: GameRoomLink, interval: Duration = .seconds(1.8)) {
        self.link = link
        self.client = NativeGameClient(link: link)
        self.interval = interval
        if self.client == nil {
            self.phase = .failure(title: "该房间不是原生对局房间", detail: "只有 native 路由（/native/{token}）才支持原生对局；legacy 网页房间请用浏览器打开。")
        }
    }

    // MARK: - 投影

    public var snapshot: NativeGameSnapshot? {
        switch phase {
        case .playing(let s), .finished(let s), .unsupported(let s, _): return s
        case .loading, .failure: return nil
        }
    }

    public var kind: NativeGameKind? { snapshot?.kind }

    public var gameTitle: String { kind?.title ?? "原生对局" }

    public var canPlay: Bool {
        guard case .playing(let snapshot) = phase, !isSubmitting else { return false }
        return snapshot.isMyTurn && !snapshot.isTerminal
    }

    /// 对方昵称（state.partner.name；服务端空串时由 displayName 回落「对方」）。
    public var partnerName: String { snapshot?.partner?.displayName ?? "对方" }

    /// 对方头像绝对 URL（原生对局页的 avatar_url 是相对路径，见 NativeGameClient.resolveAvatarURL）。
    public var avatarURL: URL? {
        guard let client, let raw = snapshot?.partner?.avatarUrl else { return nil }
        return client.resolveAvatarURL(raw)
    }

    /// 轮次/操作提示（按棋种；网页同义文案见 native.js:537-553、:1049-1060）。
    public var statusText: String {
        switch phase {
        case .loading: return "正在读取局面…"
        case .unsupported(_, let reason): return reason
        case .finished: return "对局结束"
        case .failure: return "无法读取局面"
        case .playing(let snapshot):
            guard let kind = snapshot.kind else { return "未知棋种" }
            switch kind {
            case .tictactoe, .gomoku:
                return snapshot.isMyTurn ? "轮到你落子" : partnerName + "正在应手"
            case .pigDice:
                return snapshot.isMyTurn ? "轮到你掷骰或存分" : partnerName + "正在掷骰"
            case .blackjack:
                return snapshot.isMyTurn ? "轮到你（要牌或停牌）" : "等待结算"
            case .turtleSoup:
                guard let t = snapshot.game?.turtleSoup else { return "海龟汤" }
                if t.processing == true || t.preparing == true { return partnerName + "正在思考…" }
                return "可以要提示或放弃；提问请在聊天里进行"
            case .drawGuess:
                return snapshot.game?.drawGuess?.isDrawer == true ? "画好后让搭档猜，或自己提交猜测" : "猜猜搭档画的是什么"
            case .xiangqi:
                return "服务端未就绪"
            }
        }
    }

    /// 结算横幅文案：井字棋/五子棋/骰子/21 点沿用网页胜负语；你画我猜/海龟汤用专门句式
    /// （native.js:1116-1122）。
    public var resultBanner: String? {
        guard case .finished(let snapshot) = phase else { return nil }
        switch snapshot.kind {
        case .drawGuess:
            return snapshot.outcomeText == "合作猜中了" ? "✨ 合作猜中啦！" : "😅 本轮未猜中"
        case .turtleSoup:
            return snapshot.outcomeText == "你解答成功了" ? "🔍 你解开汤底了！" : "本局未解答成功"
        default:
            switch snapshot.outcomeText {
            case "你赢了": return "🎉 你赢了这一局"
            case "对方赢了": return "🌿 " + partnerName + "赢了这一局"
            case "平局": return "🤝 棋逢对手，本局平局"
            case .some(let other): return other
            case nil: return nil
            }
        }
    }


    /// 退出对局页时主动关闭服务端房间（POST /api/native/{ticket}/action {"action":"close"}），
    /// 确保不会遗留活跃房间占用配额或继续计费/倒计时；终局/已关闭或幂等重入时安全跳过。
    public func closeRoomOnExit() {
        guard !skipCloseOnDisappear, !didRequestClose, let client else { return }
        if snapshot?.game?.status == "closed" { return }
        didRequestClose = true
        Task.detached {
            _ = try? await client.closeRoom()
        }
    }

    /// 伙伴终局反应台词（逐条对齐网页 native.js:1032-1047 companionReactionLine）。
    public var companionReactionLine: String? {
        guard case .finished(let snapshot) = phase, let game = snapshot.game else { return nil }
        let partner = partnerName
        let seed = game.gameId ?? game.gameType ?? "round"
        var hash: UInt32 = 0
        for scalar in seed.unicodeScalars {
            hash = hash &* 31 &+ scalar.value
        }
        let winner = game.result?.winner ?? {
            switch game.outcome {
            case "player": return "user"
            case "bot": return "companion"
            case "draw": return "draw"
            default: return ""
            }
        }()
        let isCoop = snapshot.kind == .turtleSoup || snapshot.kind == .drawGuess
        let pool: [String]
        if isCoop {
            pool = winner == "user"
                ? ["\(partner)：默契满分！我们配合得太棒了，再来一轮？", "\(partner)：一下子就对上电波啦，继续下一题吧～"]
                : ["\(partner)：差一点点就猜中啦，下一轮一定更有默契！", "\(partner)：这题挺有意思的，要不要换一题再来？"]
        } else if winner == "user" {
            pool = ["\(partner)：这一局下得真漂亮，下局我要认真反击啦～", "\(partner)：被你稳稳拿捏住啦！要不要再来一局？"]
        } else if winner == "companion" {
            pool = ["\(partner)：险胜一筹～刚刚那步好惊险，要不要复仇一局？", "\(partner)：这局归我啦！随时欢迎你再来挑战～"]
        } else {
            pool = ["\(partner)：棋逢对手难分高下，再来一局分个胜负吧？", "\(partner)：势均力敌的一局！要不要再战一盘？"]
        }
        return pool[Int(hash) % pool.count]
    }

    /// 「最近行动」条目（对齐网页 native.js:970-1022 renderHistory）。
    public struct HistoryEntry: Identifiable, Equatable {
        public let id: String
        public let step: Int?
        public let actor: String
        public let detail: String
    }

    public var recentHistory: [HistoryEntry] {
        guard let snapshot, let game = snapshot.game else { return [] }
        let partner = partnerName
        if snapshot.kind == .turtleSoup, let entries = game.turtleSoup?.entries, !entries.isEmpty {
            let kindLabels = ["hint": "提示", "question": "提问", "answer": "推理", "reverse": "反猜"]
            return entries.enumerated().suffix(8).reversed().map { idx, entry in
                let actor = kindLabels[entry.kind ?? ""] ?? "进展"
                let detail: String
                if entry.kind == "hint" {
                    detail = entry.response ?? "已揭示提示"
                } else if entry.kind == "question" {
                    detail = "\(entry.prompt ?? "") → \(entry.response ?? "")"
                } else {
                    detail = entry.response ?? entry.prompt ?? "进展"
                }
                return HistoryEntry(id: "ts-\(idx)", step: idx + 1, actor: actor, detail: detail)
            }
        }
        if snapshot.kind == .pigDice, let history = game.pigDice?.history, !history.isEmpty {
            return history.enumerated().suffix(8).reversed().map { idx, item in
                let actor = item.actor == "human" ? "你" : partner
                let detail: String
                switch item.kind {
                case "cup_roll": detail = "骰盅 \(item.valueText ?? "")"
                case "roll": detail = "掷出 \(item.valueText ?? "") 点"
                case "hold": detail = "存分"
                default: detail = [item.kind, item.valueText].compactMap { $0 }.joined(separator: " ")
                }
                return HistoryEntry(id: "pd-\(idx)", step: idx + 1, actor: actor, detail: detail)
            }
        }
        if snapshot.kind == .drawGuess, let guesses = game.drawGuess?.guesses, !guesses.isEmpty {
            let guesser = (game.drawGuess?.viewerRole == "guesser") ? "你" : partner
            return guesses.enumerated().suffix(8).reversed().map { idx, g in
                let mark = (g.correct == true) ? " · 命中" : " · 未命中"
                return HistoryEntry(id: "dg-\(idx)", step: idx + 1, actor: guesser, detail: (g.guess ?? "") + mark)
            }
        }
        if let moves = game.moves, !moves.isEmpty, (snapshot.kind == .tictactoe || snapshot.kind == .gomoku) {
            let mine = (snapshot.kind == .gomoku) ? game.gomoku?.humanColor : game.state?.humanMark
            let cols = Array("ABCDEFGHIJKLMNO")
            return moves.enumerated().suffix(8).reversed().map { idx, mv in
                let row = mv.count > 0 ? mv[0] : 0
                let col = mv.count > 1 ? mv[1] : 0
                let mark = mv.count > 2 ? mv[2] : 0
                let actor = (mine != nil && mark == mine) ? "你" : partner
                let colLabel = (snapshot.kind == .gomoku && col >= 0 && col < cols.count) ? "\(cols[col])" : "第 \(col + 1) 列"
                let detail = snapshot.kind == .gomoku ? "\(colLabel)\(row + 1)（第 \(row + 1) 行第 \(col + 1) 列）" : "第 \(row + 1) 行，第 \(col + 1) 列"
                return HistoryEntry(id: "mv-\(idx)", step: idx + 1, actor: actor, detail: detail)
            }
        }
        return []
    }

    // MARK: - 轮询

    /// 轮询循环：View 的 .task 调用，离开页面自动取消；终局/不可用/链接失效即停。
    public func run() async {
        guard !isRunning, client != nil else { return }
        isRunning = true
        defer { isRunning = false }
        while !Task.isCancelled {
            let shouldContinue = await refreshOnce()
            if !shouldContinue { return }
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }

    /// 拉一次局面。返回 false 表示无需继续轮询。
    @discardableResult
    public func refreshOnce() async -> Bool {
        guard let client else { return false }
        let previousId = snapshot?.game?.gameId
        do {
            apply(try await client.fetchState())
            if snapshot?.game?.gameId != previousId { gameGeneration += 1 }
            notice = nil
            return !shouldStopPolling
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let presentation = Self.presentation(for: error)
            phase = .failure(title: presentation.title, detail: presentation.detail)
            return !Self.isFatal(error)
        }
    }

    private var shouldStopPolling: Bool {
        switch phase {
        case .finished, .unsupported: return true
        case .playing, .loading, .failure: return false
        }
    }

    private func apply(_ snapshot: NativeGameSnapshot) {
        guard let kind = snapshot.kind, kind.isPlayable else {
            let reason = snapshot.kind == .xiangqi
                ? "中国象棋依赖服务端 Pikafish 引擎，当前网关不可用（game_xiangqi_engine_unavailable）。"
                : "这个房间的棋种暂时不支持原生渲染。"
            phase = .unsupported(snapshot, reason: reason)
            return
        }
        if snapshot.isTerminal {
            phase = .finished(snapshot)
            GameStatsSupport.recordFinishedMatch(snapshot: snapshot)
        } else {
            phase = .playing(snapshot)
        }
    }

    // MARK: - 行动（键集严格对齐 provider.py:1788-1908）

    /// 井字棋/五子棋落子。只在「我的回合」且目标格为空时发起。
    public func play(row: Int, column: Int) async {
        guard let client, case .playing(let snapshot) = phase, canPlay else { return }
        let size = snapshot.kind == .gomoku ? 15 : 3
        guard (0..<size).contains(row), (0..<size).contains(column) else { return }
        if snapshot.kind == .gomoku {
            guard let board = snapshot.game?.gomoku?.board,
                  row < board.count, column < board[row].count, board[row][column] == 0 else { return }
            await submit { try await client.gomokuMove(row: row, column: column) }
        } else {
            guard let board = snapshot.game?.state?.board,
                  row < board.count, column < board[row].count, board[row][column] == 0 else { return }
            await submit { try await client.move(row: row, column: column) }
        }
    }

    /// 掷骰；method 为 nil 时服务端按 table 处理（provider.py:1872-1877）。
    public func pigDiceRoll(method: String? = nil) async {
        guard let client, canPlay else { return }
        await submit { try await client.pigDiceRoll(method: method) }
    }

    public func pigDiceHold() async {
        guard let client, canPlay else { return }
        await submit { try await client.pigDiceHold() }
    }

    public func blackjackHit() async {
        guard let client, canPlay else { return }
        await submit { try await client.blackjackHit() }
    }

    public func blackjackStand() async {
        guard let client, canPlay else { return }
        await submit { try await client.blackjackStand() }
    }

    public func turtleHint() async {
        guard let client, canPlay else { return }
        await submit { try await client.turtleHint() }
    }

    public func turtleGiveUp() async {
        guard let client, canPlay else { return }
        await submit { try await client.turtleGiveUp() }
    }

    // MARK: - 你画我猜（按 ticket role 限制，provider.py:1812-1816）

    public var isDrawer: Bool { snapshot?.game?.drawGuess?.isDrawer == true }

    public func drawStrokes(_ strokes: [NativeDrawStroke]) async {
        guard let client, canPlay, isDrawer else { return }
        await submit { try await client.drawStrokes(strokes) }
    }

    public func drawUndo() async {
        guard let client, canPlay, isDrawer else { return }
        await submit { try await client.drawUndo() }
    }

    public func drawClear() async {
        guard let client, canPlay, isDrawer else { return }
        await submit { try await client.drawClear() }
    }

    public func drawBotGuess(imageDataUrl: String) async {
        guard let client, canPlay, isDrawer else { return }
        await submit { try await client.drawBotGuess(imageDataUrl: imageDataUrl) }
    }

    public func drawGuess(_ guess: String) async {
        guard let client, canPlay, !isDrawer else { return }
        await submit { try await client.drawGuessAttempt(guess) }
    }

    public func drawGiveUp() async {
        guard let client, canPlay else { return }
        await submit { try await client.drawGiveUp() }
    }

    private func submit(_ action: () async throws -> NativeGameSnapshot) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            apply(try await action())
            notice = nil
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let presentation = Self.presentation(for: error)
            notice = presentation.title + (presentation.detail.map { "：" + $0 } ?? "")
            if Self.isFatal(error) {
                phase = .failure(title: presentation.title, detail: presentation.detail)
            }
        }
    }

    // MARK: - 再来一局

    /// 再来一局：POST /api/native/{ticket}/rematch（空 body），返回新 ticket；
    /// 旧 ticket 被服务端就地重绑，但用新 ticket 重建链接更干净（provider.py:2137-2141、:2149-2158）。
    public func rematch() async {
        guard case .finished = phase, let client, !isRematching else { return }
        isRematching = true
        defer { isRematching = false }
        do {
            let result = try await client.rematch()
            if let ticket = result.ticket, let newLink = link.replacingCode(ticket) {
                link = newLink
                self.client = NativeGameClient(link: newLink, transport: client.transport)
            }
            apply(try result.snapshot.validated())
            notice = nil
            if result.ticket == nil {
                notice = "服务端未返回新房间号，已按旧链接重开"
            }
            didRequestClose = false
            restartPollingIfNeeded()
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let presentation = Self.presentation(for: error)
            notice = presentation.title + (presentation.detail.map { "：" + $0 } ?? "")
        }
    }

    /// 终局后轮询已退出；rematch 成功要把循环重新拉起来（离开页面时仍由 .task 取消兜底）。
    private func restartPollingIfNeeded() {
        guard !isRunning else { return }
        Task { await self.run() }
    }

    // MARK: - 错误呈现

    /// 410 = 链接过期、404/405 = 原生端点不可用、原生错误码 expired/xiangqi：不再轮询。
    private static func isFatal(_ error: Error) -> Bool {
        if let error = error as? GatewayError {
            if error.isEndpointUnavailable { return true }
            if let status = error.httpStatus, status == 410 { return true }
        }
        if let error = error as? NativeGameError {
            return error.isLinkExpired || error.isXiangqiEngineUnavailable
        }
        return false
    }

    private static func presentation(for error: Error) -> GatewayErrorPresentation {
        if let error = error as? NativeGameError {
            if error.isXiangqiEngineUnavailable {
                return GatewayErrorPresentation(
                    kind: .endpointUnavailable,
                    title: "中国象棋暂不可用",
                    detail: "服务端未安装 Pikafish 引擎（game_xiangqi_engine_unavailable，provider.py:1770-1774）。"
                )
            }
            if error.isLinkExpired {
                return GatewayErrorPresentation(kind: .httpStatus(410), title: "对局链接已失效", detail: "请回到大厅重新创建或加入房间。")
            }
            if error.isRoleMismatch {
                return GatewayErrorPresentation(kind: .httpStatus(error.httpStatus), title: "角色不匹配", detail: "该操作只允许画者或猜者执行（game_drawer_only / game_guesser_only）。")
            }
            if error.isStillActive {
                return GatewayErrorPresentation(kind: .httpStatus(error.httpStatus), title: "旧对局尚未结束", detail: "再来一局需要旧局已结束（game_still_active）。")
            }
            return GatewayErrorPresentation(kind: .httpStatus(error.httpStatus), title: "对局操作被拒绝", detail: "该操作未被接受，请稍后重试或返回大厅重新进入对局。")
        }
        if let error = error as? GatewayError {
            if error.isEndpointUnavailable {
                return GatewayErrorPresentation(
                    kind: .endpointUnavailable,
                    title: "原生对局端点不可用",
                    detail: "网关未开启 mobile.proxy_rooms 代理，或房间链接已失效（docs/12 §2 代理路由；vendor game/server.py:97-99）。"
                )
            }
            if let status = error.httpStatus, status == 410 {
                return GatewayErrorPresentation(kind: .httpStatus(410), title: "对局链接已失效", detail: "请回到大厅重新创建或加入房间。")
            }
        }
        return GatewayErrorText.presentation(for: error, context: .status)
    }
}
