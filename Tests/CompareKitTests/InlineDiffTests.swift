import CompareKit
import Testing

struct InlineDiffTests {
    @Test func highlightsIndividualHanAndSupplementaryIdeographs() {
        var budget = 1_000
        let result = InlineDiff.ranges(old: "前汉𠀀后", new: "前字𠀁后", budget: &budget)
        #expect(result.old == [1..<4])
        #expect(result.new == [1..<4])

        let unchangedHan = InlineDiff.ranges(old: "前汉𠀀后", new: "前汉明后", budget: &budget)
        #expect(unchangedHan.old == [2..<4])
        #expect(unchangedHan.new == [2..<3])
    }

    @Test func measuresEmojiAndCombiningCharactersInUTF16() {
        var budget = 1_000
        let emoji = InlineDiff.ranges(old: "前😀\t后", new: "前👩‍💻\t后", budget: &budget)
        #expect(emoji.old == [1..<3])
        #expect(emoji.new == [1..<6])

        let keycap = InlineDiff.ranges(old: "x1️⃣y", new: "x2️⃣y", budget: &budget)
        #expect(keycap.old == [1..<4])
        #expect(keycap.new == [1..<4])

        let accent = InlineDiff.ranges(old: "😀Cafe\u{0301}\t后", new: "😀Café\t后", budget: &budget)
        #expect(accent.old == [2..<7])
        #expect(accent.new == [2..<6])
    }

    @Test func keepsWordsAndWhitespaceRunsTogether() {
        var budget = 1_000
        let result = InlineDiff.ranges(old: "id_1\t  tail", new: "id_2  tail", budget: &budget)
        #expect(result.old == [0..<7])
        #expect(result.new == [0..<6])

        let tabs = InlineDiff.ranges(old: "id\t \ttail", new: "id \ttail", budget: &budget)
        #expect(tabs.old == [2..<5])
        #expect(tabs.new == [2..<4])

        let insertion = InlineDiff.ranges(old: "id", new: "id!", budget: &budget)
        #expect(insertion.old.isEmpty)
        #expect(insertion.new == [2..<3])
    }

    @Test func fallsBackForLongLinesAndSharesTheBudget() {
        let limit = String(repeating: "é", count: 999) + "."
        let atLimit = String(repeating: "é", count: 999) + "!"
        var budget = 2_000
        let compared = InlineDiff.ranges(old: limit[...], new: atLimit[...], budget: &budget)
        #expect(compared.old == [999..<1_000])
        #expect(compared.new == [999..<1_000])
        #expect(budget == 0)

        let exhausted = InlineDiff.ranges(old: "a.", new: "a!", budget: &budget)
        #expect(exhausted.old == [0..<2])
        #expect(exhausted.new == [0..<2])

        let tooLong = String(repeating: "😀", count: 1_001)
        budget = 5_000
        let oversized = InlineDiff.ranges(old: "", new: tooLong[...], budget: &budget)
        #expect(oversized.old.isEmpty)
        #expect(oversized.new == [0..<2_002])
        #expect(budget == 5_000)

        budget = 3
        let insufficient = InlineDiff.ranges(old: "a.", new: "a!", budget: &budget)
        #expect(insufficient.old == [0..<2])
        #expect(insufficient.new == [0..<2])
        #expect(budget == 3)
    }

    @Test func pairsUnevenBlocksInOrderBySimilarity() throws {
        let left = try document("start\ninvoke(old)\nvalidate(old)\nend\n")
        let right = try document("start\ninvoke(new)\n// added\nvalidate(new)\nend\n")
        let pairs = InlineDiff.linePairs(left: left, right: right, change: .init(left: 1..<3, right: 1..<4))
        #expect(pairs.map(\.left) == [1, nil, 2])
        #expect(pairs.map(\.right) == [1, 2, 3])

        let reversed = InlineDiff.linePairs(left: right, right: left, change: .init(left: 1..<4, right: 1..<3))
        #expect(reversed.map(\.left) == [1, 2, 3])
        #expect(reversed.map(\.right) == [1, nil, 2])
    }

    @Test func pairsEqualCountsPositionallyAndLeavesUnmatchedLinesWhole() throws {
        let left = try document(lines: ["a", "b"])
        let right = try document(lines: ["x", "y", "z"])
        let positional = InlineDiff.linePairs(left: left, right: right, change: .init(left: 0..<2, right: 0..<2))
        #expect(positional.map(\.left) == [0, 1])
        #expect(positional.map(\.right) == [0, 1])

        let unmatched = InlineDiff.linePairs(left: left, right: right, change: .init(left: 0..<2, right: 0..<3))
        #expect(unmatched.map(\.left) == [0, 1, nil, nil, nil])
        #expect(unmatched.map(\.right) == [nil, nil, 0, 1, 2])
    }

    @Test func boundsAlignmentWorkForLargeUnevenBlocks() throws {
        let lines = (0..<150).map { "render item \($0)" }
        let left = try document(lines: lines)
        let right = try document(lines: Array(repeating: "#", count: 20) + lines)
        let pairs = InlineDiff.linePairs(left: left, right: right, change: .init(left: 0..<150, right: 0..<170))

        #expect(pairs.count == 170)
        #expect(pairs.prefix(20).allSatisfy { $0.left == nil })
        #expect(pairs.dropFirst(20).map(\.left) == Array(0..<150).map(Optional.some))
        #expect(pairs.map(\.right) == Array(0..<170).map(Optional.some))
    }
}
