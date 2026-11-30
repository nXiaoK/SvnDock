public struct SideBySideLayout: Sendable {
    public enum RowKind: Sendable, Equatable {
        case equal, changed, added, removed, folded(count: Int)
    }

    public struct Row: Sendable, Equatable {
        public let kind: RowKind
        public let left: Int?
        public let right: Int?
    }

    public let rows: [Row]
    public let statistics: LineDiff.Statistics

    public init(left: TextDocument, right: TextDocument, changes: [LineDiff.Change], context: Int?) {
        rows = LayoutRows.build(lineCount: left.lines.count, changes: changes, context: context) { change, rows in
            for pair in InlineDiff.linePairs(left: left, right: right, change: change) {
                let kind: RowKind = if pair.left == nil { .added } else if pair.right == nil { .removed } else { .changed }
                rows.append(Row(kind: kind, left: pair.left, right: pair.right))
            }
        }
        statistics = LineDiff.Statistics(changes: changes)
    }

    public func expanding(_ foldedRowIndex: Int, by count: Int?) -> SideBySideLayout {
        Self(rows: LayoutRows.expanding(rows, at: foldedRowIndex, by: count), statistics: statistics)
    }

    private init(rows: [Row], statistics: LineDiff.Statistics) {
        self.rows = rows
        self.statistics = statistics
    }
}

public struct UnifiedLayout: Sendable {
    public typealias Row = SideBySideLayout.Row

    public let rows: [Row]
    public let statistics: LineDiff.Statistics

    public init(left: TextDocument, right _: TextDocument, changes: [LineDiff.Change], context: Int?) {
        rows = LayoutRows.build(lineCount: left.lines.count, changes: changes, context: context) { change, rows in
            for index in change.left { rows.append(Row(kind: .removed, left: index, right: nil)) }
            for index in change.right { rows.append(Row(kind: .added, left: nil, right: index)) }
        }
        statistics = LineDiff.Statistics(changes: changes)
    }

    public func expanding(_ foldedRowIndex: Int, by count: Int?) -> UnifiedLayout {
        Self(rows: LayoutRows.expanding(rows, at: foldedRowIndex, by: count), statistics: statistics)
    }

    private init(rows: [Row], statistics: LineDiff.Statistics) {
        self.rows = rows
        self.statistics = statistics
    }
}

private enum LayoutRows {
    typealias Row = SideBySideLayout.Row

    static func build(
        lineCount: Int, changes: [LineDiff.Change], context: Int?, appendChange: (LineDiff.Change, inout [Row]) -> Void
    ) -> [Row] {
        let context = context.map { max(0, $0) }
        var rows: [Row] = []
        var left = 0
        var right = 0
        for (index, change) in changes.enumerated() {
            appendGap(left: left, right: right, count: change.left.lowerBound - left, context: context,
                      followsChange: index > 0, precedesChange: true, into: &rows)
            appendChange(change, &rows)
            left = change.left.upperBound
            right = change.right.upperBound
        }
        appendGap(left: left, right: right, count: lineCount - left, context: context,
                  followsChange: !changes.isEmpty, precedesChange: false, into: &rows)
        return rows
    }

    static func expanding(_ rows: [Row], at index: Int, by count: Int?) -> [Row] {
        guard rows.indices.contains(index), case let .folded(hidden) = rows[index].kind,
              let left = rows[index].left, let right = rows[index].right else { return rows }
        let revealed = min(count ?? hidden, hidden)
        guard revealed > 0 else { return rows }

        var replacement: [Row] = []
        appendEqual(left: left, right: right, count: revealed, into: &replacement)
        if revealed < hidden {
            replacement.append(Row(kind: .folded(count: hidden - revealed), left: left + revealed, right: right + revealed))
        }
        var expanded = rows
        expanded.replaceSubrange(index...index, with: replacement)
        return expanded
    }

    private static func appendGap(
        left: Int, right: Int, count: Int, context: Int?, followsChange: Bool, precedesChange: Bool, into rows: inout [Row]
    ) {
        // Division expresses the threshold without overflowing for a large context.
        guard let context, count >= 4, context <= (count - 4) / 2 else {
            appendEqual(left: left, right: right, count: count, into: &rows)
            return
        }

        let prefix = followsChange ? context : 0
        let suffix = precedesChange ? context : 0
        let hidden = count - prefix - suffix
        appendEqual(left: left, right: right, count: prefix, into: &rows)
        rows.append(Row(kind: .folded(count: hidden), left: left + prefix, right: right + prefix))
        appendEqual(left: left + prefix + hidden, right: right + prefix + hidden, count: suffix, into: &rows)
    }

    private static func appendEqual(left: Int, right: Int, count: Int, into rows: inout [Row]) {
        for offset in 0..<count {
            rows.append(Row(kind: .equal, left: left + offset, right: right + offset))
        }
    }
}
