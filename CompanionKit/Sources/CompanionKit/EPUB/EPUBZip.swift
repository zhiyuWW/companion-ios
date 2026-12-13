import Compression
import Foundation

/// 最小 ZIP 只读解析器（EPUB 容器用；零第三方依赖）。
///
/// 解析链：End of Central Directory（自尾部向前找）→ Central Directory → Local File Header → 数据。
/// 只支持 ZIP method 0（stored）与 method 8（deflate）。
///
/// deflate 解压用 compression_decode_buffer + COMPRESSION_ZLIB。实测结论：Apple 的
/// COMPRESSION_ZLIB 解的是 RFC 1951 裸 deflate（无 zlib 两字节头 + adler32 尾），与 ZIP
/// method 8 的载荷格式完全一致，因此不需要剥头或补尾（用 Python zlib.compressobj(9, DEFLATED, -15)
/// 生成的裸流在本机 40/40 字节解码一致）。
///
/// ZIP64 不支持：EOCD 哨兵值、中央目录尺寸哨兵值、0x0001 extra field 任一出现即抛
/// .unsupportedZip64，不静默按 32 位截断。
struct EPUBZipArchive {
    struct Entry {
        let path: String
        let method: UInt16
        let flags: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    /// 按条目路径索引的中央目录（路径大小写敏感，符合 ZIP / EPUB 规范）。
    private let entries: [String: Entry]

    init(data: Data) throws {
        guard !data.isEmpty else { throw EPUBError.emptyData }
        let bytes = [UInt8](data)
        self.bytes = bytes

        let eocd = try Self.findEndOfCentralDirectory(in: bytes)
        guard let entryCount = Self.uint16(bytes, at: eocd + 10),
              let directorySize = Self.uint32(bytes, at: eocd + 12),
              let directoryOffset = Self.uint32(bytes, at: eocd + 16) else {
            throw EPUBError.corruptedArchive
        }
        guard entryCount != 0xFFFF,
              directorySize != 0xFFFF_FFFF,
              directoryOffset != 0xFFFF_FFFF else {
            throw EPUBError.unsupportedZip64
        }
        guard Int(directoryOffset) + Int(directorySize) <= bytes.count else {
            throw EPUBError.corruptedArchive
        }

        var table: [String: Entry] = [:]
        var cursor = Int(directoryOffset)
        for _ in 0..<Int(entryCount) {
            guard Self.hasSignature(bytes, at: cursor, 0x0201_4B50) else {
                throw EPUBError.corruptedArchive
            }
            guard let flags = Self.uint16(bytes, at: cursor + 8),
                  let method = Self.uint16(bytes, at: cursor + 10),
                  let compressedSize = Self.uint32(bytes, at: cursor + 20),
                  let uncompressedSize = Self.uint32(bytes, at: cursor + 24),
                  let nameLength = Self.uint16(bytes, at: cursor + 28),
                  let extraLength = Self.uint16(bytes, at: cursor + 30),
                  let commentLength = Self.uint16(bytes, at: cursor + 32),
                  let localOffset = Self.uint32(bytes, at: cursor + 42) else {
                throw EPUBError.corruptedArchive
            }
            guard compressedSize != 0xFFFF_FFFF,
                  uncompressedSize != 0xFFFF_FFFF,
                  localOffset != 0xFFFF_FFFF else {
                throw EPUBError.unsupportedZip64
            }
            let nameStart = cursor + 46
            let extraStart = nameStart + Int(nameLength)
            let nextCursor = extraStart + Int(extraLength) + Int(commentLength)
            guard nextCursor <= bytes.count else { throw EPUBError.corruptedArchive }
            if Self.hasZip64ExtraField(bytes, start: extraStart, length: Int(extraLength)) {
                throw EPUBError.unsupportedZip64
            }
            let path = Self.decodePath(bytes[nameStart..<extraStart])
            table[path] = Entry(
                path: path,
                method: method,
                flags: flags,
                compressedSize: Int(compressedSize),
                uncompressedSize: Int(uncompressedSize),
                localHeaderOffset: Int(localOffset))
            cursor = nextCursor
        }
        // Adobe DRM / 加密资源清单：读取器不解密（不绕过 DRM）。清单存在即抛加密错误，
        // 否则会把密文当正文解出乱码（m11c 记录的已知缺口）。
        if let encryptedManifest = table["META-INF/encryption.xml"] {
            throw EPUBError.encryptedEntry(encryptedManifest.path)
        }
        self.entries = table
    }

    /// 归档里是否存在该路径的条目。
    func contains(_ path: String) -> Bool {
        entries[path] != nil
    }

    /// 读取并解压一个条目；条目不存在抛 .missingEntry。
    func read(_ path: String) throws -> Data {
        guard let entry = entries[path] else { throw EPUBError.missingEntry(path) }
        return try read(entry)
    }

    private func read(_ entry: Entry) throws -> Data {
        let offset = entry.localHeaderOffset
        guard Self.hasSignature(bytes, at: offset, 0x0403_4B50),
              let nameLength = Self.uint16(bytes, at: offset + 26),
              let extraLength = Self.uint16(bytes, at: offset + 28) else {
            throw EPUBError.corruptedArchive
        }
        let dataStart = offset + 30 + Int(nameLength) + Int(extraLength)
        let dataEnd = dataStart + entry.compressedSize
        guard dataStart >= 0, dataEnd <= bytes.count else { throw EPUBError.corruptedArchive }
        if entry.flags & 0x0001 != 0 { throw EPUBError.encryptedEntry(entry.path) }

        let payload = Array(bytes[dataStart..<dataEnd])
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else {
                throw EPUBError.corruptedArchive
            }
            return Data(payload)
        case 8:
            return try Self.inflate(payload, uncompressedSize: entry.uncompressedSize)
        default:
            throw EPUBError.unsupportedCompression(method: entry.method, path: entry.path)
        }
    }

    // MARK: - ZIP 结构

    /// 从尾部向前找 EOCD（最多回退 65535 + 22 字节，含注释上限）。
    private static func findEndOfCentralDirectory(in bytes: [UInt8]) throws -> Int {
        guard bytes.count >= 22 else { throw EPUBError.notAZipArchive }
        let minimum = max(0, bytes.count - 22 - 0xFFFF)
        var offset = bytes.count - 22
        while offset >= minimum {
            if hasSignature(bytes, at: offset, 0x0605_4B50) { return offset }
            // 找不到普通 EOCD 却撞见 ZIP64 EOCD / locator：是 ZIP64，给可识别错误。
            if hasSignature(bytes, at: offset, 0x0606_4B50) || hasSignature(bytes, at: offset, 0x0706_4B50) {
                throw EPUBError.unsupportedZip64
            }
            offset -= 1
        }
        throw EPUBError.notAZipArchive
    }

    /// 扫描中央目录条目的 extra field，命中 ZIP64 扩展（id = 0x0001）即报错。
    private static func hasZip64ExtraField(_ bytes: [UInt8], start: Int, length: Int) -> Bool {
        var cursor = start
        let end = start + length
        while cursor + 4 <= end {
            guard let identifier = uint16(bytes, at: cursor),
                  let size = uint16(bytes, at: cursor + 2) else { return false }
            if identifier == 0x0001 { return true }
            cursor += 4 + Int(size)
        }
        return false
    }

    private static func decodePath(_ bytes: ArraySlice<UInt8>) -> String {
        if let path = String(bytes: bytes, encoding: .utf8) { return path }
        return String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    private static func hasSignature(_ bytes: [UInt8], at offset: Int, _ signature: UInt32) -> Bool {
        uint32(bytes, at: offset) == signature
    }

    private static func uint16(_ bytes: [UInt8], at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    // MARK: - deflate

    /// RFC 1951 裸 deflate 解压（ZIP method 8 的载荷就是这个格式）。
    private static func inflate(_ input: [UInt8], uncompressedSize: Int) throws -> Data {
        guard uncompressedSize > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: uncompressedSize)
        let decoded: Int = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                guard let sourceBase = source.bindMemory(to: UInt8.self).baseAddress,
                      let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    destinationBase, uncompressedSize,
                    sourceBase, input.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == uncompressedSize else { throw EPUBError.corruptedArchive }
        return Data(output)
    }
}
