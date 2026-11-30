import CompareKit
import Testing

struct LineDiffTests {
    @Test func reconstructsTheRightSideWithAMinimalScript() throws {
        var random = TestRandom(seed: 0xC04A_5EED)
        let alphabet = ["", "alpha", "    alpha", "\tbeta", "中", "😀", "cafe\u{0301}"]
        for iteration in 0..<2_400 {
            let left = (0..<random.next(24)).map { _ in alphabet[random.next(alphabet.count)] }
            let right = (0..<random.next(24)).map { _ in alphabet[random.next(alphabet.count)] }
            let changes = try LineDiff.compare(document(lines: left), document(lines: right))
            var leftIndex = 0
            var rightIndex = 0
            var result: [String] = []
            var editCount = 0
            for change in changes {
                try #require((leftIndex...left.count).contains(change.left.lowerBound), "Case \(iteration)")
                try #require((rightIndex...right.count).contains(change.right.lowerBound), "Case \(iteration)")
                try #require(change.left.upperBound <= left.count && change.right.upperBound <= right.count)
                #expect(change.left.lowerBound - leftIndex == change.right.lowerBound - rightIndex)
                result.append(contentsOf: left[leftIndex..<change.left.lowerBound])
                result.append(contentsOf: right[change.right])
                leftIndex = change.left.upperBound
                rightIndex = change.right.upperBound
                editCount += change.left.count + change.right.count
            }
            result.append(contentsOf: left[leftIndex...])
            #expect(result == right, "Case \(iteration) with \(changes)")
            #expect(editCount == minimumEditCount(left, right), "Case \(iteration) with \(changes)")
        }
    }

    @Test func returnsNoChangesForIdenticalInputs() throws {
        for lines in [[], [""], ["alpha", "", "中文", "alpha"]] {
            let input = try document(lines: lines)
            #expect(LineDiff.compare(input, input).isEmpty)
        }
    }

    @Test func comparesWhitespaceWithEachOption() throws {
        let left = try document("  a\tb \t\n")
        let right = try document(" a   b\n")
        let trailing = try document("  a\tb\n")
        let missing = try document("ab\n")

        #expect(!LineDiff.compare(left, right).isEmpty)
        #expect(!LineDiff.compare(left, trailing, options: .init(whitespace: .exact)).isEmpty)
        #expect(LineDiff.compare(left, trailing, options: .init(whitespace: .ignoreTrailing)).isEmpty)
        #expect(!LineDiff.compare(left, right, options: .init(whitespace: .ignoreTrailing)).isEmpty)
        #expect(LineDiff.compare(left, right, options: .init(whitespace: .ignoreAmount)).isEmpty)
        #expect(!LineDiff.compare(left, missing, options: .init(whitespace: .ignoreAmount)).isEmpty)
        #expect(LineDiff.compare(left, missing, options: .init(whitespace: .ignoreAll)).isEmpty)
    }

    @Test func preservesExactUnicodeAndOptionallyFoldsCase() throws {
        let decomposed = try document("cafe\u{0301}")
        let composed = try document("café")
        #expect(LineDiff.compare(decomposed, composed) == [.init(left: 0..<1, right: 0..<1)])

        let left = try document("Straße\nΣ\nA 中\n")
        let right = try document("STRASSE\nς\na中\n")
        #expect(!LineDiff.compare(left, right).isEmpty)
        #expect(LineDiff.compare(left, right, options: .init(ignoreCase: true)) == [.init(left: 2..<3, right: 2..<3)])
        #expect(LineDiff.compare(left, right, options: .init(whitespace: .ignoreAll, ignoreCase: true)).isEmpty)
    }

    @Test func comparesIndividualLineEndingsAndTheFinalNewline() throws {
        let left = try document("one\r\ntwo\nthree\rfour\n")
        let right = try document("one\ntwo\nthree\r\nfour")
        #expect(LineDiff.compare(left, right).isEmpty)
        #expect(LineDiff.compare(left, right, options: .init(ignoreLineEndings: false)) == [
            .init(left: 0..<1, right: 0..<1), .init(left: 2..<4, right: 2..<4)
        ])
    }

    @Test func fallsBackToReplacingOnlyTheTrimmedInterval() throws {
        let left = try document(lines: ["head"] + Array(repeating: "old", count: 2_100) + ["anchor", "old", "tail"])
        let right = try document(lines: ["head"] + Array(repeating: "new", count: 2_100) + ["anchor", "new", "tail"])

        #expect(LineDiff.compare(left, right) == [.init(left: 1..<2_103, right: 1..<2_103)])
    }

    @Test func slidesAmbiguousChangesToBlankOrShallowBoundaries() throws {
        let before = try document("head\n\ntail\n")
        let after = try document("head\n\nnew\n\ntail\n")
        #expect(LineDiff.compare(before, after) == [.init(left: 1..<1, right: 1..<3)])
        #expect(LineDiff.compare(after, before) == [.init(left: 1..<3, right: 1..<1)])

        let beforeIndent = try document("head\n}\n    tail\n")
        let afterIndent = try document("head\n}\n    extra\n}\n    tail\n")
        #expect(LineDiff.compare(beforeIndent, afterIndent) == [.init(left: 1..<1, right: 1..<3)])
    }

    @Test(.enabled(if: usePerformanceBudget, "The time budget applies to Apple Silicon Release builds"))
    func comparesFiftyThousandLinesWithinBudget() throws {
        let original = (0..<50_000).map { "    return value_\($0);" }
        var updated = original
        for index in stride(from: 50, to: 50_000, by: 100) {
            updated[index] = "    return updated_\(index);"
        }
        let left = try document(lines: original)
        let right = try document(lines: updated)

        let start = ContinuousClock.now
        let changes = LineDiff.compare(left, right)
        let elapsed = start.duration(to: .now)
        let components = elapsed.components
        let milliseconds = Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
        print("50,000 lines, 500 replacements: \(milliseconds) ms (budget 150 ms)")

        #expect(changes.count == 500)
        #expect(changes.allSatisfy { $0.left.count == 1 && $0.right.count == 1 })
        #expect(elapsed <= .milliseconds(150))
    }

    private static var usePerformanceBudget: Bool {
        #if DEBUG || !arch(arm64)
        false
        #else
        true
        #endif
    }

    private func minimumEditCount(_ left: [String], _ right: [String]) -> Int {
        var previous = Array(0...right.count)
        var current = previous
        for (leftIndex, line) in left.enumerated() {
            current[0] = leftIndex + 1
            for (rightIndex, other) in right.enumerated() {
                current[rightIndex + 1] = line == other
                    ? previous[rightIndex]
                    : 1 + min(previous[rightIndex + 1], current[rightIndex])
            }
            swap(&previous, &current)
        }
        return previous[right.count]
    }
}
