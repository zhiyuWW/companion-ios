import SwiftUI
import CompanionKit

/// 游戏卡徽章（M26 A5）：52pt / 16pt 圆角 / 每棋种明暗三元色 + 1pt 边框。
///
/// 上游证据（/tmp/companion_android，只读）：
/// - `feature/games/GameEmblemBadge.kt:30,188-196`：52.dp、RoundedCornerShape(16.dp)、
///   线性渐变背景（bgStart→bgEnd）+ 1.dp border；
/// - `feature/games/GameEmblemBadge.kt:66-186`：19 棋种 × 明暗三元色表；
/// - `feature/games/GamesScreen.kt:563`：`GameEmblemBadge(gameKind = game.canonicalKind)`。
///
/// 色值/尺寸/归一逻辑在 CompanionKit `Games/GameEmblemCatalog.swift`，字形在
/// `Games/GameEmblemGlyph.swift`（19 棋种双字缩写 + 未知按显示名推导 + 「棋」兜底），
/// 本文件只做 SwiftUI 绘制。诚实标注：上游 19 个棋种各自的 Compose Canvas 手绘字形（:223-821）
/// 未逐笔移植，用字形目录的稳定文字字形替代（并非照着上游画出了同一图形）。
struct GameEmblemBadge: View {
    /// 棋种 canonicalKind；`native:gomoku` 这类前缀由目录归一。
    let gameKind: String
    /// 未知棋种按显示名推导字形用；bespoke 棋种忽略。
    var displayName: String?
    /// 可选自定义尺寸（默认 52pt）；传精确尺寸可避免在长网格中叠加 .scaleEffect 额外合成层。
    var size: CGFloat = GameEmblemCatalog.sizePoints

    @Environment(\.colorScheme) private var colorScheme

    private var spec: GameEmblemSpec {
        GameEmblemCatalog.spec(for: gameKind, isDark: colorScheme == .dark)
    }

    /// 19 个 bespoke 棋种 + 未知兜底；UI 只负责展示 token。
    private var glyph: GameEmblemGlyph {
        GameEmblemGlyphCatalog.glyph(forGameKind: gameKind, displayName: displayName)
    }

    var body: some View {
        let ratio = size / GameEmblemCatalog.sizePoints
        let radius = GameEmblemCatalog.cornerRadiusPoints * ratio
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [spec.backgroundStart.color, spec.backgroundEnd.color],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(spec.border.color, lineWidth: GameEmblemCatalog.borderWidthPoints)
            Text(glyph.token)
                .font(.system(size: (glyph.token.count > 1 ? 16 : 22) * ratio, weight: .semibold))
                .foregroundStyle(spec.border.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private extension GameEmblemRGB {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}
