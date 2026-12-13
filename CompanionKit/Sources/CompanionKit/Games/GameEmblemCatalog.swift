import Foundation

/// 游戏卡徽章规格（纯逻辑，R4：不引入 SwiftUI）。
///
/// 上游证据（/tmp/companion_android，只读）：
/// - `feature/games/GameEmblemBadge.kt:30-57`：`BESPOKE_EMBLEM_KINDS` 19 个棋种；
///   注释写明徽章尺寸 52.dp、圆角 16.dp。
/// - `feature/games/GameEmblemBadge.kt:63,66-186`：kind 归一（`substringAfter(':').lowercase()`）
///   后按棋种 × 明暗取 (背景渐变起, 背景渐变止, 边框) 三元色；未命中走 else 兜底。
/// - `feature/games/GameEmblemBadge.kt:188-196`：`RoundedCornerShape(16.dp)` + `.size(52.dp)`
///   + `.clip(shape)` + 线性渐变背景 + `.border(1.dp, borderColor, shape)`。
/// - `feature/games/GamesScreen.kt:563`：`GameEmblemBadge(gameKind = game.canonicalKind)`。
///
/// 说明（诚实标注）：上游 19 个棋种各自约 30 行 Compose Canvas 手绘字形（GameEmblemBadge.kt:223-821）。
/// 本批只移植「尺寸 / 圆角 / 每棋种三元色 / 边框」这层可判真假的规格；手绘字形未逐笔移植。
/// App 层徽章字形改由 `GameEmblemGlyphCatalog` 提供（不再用目录 emoji 充当字形）。
public struct GameEmblemRGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    /// `0xRRGGBB` / `0xAARRGGBB` 均按 RGB 解析（徽章颜色上游全部不透明）。
    public init(hex: UInt32) {
        self.red = Double((hex >> 16) & 0xFF) / 255.0
        self.green = Double((hex >> 8) & 0xFF) / 255.0
        self.blue = Double(hex & 0xFF) / 255.0
    }
}

public struct GameEmblemSpec: Equatable, Sendable {
    public let backgroundStart: GameEmblemRGB
    public let backgroundEnd: GameEmblemRGB
    public let border: GameEmblemRGB
}

public enum GameEmblemCatalog {
    /// 上游 `GameEmblemBadge.kt:30`：52.dp。
    public static let sizePoints: Double = 52
    /// 上游 `GameEmblemBadge.kt:188`：RoundedCornerShape(16.dp)。
    public static let cornerRadiusPoints: Double = 16
    /// 上游 `GameEmblemBadge.kt:193`：边框 1.dp。
    public static let borderWidthPoints: Double = 1

    /// 上游 `GameEmblemBadge.kt:35-56`（19 个棋种，与目录 BuiltInGamesCatalog 一一对应）。
    public static let bespokeKinds: Set<String> = [
        "gomoku", "xiangqi", "tictactoe", "othello", "connect4",
        "liars_dice", "battleship", "mastermind", "twenty_questions",
        "fate_roulette", "ludo", "liars_bar", "old_maid", "custom_board",
        "truth_or_dare", "turtle_soup", "pig_dice", "draw_guess", "blackjack",
    ]

    /// 上游 `GameEmblemBadge.kt:64`：`gameKind.substringAfter(':').ifBlank { gameKind }.lowercase()`。
    public static func canonicalKind(_ gameKind: String) -> String {
        let afterColon = gameKind.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .dropFirst().first.map(String.init) ?? gameKind
        let trimmed = afterColon.trimmingCharacters(in: .whitespaces)
        let base = trimmed.isEmpty ? gameKind : trimmed
        return base.lowercased()
    }

    private struct Triple {
        let start: UInt32
        let end: UInt32
        let border: UInt32
    }

    /// 上游 `GameEmblemBadge.kt:66-186` 的三元色表，逐棋种 × 明暗抄录。
    private static func triple(for kind: String, isDark: Bool) -> Triple {
        switch kind {
        case "gomoku":
            return isDark
                ? Triple(start: 0xFF332B1E, end: 0xFF262016, border: 0xFF56472E)
                : Triple(start: 0xFFF6EBD4, end: 0xFFEBDCB9, border: 0xFFDDC79D)
        case "xiangqi":
            return isDark
                ? Triple(start: 0xFF36211F, end: 0xFF291817, border: 0xFF623834)
                : Triple(start: 0xFFFCEEE8, end: 0xFFF6DFD5, border: 0xFFE7BFB1)
        case "tictactoe":
            return isDark
                ? Triple(start: 0xFF1A3127, end: 0xFF13251D, border: 0xFF2E5746)
                : Triple(start: 0xFFEBF4EE, end: 0xFFDCECE2, border: 0xFFC2DEC9)
        case "othello":
            return isDark
                ? Triple(start: 0xFF1B3229, end: 0xFF13241D, border: 0xFF305C4A)
                : Triple(start: 0xFFE9F4EE, end: 0xFFD8EBE0, border: 0xFFBAD8C6)
        case "connect4":
            return isDark
                ? Triple(start: 0xFF232C3D, end: 0xFF18202F, border: 0xFF3E4F6E)
                : Triple(start: 0xFFEDF2FA, end: 0xFFDFE8F7, border: 0xFFC2D3EC)
        case "custom_board":
            return isDark
                ? Triple(start: 0xFF2F2A22, end: 0xFF231F18, border: 0xFF524938)
                : Triple(start: 0xFFF5F0E6, end: 0xFFEBE3D3, border: 0xFFD8CBB2)
        case "battleship":
            return isDark
                ? Triple(start: 0xFF162C36, end: 0xFF0F2028, border: 0xFF2B5364)
                : Triple(start: 0xFFEAF5F8, end: 0xFFD8ECF2, border: 0xFFB7D9E4)
        case "ludo":
            return isDark
                ? Triple(start: 0xFF282D22, end: 0xFF1E2219, border: 0xFF47523C)
                : Triple(start: 0xFFF2F6E9, end: 0xFFE6EED7, border: 0xFFCEDBB6)
        case "liars_dice":
            return isDark
                ? Triple(start: 0xFF36281F, end: 0xFF291D16, border: 0xFF614736)
                : Triple(start: 0xFFFCF1E6, end: 0xFFF6E3CF, border: 0xFFE5C6A7)
        case "mastermind":
            return isDark
                ? Triple(start: 0xFF2B2438, end: 0xFF1F1A2B, border: 0xFF4C3F63)
                : Triple(start: 0xFFF3EFFA, end: 0xFFE7E0F5, border: 0xFFD0C3E8)
        case "twenty_questions":
            return isDark
                ? Triple(start: 0xFF1C2E34, end: 0xFF142228, border: 0xFF32535E)
                : Triple(start: 0xFFECF5F6, end: 0xFFDCEDF0, border: 0xFFBEDBE0)
        case "fate_roulette":
            return isDark
                ? Triple(start: 0xFF36262F, end: 0xFF281B22, border: 0xFF614254)
                : Triple(start: 0xFFFCF0F4, end: 0xFFF6E0E8, border: 0xFFE5C1CE)
        case "liars_bar":
            return isDark
                ? Triple(start: 0xFF352320, end: 0xFF271917, border: 0xFF603D37)
                : Triple(start: 0xFFFBF0EA, end: 0xFFF5E1D6, border: 0xFFE3C2B0)
        case "old_maid":
            return isDark
                ? Triple(start: 0xFF332732, end: 0xFF261C25, border: 0xFF5B4459)
                : Triple(start: 0xFFFAF0F8, end: 0xFFF2E2EF, border: 0xFFDFC3D9)
        case "truth_or_dare":
            return isDark
                ? Triple(start: 0xFF382328, end: 0xFF2A191D, border: 0xFF663C46)
                : Triple(start: 0xFFFDF0F2, end: 0xFFF8DFE4, border: 0xFFE8BFC7)
        case "draw_guess":
            return isDark
                ? Triple(start: 0xFF30232E, end: 0xFF241A23, border: 0xFF553B52)
                : Triple(start: 0xFFFAF0F5, end: 0xFFF3E2EB, border: 0xFFE3C6D6)
        case "turtle_soup":
            return isDark
                ? Triple(start: 0xFF20283A, end: 0xFF171E2D, border: 0xFF384664)
                : Triple(start: 0xFFEEF2FA, end: 0xFFE1E8F5, border: 0xFFC8D4EC)
        case "blackjack":
            return isDark
                ? Triple(start: 0xFF1B2E26, end: 0xFF14221C, border: 0xFF305344)
                : Triple(start: 0xFFEDF5F0, end: 0xFFDCECE3, border: 0xFFBED8C9)
        case "pig_dice":
            return isDark
                ? Triple(start: 0xFF34271D, end: 0xFF271D15, border: 0xFF5C4432)
                : Triple(start: 0xFFFCF3E8, end: 0xFFF7E5D1, border: 0xFFE8CBAE)
        default:
            return isDark
                ? Triple(start: 0xFF1C3028, end: 0xFF14241E, border: 0xFF2E4E41)
                : Triple(start: 0xFFEAF2EC, end: 0xFFDFECE3, border: 0xFFC5DACB)
        }
    }

    /// kind 归一后取徽章规格；未收录棋种走上游 else 兜底色。
    public static func spec(for gameKind: String, isDark: Bool) -> GameEmblemSpec {
        let triple = triple(for: canonicalKind(gameKind), isDark: isDark)
        return GameEmblemSpec(
            backgroundStart: GameEmblemRGB(hex: triple.start),
            backgroundEnd: GameEmblemRGB(hex: triple.end),
            border: GameEmblemRGB(hex: triple.border)
        )
    }
}
