import Testing
import Foundation
@testable import CompanionKit

/// M26 A4：游戏大厅分类与内置目录（上游 GamesViewModel.kt:41-95,221,243-248 + BuiltInGamesCatalog.kt:23-199）。
@Suite("Game 大厅分类与目录（M26）")
struct GameLobbyCatalogTests {
    @Test("GameCategory 五值标签逐字对齐上游")
    func categoryLabels() {
        #expect(GameCategory.allCases.map(\.rawValue) == ["all", "board", "strategy", "deduction", "party"])
        #expect(GameCategory.allCases.map(\.label) == ["全部", "棋类", "策略", "推理", "派对"])
        #expect(GameCategory.filterable.count == 4)
        #expect(GameCategory.filterable == [.board, .strategy, .deduction, .party])
    }

    @Test("内置目录 19 条且分类分布对齐上游")
    func catalogShape() {
        #expect(GameLobbyCatalog.all.count == 19)
        #expect(Set(GameLobbyCatalog.all.map(\.type)).count == 19)
        let counts = Dictionary(grouping: GameLobbyCatalog.all, by: \.category).mapValues(\.count)
        #expect(counts[.board] == 6)
        #expect(counts[.strategy] == 4)
        #expect(counts[.deduction] == 4)
        #expect(counts[.party] == 5)
        #expect(counts[.all] == nil)
    }

    @Test("分类映射逐条抽查（目录五档）")
    func categoryMapping() {
        #expect(GameLobbyCatalog.category(forGameType: "gomoku") == .board)
        #expect(GameLobbyCatalog.category(forGameType: "custom_board") == .board)
        #expect(GameLobbyCatalog.category(forGameType: "blackjack") == .strategy)
        #expect(GameLobbyCatalog.category(forGameType: "pig_dice") == .strategy)
        #expect(GameLobbyCatalog.category(forGameType: "liars_dice") == .deduction)
        #expect(GameLobbyCatalog.category(forGameType: "twenty_questions") == .deduction)
        #expect(GameLobbyCatalog.category(forGameType: "draw_guess") == .party)
        #expect(GameLobbyCatalog.categoryTag(forGameType: "draw_guess") == "派对")
        #expect(GameLobbyCatalog.meta(forGameType: "turtle_soup")?.title == "海龟汤")
        #expect(GameLobbyCatalog.meta(forGameType: "turtle_soup")?.emoji == "🥣")
    }

    @Test("canonicalKind / 未知棋种回落 PARTY（上游 :61-63,221）")
    func canonicalAndFallback() {
        #expect(GameLobbyCatalog.canonicalKind("native:gomoku") == "gomoku")
        #expect(GameLobbyCatalog.canonicalKind("GOMOKU") == "gomoku")
        #expect(GameLobbyCatalog.canonicalKind("gomoku") == "gomoku")
        // 上游 substringAfter(':') 为空串时回落原始 gameType，故 "native:" 归一为 "native:"。
        #expect(GameLobbyCatalog.canonicalKind("native:") == "native:")
        #expect(GameLobbyCatalog.category(forGameType: "mystery_game") == .party)
        #expect(GameLobbyCatalog.categoryTag(forGameType: "mystery_game") == "派对")
        #expect(GameLobbyCatalog.meta(forGameType: "mystery_game") == nil)
        #expect(GameLobbyCatalog.category(forGameType: "server:tictactoe") == .board)
    }

    @Test("筛选语义：ALL 原样、其余过滤且保持顺序（上游 :90-95）")
    func filtering() {
        let types = ["native:gomoku", "native:blackjack", "mystery_game", "native:draw_guess"]
        #expect(GameLobbyCatalog.filtered(types, category: .all, gameType: { $0 }) == types)
        #expect(GameLobbyCatalog.filtered(types, category: .board, gameType: { $0 }) == ["native:gomoku"])
        #expect(GameLobbyCatalog.filtered(types, category: .strategy, gameType: { $0 }) == ["native:blackjack"])
        #expect(GameLobbyCatalog.filtered(types, category: .party, gameType: { $0 }) == ["mystery_game", "native:draw_guess"])
        #expect(GameLobbyCatalog.filtered(types, category: .deduction, gameType: { $0 }).isEmpty)
        #expect(GameLobbyCatalog.filtered([String](), category: .board, gameType: { $0 }).isEmpty)
    }
}

/// M26 A5：游戏卡徽章规格（上游 GameEmblemBadge.kt:30,35-56,63-196）。
@Suite("Game 徽章规格（M26）")
struct GameEmblemCatalogTests {
    @Test("尺寸 / 圆角 / 边框对齐上游 52dp / 16dp / 1dp")
    func frame() {
        #expect(GameEmblemCatalog.sizePoints == 52)
        #expect(GameEmblemCatalog.cornerRadiusPoints == 16)
        #expect(GameEmblemCatalog.borderWidthPoints == 1)
    }

    @Test("19 个 bespoke 棋种与内置目录一一对应")
    func bespokeKinds() {
        #expect(GameEmblemCatalog.bespokeKinds.count == 19)
        #expect(GameEmblemCatalog.bespokeKinds == Set(GameLobbyCatalog.all.map(\.type)))
        #expect(GameEmblemCatalog.bespokeKinds.contains("blackjack"))
        #expect(GameEmblemCatalog.bespokeKinds.contains("old_maid"))
    }

    @Test("gomoku 明暗三元色逐字对齐（:67-71）")
    func gomokuColors() {
        let dark = GameEmblemCatalog.spec(for: "native:gomoku", isDark: true)
        #expect(abs(dark.backgroundStart.red - Double(0x33) / 255) < 1e-9)
        #expect(abs(dark.backgroundStart.green - Double(0x2B) / 255) < 1e-9)
        #expect(abs(dark.backgroundStart.blue - Double(0x1E) / 255) < 1e-9)
        #expect(abs(dark.backgroundEnd.red - Double(0x26) / 255) < 1e-9)
        #expect(abs(dark.border.blue - Double(0x2E) / 255) < 1e-9)

        let light = GameEmblemCatalog.spec(for: "gomoku", isDark: false)
        #expect(abs(light.backgroundStart.red - Double(0xF6) / 255) < 1e-9)
        #expect(abs(light.border.red - Double(0xDD) / 255) < 1e-9)
    }

    @Test("19 棋种均有独立深色背景且明暗不同")
    func distinctColors() {
        let darkStarts = GameEmblemCatalog.bespokeKinds.map {
            GameEmblemCatalog.spec(for: $0, isDark: true).backgroundStart
        }
        #expect(Set(darkStarts.map { "\($0.red),\($0.green),\($0.blue)" }).count == 19)
        for kind in GameEmblemCatalog.bespokeKinds {
            let dark = GameEmblemCatalog.spec(for: kind, isDark: true)
            let light = GameEmblemCatalog.spec(for: kind, isDark: false)
            #expect(dark != light, "棋种 \(kind) 明暗规格不应相同")
            let darkLuma = dark.backgroundStart.red + dark.backgroundStart.green + dark.backgroundStart.blue
            let lightLuma = light.backgroundStart.red + light.backgroundStart.green + light.backgroundStart.blue
            #expect(lightLuma > darkLuma, "棋种 \(kind) 浅色背景应更亮")
        }
    }

    @Test("未收录棋种走 else 兜底色（:182-186）")
    func fallback() {
        let dark = GameEmblemCatalog.spec(for: "mystery_game", isDark: true)
        #expect(abs(dark.backgroundStart.red - Double(0x1C) / 255) < 1e-9)
        #expect(abs(dark.border.green - Double(0x4E) / 255) < 1e-9)
        let light = GameEmblemCatalog.spec(for: "mystery_game", isDark: false)
        #expect(abs(light.backgroundStart.green - Double(0xF2) / 255) < 1e-9)
    }

    @Test("canonicalKind 带前缀与大小写（:64）")
    func canonicalKind() {
        #expect(GameEmblemCatalog.canonicalKind("native:blackjack") == "blackjack")
        #expect(GameEmblemCatalog.canonicalKind("PIG_DICE") == "pig_dice")
        #expect(GameEmblemCatalog.spec(for: "native:blackjack", isDark: true)
            == GameEmblemCatalog.spec(for: "blackjack", isDark: true))
    }
}
