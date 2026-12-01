import CompareKit
import Foundation

public struct MergeDisplay: Sendable {
    public enum BlockKind: Equatable, Sendable {
        case unchanged, local, incoming, shared, unresolved(Int), resolved

        var tone: CompareDisplay.MergeTone? {
            switch self {
            case .unchanged: nil
            case .local, .incoming, .shared: .automatic
            case .unresolved: .conflict
            case .resolved: .resolved
            }
        }

        var hasControlRow: Bool {
            switch self {
            case .local, .incoming, .shared, .unresolved: true
            case .unchanged, .resolved: false
            }
        }
    }

    public struct Block: Identifiable, Equatable, Sendable {
        public let id: Int
        public let rows: Range<Int>
        public let kind: BlockKind
        public let editorRows: Range<Int>?
        fileprivate let resultStart: Int
        fileprivate let resultCount: Int
    }

    public struct RowUpdate: Sendable {
        public let before: Range<Int>
        public let after: Range<Int>
    }

    private struct BlockState: Equatable, Sendable {
        let resolution: MergeDocument.Resolution?
        let expanded: Bool
        let editing: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.expanded == rhs.expanded, lhs.editing == rhs.editing else { return false }
            if case .custom(let left) = lhs.resolution, case .custom(let right) = rhs.resolution {
                return left.count == right.count && zip(left, right).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
            }
            return lhs.resolution == rhs.resolution
        }
    }

    public let id = UUID()
    public let session: UUID
    public let columns: [CompareDisplay.Column]
    public let blocks: [Block]
    public let changes: [Range<Int>]
    private let states: [BlockState]
    public var rowCount: Int { columns[0].cells.count }

    public func rowUpdates(since previous: Self) -> [RowUpdate]? {
        guard session == previous.session, blocks.count == previous.blocks.count else { return nil }
        return states.indices.compactMap { index in
            states[index] == previous.states[index] ? nil : .init(before: previous.blocks[index].rows, after: blocks[index].rows)
        }
    }

    public func blocks(in rows: Range<Int>) -> ArraySlice<Block> {
        var low = 0
        var high = blocks.count
        while low < high {
            let middle = (low + high) / 2
            if blocks[middle].rows.upperBound <= rows.lowerBound { low = middle + 1 }
            else { high = middle }
        }
        let start = low
        while low < blocks.count, blocks[low].rows.lowerBound < rows.upperBound { low += 1 }
        return blocks[start..<low]
    }

    static func make(_ document: MergeDocument, mine: TextDocument, theirs: TextDocument,
                     session: UUID, expanded: Set<Int>, editing: Int? = nil, reusing previous: Self? = nil) -> Self {
        var left: [CompareDisplay.Cell] = []
        var center: [CompareDisplay.Cell] = []
        var right: [CompareDisplay.Cell] = []
        var blocks: [Block] = []
        var changes: [Range<Int>] = []
        var states: [BlockState] = []
        var ordinal = 0
        var resultLine = 0

        let reusable = previous.flatMap { $0.session == session && $0.blocks.count == document.blocks.count ? $0 : nil }
        for (index, block) in document.blocks.enumerated() {
            let state = BlockState(resolution: block.resolution, expanded: expanded.contains(index), editing: editing == index)
            states.append(state)
            let kind: BlockKind
            switch block.kind {
            case .unchanged: kind = block.resolution == nil ? .unchanged : .resolved
            case .mineOnly: kind = block.resolution == nil ? .local : .resolved
            case .theirsOnly: kind = block.resolution == nil ? .incoming : .resolved
            case .sameChange: kind = block.resolution == nil ? .shared : .resolved
            case .conflict(let resolution):
                ordinal += 1
                kind = resolution == nil ? .unresolved(ordinal) : .resolved
            }
            let initialRow = center.count
            if let reusable, reusable.states[index] == state {
                let old = reusable.blocks[index]
                left.append(contentsOf: reusable.columns[0].cells[old.rows])
                let numbers = reusable.columns[1].cells[old.rows]
                if old.resultStart == resultLine {
                    center.append(contentsOf: numbers)
                } else {
                    let offset = resultLine - old.resultStart
                    for cell in numbers {
                        center.append(.init(kind: cell.kind, line: cell.line.map { $0 + offset }, otherLine: cell.otherLine,
                                            text: cell.text, ending: cell.ending, inline: cell.inline))
                    }
                }
                right.append(contentsOf: reusable.columns[2].cells[old.rows])
                let rows = initialRow..<center.count
                let offset = initialRow - old.rows.lowerBound
                let editorRows = old.editorRows.map { ($0.lowerBound + offset)..<($0.upperBound + offset) }
                blocks.append(.init(id: index, rows: rows, kind: kind, editorRows: editorRows,
                                    resultStart: resultLine, resultCount: old.resultCount))
                if kind != .unchanged { changes.append(rows) }
                resultLine += old.resultCount
                continue
            }
            let output = document.resultLines(in: index)
            func appendRow(_ offset: Int) {
                let leftTone = kind == .incoming ? nil : kind.tone
                let rightTone = kind == .local ? nil : kind.tone
                left.append(cell(mine, lines: block.mine, offset: offset, tone: leftTone))
                right.append(cell(theirs, lines: block.theirs, offset: offset, tone: rightTone))
                let pending: Bool
                if case .unresolved = kind { pending = true } else { pending = false }
                let line = output.indices.contains(offset) ? resultLine + offset : nil
                center.append(cell(text: pending ? nil : line.map { _ in Substring(output[offset]) },
                                   line: pending ? nil : line, ending: nil, tone: kind.tone))
            }
            let control = cell(text: nil, line: nil, ending: nil, tone: kind.tone, control: true)
            if kind.hasControlRow {
                left.append(kind == .incoming ? cell(text: nil, line: nil, ending: nil, tone: nil, control: true) : control)
                center.append(control)
                right.append(kind == .local ? cell(text: nil, line: nil, ending: nil, tone: nil, control: true) : control)
            }
            let editingHere = state.editing
            let editorRows = editingHere ? center.count..<(center.count + 5) : nil
            if let editorRows {
                for _ in editorRows {
                    left.append(control)
                    center.append(control)
                    right.append(control)
                }
            }
            let count = max(block.mine.count, output.count, block.theirs.count)
            if kind == .unchanged, count > 14, !state.expanded, !editingHere {
                let prefix = index == 0 ? 0 : 3
                let suffix = index == document.blocks.count - 1 ? 0 : 3
                for offset in 0..<prefix { appendRow(offset) }
                let folded = count - prefix - suffix
                left.append(fold(count: folded))
                center.append(fold(count: folded))
                right.append(fold(count: folded))
                for offset in (count - suffix)..<count { appendRow(offset) }
            } else {
                for offset in 0..<max(count, 1) { appendRow(offset) }
            }
            let rows = initialRow..<center.count
            let resultCount: Int
            if case .unresolved = kind { resultCount = 0 } else { resultCount = output.count }
            blocks.append(.init(id: index, rows: rows, kind: kind, editorRows: editorRows,
                                resultStart: resultLine, resultCount: resultCount))
            if kind != .unchanged { changes.append(rows) }
            // The numbering describes only visible decisions until save.
            resultLine += resultCount
        }
        return Self(session: session, columns: [.init(side: .mine, cells: left), .init(side: .result, cells: center),
                                                .init(side: .theirs, cells: right)],
                    blocks: blocks, changes: changes, states: states)
    }

    private static func fold(count: Int) -> CompareDisplay.Cell {
        .init(kind: .fold(count), line: nil, otherLine: nil, text: nil, ending: nil, inline: [])
    }

    private static func cell(_ document: TextDocument, lines: Range<Int>, offset: Int,
                             tone: CompareDisplay.MergeTone?) -> CompareDisplay.Cell {
        let line = lines.lowerBound + offset
        guard lines.contains(line) else { return cell(text: nil, line: nil, ending: nil, tone: tone) }
        return cell(text: document.lines[line], line: line, ending: document.lineEnding(at: line), tone: tone)
    }

    private static func cell(text: Substring?, line: Int?, ending: TextDocument.LineEnding?,
                             tone: CompareDisplay.MergeTone?, control: Bool = false) -> CompareDisplay.Cell {
        let placeholder = text == nil && !control
        let kind = tone.map { CompareDisplay.RowKind.merge($0, placeholder: placeholder) } ?? (placeholder ? .placeholder : .equal)
        return .init(kind: kind, line: line, otherLine: nil, text: text, ending: ending, inline: [])
    }
}
