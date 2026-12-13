import Foundation

/// XHTML / HTML 正文抽取：有限状态机去标签，块级元素边界形成段落（不引正则库，也不建 DOM）。
enum EPUBXHTMLText {
    struct Result: Equatable {
        /// 章节标题：title 元素优先，其次首个 h1-h6；都没有为 nil。
        let title: String?
        /// 阅读顺序的段落文本（已去标签、解码实体、压缩空白）。
        let paragraphs: [String]
    }

    /// 视为段落边界的块级元素（小写本地名）。
    private static let blockElements: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol",
        "blockquote", "section", "article", "header", "footer", "main", "aside", "nav",
        "table", "tr", "td", "th", "figure", "figcaption", "pre", "hr", "dl", "dt", "dd",
        "body", "html",
    ]

    static func extract(_ markup: String) -> Result {
        let tokens = EPUBXML.tokens(from: markup)
        var paragraphs: [String] = []
        var buffer = ""
        var capturedTitle: String?
        var titleBuffer: String?
        var headingBuffer: String?
        var firstHeading: String?
        /// 位于 head / script / style 内的嵌套深度；其中的文本不进正文。
        var skipDepth = 0

        func flush() {
            let text = EPUBXML.normalizeWhitespace(EPUBXML.decodeEntities(buffer))
            buffer = ""
            guard !text.isEmpty else { return }
            paragraphs.append(text)
        }

        for token in tokens {
            switch token.kind {
            case .text:
                if titleBuffer != nil {
                    titleBuffer?.append(token.text)
                    continue
                }
                guard skipDepth == 0 else { continue }
                buffer += token.text
                headingBuffer?.append(token.text)
            case .open:
                let name = token.localName
                if name == "title" {
                    titleBuffer = ""
                    continue
                }
                if name == "script" || name == "style" || name == "head" {
                    if !token.selfClosing { skipDepth += 1 }
                    continue
                }
                guard skipDepth == 0 else { continue }
                if name == "br" {
                    buffer += " "
                    continue
                }
                if isHeading(name), headingBuffer == nil {
                    headingBuffer = ""
                }
                if blockElements.contains(name) {
                    flush()
                }
            case .close:
                let name = token.localName
                if name == "title" {
                    if let raw = titleBuffer {
                        let value = EPUBXML.normalizeWhitespace(EPUBXML.decodeEntities(raw))
                        if capturedTitle == nil, !value.isEmpty { capturedTitle = value }
                    }
                    titleBuffer = nil
                    continue
                }
                if name == "script" || name == "style" || name == "head" {
                    if skipDepth > 0 { skipDepth -= 1 }
                    continue
                }
                guard skipDepth == 0 else { continue }
                if isHeading(name), let raw = headingBuffer {
                    let value = EPUBXML.normalizeWhitespace(EPUBXML.decodeEntities(raw))
                    if firstHeading == nil, !value.isEmpty { firstHeading = value }
                    headingBuffer = nil
                }
                if blockElements.contains(name) {
                    flush()
                }
            }
        }
        flush()
        return Result(title: capturedTitle ?? firstHeading, paragraphs: paragraphs)
    }

    private static func isHeading(_ name: String) -> Bool {
        ["h1", "h2", "h3", "h4", "h5", "h6"].contains(name)
    }
}
