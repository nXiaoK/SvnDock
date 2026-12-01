import CompareKit
import Foundation

func document(_ text: String) throws -> TextDocument {
    try TextDocument.decode(Data(text.utf8))
}

func document(lines: [String]) throws -> TextDocument {
    try document(lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n")
}

struct TestRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next(_ upperBound: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(upperBound))
    }
}
