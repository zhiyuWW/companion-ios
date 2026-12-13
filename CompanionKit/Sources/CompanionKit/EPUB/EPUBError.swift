import Foundation

/// EPUB 读取错误（App 层据此映射中文文案）。
///
/// 每个 case 都对应一种可判定的失败，不做静默降级：结构错误（不是 ZIP / 截断 / 越界）
/// 归入 .notAZipArchive / .corruptedArchive；明确不支持的能力（ZIP64 / 加密 DRM /
/// 未知压缩方法）各有独立 case，便于上层提示「暂不支持」而不是误报「文件损坏」。
public enum EPUBError: Error, Equatable, Sendable {
    /// 输入为空字节。
    case emptyData
    /// 找不到 ZIP End of Central Directory（不是 ZIP，或尾部被截断）。
    case notAZipArchive
    /// 文件使用 ZIP64 扩展（本读取器不支持，明确报错而不是静默截断）。
    case unsupportedZip64
    /// ZIP 结构自相矛盾或数据越界。
    case corruptedArchive
    /// 条目设置了加密标志（EPUB DRM / 加密资源）。
    case encryptedEntry(String)
    /// 条目压缩方法不是 0（stored）或 8（deflate）。
    case unsupportedCompression(method: UInt16, path: String)
    /// 归档内缺少必需的条目（如 META-INF/container.xml）。
    case missingEntry(String)
    /// META-INF/container.xml 里没有可用的 rootfile。
    case invalidContainerXML
    /// OPF 结构不合法（缺 manifest、spine 引用不存在的 id 等）。
    case invalidOPF(String)
    /// spine 为空（没有任何 itemref），无法确定阅读顺序。
    case emptySpine
    /// 文本内容无法按 UTF-8 / GB18030 / UTF-16 解码。
    case unsupportedTextEncoding(String)
}

extension EPUBError {
    /// 用户可见中文文案（App 层直接展示，不暴露英文 case 名）。
    ///
    /// 口径（docs/05-feature-matrix.md M11 行）：能力缺失（ZIP64 / 加密 / 未知压缩方法）
    /// 一律说「暂不支持」；结构或内容错误说「文件损坏或不是有效的 EPUB」；
    /// 空文件与文本编码各有单独文案，避免把「不支持的格式」误报成「文件损坏」。
    public var userMessage: String {
        switch self {
        case .emptyData:
            return "文件为空"
        case .unsupportedZip64:
            return "暂不支持该 EPUB 格式（ZIP64），请使用标准 EPUB 2/3 文件"
        case .encryptedEntry:
            return "暂不支持加密或带 DRM 的 EPUB，请导入无 DRM 的版本"
        case .unsupportedCompression:
            return "暂不支持该 EPUB 使用的压缩方式，请使用标准 ZIP deflate 文件"
        case .notAZipArchive, .corruptedArchive, .missingEntry,
             .invalidContainerXML, .invalidOPF, .emptySpine:
            return "文件损坏或不是有效的 EPUB"
        case .unsupportedTextEncoding:
            return "不支持的文本编码（支持 UTF-8 / GB18030 / UTF-16）"
        }
    }
}
