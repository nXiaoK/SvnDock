import Foundation

public struct TextDocument: Sendable, Equatable {
    public enum Encoding: String, CaseIterable, Sendable, Equatable {
        case utf8, utf8BOM, utf16LE, utf16BE, gb18030
    }

    public enum LineEnding: Sendable, Hashable {
        case lf, crlf, cr

        fileprivate var ascii: [UInt8] {
            switch self {
            case .lf: [0x0A]
            case .crlf: [0x0D, 0x0A]
            case .cr: [0x0D]
            }
        }
    }

    public enum DecodingError: Error, Sendable, Equatable {
        case binary
    }

    public struct LineEndingProfile: Sendable, Equatable {
        public var lf: Int
        public var crlf: Int
        public var cr: Int

        public var uniform: LineEnding? {
            if lf > 0, crlf == 0, cr == 0 { return .lf }
            if lf == 0, crlf > 0, cr == 0 { return .crlf }
            if lf == 0, crlf == 0, cr > 0 { return .cr }
            return nil
        }

        public init(lf: Int = 0, crlf: Int = 0, cr: Int = 0) {
            self.lf = lf
            self.crlf = crlf
            self.cr = cr
        }
    }

    public let lines: [Substring]
    public let encoding: Encoding
    public let lineEndings: LineEndingProfile
    public let endsWithNewline: Bool

    private let originalData: Data
    private let separators: [LineEnding]

    public static func decode(_ data: Data, preferring: Encoding? = nil) throws(DecodingError) -> TextDocument {
        let sampleSize = 64 * 1024
        if let bom = Encoding.detectBOM(in: data) {
            guard let text = bom.encoding.decode(data.dropFirst(bom.length), nulSampleSize: sampleSize - bom.length) else {
                throw .binary
            }
            return TextDocument(text, encoding: bom.encoding, originalData: data)
        }

        let candidates: [Encoding]
        switch preferring {
        case .utf16LE: candidates = [.utf16LE, .utf8, .gb18030]
        case .utf16BE: candidates = [.utf16BE, .utf8, .gb18030]
        case .gb18030: candidates = [.gb18030, .utf8]
        case .utf8, .utf8BOM, nil: candidates = [.utf8, .gb18030]
        }
        for encoding in candidates {
            if let text = encoding.decode(data, nulSampleSize: sampleSize) {
                return TextDocument(text, encoding: encoding, originalData: data)
            }
        }
        throw .binary
    }

    public func encoded(lineEnding: LineEnding? = nil) -> Data {
        guard let lineEnding, !separators.isEmpty, lineEnding != lineEndings.uniform else { return originalData }

        let replacement = lineEnding.ascii.flatMap { encoding.encodeASCII($0) }
        let unitWidth = encoding.unitWidth
        return originalData.withUnsafeBytes { bytes in
            var result = Data(capacity: bytes.count)
            var start = 0
            var offset = 0
            while offset < bytes.count {
                let unit = encoding.codeUnit(in: bytes, at: offset)
                guard unit == 0x0D || unit == 0x0A else {
                    offset += unitWidth
                    continue
                }

                result.append(contentsOf: bytes[start..<offset])
                result.append(contentsOf: replacement)
                offset += unitWidth
                if unit == 0x0D, offset < bytes.count, encoding.codeUnit(in: bytes, at: offset) == 0x0A {
                    offset += unitWidth
                }
                start = offset
            }
            result.append(contentsOf: bytes[start...])
            return result
        }
    }

    public func lineEnding(at index: Int) -> LineEnding? {
        separators.indices.contains(index) ? separators[index] : nil
    }

    public func hasSameLineEndings(as other: Self) -> Bool {
        separators == other.separators
    }

    private init(_ text: String, encoding: Encoding, originalData: Data) {
        let utf8 = text.utf8
        var lines: [Substring] = []
        var separators: [LineEnding] = []
        var profile = LineEndingProfile()
        var start = utf8.startIndex
        var index = start
        while index < utf8.endIndex {
            let end = index
            let byte = utf8[index]
            utf8.formIndex(after: &index)
            switch byte {
            case 0x0A:
                profile.lf += 1
                separators.append(.lf)
            case 0x0D where index < utf8.endIndex && utf8[index] == 0x0A:
                utf8.formIndex(after: &index)
                profile.crlf += 1
                separators.append(.crlf)
            case 0x0D:
                profile.cr += 1
                separators.append(.cr)
            default:
                continue
            }
            lines.append(text[start..<end])
            start = index
        }
        if start < utf8.endIndex {
            lines.append(text[start...])
        }

        self.lines = lines
        self.encoding = encoding
        self.lineEndings = profile
        self.endsWithNewline = !separators.isEmpty && separators.count == lines.count
        self.originalData = originalData
        self.separators = separators
    }
}

private extension TextDocument.Encoding {
    // The Foundation encoding ID for kCFStringEncodingGB_18030_2000.
    static let gb18030Foundation = String.Encoding(rawValue: 0x80000632)

    var unitWidth: Int {
        switch self {
        case .utf16LE, .utf16BE: 2
        case .utf8, .utf8BOM, .gb18030: 1
        }
    }

    static func detectBOM(in data: Data) -> (encoding: Self, length: Int)? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return (.utf8BOM, 3) }
        if data.starts(with: [0xFF, 0xFE]) { return (.utf16LE, 2) }
        if data.starts(with: [0xFE, 0xFF]) { return (.utf16BE, 2) }
        return nil
    }

    func decode(_ data: Data, nulSampleSize: Int) -> String? {
        if unitWidth == 2 {
            guard data.count.isMultiple(of: 2) else { return nil }
            return data.withUnsafeBytes { bytes in
                var units: [UInt16] = []
                units.reserveCapacity(bytes.count / 2)
                for offset in stride(from: 0, to: bytes.count, by: 2) {
                    let unit = codeUnit(in: bytes, at: offset)
                    guard unit != 0 || offset >= nulSampleSize else { return nil }
                    units.append(unit)
                }
                let text = String(decoding: units, as: UTF16.self)
                return text.utf16.elementsEqual(units) ? text : nil
            }
        }

        guard !data.prefix(nulSampleSize).contains(0) else { return nil }
        if self == .gb18030 {
            guard Self.hasGB18030ByteSequences(data) else { return nil }
            return String(data: data, encoding: Self.gb18030Foundation)
        }
        // Requiring the same UTF bytes rejects malformed input on macOS 14 as well.
        let text = String(decoding: data, as: UTF8.self)
        return text.utf8.elementsEqual(data) ? text : nil
    }

    private static func hasGB18030ByteSequences(_ data: Data) -> Bool {
        // Foundation also accepts the single-byte Windows code page alias for the euro sign.
        data.withUnsafeBytes { bytes in
            var index = 0
            while index < bytes.count {
                let first = bytes[index]
                index += 1
                if first <= 0x7F { continue }
                guard (0x81...0xFE).contains(first), index < bytes.count else { return false }

                let second = bytes[index]
                index += 1
                if (0x30...0x39).contains(second) {
                    guard bytes.count - index >= 2,
                          (0x81...0xFE).contains(bytes[index]),
                          (0x30...0x39).contains(bytes[index + 1]) else { return false }
                    index += 2
                } else if !(0x40...0xFE).contains(second) || second == 0x7F {
                    return false
                }
            }
            return true
        }
    }

    func codeUnit(in bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        let first = UInt16(bytes[offset])
        switch self {
        case .utf16LE: return first | (UInt16(bytes[offset + 1]) << 8)
        case .utf16BE: return (first << 8) | UInt16(bytes[offset + 1])
        case .utf8, .utf8BOM, .gb18030: return first
        }
    }

    func encodeASCII(_ byte: UInt8) -> [UInt8] {
        switch self {
        case .utf16LE: [byte, 0]
        case .utf16BE: [0, byte]
        case .utf8, .utf8BOM, .gb18030: [byte]
        }
    }
}
