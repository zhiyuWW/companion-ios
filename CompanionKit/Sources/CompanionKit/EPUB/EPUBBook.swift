import Foundation

/// 解析完成的 EPUB 书（章节模型复用 Together/ImportedChapter，App 层可直接送进阅读页）。
public struct EPUBBook: Equatable, Sendable {
    /// 书名：优先 OPF metadata 的 dc:title，缺失回退到文件名（去扩展名）。
    public let title: String
    /// 阅读顺序的章节（顺序 = OPF spine 的 itemref 顺序）。
    public let chapters: [ImportedChapter]

    init(title: String, chapters: [ImportedChapter]) {
        self.title = title
        self.chapters = chapters
    }

    /// 从内存字节打开一本 EPUB（ZIP → META-INF/container.xml → OPF manifest/spine → XHTML 取文）。
    ///
    /// - Parameters:
    ///   - data: 完整 EPUB 文件字节。
    ///   - fileName: 原始文件名；仅用于在 OPF 缺 dc:title 时回退书名。
    /// - Throws: EPUBError；结构损坏、ZIP64、加密条目、空 spine 等均有独立 case。
    public static func open(data: Data, fileName: String = "untitled.epub") throws -> EPUBBook {
        let archive = try EPUBZipArchive(data: data)
        let packagePath = try containerRootFile(in: archive)
        let packageText = try text(at: packagePath, in: archive)
        let package = try parsePackage(packageText, path: packagePath)

        var chapters: [ImportedChapter] = []
        for idref in package.spine {
            guard let item = package.manifest[idref] else {
                throw EPUBError.invalidOPF("spine 引用了 manifest 中不存在的 id：" + idref)
            }
            guard isXHTML(item) else { continue }
            let path = resolve(item.href, relativeTo: package.path)
            let markup = try text(at: path, in: archive)
            let extracted = EPUBXHTMLText.extract(markup)
            let fallback = fileStem(path)
            let chapterTitle = extracted.title ?? (fallback.isEmpty ? "正文" : fallback)
            chapters.append(ImportedChapter(title: chapterTitle, paragraphs: extracted.paragraphs))
        }
        guard !chapters.isEmpty else {
            throw EPUBError.invalidOPF("spine 中没有可读的 XHTML 章节")
        }

        let metadataTitle = package.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackTitle = fileStem(fileName)
        let title = metadataTitle.isEmpty
            ? (fallbackTitle.isEmpty ? "未命名书籍" : fallbackTitle)
            : metadataTitle
        return EPUBBook(title: title, chapters: chapters)
    }

    // MARK: - 容器

    /// 读 META-INF/container.xml，取第一个 rootfile 的 full-path（OPF 路径）。
    private static func containerRootFile(in archive: EPUBZipArchive) throws -> String {
        let text = try text(at: "META-INF/container.xml", in: archive)
        for token in EPUBXML.tokens(from: text) where token.kind == .open && token.localName == "rootfile" {
            if let rootPath = token.attributes["full-path"], !rootPath.isEmpty {
                return rootPath
            }
        }
        throw EPUBError.invalidContainerXML
    }

    // MARK: - OPF

    /// 解析 OPF 的 metadata 标题、manifest（id → href/media-type）与 spine（idref 顺序）。
    private static func parsePackage(_ text: String, path: String) throws -> OPFDocument {
        let tokens = EPUBXML.tokens(from: text)
        var manifest: [String: OPFManifestItem] = [:]
        var spine: [String] = []
        var capturedTitle: String?
        var titleBuffer: String?

        for token in tokens {
            switch token.kind {
            case .text:
                if titleBuffer != nil { titleBuffer?.append(token.text) }
            case .open:
                switch token.localName {
                case "title":
                    titleBuffer = ""
                case "item":
                    if let id = token.attributes["id"], let href = token.attributes["href"] {
                        manifest[id] = OPFManifestItem(
                            href: href,
                            mediaType: token.attributes["media-type"] ?? "")
                    }
                case "itemref":
                    if let idref = token.attributes["idref"] { spine.append(idref) }
                default:
                    break
                }
            case .close:
                if token.localName == "title", let raw = titleBuffer {
                    let value = EPUBXML.normalizeWhitespace(EPUBXML.decodeEntities(raw))
                    if capturedTitle == nil, !value.isEmpty { capturedTitle = value }
                    titleBuffer = nil
                }
            }
        }

        guard !manifest.isEmpty else { throw EPUBError.invalidOPF("缺少 manifest") }
        guard !spine.isEmpty else { throw EPUBError.emptySpine }
        return OPFDocument(path: path, title: capturedTitle, manifest: manifest, spine: spine)
    }

    // MARK: - 路径与媒体类型

    private static func text(at path: String, in archive: EPUBZipArchive) throws -> String {
        let data = try archive.read(path)
        guard let decoded = LocalBookImporter.decodeText(data) else {
            throw EPUBError.unsupportedTextEncoding(path)
        }
        return decoded
    }

    /// spine 条目是否可当正文读（以 media-type 为准；缺 media-type 时按扩展名兜底）。
    private static func isXHTML(_ item: OPFManifestItem) -> Bool {
        let mediaType = item.mediaType.lowercased()
        if mediaType.contains("xhtml") || mediaType.contains("html") { return true }
        if !mediaType.isEmpty { return false }
        let href = item.href.lowercased()
        return href.hasSuffix(".xhtml") || href.hasSuffix(".html") || href.hasSuffix(".htm")
    }

    /// 把 manifest 的 href 解析成归档内路径：去 fragment、percent 解码、相对 OPF 目录、归一化 . 与 ..
    private static func resolve(_ href: String, relativeTo packagePath: String) -> String {
        var target = href
        if let fragment = target.firstIndex(of: "#") { target = String(target[..<fragment]) }
        if let decoded = target.removingPercentEncoding { target = decoded }
        if target.hasPrefix("/") { return normalizePath(String(target.dropFirst())) }
        let base: String
        if let slash = packagePath.lastIndex(of: "/") {
            base = String(packagePath[...slash])
        } else {
            base = ""
        }
        return normalizePath(base + target)
    }

    private static func normalizePath(_ path: String) -> String {
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".":
                continue
            case "..":
                if !parts.isEmpty { parts.removeLast() }
            default:
                parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    /// dir/name.ext → name；没有扩展名时原样返回最后一段。
    private static func fileStem(_ path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return last }
        return String(last[..<dot])
    }
}

/// OPF manifest 的单条 item。
private struct OPFManifestItem {
    let href: String
    let mediaType: String
}

/// OPF 里本读取器需要的信息。
private struct OPFDocument {
    let path: String
    let title: String?
    let manifest: [String: OPFManifestItem]
    let spine: [String]
}
