import CompareKit
import Foundation

public struct ComparisonOptions: Codable, Equatable, Sendable {
    public enum CodeFont: String, Codable, CaseIterable, Sendable { case system, menlo, monaco }

    public enum Context: String, Codable, CaseIterable, Sendable {
        case three, ten, all

        var lines: Int? {
            switch self {
            case .three: 3
            case .ten: 10
            case .all: nil
            }
        }
    }

    public var sideBySide = true
    public var ignoreLineEndings = true
    public var ignoreWhitespace = false
    public var context: Context = .three
    public var fontSize = 12
    public var wrapsUnified = false
    public var showsInvisibles = false
    private var savedCodeFont: CodeFont?
    private var savedTabWidth: Int?

    public var codeFont: CodeFont {
        get { savedCodeFont ?? .system }
        set { savedCodeFont = newValue == .system ? nil : newValue }
    }

    public var tabWidth: Int {
        get { savedTabWidth ?? 4 }
        set { savedTabWidth = newValue == 4 ? nil : newValue }
    }

    public init() {}

    var diff: CompareOptions {
        .init(whitespace: ignoreWhitespace ? .ignoreAll : .exact, ignoreLineEndings: ignoreLineEndings)
    }

    var clamped: Self {
        var value = self
        value.fontSize = min(18, max(10, value.fontSize))
        value.tabWidth = min(8, max(2, value.tabWidth))
        return value
    }
}

public struct CompareDisplay: Sendable {
    public enum Side: Sendable, Equatable { case base, working, unified, mine, result, theirs }
    public enum MergeTone: Sendable, Equatable { case automatic, conflict, resolved }
    public enum RowKind: Sendable, Equatable {
        case equal, added, removed, placeholder, fold(Int)
        case merge(MergeTone, placeholder: Bool)

        public var isPlaceholder: Bool {
            switch self {
            case .placeholder, .merge(_, placeholder: true): true
            default: false
            }
        }
    }

    public struct Cell: Sendable {
        public let kind: RowKind
        public let line: Int?
        public let otherLine: Int?
        public let text: Substring?
        public let ending: TextDocument.LineEnding?
        public let inline: [Range<Int>]
    }

    public struct Column: Sendable {
        public let side: Side
        public let cells: [Cell]

        public func rows(_ range: Range<Int>) -> Self {
            .init(side: side, cells: Array(cells[range]))
        }
    }

    public struct Anchor: Sendable, Equatable {
        public let base: Int?
        public let working: Int?
        public let fraction: Double
    }

    public let id = UUID()
    public let base: TextDocument?
    public let working: TextDocument?
    public let columns: [Column]
    public let changes: [Range<Int>]
    public let statistics: LineDiff.Statistics
    public let lineEndingsDiffer: Bool
    public let lineEndingsOnly: Bool

    private struct LineLocation: Sendable {
        let lines: Range<Int>
        let row: Int
    }

    private let baseLocations: [LineLocation]
    private let workingLocations: [LineLocation]

    public var rowCount: Int { columns.first?.cells.count ?? 0 }

    static func make(base: TextDocument?, working: TextDocument?, options: ComparisonOptions, edits: [LineDiff.Change],
                     layout: ComparisonLayout?, highlights: InlineHighlights) -> Self {
        let statistics: LineDiff.Statistics
        let lineEndingsDiffer: Bool
        let lineEndingsOnly: Bool
        let columns: [Column]
        let rows: [SideBySideLayout.Row]

        if let base, let working, let layout {
            rows = layout.rows
            statistics = .init(changes: edits)
            let left = base.lineEndings
            let right = working.lineEndings
            func styles(_ profile: TextDocument.LineEndingProfile) -> [Bool] {
                [profile.lf > 0, profile.crlf > 0, profile.cr > 0]
            }
            let sameText = edits.isEmpty && options.ignoreLineEndings
                && (!options.ignoreWhitespace || base.lines.elementsEqual(working.lines, by: { $0.utf8.elementsEqual($1.utf8) }))
            lineEndingsDiffer = base.endsWithNewline != working.endsWithNewline || styles(left) != styles(right)
                || (left.uniform == nil && right.uniform == nil && left != right)
                || (sameText && !base.hasSameLineEndings(as: working))
            lineEndingsOnly = lineEndingsDiffer && sameText
            if case .sideBySide = layout {
                columns = [
                    .init(side: .base, cells: rows.map { cell($0, document: base, base: true, inline: highlights.base) }),
                    .init(side: .working, cells: rows.map { cell($0, document: working, base: false, inline: highlights.working) })
                ]
            } else {
                columns = [.init(side: .unified, cells: rows.map { row in
                    if row.kind == .removed {
                        return cell(row, document: base, base: true, inline: highlights.base)
                    }
                    return cell(row, document: working, base: false, inline: highlights.working)
                })]
            }
        } else {
            rows = []
            lineEndingsDiffer = false
            lineEndingsOnly = false
            let isBase = base != nil
            let document = base ?? working
            let indices = document?.lines.indices ?? 0..<0
            let edits = [LineDiff.Change(left: isBase ? indices : 0..<0, right: isBase ? 0..<0 : indices)]
            statistics = .init(changes: edits)
            columns = [.init(side: isBase ? .base : .working, cells: indices.map { index in
                Cell(kind: isBase ? .removed : .added, line: index, otherLine: nil,
                     text: document?.lines[index], ending: document?.lineEnding(at: index), inline: [])
            })]
        }

        var baseLocations: [LineLocation] = []
        var workingLocations: [LineLocation] = []
        var changes: [Range<Int>] = []
        var start: Int?
        if base != nil, working != nil {
            for (index, row) in rows.enumerated() {
                let span: Int
                if case let .folded(count) = row.kind { span = count } else { span = 1 }
                if let line = row.left { baseLocations.append(.init(lines: line..<(line + span), row: index)) }
                if let line = row.right { workingLocations.append(.init(lines: line..<(line + span), row: index)) }
                switch row.kind {
                case .changed, .added, .removed: start = start ?? index
                case .equal, .folded:
                    if let first = start { changes.append(first..<index) }
                    start = nil
                }
            }
            if let start { changes.append(start..<rows.count) }
        } else {
            let cells = columns[0].cells.indices
            let locations = cells.map { LineLocation(lines: $0..<($0 + 1), row: $0) }
            if base != nil { baseLocations = locations } else { workingLocations = locations }
            if !cells.isEmpty { changes = [cells] }
        }
        return Self(base: base, working: working, columns: columns, changes: changes, statistics: statistics,
                    lineEndingsDiffer: lineEndingsDiffer, lineEndingsOnly: lineEndingsOnly,
                    baseLocations: baseLocations, workingLocations: workingLocations)
    }

    public func anchor(at row: Int, fraction: Double) -> Anchor? {
        guard (0..<rowCount).contains(row) else { return nil }
        let cell = columns[0].cells[row]
        if columns.count == 2 {
            return Anchor(base: cell.line, working: columns[1].cells[row].line, fraction: fraction)
        }
        if columns[0].side == .base || (columns[0].side == .unified && cell.kind == .removed) {
            return Anchor(base: cell.line, working: cell.otherLine, fraction: fraction)
        }
        return Anchor(base: cell.otherLine, working: cell.line, fraction: fraction)
    }

    public func row(for anchor: Anchor) -> Int {
        if let working = anchor.working, let row = Self.find(working, in: workingLocations) { return row }
        if let base = anchor.base, let row = Self.find(base, in: baseLocations) { return row }
        return 0
    }

    private static func find(_ line: Int, in locations: [LineLocation]) -> Int? {
        var low = 0
        var high = locations.count
        while low < high {
            let middle = low + (high - low) / 2
            if locations[middle].lines.upperBound <= line { low = middle + 1 } else { high = middle }
        }
        return (low < locations.count ? locations[low] : locations.last)?.row
    }

    private static func cell(_ row: SideBySideLayout.Row, document: TextDocument, base: Bool,
                             inline: [Int: [Range<Int>]]) -> Cell {
        let line = base ? row.left : row.right
        let other = base ? row.right : row.left
        if case let .folded(count) = row.kind {
            return .init(kind: .fold(count), line: line, otherLine: other, text: nil, ending: nil, inline: [])
        }
        guard let line else {
            return .init(kind: .placeholder, line: nil, otherLine: other, text: nil, ending: nil, inline: [])
        }
        let kind: RowKind = row.kind == .equal ? .equal : base ? .removed : .added
        return .init(kind: kind, line: line, otherLine: other, text: document.lines[line],
                     ending: document.lineEnding(at: line), inline: inline[line] ?? [])
    }
}

enum ComparisonLayout: Sendable {
    case sideBySide(SideBySideLayout)
    case unified(UnifiedLayout)

    var rows: [SideBySideLayout.Row] {
        switch self {
        case .sideBySide(let layout): layout.rows
        case .unified(let layout): layout.rows
        }
    }

    func expanding(_ row: Int, by count: Int?) -> Self {
        switch self {
        case .sideBySide(let layout): .sideBySide(layout.expanding(row, by: count))
        case .unified(let layout): .unified(layout.expanding(row, by: count))
        }
    }
}

struct InlineHighlights: Sendable {
    var base: [Int: [Range<Int>]] = [:]
    var working: [Int: [Range<Int>]] = [:]

    init() {}

    init(base left: TextDocument, working right: TextDocument, edits: [LineDiff.Change]) {
        var budget = 24_000
        for edit in edits where !edit.left.isEmpty && !edit.right.isEmpty {
            if Task.isCancelled || budget <= 0 { break }
            for pair in InlineDiff.linePairs(left: left, right: right, change: edit) {
                guard budget > 0 else { break }
                guard let old = pair.left, let new = pair.right,
                      !left.lines[old].utf8.elementsEqual(right.lines[new].utf8) else { continue }
                let ranges = InlineDiff.ranges(old: left.lines[old], new: right.lines[new], budget: &budget)
                if !ranges.old.isEmpty { base[old] = ranges.old }
                if !ranges.new.isEmpty { working[new] = ranges.new }
            }
        }
    }
}
