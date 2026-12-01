public struct MergeDocument: Sendable {
    public enum Resolution: Sendable, Equatable {
        case mine, theirs, mineThenTheirs, theirsThenMine, base, custom([String])
    }

    public enum BlockKind: Sendable, Equatable {
        case unchanged, mineOnly, theirsOnly, sameChange, conflict(Resolution?)
    }

    public struct Block: Sendable, Equatable {
        public private(set) var kind: BlockKind
        public let base: Range<Int>
        public let mine: Range<Int>
        public let theirs: Range<Int>

        public var resolution: Resolution? {
            if case let .conflict(resolution) = kind { return resolution }
            return editedLines.map(Resolution.custom)
        }

        private var editedLines: [String]?

        init(kind: BlockKind, base: Range<Int>, mine: Range<Int>, theirs: Range<Int>) {
            self.kind = kind
            self.base = base
            self.mine = mine
            self.theirs = theirs
        }

        fileprivate mutating func resolve(with resolution: Resolution) {
            if case .conflict = kind {
                kind = .conflict(resolution)
            } else if case let .custom(lines) = resolution {
                editedLines = lines
            }
        }
    }

    public private(set) var blocks: [Block]

    private let base: [Substring]
    private let mine: [Substring]
    private let theirs: [Substring]

    init(base: [Substring], mine: [Substring], theirs: [Substring], blocks: [Block]) {
        self.base = base
        self.mine = mine
        self.theirs = theirs
        self.blocks = blocks
    }

    public var unresolvedCount: Int {
        blocks.reduce(0) { count, block in
            block.kind == .conflict(nil) ? count + 1 : count
        }
    }

    public mutating func resolve(_ blockIndex: Int, with resolution: Resolution) {
        guard blocks.indices.contains(blockIndex) else { return }
        blocks[blockIndex].resolve(with: resolution)
    }

    public mutating func resolveAll(with resolution: Resolution) {
        for index in blocks.indices {
            if case .conflict = blocks[index].kind {
                blocks[index].resolve(with: resolution)
            }
        }
    }

    public func resultLines(markingUnresolved: Bool) -> [String] {
        var result: [String] = []
        result.reserveCapacity(base.count)
        for index in blocks.indices {
            appendResult(of: blocks[index], markingUnresolved: markingUnresolved, to: &result)
        }
        return result
    }

    public func resultLines(in block: Int, markingUnresolved: Bool = false) -> [String] {
        guard blocks.indices.contains(block) else { return [] }
        var result: [String] = []
        appendResult(of: blocks[block], markingUnresolved: markingUnresolved, to: &result)
        return result
    }

    private func appendResult(of block: Block, markingUnresolved: Bool, to result: inout [String]) {
        func append(_ lines: ArraySlice<Substring>) {
            result.append(contentsOf: lines.lazy.map { String($0) })
        }

        if markingUnresolved, block.kind == .conflict(nil) {
            result.append("<<<<<<< .mine")
            append(mine[block.mine])
            result.append("||||||| .base")
            append(base[block.base])
            result.append("=======")
            append(theirs[block.theirs])
            result.append(">>>>>>> .theirs")
            return
        }

        let fallback: Resolution = switch block.kind {
        case .unchanged: .base
        case .mineOnly, .sameChange, .conflict: .mine
        case .theirsOnly: .theirs
        }
        switch block.resolution ?? fallback {
        case .mine: append(mine[block.mine])
        case .theirs: append(theirs[block.theirs])
        case .base: append(base[block.base])
        case .mineThenTheirs:
            append(mine[block.mine])
            append(theirs[block.theirs])
        case .theirsThenMine:
            append(theirs[block.theirs])
            append(mine[block.mine])
        case let .custom(lines): result.append(contentsOf: lines)
        }
    }
}
