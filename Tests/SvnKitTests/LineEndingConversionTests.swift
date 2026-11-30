import Foundation
@testable import SvnKit
import Testing

struct LineEndingConversionTests {
    @Test func preservesLegacyAndUTF8BytesAcrossLineEndings() {
        let prefix = Data("café\n".utf8)
        let oldLine = Data([190, 201, 196, 218, 200, 221])
        let newLine = Data([208, 194, 196, 218, 200, 221])
        let base = Data("café\r\n".utf8) + oldLine + Data([13, 10])
        let working = prefix + newLine + Data([10])
        #expect(LineEndingConversion.preserving(base: base, working: working) ==
                Data("café\r\n".utf8) + newLine + Data([13, 10]))
    }

    @Test func rejectsBinaryAndMalformedTextEvenWithUniformEndings() {
        let base = Data("base\r\n".utf8)
        for invalid: [UInt8] in [[0, 10], [0xFF, 10]] {
            #expect(LineEndingConversion.preserving(base: base, working: Data(invalid)) == nil)
        }
    }
}
