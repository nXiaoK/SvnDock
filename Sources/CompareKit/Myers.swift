enum Myers {
    static func changes(_ left: [Int], _ right: [Int], maxEdits: Int) -> [LineDiff.Change]? {
        var changes: [LineDiff.Change] = []
        guard appendChanges(left, right, leftRange: left.indices, rightRange: right.indices,
                            maxEdits: maxEdits, into: &changes) != nil else { return nil }
        return changes
    }

    static func trim(
        _ left: [Int], _ right: [Int], leftRange: Range<Int>, rightRange: Range<Int>
    ) -> (left: Range<Int>, right: Range<Int>) {
        var leftStart = leftRange.lowerBound
        var rightStart = rightRange.lowerBound
        var leftEnd = leftRange.upperBound
        var rightEnd = rightRange.upperBound

        while leftStart < leftEnd, rightStart < rightEnd, left[leftStart] == right[rightStart] {
            leftStart += 1
            rightStart += 1
        }
        while leftStart < leftEnd, rightStart < rightEnd, left[leftEnd - 1] == right[rightEnd - 1] {
            leftEnd -= 1
            rightEnd -= 1
        }
        return (leftStart..<leftEnd, rightStart..<rightEnd)
    }

    private static func appendChanges(
        _ left: [Int], _ right: [Int], leftRange: Range<Int>, rightRange: Range<Int>,
        maxEdits: Int, into changes: inout [LineDiff.Change]
    ) -> Int? {
        let ranges = trim(left, right, leftRange: leftRange, rightRange: rightRange)
        let leftRange = ranges.left
        let rightRange = ranges.right
        if leftRange.isEmpty || rightRange.isEmpty {
            let edits = leftRange.count + rightRange.count
            guard edits <= maxEdits else { return nil }
            if edits > 0 {
                appendChange(left: leftRange, right: rightRange, into: &changes)
            }
            return edits
        }

        guard let split = middleSplit(left, right, leftRange: leftRange, rightRange: rightRange,
                                      maxEdits: min(maxEdits, leftRange.count + rightRange.count)) else { return nil }
        let leftSplit = leftRange.lowerBound + split.left
        let rightSplit = rightRange.lowerBound + split.right
        guard let before = appendChanges(left, right, leftRange: leftRange.lowerBound..<leftSplit,
                                         rightRange: rightRange.lowerBound..<rightSplit,
                                         maxEdits: split.edits, into: &changes),
              let after = appendChanges(left, right, leftRange: leftSplit..<leftRange.upperBound,
                                        rightRange: rightSplit..<rightRange.upperBound,
                                        maxEdits: split.edits - before, into: &changes) else { return nil }
        return before + after
    }

    private static func appendChange(left: Range<Int>, right: Range<Int>, into changes: inout [LineDiff.Change]) {
        if let last = changes.last, last.left.upperBound == left.lowerBound, last.right.upperBound == right.lowerBound {
            changes[changes.count - 1] = .init(left: last.left.lowerBound..<left.upperBound,
                                               right: last.right.lowerBound..<right.upperBound)
        } else {
            changes.append(.init(left: left, right: right))
        }
    }

    private struct Split {
        let left: Int
        let right: Int
        let edits: Int
    }

    // Find a midpoint of the shortest path before recursing. Holding only the two
    // active frontiers keeps memory linear even when the edit budget is large.
    private static func middleSplit(
        _ left: [Int], _ right: [Int], leftRange: Range<Int>, rightRange: Range<Int>, maxEdits: Int
    ) -> Split? {
        let delta = leftRange.count - rightRange.count
        guard abs(delta) <= maxEdits else { return nil }
        let oddDistance = !delta.isMultiple(of: 2)
        let maxDepth = (maxEdits + (oddDistance ? 1 : 0)) / 2
        var forward = Frontier(maxDepth: maxDepth, left: leftRange, right: rightRange, direction: 1)
        var reverse = Frontier(maxDepth: maxDepth, left: leftRange, right: rightRange, direction: -1)

        for depth in 0...maxDepth {
            for diagonal in stride(from: -depth, through: depth, by: 2) {
                forward.advance(left, right, depth: depth, diagonal: diagonal)
                let opposite = delta - diagonal
                if oddDistance, abs(opposite) < depth,
                   forward.overlaps(reverse, diagonal: diagonal, opposite: opposite) {
                    let x = forward[diagonal]
                    return Split(left: x, right: x - diagonal, edits: 2 * depth - 1)
                }
            }
            if oddDistance, depth == maxDepth { break }
            for diagonal in stride(from: -depth, through: depth, by: 2) {
                reverse.advance(left, right, depth: depth, diagonal: diagonal)
                let opposite = delta - diagonal
                if !oddDistance, abs(opposite) <= depth,
                   forward.overlaps(reverse, diagonal: opposite, opposite: diagonal) {
                    let x = forward[opposite]
                    return Split(left: x, right: x - opposite, edits: 2 * depth)
                }
            }
        }
        return nil
    }

    // Each slot records the furthest X on the diagonal after one more edit and
    // a run of equal elements. The preceding depth occupies the other parity.
    private struct Frontier {
        private var positions: [Int]
        private let center: Int
        private let leftStart: Int
        private let rightStart: Int
        private let leftCount: Int
        private let rightCount: Int
        private let direction: Int

        init(maxDepth: Int, left: Range<Int>, right: Range<Int>, direction: Int) {
            positions = Array(repeating: 0, count: 2 * maxDepth + 3)
            center = maxDepth + 1
            leftStart = direction == 1 ? left.lowerBound : left.upperBound - 1
            rightStart = direction == 1 ? right.lowerBound : right.upperBound - 1
            leftCount = left.count
            rightCount = right.count
            self.direction = direction
        }

        subscript(diagonal: Int) -> Int {
            positions[center + diagonal]
        }

        mutating func advance(_ left: [Int], _ right: [Int], depth: Int, diagonal: Int) {
            var x: Int
            if diagonal == -depth {
                x = self[diagonal + 1]
            } else if diagonal == depth {
                x = self[diagonal - 1] + 1
            } else {
                x = max(self[diagonal - 1] + 1, self[diagonal + 1])
            }
            var y = x - diagonal
            while x < leftCount, y < rightCount,
                  left[leftStart + direction * x] == right[rightStart + direction * y] {
                x += 1
                y += 1
            }
            positions[center + diagonal] = x
        }

        func overlaps(_ other: Self, diagonal: Int, opposite: Int) -> Bool {
            let x = self[diagonal]
            let reverseX = other[opposite]
            return x + reverseX >= leftCount && x <= leftCount && reverseX <= leftCount
                && x - diagonal <= rightCount && reverseX - opposite <= rightCount
        }
    }
}
