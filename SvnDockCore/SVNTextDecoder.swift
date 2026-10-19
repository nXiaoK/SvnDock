import CoreFoundation
import Foundation

public enum SVNTextEncoding: String, CaseIterable, Codable, Hashable, Sendable {
    case utf8
    case gb18030

    public var displayName: String {
        switch self {
        case .utf8: "UTF-8"
        case .gb18030: "GB18030 / GBK"
        }
    }

    fileprivate var stringEncoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .gb18030:
            .init(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        }
    }
}

public struct SVNDecodedText: Equatable, Sendable {
    public let text: String
    public let encoding: SVNTextEncoding
    public let originalData: Data

    public init(text: String, encoding: SVNTextEncoding = .utf8, originalData: Data? = nil) {
        self.text = text
        self.encoding = encoding
        self.originalData = originalData ?? text.data(using: encoding.stringEncoding) ?? Data(text.utf8)
    }
}

public enum SVNTextDecodingError: LocalizedError, Equatable, Sendable {
    case unsupportedEncoding(SVNTextEncoding?)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedEncoding(encoding):
            if let encoding { return "无法使用 \(encoding.displayName) 解码此文本，请选择其他编码。" }
            return "无法使用 UTF-8 或 GB18030 解码此文本，请使用原始文件检查其编码。"
        }
    }
}

public enum SVNTextDecoder {
    /// An explicit legacy selection applies to hunk content while SVN's
    /// protocol headers retain their UTF-8 filename spelling.
    public static func decodeDiff(_ data: Data, encoding: SVNTextEncoding? = nil) throws -> SVNDecodedText {
        guard encoding == .gb18030 else { return try decode(data, encoding: encoding) }
        var text = ""
        var inHunk = false
        for (index, line) in data.split(separator: 0x0a, omittingEmptySubsequences: false).enumerated() {
            let bytes = Data(line)
            if bytes.starts(with: Data("Index: ".utf8)) { inHunk = false }
            if bytes.starts(with: [0x40, 0x40]) { inHunk = true }
            let decoded = inHunk ? String(data: bytes, encoding: SVNTextEncoding.gb18030.stringEncoding)
                : String(data: bytes, encoding: .utf8)
                    ?? String(data: bytes, encoding: SVNTextEncoding.gb18030.stringEncoding)
            guard let decoded else { throw SVNTextDecodingError.unsupportedEncoding(.gb18030) }
            if index > 0 { text.append("\n") }
            text.append(decoded)
        }
        return .init(text: text, encoding: .gb18030, originalData: data)
    }

    /// SVN emits UTF-8 headers beside unchanged file bytes in a unified diff.
    /// Split at byte-level LF boundaries before fallback so a legacy body does
    /// not reinterpret Unicode filenames in otherwise valid UTF-8 headers.
    public static func decode(_ data: Data, encoding: SVNTextEncoding? = nil) throws -> SVNDecodedText {
        if let encoding {
            guard let text = String(data: data, encoding: encoding.stringEncoding) else {
                throw SVNTextDecodingError.unsupportedEncoding(encoding)
            }
            return .init(text: text, encoding: encoding, originalData: data)
        }
        if let text = String(data: data, encoding: .utf8) {
            return .init(text: text, originalData: data)
        }
        var text = ""
        text.reserveCapacity(data.count)
        for (index, line) in data.split(separator: 0x0a, omittingEmptySubsequences: false).enumerated() {
            let bytes = Data(line)
            guard let decoded = String(data: bytes, encoding: .utf8)
                    ?? String(data: bytes, encoding: SVNTextEncoding.gb18030.stringEncoding) else {
                throw SVNTextDecodingError.unsupportedEncoding(nil)
            }
            if index > 0 { text.append("\n") }
            text.append(decoded)
        }
        return .init(text: text, encoding: .gb18030, originalData: data)
    }
}
