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

    /// Encode an edited result using this document's encoding and, when no
    /// uniform ending is supplied, its original sequence of separators.
    public func encoded(lines: [String], lineEnding: LineEnding?, endsWithNewline: Bool) -> Data? {
        var result = Data(encoding.bom)
        let fallback = separators.last ?? .lf
        for (index, line) in lines.enumerated() {
            guard let bytes = encoding.encode(line[...]) else { return nil }
            result.append(bytes)
            if index + 1 < lines.count || endsWithNewline {
                let ending = lineEnding ?? self.lineEnding(at: index) ?? fallback
                result.append(contentsOf: encoding.bytes(for: ending))
            }
        }
        return result
    }

    public func lineEnding(at index: Int) -> LineEnding? {
        separators.indices.contains(index) ? separators[index] : nil
    }

    public func hasSameLineEndings(as other: Self) -> Bool {
        separators == other.separators
    }

    /// Splice only the selected lines. Untouched bytes (including the BOM and
    /// any mixed separators) are never decoded and re-encoded for the write.
    public func restoringLines(_ range: Range<Int>, from base: Self, lines baseRange: Range<Int>)
        -> (range: Range<Int>, replacement: Data)? {
        guard range.lowerBound >= 0, range.upperBound <= lines.count,
              baseRange.lowerBound >= 0, baseRange.upperBound <= base.lines.count else { return nil }
        let offsets = lineByteOffsets()
        let atEnd = range.upperBound == lines.count
        let keepFinalSeparator = !atEnd || (lines.isEmpty ? base.endsWithNewline : endsWithNewline)
        let localEnding = lineEnding(at: range.lowerBound) ?? lineEnding(at: range.lowerBound - 1)
            ?? base.lineEnding(at: baseRange.lowerBound) ?? .lf
        var start = offsets[range.lowerBound]
        let end = offsets[range.upperBound]
        var replacement = Data()
        if atEnd, !endsWithNewline, range.lowerBound > 0 {
            if range.isEmpty, !baseRange.isEmpty {
                replacement.append(contentsOf: encoding.bytes(for: localEnding))
            } else if !range.isEmpty, baseRange.isEmpty, let previous = lineEnding(at: range.lowerBound - 1) {
                start -= previous.ascii.count * encoding.unitWidth
            }
        }
        for (offset, index) in baseRange.enumerated() {
            guard let line = encoding.encode(base.lines[index]) else { return nil }
            replacement.append(line)
            if index + 1 < baseRange.upperBound || keepFinalSeparator {
                let ending = offset < range.count ? (lineEnding(at: range.lowerBound + offset) ?? localEnding) : localEnding
                replacement.append(contentsOf: encoding.bytes(for: ending))
            }
        }
        return (start..<end, replacement)
    }

    private func lineByteOffsets() -> [Int] {
        let start = Encoding.detectBOM(in: originalData)?.length ?? 0
        return originalData.withUnsafeBytes { bytes in
            var offsets = [start]
            offsets.reserveCapacity(lines.count + 1)
            let width = encoding.unitWidth
            var offset = start
            while offset < bytes.count {
                let unit = encoding.codeUnit(in: bytes, at: offset)
                offset += width
                if unit == 0x0D, offset < bytes.count, encoding.codeUnit(in: bytes, at: offset) == 0x0A {
                    offset += width
                }
                if unit == 0x0D || unit == 0x0A { offsets.append(offset) }
            }
            if offsets.last != bytes.count { offsets.append(bytes.count) }
            return offsets
        }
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

    var bom: [UInt8] {
        switch self {
        case .utf8BOM: [0xEF, 0xBB, 0xBF]
        case .utf16LE: [0xFF, 0xFE]
        case .utf16BE: [0xFE, 0xFF]
        case .utf8, .gb18030: []
        }
    }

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

    func encode(_ line: Substring) -> Data? {
        switch self {
        case .utf8, .utf8BOM: Data(line.utf8)
        case .utf16LE: String(line).data(using: .utf16LittleEndian)
        case .utf16BE: String(line).data(using: .utf16BigEndian)
        case .gb18030: String(line).data(using: Self.gb18030Foundation)
        }
    }

    func bytes(for ending: TextDocument.LineEnding) -> [UInt8] {
        ending.ascii.flatMap { encodeASCII($0) }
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
