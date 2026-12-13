import Foundation
import Testing
@testable import CompanionKit

@Suite struct EPUBTests {
    // MARK: - 最小 ZIP 构造器（测试自己拼字节，不依赖真实文件）

    private struct Entry {
        let path: String
        let method: UInt16
        let payload: [UInt8]
        let uncompressedSize: Int
        var flags: UInt16 = 0
    }

    private func stored(_ path: String, _ text: String) -> Entry {
        let payload = Array(text.utf8)
        return Entry(path: path, method: 0, payload: payload, uncompressedSize: payload.count)
    }

    private func hexBytes(_ hex: String) -> [UInt8] {
        var result: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            result.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return result
    }

    private func appendU16(_ value: UInt16, _ bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
    }

    private func appendU32(_ value: UInt32, _ bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }

    private func makeZip(_ entries: [Entry]) -> Data {
        var output: [UInt8] = []
        var centralDirectory: [UInt8] = []
        for entry in entries {
            let name = Array(entry.path.utf8)
            let localOffset = output.count

            appendU32(0x0403_4B50, &output)
            appendU16(20, &output)
            appendU16(entry.flags, &output)
            appendU16(entry.method, &output)
            appendU16(0, &output)
            appendU16(0, &output)
            appendU32(0, &output)
            appendU32(UInt32(entry.payload.count), &output)
            appendU32(UInt32(entry.uncompressedSize), &output)
            appendU16(UInt16(name.count), &output)
            appendU16(0, &output)
            output.append(contentsOf: name)
            output.append(contentsOf: entry.payload)

            appendU32(0x0201_4B50, &centralDirectory)
            appendU16(20, &centralDirectory)
            appendU16(20, &centralDirectory)
            appendU16(entry.flags, &centralDirectory)
            appendU16(entry.method, &centralDirectory)
            appendU16(0, &centralDirectory)
            appendU16(0, &centralDirectory)
            appendU32(0, &centralDirectory)
            appendU32(UInt32(entry.payload.count), &centralDirectory)
            appendU32(UInt32(entry.uncompressedSize), &centralDirectory)
            appendU16(UInt16(name.count), &centralDirectory)
            appendU16(0, &centralDirectory)
            appendU16(0, &centralDirectory)
            appendU16(0, &centralDirectory)
            appendU16(0, &centralDirectory)
            appendU32(0, &centralDirectory)
            appendU32(UInt32(localOffset), &centralDirectory)
            centralDirectory.append(contentsOf: name)
        }
        let directoryOffset = output.count
        output.append(contentsOf: centralDirectory)
        appendU32(0x0605_4B50, &output)
        appendU16(0, &output)
        appendU16(0, &output)
        appendU16(UInt16(entries.count), &output)
        appendU16(UInt16(entries.count), &output)
        appendU32(UInt32(centralDirectory.count), &output)
        appendU32(UInt32(directoryOffset), &output)
        appendU16(0, &output)
        return Data(output)
    }

    // MARK: - 测试夹具

    private func containerXML(opfPath: String) -> String {
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"" + opfPath + "\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"
    }

    private func opfXML(
        title: String?,
        items: [(id: String, href: String, mediaType: String)],
        spine: [String]
    ) -> String {
        let metadata = title.map { "<dc:title>" + $0 + "</dc:title>" } ?? ""
        let manifest = items.map {
            "<item id=\"" + $0.id + "\" href=\"" + $0.href + "\" media-type=\"" + $0.mediaType + "\"/>"
        }.joined()
        let itemrefs = spine.map { "<itemref idref=\"" + $0 + "\"/>" }.joined()
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\">"
            + "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">" + metadata + "</metadata>"
            + "<manifest>" + manifest + "</manifest>"
            + "<spine>" + itemrefs + "</spine></package>"
    }

    private func xhtmlXML(title: String?, body: String) -> String {
        let head = title.map { "<title>" + $0 + "</title>" } ?? ""
        return "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head>" + head + "</head><body>" + body + "</body></html>"
    }

    private func makeEPUB(
        opfPath: String = "OPS/content.opf",
        title: String? = "测试书",
        items: [(id: String, href: String, mediaType: String)],
        spine: [String],
        chapters: [Entry]
    ) -> Data {
        var entries: [Entry] = [
            stored("META-INF/container.xml", containerXML(opfPath: opfPath)),
            stored(opfPath, opfXML(title: title, items: items, spine: spine)),
        ]
        entries.append(contentsOf: chapters)
        return makeZip(entries)
    }

    // MARK: - 1. stored ZIP

    @Test func storedZipBookReads() throws {
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: "第一章 起点", body: "<p>第一段。</p><p>第二段。</p>"))])
        let book = try EPUBBook.open(data: data)
        #expect(book.title == "测试书")
        #expect(book.chapters.count == 1)
        #expect(book.chapters[0].title == "第一章 起点")
        #expect(book.chapters[0].paragraphs == ["第一段。", "第二段。"])
    }

    // MARK: - 2. deflate ZIP（外部 Python 生成的 RFC1951 裸 deflate，非 Apple 自产自销）

    @Test func deflateZipBookReads() throws {
        // Python: zlib.compressobj(9, zlib.DEFLATED, -15) 压缩下方 40 字节 UTF-8 文本。
        let hex = "b329b07bd6d7f36447d7cb19ad2fd6ef56504bcc2db05678b6b5fbc5faa90a29a969398925a936fa057600"
        let plainText = "<p>掌上阅读 &amp; 测试 deflate</p>"
        #expect(plainText.utf8.count == 40)
        let payload = hexBytes(hex)
        #expect(payload.count == 43)
        let deflated = Entry(
            path: "OPS/Text/deflated.xhtml",
            method: 8,
            payload: payload,
            uncompressedSize: plainText.utf8.count)
        let data = makeEPUB(
            items: [("c1", "Text/deflated.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [deflated])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters.count == 1)
        #expect(book.chapters[0].title == "deflated")
        #expect(book.chapters[0].paragraphs == ["掌上阅读 & 测试 deflate"])
    }

    // MARK: - 3. spine 顺序

    @Test func spineOrderFollowsItemrefOrder() throws {
        let data = makeEPUB(
            items: [
                ("c1", "Text/one.xhtml", "application/xhtml+xml"),
                ("c2", "Text/two.xhtml", "application/xhtml+xml"),
                ("c3", "Text/three.xhtml", "application/xhtml+xml"),
            ],
            spine: ["c3", "c1", "c2"],
            chapters: [
                stored("OPS/Text/one.xhtml", xhtmlXML(title: "一", body: "<p>甲</p>")),
                stored("OPS/Text/two.xhtml", xhtmlXML(title: "二", body: "<p>乙</p>")),
                stored("OPS/Text/three.xhtml", xhtmlXML(title: "三", body: "<p>丙</p>")),
            ])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters.map(\.title) == ["三", "一", "二"])
        #expect(book.chapters.map { $0.paragraphs } == [["丙"], ["甲"], ["乙"]])
    }

    // MARK: - 4. 书名：OPF 优先、文件名回退

    @Test func bookTitleComesFromOPFMetadata() throws {
        let data = makeEPUB(
            title: "  元数据书名  ",
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: nil, body: "<p>正文</p>"))])
        let book = try EPUBBook.open(data: data, fileName: "文件名.epub")
        #expect(book.title == "元数据书名")
    }

    @Test func bookTitleFallsBackToFileName() throws {
        let data = makeEPUB(
            title: nil,
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: nil, body: "<p>正文</p>"))])
        let book = try EPUBBook.open(data: data, fileName: "本地书.epub")
        #expect(book.title == "本地书")
    }

    // MARK: - 5. 实体解码

    @Test func decodesCommonAndNumericEntities() throws {
        let decoded = EPUBXML.decodeEntities("&amp; &lt; &gt; &quot; &#39; &#x4E2D; &#20013; &bogus;")
        #expect(decoded == "& < > \" ' 中 中 &bogus;")
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: "实体", body: "<p>A &amp; B &lt;tag&gt; &quot;q&quot; &#39;s&#39; &#x4E2D;&#20013;</p>"))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters[0].paragraphs == ["A & B <tag> \"q\" 's' 中中"])
    }

    // MARK: - 6. 损坏数据

    @Test func corruptedDataThrows() throws {
        #expect(throws: EPUBError.emptyData) {
            try EPUBBook.open(data: Data())
        }
        #expect(throws: EPUBError.notAZipArchive) {
            try EPUBBook.open(data: Data("这不是一个 zip 文件".utf8))
        }

        // 结构合法但中央目录偏移越界 → corruptedArchive。
        var bytes = Array(makeZip([stored("a.txt", "b")]))
        let eocd = bytes.count - 22
        bytes[eocd + 16] = 0xFF
        bytes[eocd + 17] = 0xFF
        bytes[eocd + 18] = 0x00
        bytes[eocd + 19] = 0x00
        #expect(throws: EPUBError.corruptedArchive) {
            try EPUBBook.open(data: Data(bytes))
        }
    }

    // MARK: - 7. ZIP64 明确报错

    @Test func zip64ThrowsExplicitError() {
        var bytes: [UInt8] = []
        appendU32(0x0605_4B50, &bytes)
        appendU16(0, &bytes)
        appendU16(0, &bytes)
        appendU16(0xFFFF, &bytes)
        appendU16(0xFFFF, &bytes)
        appendU32(0xFFFF_FFFF, &bytes)
        appendU32(0xFFFF_FFFF, &bytes)
        appendU16(0, &bytes)
        #expect(bytes.count == 22)
        #expect(throws: EPUBError.unsupportedZip64) {
            try EPUBBook.open(data: Data(bytes))
        }
    }

    // MARK: - 8. 空 spine

    @Test func emptySpineThrows() {
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: [],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: nil, body: "<p>正文</p>"))])
        #expect(throws: EPUBError.emptySpine) {
            try EPUBBook.open(data: data)
        }
    }

    // MARK: - 9. 加密条目 / 未知压缩方法

    @Test func encryptedEntryThrows() {
        let encrypted = Entry(
            path: "OPS/Text/ch1.xhtml",
            method: 0,
            payload: Array(xhtmlXML(title: nil, body: "<p>正版加密</p>").utf8),
            uncompressedSize: xhtmlXML(title: nil, body: "<p>正版加密</p>").utf8.count,
            flags: 0x0001)
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [encrypted])
        #expect(throws: EPUBError.encryptedEntry("OPS/Text/ch1.xhtml")) {
            try EPUBBook.open(data: data)
        }
    }

    @Test func unsupportedCompressionThrows() {
        let raw = Array(xhtmlXML(title: nil, body: "<p>正文</p>").utf8)
        let unsupported = Entry(path: "OPS/Text/ch1.xhtml", method: 12, payload: raw, uncompressedSize: raw.count)
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [unsupported])
        #expect(throws: EPUBError.unsupportedCompression(method: 12, path: "OPS/Text/ch1.xhtml")) {
            try EPUBBook.open(data: data)
        }
    }

    // MARK: - 10. container / manifest 错误

    @Test func missingContainerThrows() {
        let data = makeZip([
            stored("OPS/content.opf", opfXML(
                title: "书",
                items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
                spine: ["c1"])),
        ])
        #expect(throws: EPUBError.missingEntry("META-INF/container.xml")) {
            try EPUBBook.open(data: data)
        }
    }

    @Test func invalidContainerXMLThrows() {
        let data = makeZip([stored("META-INF/container.xml", "<container><rootfiles></rootfiles></container>")])
        #expect(throws: EPUBError.invalidContainerXML) {
            try EPUBBook.open(data: data)
        }
    }

    @Test func spineReferencingUnknownIDThrows() {
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["does-not-exist"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: nil, body: "<p>正文</p>"))])
        #expect(throws: EPUBError.self) {
            try EPUBBook.open(data: data)
        }
    }

    // MARK: - 11. XHTML 取文规则

    @Test func skipsHeadScriptAndStyleText() throws {
        let body = "<p>正文一</p><script>不该出现()</script><style>.x{color:red}</style><p>正文二</p>"
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: "章节名", body: body))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters[0].title == "章节名")
        #expect(book.chapters[0].paragraphs == ["正文一", "正文二"])
    }

    @Test func blockElementsSplitParagraphsAndInlineMerges() throws {
        let body = "<div>第一段<span>内联</span></div><p>第二段<br/>换行</p>"
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: nil, body: body))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters[0].paragraphs == ["第一段内联", "第二段 换行"])
    }

    @Test func chapterTitleFallsBackToHeadingThenFileName() throws {
        let data = makeEPUB(
            items: [
                ("c1", "Text/one.xhtml", "application/xhtml+xml"),
                ("c2", "Text/plain_name.xhtml", "application/xhtml+xml"),
            ],
            spine: ["c1", "c2"],
            chapters: [
                stored("OPS/Text/one.xhtml", xhtmlXML(title: nil, body: "<h1>标题来自 H1</h1><p>甲</p>")),
                stored("OPS/Text/plain_name.xhtml", xhtmlXML(title: nil, body: "<p>乙</p>")),
            ])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters[0].title == "标题来自 H1")
        #expect(book.chapters[1].title == "plain_name")
    }

    // MARK: - 12. 路径解析

    @Test func percentEncodedHrefResolves() throws {
        let data = makeEPUB(
            items: [("c1", "Text/ch%201.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch 1.xhtml", xhtmlXML(title: "空格路径", body: "<p>正文</p>"))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters.count == 1)
        #expect(book.chapters[0].title == "空格路径")
        #expect(book.chapters[0].paragraphs == ["正文"])
    }

    @Test func parentDirectoryHrefResolves() throws {
        let data = makeEPUB(
            opfPath: "OPS/package/content.opf",
            items: [("c1", "../Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: "上级路径", body: "<p>正文</p>"))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters[0].title == "上级路径")
    }

    // MARK: - 13. 空白与缩进

    @Test func collapsesWhitespaceAndTrimsIndent() throws {
        let body = "<p>\n    第一行\n    继续\n</p><p>\u{3000}第二段</p>"
        let data = makeEPUB(
            items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
            spine: ["c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: nil, body: body))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters[0].paragraphs == ["第一行 继续", "第二段"])
    }

    // MARK: - 14. 非 XHTML spine 条目被跳过

    @Test func nonXHTMLSpineItemsAreSkipped() throws {
        let data = makeEPUB(
            items: [
                ("cover", "Images/cover.jpg", "image/jpeg"),
                ("c1", "Text/ch1.xhtml", "application/xhtml+xml"),
            ],
            spine: ["cover", "c1"],
            chapters: [stored("OPS/Text/ch1.xhtml", xhtmlXML(title: "正文章", body: "<p>正文</p>"))])
        let book = try EPUBBook.open(data: data)
        #expect(book.chapters.count == 1)
        #expect(book.chapters[0].title == "正文章")
    }

    // MARK: - 15. Adobe DRM：META-INF/encryption.xml 存在即报加密（不能把密文当正文）

    @Test func presentEncryptionManifestThrowsEncryptedEntry() {
        let data = makeZip([
            stored("META-INF/encryption.xml",
                   "<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"></encryption>"),
            stored("META-INF/container.xml", containerXML(opfPath: "OPS/content.opf")),
            stored("OPS/content.opf", opfXML(
                title: "DRM 书",
                items: [("c1", "Text/ch1.xhtml", "application/xhtml+xml")],
                spine: ["c1"])),
            stored("OPS/Text/ch1.xhtml", xhtmlXML(title: "一", body: "<p>密文载荷</p>")),
        ])
        #expect(throws: EPUBError.encryptedEntry("META-INF/encryption.xml")) {
            try EPUBBook.open(data: data)
        }
    }

    // MARK: - 16. 中文用户文案：区分「暂不支持」与「文件损坏」

    @Test func userMessagesSeparateUnsupportedFromCorrupt() {
        // 能力缺失 → 「暂不支持」，不得误报「文件损坏」。
        let unsupported: [EPUBError] = [
            .unsupportedZip64,
            .encryptedEntry("OPS/Text/ch1.xhtml"),
            .unsupportedCompression(method: 12, path: "OPS/Text/ch1.xhtml"),
        ]
        for error in unsupported {
            #expect(error.userMessage.contains("暂不支持"))
            #expect(!error.userMessage.contains("文件损坏"))
        }
        // 结构/内容错误 → 「文件损坏或不是有效的 EPUB」。
        let corrupted: [EPUBError] = [
            .notAZipArchive,
            .corruptedArchive,
            .missingEntry("META-INF/container.xml"),
            .invalidContainerXML,
            .invalidOPF("缺少 manifest"),
            .emptySpine,
        ]
        for error in corrupted {
            #expect(error.userMessage.contains("文件损坏"))
        }
        // 空文件与文本编码各有独立文案。
        #expect(EPUBError.emptyData.userMessage.contains("文件为空"))
        #expect(EPUBError.unsupportedTextEncoding("OPS/Text/ch1.xhtml").userMessage.contains("不支持的文本编码"))
    }

    // MARK: - 17. Together 接入：EPUB data → ImportedBook（复用 ImportedChapter）

    @Test func togetherImporterMapsEPUBToImportedBook() throws {
        let data = makeEPUB(
            items: [
                ("c1", "Text/one.xhtml", "application/xhtml+xml"),
                ("c2", "Text/two.xhtml", "application/xhtml+xml"),
            ],
            spine: ["c1", "c2"],
            chapters: [
                stored("OPS/Text/one.xhtml", xhtmlXML(title: "第一章", body: "<p>甲</p><p>乙</p>")),
                stored("OPS/Text/two.xhtml", xhtmlXML(title: "第二章", body: "<p>丙</p>")),
            ])
        let book = try TogetherBookImporter.importBook(data: data, fileName: "接入.epub")
        #expect(book.format == .epub)
        #expect(book.title == "测试书")
        #expect(book.chapters == [
            ImportedChapter(title: "第一章", paragraphs: ["甲", "乙"]),
            ImportedChapter(title: "第二章", paragraphs: ["丙"]),
        ])
    }

    @Test func togetherImporterKeepsTextRouting() throws {
        let markdown = try TogetherBookImporter.importBook(
            data: Data("# 第一章\n\n正文段落".utf8), fileName: "a.md")
        #expect(markdown.format == .markdown)
        #expect(markdown.chapters.first?.title == "第一章")
        #expect(LocalBookImporter.format(forFileName: "a.epub") == .epub)
        #expect(LocalBookImporter.format(forFileName: "a.markdown") == .markdown)
        #expect(LocalBookImporter.format(forFileName: "a.txt") == .txt)
    }
}
