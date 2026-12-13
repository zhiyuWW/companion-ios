import Foundation
import CompanionKit

/// 游戏战绩 SQLite 仓储 App 层共享装配点（v5 `game_stats` 表，零网络）。
enum GameStatsSupport {
    private static let box = StatsRepositoryBox()

    static var repository: (any GameStatsRepository)? {
        get { box.value }
        set { box.set(newValue) }
    }

    static func loadAll() async -> [GameStatRecord] {
        guard let repo = repository else { return [] }
        return (try? await repo.all()) ?? []
    }

    static func recordFinishedMatch(snapshot: NativeGameSnapshot) {
        guard let repo = repository,
              snapshot.isTerminal,
              let game = snapshot.game,
              game.status == "finished",
              let type = game.gameType, !type.isEmpty else { return }
        let outcome: GameDiaryOutcome = {
            switch game.outcome {
            case "player": return .win
            case "bot": return .loss
            case "draw": return .draw
            default:
                if snapshot.outcomeText == "你赢了" || snapshot.outcomeText == "合作猜中了" || snapshot.outcomeText == "你解答成功了" {
                    return .win
                }
                if snapshot.outcomeText == "对方赢了" || snapshot.outcomeText == "本轮未猜中" || snapshot.outcomeText == "本局未解答成功" {
                    return .loss
                }
                return .draw
            }
        }()
        let gameID = game.gameId ?? ""
        Task.detached {
            _ = try? await repo.recordMatch(gameType: type, outcome: outcome, gameID: gameID, playedAt: Date())
        }
    }
}

private final class StatsRepositoryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any GameStatsRepository)?

    var value: (any GameStatsRepository)? {
        lock.lock(); defer { lock.unlock() }; return stored
    }

    func set(_ newValue: (any GameStatsRepository)?) {
        lock.lock(); defer { lock.unlock() }; stored = newValue
    }
}
