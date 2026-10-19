import Foundation
import XCTest
@testable import SvnDockCore

final class SVNTextDecoderTests: XCTestCase {
    func testLegacyDiffRetainsUTF8HeadersAndLineBoundaries() throws {
        let header = "Index: café.java\r\n--- café.java\r\n+++ café.java\r\n@@ -1 +1 @@\r\n"
        let bytes = Data(header.utf8) + Data([0x2d, 190, 201, 196, 218, 200, 221, 13, 10,
                                            0x2b, 208, 194, 196, 218, 200, 221, 13, 10])
        let decoded = try SVNTextDecoder.decode(bytes)
        XCTAssertEqual(decoded.encoding, .gb18030)
        XCTAssertEqual(decoded.originalData, bytes)
        XCTAssertEqual(decoded.text, header + "-旧内容\r\n+新内容\r\n")
        XCTAssertEqual(try SVNTextDecoder.decodeDiff(bytes, encoding: .gb18030).text, decoded.text)
        let document = UnifiedDiffParser.parse(decoded.text)
        XCTAssertEqual(document.rows.first?.oldText, "旧内容")
        XCTAssertEqual(document.rows.first?.newText, "新内容")
    }

    func testGB18030SupportsFourByteCharactersAndEmptyLines() throws {
        let data = Data([10, 149, 52, 178, 53, 10, 10])
        let decoded = try SVNTextDecoder.decode(data)
        XCTAssertEqual(decoded.text, "\n𠮷\n\n")
        XCTAssertEqual(decoded.encoding, .gb18030)
    }

    func testUTF8TakesPrecedenceAndUnsupportedBytesFailWithoutReplacement() throws {
        let text = "中文\n𠮷\n"
        XCTAssertEqual(try SVNTextDecoder.decode(Data(text.utf8)).encoding, .utf8)
        XCTAssertEqual(try SVNTextDecoder.decode(Data()).text, "")
        XCTAssertThrowsError(try SVNTextDecoder.decode(Data([0xff])))
        XCTAssertThrowsError(try SVNTextDecoder.decode(Data([214, 208]), encoding: .utf8))
        XCTAssertEqual(try SVNTextDecoder.decode(Data([214, 208]), encoding: .gb18030).text, "中")
    }
}
