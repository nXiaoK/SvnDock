import CompareKit
import Foundation
import Testing

struct TextDocumentTests {
    @Test(arguments: [TextDocument.LineEnding.lf, .crlf, .cr])
    func roundTripsAllEncodings(_ ending: TextDocument.LineEnding) throws {
        for (encoding, bytes) in encodedSamples(ending: ending) {
            let document = try TextDocument.decode(bytes)

            #expect(document.lines == ["中文😀", "last", ""])
            #expect(document.encoding == encoding)
            #expect(document.lineEndings.uniform == ending)
            #expect(document.endsWithNewline)
            #expect(document.encoded() == bytes)
        }
    }

    @Test func rewritesOnlyExistingLineEndings() throws {
        for (encoding, bytes) in encodedSamples(ending: .crlf) {
            let document = try TextDocument.decode(bytes)
            let expected = try #require(encodedSamples(ending: .lf).first { $0.0 == encoding })
            #expect(document.encoded(lineEnding: .lf) == expected.1)
        }

        let bytes = Data("first\r\n\rlast\nend".utf8)
        let document = try TextDocument.decode(bytes)
        #expect(document.lines == ["first", "", "last", "end"])
        #expect(document.lineEndings == .init(lf: 1, crlf: 1, cr: 1))
        #expect(document.lineEndings.uniform == nil)
        #expect(!document.endsWithNewline)
        #expect(document.encoded() == bytes)
        #expect(document.encoded(lineEnding: .crlf) == Data("first\r\n\r\nlast\r\nend".utf8))
    }

    @Test func distinguishesEmptyAndUnterminatedLines() throws {
        let empty = try TextDocument.decode(Data())
        #expect(empty.lines.isEmpty)
        #expect(!empty.endsWithNewline)
        #expect(empty.lineEndings == .init())
        #expect(empty.encoded(lineEnding: .lf).isEmpty)

        let newline = try TextDocument.decode(Data("\n".utf8))
        #expect(newline.lines == [""])
        #expect(newline.endsWithNewline)

        let unterminated = try TextDocument.decode(Data("before\u{0085}after".utf8))
        #expect(unterminated.lines == ["before\u{0085}after"])
        #expect(!unterminated.endsWithNewline)
    }

    @Test func handlesBOMAndPreferences() throws {
        let ambiguous = Data([0xC2, 0xA9])
        #expect(try TextDocument.decode(ambiguous).lines == ["©"])
        #expect(try TextDocument.decode(ambiguous, preferring: .gb18030).lines == ["漏"])
        #expect(try TextDocument.decode(ambiguous, preferring: .utf8BOM).encoding == .utf8)

        for (encoding, raw) in [(TextDocument.Encoding.utf16LE, [0x61, 0, 0x0A, 0]),
                                (.utf16BE, [0, 0x61, 0, 0x0A])] as [(TextDocument.Encoding, [UInt8])] {
            let bytes = Data(raw)
            let document = try TextDocument.decode(bytes, preferring: encoding)
            #expect(document.encoding == encoding)
            #expect(document.lines == ["a"])
            #expect(document.encoded() == bytes)
            #expect(throws: TextDocument.DecodingError.binary) { try TextDocument.decode(bytes) }
        }

        let raw = [UInt8(0), 0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61]
        let slicedBytes = Data(raw).dropFirst()
        let withLeadingFEFF = try TextDocument.decode(slicedBytes, preferring: .utf16BE)
        #expect(withLeadingFEFF.encoding == .utf8BOM)
        #expect(withLeadingFEFF.lines == ["\u{FEFF}a"])
        #expect(withLeadingFEFF.encoded() == slicedBytes)
    }

    @Test func validatesUTF16CodeUnitsWhenRewriting() throws {
        let source = "Ċč\r\nഅ\r😀"
        let rewritten = "Ċč\nഅ\n😀"
        for littleEndian in [true, false] {
            let bytes = utf16(source, littleEndian: littleEndian)
            let document = try TextDocument.decode(bytes)
            #expect(document.lines == ["Ċč", "അ", "😀"])
            #expect(document.encoded(lineEnding: .lf) == utf16(rewritten, littleEndian: littleEndian))
            #expect(!document.endsWithNewline)
        }
    }

    @Test func splicesOnlyTheChosenLinesInTheWorkingEncodingAndLineEndings() throws {
        let base = try TextDocument.decode(Data("首行\n仓库\n末行\n".utf8))
        let source = "首行\r\n本地\r末行"
        let restored = "首行\r\n仓库\r末行"
        let gb18030 = String.Encoding(rawValue: 0x80000632)
        let pairs = [
            (utf16(source, littleEndian: false), utf16(restored, littleEndian: false)),
            (try #require(source.data(using: gb18030)), try #require(restored.data(using: gb18030)))
        ]
        for (original, expected) in pairs {
            var bytes = original
            let working = try TextDocument.decode(bytes)
            let edit = try #require(working.restoringLines(1..<2, from: base, lines: 1..<2))
            bytes.replaceSubrange(edit.range, with: edit.replacement)
            #expect(bytes == expected)
            let end = try #require(working.restoringLines(2..<3, from: base, lines: 2..<2))
            bytes = original
            bytes.replaceSubrange(end.range, with: end.replacement)
            let trimmed = try TextDocument.decode(bytes)
            #expect(trimmed.lines == ["首行", "本地"])
            #expect(!trimmed.endsWithNewline)
        }
    }

    @Test func detectsBinaryAndRejectsMalformedSequences() throws {
        let invalid: [[UInt8]] = [
            [0x00, 0x41],
            [0xFF],
            [0x81],
            [0x80],
            [0x81, 0x30, 0x81, 0x3A],
            [0xFE, 0x39, 0xFE, 0x39],
            [0xEF, 0xBB, 0xBF, 0xC0, 0xAF],
            [0xFF, 0xFE, 0x00, 0x00],
            [0xFF, 0xFE, 0x00, 0xD8],
            [0xFE, 0xFF, 0xDC, 0x00],
            [0xFE, 0xFF, 0x41]
        ]
        for bytes in invalid {
            #expect(throws: TextDocument.DecodingError.binary) { try TextDocument.decode(Data(bytes)) }
        }

        var beyondSample = Data(repeating: 0x61, count: 64 * 1024)
        beyondSample.append(0)
        #expect(try TextDocument.decode(beyondSample).encoded() == beyondSample)

        let literalReplacement = Data([0x84, 0x31, 0xA4, 0x37])
        #expect(try TextDocument.decode(literalReplacement).lines == ["\u{FFFD}"])
        #expect(try TextDocument.decode(literalReplacement).encoded() == literalReplacement)
    }

    private func encodedSamples(ending: TextDocument.LineEnding) -> [(TextDocument.Encoding, Data)] {
        let separator: String
        switch ending {
        case .lf: separator = "\n"
        case .crlf: separator = "\r\n"
        case .cr: separator = "\r"
        }
        let suffix = "\(separator)last\(separator)\(separator)"
        let text = "中文😀" + suffix
        let utf8 = Data(text.utf8)
        let gb18030 = Data([0xD6, 0xD0, 0xCE, 0xC4, 0x94, 0x39, 0xFC, 0x36]) + Data(suffix.utf8)
        return [(.utf8, utf8), (.utf8BOM, Data([0xEF, 0xBB, 0xBF]) + utf8),
                (.utf16LE, utf16(text, littleEndian: true)), (.utf16BE, utf16(text, littleEndian: false)),
                (.gb18030, gb18030)]
    }

    private func utf16(_ text: String, littleEndian: Bool) -> Data {
        let bom: [UInt8] = littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]
        let units = text.utf16.map { littleEndian ? $0.littleEndian : $0.bigEndian }
        return Data(bom) + units.withUnsafeBytes { Data($0) }
    }
}
