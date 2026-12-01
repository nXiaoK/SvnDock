import CompareKit
import Foundation
import Testing

struct ThreeWayMergeTests {
    @Test func automaticallyTakesSingleSidedEdits() throws {
        let base = try document(lines: ["start", "first", "second", "finish"])
        let edited = try document(lines: ["start", "added", "first", "changed"])
        let mine = ThreeWayMerge.merge(base: base, mine: edited, theirs: base)
        let theirs = ThreeWayMerge.merge(base: base, mine: base, theirs: edited)

        #expect(mine.blocks.map(\.kind) == [.unchanged, .mineOnly, .unchanged, .mineOnly])
        #expect(theirs.blocks.map(\.kind) == [.unchanged, .theirsOnly, .unchanged, .theirsOnly])
        #expect(mine.unresolvedCount == 0)
        #expect(theirs.unresolvedCount == 0)
        #expect(mine.resultLines(markingUnresolved: true) == edited.lines.map(String.init))
        #expect(theirs.resultLines(markingUnresolved: true) == edited.lines.map(String.init))
    }

    @Test func automaticallyTakesIdenticalEditsIncludingEmptyDocuments() throws {
        let empty = try document("")
        let base = try document("old\n")
        let edited = try document("new\n")
        for (original, update) in [(empty, edited), (base, empty), (base, edited)] {
            let merged = ThreeWayMerge.merge(base: original, mine: update, theirs: update)
            #expect(merged.blocks.map(\.kind) == [.sameChange])
            #expect(merged.unresolvedCount == 0)
            #expect(merged.resultLines(markingUnresolved: true) == update.lines.map(String.init))
        }
        #expect(ThreeWayMerge.merge(base: empty, mine: empty, theirs: empty).blocks.isEmpty)
        #expect(ThreeWayMerge.merge(base: base, mine: base, theirs: base).blocks.map(\.kind) == [.unchanged])
    }

    @Test func overlappingEditsFormATransitiveConflict() throws {
        let base = try document(lines: ["before", "a", "b", "c", "d", "e", "after"])
        let mine = try document(lines: ["before", "mine AB", "c", "mine DE", "after"])
        let theirs = try document(lines: ["before", "a", "theirs BCD", "e", "after"])
        let merged = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)

        #expect(merged.blocks.map(\.kind) == [.unchanged, .conflict(nil), .unchanged])
        let conflict = try #require(merged.blocks.first { $0.kind == .conflict(nil) })
        #expect(conflict.base == 1..<6)
        #expect(conflict.mine == 1..<4)
        #expect(conflict.theirs == 1..<4)
    }

    @Test func joinsConflictRegionsWithNoUnchangedLineBetweenThem() throws {
        let base = try document(lines: ["before", "a", "b", "c", "d", "after"])
        let mine = try document(lines: ["before", "mine A", "mine B", "c", "mine D", "after"])
        let theirs = try document(lines: ["before", "theirs A", "b", "theirs C", "theirs D", "after"])
        let merged = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)

        #expect(merged.blocks.map(\.kind) == [.unchanged, .conflict(nil), .unchanged])
        let conflict = try #require(merged.blocks.first { $0.kind == .conflict(nil) })
        #expect(conflict.base == 1..<5)
        #expect(conflict.mine == 1..<5)
        #expect(conflict.theirs == 1..<5)
    }

    @Test func handlesInsertionsAtTheSameGapAndInsideADeletion() throws {
        let base = try document(lines: ["before", "after"])
        let mine = try document(lines: ["before", "mine", "after"])
        let theirs = try document(lines: ["before", "theirs", "after"])
        let merged = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)
        let insertion = try #require(merged.blocks.first { $0.kind == .conflict(nil) })
        #expect(insertion.base == 1..<1)
        #expect(insertion.mine == 1..<2)
        #expect(insertion.theirs == 1..<2)
        #expect(merged.resultLines(markingUnresolved: true) == [
            "before", "<<<<<<< .mine", "mine", "||||||| .base", "=======", "theirs", ">>>>>>> .theirs", "after"
        ])
        #expect(merged.resultLines(markingUnresolved: false) == ["before", "mine", "after"])

        let full = try document(lines: ["before", "first", "second", "third", "after"])
        let inserted = try document(lines: ["before", "first", "added", "second", "third", "after"])
        let deleteVsInsert = ThreeWayMerge.merge(base: full, mine: base, theirs: inserted)
        let deletion = try #require(deleteVsInsert.blocks.first { $0.kind == .conflict(nil) })
        #expect(deletion.base == 1..<4)
        #expect(deletion.mine == 1..<1)
        #expect(deletion.theirs == 1..<5)
    }

    @Test func keepsAdjacentReplacementsAndBoundaryInsertionsIndependent() throws {
        let base = try document(lines: ["before", "first", "second", "after"])
        let mine = try document(lines: ["before", "changed first", "second", "after"])
        let theirs = try document(lines: ["before", "first", "changed second", "after"])
        let adjacent = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)
        #expect(adjacent.blocks.map(\.kind) == [.unchanged, .mineOnly, .theirsOnly, .unchanged])
        #expect(adjacent.resultLines(markingUnresolved: true) == ["before", "changed first", "changed second", "after"])

        let inserted = try document(lines: ["before", "insert at start", "first", "insert at end", "second", "after"])
        let boundary = ThreeWayMerge.merge(base: base, mine: mine, theirs: inserted)
        #expect(boundary.blocks.map(\.kind) == [.unchanged, .theirsOnly, .mineOnly, .theirsOnly, .unchanged])
        #expect(boundary.resultLines(markingUnresolved: true) == [
            "before", "insert at start", "changed first", "insert at end", "second", "after"
        ])
    }

    @Test func keepsTextComparisonExactAndIgnoresLineEndings() throws {
        let base = try document("head\r\nAlpha \r\nlast\r\n")
        let mine = try document("head\nalpha\nlast\n")
        let theirs = try document("head\rAlpha  \rlast")
        let merged = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs,
                                        options: .init(whitespace: .ignoreAll, ignoreCase: true, ignoreLineEndings: false))
        #expect(merged.blocks.map(\.kind) == [.unchanged, .conflict(nil), .unchanged])

        let composed = try document("é\n")
        let decomposed = try document("e\u{0301}\n")
        let distinctSpelling = ThreeWayMerge.merge(base: try document("old\n"), mine: composed, theirs: decomposed)
        #expect(distinctSpelling.blocks.map(\.kind) == [.conflict(nil)])
    }

    @Test func resolvesBlocksIndividuallyAndInBulk() throws {
        let base = try document(lines: ["base1", "anchor", "base2", "separator", "automatic"])
        let mine = try document(lines: ["mine1", "anchor", "mine2", "separator", "mine automatic"])
        let theirs = try document(lines: ["theirs1", "anchor", "theirs2", "separator", "automatic"])
        let initial = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)
        #expect(initial.blocks.map(\.kind) == [.conflict(nil), .unchanged, .conflict(nil), .unchanged, .mineOnly])
        #expect(initial.unresolvedCount == 2)

        let alternatives: [(MergeDocument.Resolution, [String])] = [
            (.mine, ["mine1"]), (.theirs, ["theirs1"]),
            (.mineThenTheirs, ["mine1", "theirs1"]), (.theirsThenMine, ["theirs1", "mine1"]),
            (.base, ["base1"]), (.custom(["edited", "again"]), ["edited", "again"]), (.custom([]), [])
        ]
        for (resolution, result) in alternatives {
            var copy = initial
            copy.resolve(0, with: resolution)
            #expect(copy.blocks.first?.kind == .conflict(resolution))
            #expect(copy.blocks.first?.resolution == resolution)
            #expect(copy.unresolvedCount == 1)
            #expect(copy.resultLines(markingUnresolved: false) == result + ["anchor", "mine2", "separator", "mine automatic"])
        }

        var edited = initial
        edited.resolve(0, with: .mine)
        edited.resolve(1, with: .custom(["edited common line"]))
        edited.resolve(4, with: .custom(["edited automatic line"]))
        edited.resolve(-1, with: .base)
        edited.resolve(5, with: .base)
        edited.resolveAll(with: .theirs)
        #expect(edited.unresolvedCount == 0)
        #expect(edited.blocks.map(\.kind) == [.conflict(.theirs), .unchanged, .conflict(.theirs), .unchanged, .mineOnly])
        #expect(edited.resultLines(markingUnresolved: true) == [
            "theirs1", "edited common line", "theirs2", "separator", "edited automatic line"
        ])
        #expect(initial.unresolvedCount == 2)
    }

    @Test func exchangingSidesPreservesBlockPositionsOnSeededInputs() throws {
        var random = TestRandom(seed: 0xD1FF_3000)
        let alphabet = ["alpha", "", "    beta", "中文", "😀", "gamma"]
        for iteration in 0..<600 {
            let original = (0..<random.next(20)).map { _ in alphabet[random.next(alphabet.count)] }
            let local = (0..<random.next(20)).map { _ in alphabet[random.next(alphabet.count)] }
            let incoming = (0..<random.next(20)).map { _ in alphabet[random.next(alphabet.count)] }
            let base = try document(lines: original)
            let mine = try document(lines: local)
            let theirs = try document(lines: incoming)
            let forward = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)
            let reverse = ThreeWayMerge.merge(base: base, mine: theirs, theirs: mine)

            try #require(forward.blocks.count == reverse.blocks.count, "Case \(iteration)")
            #expect(forward.blocks.flatMap(\.base) == Array(base.lines.indices))
            #expect(forward.blocks.flatMap(\.mine) == Array(mine.lines.indices))
            #expect(forward.blocks.flatMap(\.theirs) == Array(theirs.lines.indices))
            for (block, swapped) in zip(forward.blocks, reverse.blocks) {
                #expect(block.base == swapped.base && block.mine == swapped.theirs && block.theirs == swapped.mine)
                let expected = switch block.kind {
                case .mineOnly: MergeDocument.BlockKind.theirsOnly
                case .theirsOnly: MergeDocument.BlockKind.mineOnly
                default: block.kind
                }
                #expect(swapped.kind == expected, "Case \(iteration)")
            }

            let oneSide = ThreeWayMerge.merge(base: base, mine: mine, theirs: base)
            #expect(oneSide.blocks.allSatisfy { $0.kind == .unchanged || $0.kind == .mineOnly })
            #expect(oneSide.resultLines(markingUnresolved: true) == local)
            let sameEdit = ThreeWayMerge.merge(base: base, mine: mine, theirs: mine)
            #expect(sameEdit.unresolvedCount == 0)
            #expect(sameEdit.resultLines(markingUnresolved: true) == local)
        }
    }

    @Test func recreatesTheCRLFConflictFixtureInMemory() throws {
        var lines = ["package com.example.billing;", "", "import java.util.List;", "import java.util.Map;", "",
                     "public class Invoice {", ""]
        for index in 0..<12 {
            lines += ["    public String method\(index)(String input, Map<String, Object> params) {",
                      "        // 处理业务逻辑 \(index)", "        return input + \"-\(index)\";", "    }", ""]
        }
        lines.append("}")
        let source = lines.joined(separator: "\r\n") + "\r\n"
        let theirChange = "return input.toUpperCase() + \"-1\"; // theirs"
        let myChange = "return input.trim() + \"-1\"; // mine"
        let theirAutomatic = "return input + \"-5-theirs-only\";"
        let myAutomatic = "return input + \"-9-mine-only\";"
        let theirText = source.replacingOccurrences(of: "return input + \"-1\";", with: theirChange)
            .replacingOccurrences(of: "return input + \"-5\";", with: theirAutomatic)
        let myText = source.replacingOccurrences(of: "return input + \"-1\";", with: myChange)
            .replacingOccurrences(of: "return input + \"-9\";", with: myAutomatic)
        let base = try document(source)
        let mine = try document(myText)
        let theirs = try document(theirText)
        for input in [base, mine, theirs] {
            #expect(input.lineEndings.uniform == .crlf)
            #expect(input.lines.count == 68)
        }

        var merged = ThreeWayMerge.merge(base: base, mine: mine, theirs: theirs)
        #expect(merged.blocks.filter { $0.kind != .unchanged }.map(\.kind) == [.conflict(nil), .theirsOnly, .mineOnly])
        #expect(merged.unresolvedCount == 1)
        let conflict = try #require(merged.blocks.firstIndex { $0.kind == .conflict(nil) })
        #expect(merged.blocks[conflict].base == 14..<15)
        merged.resolve(conflict, with: .theirs)
        #expect(merged.unresolvedCount == 0)
        let expected = try document(theirText.replacingOccurrences(of: "return input + \"-9\";", with: myAutomatic))
        #expect(merged.resultLines(markingUnresolved: true) == expected.lines.map(String.init))
    }
}
