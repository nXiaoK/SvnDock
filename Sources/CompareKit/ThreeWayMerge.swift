public enum ThreeWayMerge: Sendable {
    public static func merge(
        base: TextDocument, mine: TextDocument, theirs: TextDocument, options _: CompareOptions = .init()
    ) -> MergeDocument {
        // Merge with exact text equality. Saving determines the line-ending style.
        var changes = ChangeStream(mine: LineDiff.compare(base, mine), theirs: LineDiff.compare(base, theirs))
        var blocks: [MergeDocument.Block] = []
        var baseIndex = 0
        var mineIndex = 0
        var theirIndex = 0

        func appendBlock(_ kind: MergeDocument.BlockKind, base: Range<Int>, mine: Range<Int>, theirs: Range<Int>) {
            if case .conflict = kind, let previous = blocks.last, case .conflict = previous.kind {
                blocks[blocks.count - 1] = .init(kind: kind, base: previous.base.lowerBound..<base.upperBound,
                                                 mine: previous.mine.lowerBound..<mine.upperBound,
                                                 theirs: previous.theirs.lowerBound..<theirs.upperBound)
            } else {
                blocks.append(.init(kind: kind, base: base, mine: mine, theirs: theirs))
            }
            baseIndex = base.upperBound
            mineIndex = mine.upperBound
            theirIndex = theirs.upperBound
        }

        func appendUnchanged(upTo end: Int) {
            let gap = end - baseIndex
            if gap > 0 {
                appendBlock(.unchanged, base: baseIndex..<end,
                            mine: mineIndex..<(mineIndex + gap), theirs: theirIndex..<(theirIndex + gap))
            }
        }

        while let first = changes.next {
            appendUnchanged(upTo: first.change.left.lowerBound)
            var region = Region(base: first.change.left)
            region.include(first)
            changes.consume(first)
            while let next = changes.next, region.overlaps(next.change.left) {
                region.include(next)
                changes.consume(next)
            }

            // Each side spans the same base interval, adjusted by its edits.
            let mineRange = mineIndex..<(mineIndex + region.base.count + region.mineDelta)
            let theirRange = theirIndex..<(theirIndex + region.base.count + region.theirDelta)
            let kind: MergeDocument.BlockKind
            if !region.touchesTheirs {
                kind = .mineOnly
            } else if !region.touchesMine {
                kind = .theirsOnly
            } else if mine.lines[mineRange].elementsEqual(theirs.lines[theirRange], by: {
                $0.utf8.elementsEqual($1.utf8)
            }) {
                kind = .sameChange
            } else {
                kind = .conflict(nil)
            }
            appendBlock(kind, base: region.base, mine: mineRange, theirs: theirRange)
        }
        appendUnchanged(upTo: base.lines.count)
        return MergeDocument(base: base.lines, mine: mine.lines, theirs: theirs.lines, blocks: blocks)
    }

    private enum Side { case mine, theirs }

    private struct Edit {
        let side: Side
        let change: LineDiff.Change
    }

    private struct ChangeStream {
        let mine: [LineDiff.Change]
        let theirs: [LineDiff.Change]
        private var mineIndex = 0
        private var theirIndex = 0

        init(mine: [LineDiff.Change], theirs: [LineDiff.Change]) {
            self.mine = mine
            self.theirs = theirs
        }

        var next: Edit? {
            let myChange = mineIndex < mine.count ? mine[mineIndex] : nil
            let theirChange = theirIndex < theirs.count ? theirs[theirIndex] : nil
            if let myChange, let theirChange {
                // At a shared boundary, process an insertion before a nonempty range.
                let myRange = myChange.left
                let theirRange = theirChange.left
                return (myRange.lowerBound, myRange.upperBound) <= (theirRange.lowerBound, theirRange.upperBound)
                    ? Edit(side: .mine, change: myChange)
                    : Edit(side: .theirs, change: theirChange)
            }
            if let myChange { return Edit(side: .mine, change: myChange) }
            return theirChange.map { Edit(side: .theirs, change: $0) }
        }

        mutating func consume(_ edit: Edit) {
            switch edit.side {
            case .mine: mineIndex += 1
            case .theirs: theirIndex += 1
            }
        }
    }

    private struct Region {
        var base: Range<Int>
        var mineDelta = 0
        var theirDelta = 0
        var touchesMine = false
        var touchesTheirs = false

        func overlaps(_ next: Range<Int>) -> Bool {
            if base.isEmpty { return next.isEmpty && base.lowerBound == next.lowerBound }
            if next.isEmpty { return next.lowerBound > base.lowerBound && next.lowerBound < base.upperBound }
            return base.overlaps(next)
        }

        mutating func include(_ edit: Edit) {
            base = base.lowerBound..<max(base.upperBound, edit.change.left.upperBound)
            let delta = edit.change.right.count - edit.change.left.count
            switch edit.side {
            case .mine:
                mineDelta += delta
                touchesMine = true
            case .theirs:
                theirDelta += delta
                touchesTheirs = true
            }
        }
    }
}
