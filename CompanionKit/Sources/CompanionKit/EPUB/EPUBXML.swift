import Foundation

/// 一个 XML 词法单元；只服务 EPUB 的 container.xml / OPF / XHTML 这类小文档，不做 DOM 树。
struct EPUBXMLToken: Equatable {
    enum Kind: Equatable {
        case open
        case close
        case text
    }

    let kind: Kind
    /// 原始标签名（保留命名空间前缀，如 dc:title）；text 单元为空串。
    let name: String
    /// 属性表；键统一转小写，值已做实体解码。
    let attributes: [String: String]
    /// text 单元的原文；其余为空串。
    let text: String
    let selfClosing: Bool

    /// 去掉命名空间前缀并转小写后的本地名（dc:title → title）。
    var localName: String {
        guard let colon = name.lastIndex(of: ":") else { return name.lowercased() }
        return String(name[name.index(after: colon)...]).lowercased()
    }
}

/// 最小 XML 词法扫描 + 实体解码（零依赖；够 OPF / container.xml 用）。
enum EPUBXML {
    /// 把 XML 文本切成 open / close / text 三类单元；注释、处理指令、DOCTYPE、CDATA 按规范处理。
    static func tokens(from text: String) -> [EPUBXMLToken] {
        let characters = Array(text)
        var tokens: [EPUBXMLToken] = []
        var index = 0
        var textStart = 0

        func flushText(upTo end: Int) {
            guard end > textStart else { return }
            let slice = String(characters[textStart..<end])
            if !slice.isEmpty {
                tokens.append(EPUBXMLToken(kind: .text, name: "", attributes: [:], text: slice, selfClosing: false))
            }
        }

        while index < characters.count {
            guard characters[index] == "<" else {
                index += 1
                continue
            }
            if matches(characters, at: index, prefix: "<!--") {
                flushText(upTo: index)
                index = indexAfter(characters, from: index + 4, terminator: "-->") ?? characters.count
                textStart = index
                continue
            }
            if matches(characters, at: index, prefix: "<![CDATA[") {
                flushText(upTo: index)
                let contentStart = index + 9
                let end = indexAfter(characters, from: contentStart, terminator: "]]>") ?? characters.count
                let contentEnd = max(contentStart, end - 3)
                if contentEnd > contentStart {
                    let slice = String(characters[contentStart..<contentEnd])
                    if !slice.isEmpty {
                        tokens.append(EPUBXMLToken(kind: .text, name: "", attributes: [:], text: slice, selfClosing: false))
                    }
                }
                index = end
                textStart = index
                continue
            }
            if matches(characters, at: index, prefix: "<!") || matches(characters, at: index, prefix: "<?") {
                flushText(upTo: index)
                index = indexAfter(characters, from: index + 2, terminator: ">") ?? characters.count
                textStart = index
                continue
            }

            flushText(upTo: index)
            var end = index + 1
            var quote: Character?
            while end < characters.count {
                let character = characters[end]
                if let activeQuote = quote {
                    if character == activeQuote { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if character == ">" {
                    break
                }
                end += 1
            }
            guard end < characters.count else {
                index = characters.count
                textStart = index
                break
            }
            if let token = parseTag(String(characters[(index + 1)..<end])) {
                tokens.append(token)
            }
            index = end + 1
            textStart = index
        }
        flushText(upTo: characters.count)
        return tokens
    }

    /// 解码常见 XML 实体：5 个预定义实体、nbsp 与十进制/十六进制数字实体；未知实体原样保留。
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            if characters[index] == "&",
               let semicolon = semicolonIndex(characters, from: index + 1),
               let decoded = decodeEntity(String(characters[(index + 1)..<semicolon])) {
                result.append(decoded)
                index = semicolon + 1
            } else {
                result.append(characters[index])
                index += 1
            }
        }
        return result
    }

    /// 把连续空白压成单个空格并去掉首尾空白（正文段落与标题共用）。
    static func normalizeWhitespace(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var previousWasWhitespace = true
        for character in text {
            if character.isWhitespace {
                if !previousWasWhitespace {
                    result.append(" ")
                    previousWasWhitespace = true
                }
            } else {
                result.append(character)
                previousWasWhitespace = false
            }
        }
        if result.hasSuffix(" ") { result.removeLast() }
        return result
    }

    // MARK: - 私有

    private static func parseTag(_ rawTag: String) -> EPUBXMLToken? {
        var content = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let isClosing = content.hasPrefix("/")
        if isClosing { content.removeFirst() }
        let isSelfClosing = content.hasSuffix("/")
        if isSelfClosing { content.removeLast() }

        var index = content.startIndex
        while index < content.endIndex, content[index].isWhitespace {
            index = content.index(after: index)
        }
        var name = ""
        while index < content.endIndex, !content[index].isWhitespace, content[index] != "/" {
            name.append(content[index])
            index = content.index(after: index)
        }
        guard !name.isEmpty else { return nil }
        if isClosing {
            return EPUBXMLToken(kind: .close, name: name, attributes: [:], text: "", selfClosing: false)
        }
        let attributes = parseAttributes(content[index...])
        return EPUBXMLToken(kind: .open, name: name, attributes: attributes, text: "", selfClosing: isSelfClosing)
    }

    private static func parseAttributes(_ source: Substring) -> [String: String] {
        var attributes: [String: String] = [:]
        var index = source.startIndex
        while index < source.endIndex {
            while index < source.endIndex, source[index].isWhitespace || source[index] == "/" {
                index = source.index(after: index)
            }
            guard index < source.endIndex else { break }
            var name = ""
            while index < source.endIndex, !source[index].isWhitespace, source[index] != "=" {
                name.append(source[index])
                index = source.index(after: index)
            }
            while index < source.endIndex, source[index].isWhitespace {
                index = source.index(after: index)
            }
            var value = ""
            if index < source.endIndex, source[index] == "=" {
                index = source.index(after: index)
                while index < source.endIndex, source[index].isWhitespace {
                    index = source.index(after: index)
                }
                if index < source.endIndex, source[index] == "\"" || source[index] == "'" {
                    let quote = source[index]
                    index = source.index(after: index)
                    while index < source.endIndex, source[index] != quote {
                        value.append(source[index])
                        index = source.index(after: index)
                    }
                    if index < source.endIndex { index = source.index(after: index) }
                } else {
                    while index < source.endIndex, !source[index].isWhitespace, source[index] != "/" {
                        value.append(source[index])
                        index = source.index(after: index)
                    }
                }
            }
            if !name.isEmpty {
                attributes[name.lowercased()] = decodeEntities(value)
            }
        }
        return attributes
    }

    private static func decodeEntity(_ body: String) -> String? {
        switch body {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        default: break
        }
        guard body.hasPrefix("#") else { return nil }
        let number = body.dropFirst()
        let value: UInt32?
        if number.hasPrefix("x") || number.hasPrefix("X") {
            value = UInt32(number.dropFirst(), radix: 16)
        } else {
            value = UInt32(number, radix: 10)
        }
        guard let value, let scalar = UnicodeScalar(value) else { return nil }
        return String(Character(scalar))
    }

    private static func semicolonIndex(_ characters: [Character], from start: Int) -> Int? {
        let limit = min(characters.count, start + 12)
        var index = start
        while index < limit {
            if characters[index] == ";" { return index }
            index += 1
        }
        return nil
    }

    private static func matches(_ characters: [Character], at index: Int, prefix: String) -> Bool {
        let prefixCharacters = Array(prefix)
        guard index + prefixCharacters.count <= characters.count else { return false }
        for offset in 0..<prefixCharacters.count where characters[index + offset] != prefixCharacters[offset] {
            return false
        }
        return true
    }

    private static func indexAfter(_ characters: [Character], from start: Int, terminator: String) -> Int? {
        let terminatorCharacters = Array(terminator)
        guard !terminatorCharacters.isEmpty else { return start }
        var index = start
        while index + terminatorCharacters.count <= characters.count {
            if Array(characters[index..<(index + terminatorCharacters.count)]) == terminatorCharacters {
                return index + terminatorCharacters.count
            }
            index += 1
        }
        return nil
    }
}
