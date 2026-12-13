import Testing
import Foundation
@testable import CompanionKit

private func containsEmoji(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        (0x1F000...0x1FAFF).contains(scalar.value)
            || (0x2600...0x27BF).contains(scalar.value)
            || (0x2B00...0x2BFF).contains(scalar.value)
            || scalar.value == 0xFE0F
    }
}

@Suite("M45 游戏徽章字形（GameEmblemGlyphCatalog）")
struct GameEmblemGlyphTests {
    @Test("19 个 bespoke 棋种都有稳定双字缩写与 ASCII 符号名")
    func bespokeGlyphs() {
        #expect(GameEmblemGlyphCatalog.bespokeKinds.count == 19)
        var tokens: Set<String> = []
        var symbols: Set<String> = []
        for kind in GameEmblemGlyphCatalog.bespokeKinds {
            let glyph = GameEmblemGlyphCatalog.glyph(forGameKind: kind)
            #expect(glyph.source == .bespoke)
            #expect(!glyph.token.isEmpty)
            #expect(glyph.token.count <= GameEmblemGlyphCatalog.maxTokenCharacters)
            #expect(!containsEmoji(glyph.token))
            #expect(!glyph.symbolName.isEmpty)
            #expect(glyph.symbolName.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") })
            tokens.insert(glyph.token)
            symbols.insert(glyph.symbolName)
        }
        #expect(tokens.count == 19)
        #expect(symbols.count == 19)
    }

    @Test("带前缀棋种归一后字形一致（native:Gomoku -> 五子）")
    func canonicalPrefix() {
        let plain = GameEmblemGlyphCatalog.glyph(forGameKind: "gomoku")
        let prefixed = GameEmblemGlyphCatalog.glyph(forGameKind: "native:Gomoku")
        #expect(plain.token == "五子")
        #expect(plain == prefixed)
        #expect(plain.symbolName == "five-in-a-row")
    }

    @Test("未知中文名取前两字（首字/双字缩写）")
    func chineseTitleDerived() {
        let glyph = GameEmblemGlyphCatalog.glyph(forDisplayName: "五子棋")
        #expect(glyph.token == "五子")
        #expect(glyph.source == .titleDerived)
    }

    @Test("未知英文名取前两个字母并大写")
    func englishTitleDerived() {
        #expect(GameEmblemGlyphCatalog.glyph(forDisplayName: "Chess").token == "CH")
        #expect(GameEmblemGlyphCatalog.glyph(forDisplayName: "X").token == "X")
        #expect(GameEmblemGlyphCatalog.glyph(forGameKind: "chess").token == "CH")
    }

    @Test("空串、纯空白 -> 兜底字形")
    func emptyFallback() {
        for name in ["", "   ", "\t\n"] {
            let glyph = GameEmblemGlyphCatalog.glyph(forDisplayName: name)
            #expect(glyph.token == "棋")
            #expect(glyph.symbolName == "piece")
            #expect(glyph.source == .fallback)
        }
    }

    @Test("纯 emoji 输入 -> 兜底字形，不再依赖 emoji 语义")
    func emojiFallback() {
        for name in ["⚫⚪", "🎲", "♟️♟️", "💫"] {
            let glyph = GameEmblemGlyphCatalog.glyph(forDisplayName: name)
            #expect(glyph.token == "棋")
            #expect(glyph.source == .fallback)
            #expect(!containsEmoji(glyph.token))
        }
    }

    @Test("超长名字只取前两字，字形长度有界")
    func longNameBounded() {
        let long = String(repeating: "棋", count: 50)
        let glyph = GameEmblemGlyphCatalog.glyph(forDisplayName: long)
        #expect(glyph.token.count == 2)
        #expect(glyph.token.count <= GameEmblemGlyphCatalog.maxTokenCharacters)
    }

    @Test("同名输入字形稳定（幂等），前后空白不影响结果")
    func idempotent() {
        let a = GameEmblemGlyphCatalog.glyph(forDisplayName: "中国象棋")
        let b = GameEmblemGlyphCatalog.glyph(forDisplayName: "中国象棋")
        let c = GameEmblemGlyphCatalog.glyph(forDisplayName: "  中国象棋  ")
        #expect(a == b)
        #expect(a.token == c.token)
        let kind1 = GameEmblemGlyphCatalog.glyph(forGameKind: "blackjack")
        let kind2 = GameEmblemGlyphCatalog.glyph(forGameKind: "BLACKJACK")
        #expect(kind1 == kind2)
    }

    @Test("所有输出 token 均不含 emoji 标量")
    func neverEmoji() {
        let names = ["五子棋", "Chess", "", "🎲", "⚫⚪🎲", String(repeating: "棋", count: 10)]
        for name in names {
            #expect(!containsEmoji(GameEmblemGlyphCatalog.glyph(forDisplayName: name).token))
        }
        for kind in GameEmblemGlyphCatalog.bespokeKinds {
            #expect(!containsEmoji(GameEmblemGlyphCatalog.glyph(forGameKind: kind).token))
        }
    }

    @Test("兜底字形与目录 emoji 无耦合（catalog 改名不影响 bespoke 字形）")
    func decoupledFromCatalogEmoji() {
        let glyph = GameEmblemGlyphCatalog.glyph(forGameKind: "turtle_soup",
                                                displayName: "任意显示名")
        #expect(glyph.token == "海龟")
        #expect(glyph.source == .bespoke)
        #expect(GameLobbyCatalog.meta(forGameType: "turtle_soup")?.emoji == "🥣")
    }
}
