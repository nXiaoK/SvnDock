import CompareKit
import Testing

struct LayoutTests {
    @Test func keepsBothColumnsAlignedWithPlaceholders() throws {
        let left = try document(lines: ["header", "invoke(old)", "validate(old)", "anchor", "deleted", "end"])
        let right = try document(lines: ["header", "invoke(new)", "// note", "validate(new)", "anchor", "end", "append"])
        let changes = LineDiff.compare(left, right)
        let layout = SideBySideLayout(left: left, right: right, changes: changes, context: nil)

        #expect(layout.rows.map(\.kind) == [.equal, .changed, .added, .changed, .equal, .removed, .equal, .added])
        #expect(layout.rows.map(\.left) == [0, 1, nil, 2, 3, 4, 5, nil])
        #expect(layout.rows.map(\.right) == [0, 1, 2, 3, 4, nil, 5, 6])
        #expect(layout.rows.compactMap(\.left) == Array(left.lines.indices))
        #expect(layout.rows.compactMap(\.right) == Array(right.lines.indices))
        #expect(layout.statistics.added == 4)
        #expect(layout.statistics.removed == 3)
    }

    @Test func unifiedLayoutOutputsDeletionsBeforeAdditions() throws {
        let left = try document(lines: ["header", "invoke(old)", "validate(old)", "anchor", "deleted", "end"])
        let right = try document(lines: ["header", "invoke(new)", "// note", "validate(new)", "anchor", "end", "append"])
        let changes = LineDiff.compare(left, right)
        let layout = UnifiedLayout(left: left, right: right, changes: changes, context: nil)

        #expect(layout.rows.map(\.kind) == [.equal, .removed, .removed, .added, .added, .added, .equal, .removed, .equal, .added])
        #expect(layout.rows.map(\.left) == [0, 1, 2, nil, nil, nil, 3, 4, 5, nil])
        #expect(layout.rows.map(\.right) == [0, nil, nil, 1, 2, 3, 4, nil, 5, 6])
        #expect(layout.statistics == .init(changes: changes))
        #expect(layout.statistics.added == 4)
        #expect(layout.statistics.removed == 3)
    }

    @Test func foldsGapsAtTheThresholdAndKeepsAdjacentContext() throws {
        let original = (0..<34).map { "line \($0)" }
        var updated = original
        for index in [8, 17, 25] { updated[index] = "edit \(index)" }
        let left = try document(lines: original)
        let right = try document(lines: updated)
        let changes = LineDiff.compare(left, right)
        let layout = SideBySideLayout(left: left, right: right, changes: changes, context: 2)
        let folded = layout.rows.filter { if case .folded = $0.kind { true } else { false } }

        #expect(folded.map(\.kind) == [.folded(count: 6), .folded(count: 4), .folded(count: 6)])
        #expect(folded.map(\.left) == [0, 11, 28])
        #expect(folded.map(\.right) == [0, 11, 28])
        let equal = layout.rows.filter { $0.kind == .equal }
        #expect(equal.compactMap(\.left) == [6, 7, 9, 10, 15, 16] + Array(18...24) + [26, 27])
    }

    @Test func expandsFromBothHiddenStartsWithoutSkippingOrRepeatingLines() throws {
        let original = (0..<10).map { "line \($0)" }
        let left = try document(lines: original)
        let right = try document(lines: ["inserted"] + original)
        let changes = LineDiff.compare(left, right)
        let folded = SideBySideLayout(left: left, right: right, changes: changes, context: 1)
        let partial = folded.expanding(2, by: 2)

        #expect(partial.rows.map(\.kind) == [.added, .equal, .equal, .equal, .folded(count: 7)])
        #expect(partial.rows.map(\.left) == [nil, 0, 1, 2, 3])
        #expect(partial.rows.map(\.right) == [0, 1, 2, 3, 4])
        #expect(partial.expanding(4, by: 0).rows == partial.rows)
        #expect(partial.expanding(-1, by: nil).rows == partial.rows)
        #expect(partial.expanding(0, by: nil).rows == partial.rows)

        let full = partial.expanding(4, by: nil)
        #expect(full.rows == SideBySideLayout(left: left, right: right, changes: changes, context: nil).rows)
        #expect(full.rows.compactMap(\.left) == Array(left.lines.indices))
        #expect(full.rows.compactMap(\.right) == Array(right.lines.indices))
        #expect(full.statistics == folded.statistics)

        let unified = UnifiedLayout(left: left, right: right, changes: changes, context: 1)
        let expanded = unified.expanding(2, by: 99)
        #expect(expanded.rows == UnifiedLayout(left: left, right: right, changes: changes, context: nil).rows)
        #expect(expanded.statistics == unified.statistics)
    }

    @Test func handlesWholeDocumentGapsAndEmptyInputs() throws {
        let input = try document(lines: ["alpha", "beta", "gamma", "delta"])
        let folded = SideBySideLayout(left: input, right: input, changes: [], context: 0)
        #expect(folded.rows.map(\.kind) == [.folded(count: 4)])
        #expect(folded.expanding(0, by: nil).rows.compactMap(\.left) == Array(input.lines.indices))
        #expect(SideBySideLayout(left: input, right: input, changes: [], context: -1).rows == folded.rows)
        #expect(SideBySideLayout(left: input, right: input, changes: [], context: Int.max).rows.count == 4)

        let empty = try document("")
        let layout = UnifiedLayout(left: empty, right: empty, changes: [], context: 0)
        #expect(layout.rows.isEmpty)
        #expect(layout.statistics.added == 0)
        #expect(layout.statistics.removed == 0)
    }
}
