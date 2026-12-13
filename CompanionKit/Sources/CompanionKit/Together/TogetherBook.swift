import Foundation

/// 本地书籍格式：txt / markdown 走文本导入，epub 走零依赖 EPUB 读取器（M11d 接入）。
public enum BookFormat: String, Equatable, Sendable {
    case txt
    case markdown
    case epub
}

/// 导入后的单章（纯文本，段落已切分）。
public struct ImportedChapter: Equatable, Sendable {
    public let title: String
    public let paragraphs: [String]
    public init(title: String, paragraphs: [String]) {
        self.title = title
        self.paragraphs = paragraphs
    }
}

/// 导入后的整本书。
public struct ImportedBook: Equatable, Sendable {
    public let title: String
    public let format: BookFormat
    public let chapters: [ImportedChapter]
    public init(title: String, format: BookFormat, chapters: [ImportedChapter]) {
        self.title = title
        self.format = format
        self.chapters = chapters
    }
}

/// 导入错误（App 层映射中文文案）。
public enum BookImportError: Error, Equatable, Sendable {
    case unsupportedEncoding
    case empty
    case unreadable
}

/// 本地 txt/markdown 导入（纯逻辑，可单测；对齐 Android LocalBookImporter.kt:24/145/153/180 的
/// 编码探测与章节切分思路，iOS 侧不引第三方库）。
///
/// 章节判据（写清，避免歧义）：
/// - markdown：行首 1–6 个 # 为章节标题；首个标题前的内容若非空归入「前言」。
/// - txt：单行匹配 第N章/第N回/第N节/第N卷/第N篇（N 为数字或中文数字）或 Chapter/CHAPTER + 编号，
///   且该行长度 ≤ 40 字符，视为章节标题；无命中则整本一章。
/// 段落判据：按空行切分；切分后只有 1 段时按单换行切分（中文小说常见排版）。
public enum LocalBookImporter {
    /// 章节标题行最大长度（超长的「第N章」句内引用不算标题）。
    public static let maxHeadingLength = 40

    /// 解码文本：UTF-8 → GB18030（Android 同款探测）→ UTF-16。
    public static func decodeText(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let text = String(data: data, encoding: .utf8), !text.isEmpty { return text }
        let gbRaw = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let text = String(data: data, encoding: String.Encoding(rawValue: gbRaw)), !text.isEmpty { return text }
        if let text = String(data: data, encoding: .utf16), !text.isEmpty { return text }
        return nil
    }

    /// 按文件名后缀推断格式（默认 txt；.epub 由 TogetherBookImporter 分派到 EPUB 读取器）。
    public static func format(forFileName name: String) -> BookFormat {
        let lower = name.lowercased()
        if lower.hasSuffix(".epub") { return .epub }
        if lower.hasSuffix(".md") || lower.hasSuffix(".markdown") { return .markdown }
        return .txt
    }

    /// 导入一本书：解码 → 切章 → 切段。
    public static func importBook(data: Data, fileName: String) throws -> ImportedBook {
        guard let text = decodeText(data) else { throw BookImportError.unsupportedEncoding }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BookImportError.empty }
        let format = format(forFileName: fileName)
        let title = (fileName as NSString).deletingPathExtension
        let chapters = splitChapters(trimmed, format: format)
        guard !chapters.isEmpty else { throw BookImportError.empty }
        return ImportedBook(title: title, format: format, chapters: chapters)
    }

    /// 切章（规则见类型文档）。
    public static func splitChapters(_ text: String, format: BookFormat) -> [ImportedChapter] {
        let lines = text.components(separatedBy: .newlines)
        var chapters: [(title: String, lines: [String])] = []
        var currentTitle = format == .markdown ? "前言" : "正文"
        var currentLines: [String] = []
        var sawHeading = false

        for line in lines {
            if let heading = headingTitle(for: line, format: format) {
                sawHeading = true
                let paragraphs = splitParagraphs(currentLines)
                if !paragraphs.isEmpty {
                    chapters.append((currentTitle, paragraphs))
                }
                currentTitle = heading
                currentLines = []
            } else {
                currentLines.append(line)
            }
        }
        let tail = splitParagraphs(currentLines)
        if !tail.isEmpty { chapters.append((currentTitle, tail)) }
        if !sawHeading {
            return [ImportedChapter(title: currentTitle, paragraphs: tail)]
        }
        return chapters.map { ImportedChapter(title: $0.title, paragraphs: $0.lines) }
    }

    /// 单行是否章节标题；是则返回标题（去掉 markdown # 前缀）。
    public static func headingTitle(for line: String, format: BookFormat) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if format == .markdown {
            guard trimmed.hasPrefix("#") else { return nil }
            let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : title
        }
        guard trimmed.count <= maxHeadingLength else { return nil }
        let patterns = [
            "^第[0-9零一二三四五六七八九十百千两]+[章回节卷篇部][^。！？]*$",
            "^[Cc]hapter\\s+[0-9IVXLCDMivxlcdm]+\\b.*$",
            "^CHAPTER\\s+[0-9IVXLCDMivxlcdm]+\\b.*$",
        ]
        for pattern in patterns {
            if trimmed.range(of: pattern, options: .regularExpression) != nil { return trimmed }
        }
        return nil
    }

    /// 段落切分：先按空行，退化按单换行。
    public static func splitParagraphs(_ lines: [String]) -> [String] {
        let text = lines.joined(separator: "\n")
        var paragraphs: [String] = []
        var buffer: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                let paragraph = buffer.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !paragraph.isEmpty { paragraphs.append(paragraph) }
                buffer = []
            } else {
                buffer.append(trimmed)
            }
        }
        let tail = buffer.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { paragraphs.append(tail) }
        if paragraphs.count == 1 {
            let singleLines = text.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if singleLines.count > 1 { return singleLines }
        }
        return paragraphs
    }
}

/// 一起读本地书导入分派（纯逻辑，可单测）：`.epub` → EPUB 读取器，其余 → 文本导入。
///
/// 章节模型复用 `ImportedChapter`（不新建重复章节模型）；App 层只负责取 `Data` 与文件名，
/// 格式分派、ZIP/OPF 解析都在 CompanionKit 内，保证可在 `swift test` 覆盖。
public enum TogetherBookImporter {
    /// 可导入的格式（文件选择器与页面文案共用）。
    public static let supportedFormats: [BookFormat] = [.txt, .markdown, .epub]

    /// 导入一本书：按扩展名分派。
    ///
    /// - Throws: EPUB 路径抛 `EPUBError`（用户文案见 `EPUBError.userMessage`）；
    ///   文本路径抛 `BookImportError`。
    public static func importBook(data: Data, fileName: String) throws -> ImportedBook {
        if LocalBookImporter.format(forFileName: fileName) == .epub {
            let epub = try EPUBBook.open(data: data, fileName: fileName)
            return ImportedBook(title: epub.title, format: .epub, chapters: epub.chapters)
        }
        return try LocalBookImporter.importBook(data: data, fileName: fileName)
    }
}