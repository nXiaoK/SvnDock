import Foundation

public struct CompareOptions: Sendable, Hashable {
    public enum Whitespace: Sendable, Hashable {
        case exact, ignoreTrailing, ignoreAmount, ignoreAll
    }

    public var whitespace: Whitespace
    public var ignoreCase: Bool
    public var ignoreLineEndings: Bool

    public init(whitespace: Whitespace = .exact, ignoreCase: Bool = false, ignoreLineEndings: Bool = true) {
        self.whitespace = whitespace
        self.ignoreCase = ignoreCase
        self.ignoreLineEndings = ignoreLineEndings
    }
}

public enum LineDiff: Sendable {
    public struct Change: Sendable, Equatable {
        public let left: Range<Int>
        public let right: Range<Int>

        public init(left: Range<Int>, right: Range<Int>) {
            self.left = left
            self.right = right
        }
    }

    public struct Statistics: Sendable, Equatable {
        public let added: Int
        public let removed: Int

        public init(changes: [Change]) {
            var added = 0
            var removed = 0
            for change in changes {
                added += change.right.count
                removed += change.left.count
            }
            self.added = added
            self.removed = removed
        }
    }

    public static func compare(
        _ left: TextDocument, _ right: TextDocument, options: CompareOptions = .init()
    ) -> [Change] {
        var identifiers = Identifiers<LineKey>(capacity: max(left.lines.count, right.lines.count))
        let leftIDs = lineIDs(in: left, options: options, identifiers: &identifiers)
        let rightIDs = lineIDs(in: right, options: options, identifiers: &identifiers)
        let maxEdits = max(4096, (leftIDs.count + rightIDs.count) / 4)

        guard let changes = Myers.changes(leftIDs, rightIDs, maxEdits: maxEdits) else {
            let remainder = Myers.trim(leftIDs, rightIDs, leftRange: leftIDs.indices, rightRange: rightIDs.indices)
            return [Change(left: remainder.left, right: remainder.right)]
        }
        return slidingBoundaries(in: changes, left: left, right: right, leftIDs: leftIDs, rightIDs: rightIDs)
    }

    private struct LineKey: Hashable {
        let content: TextKey
        let ending: TextDocument.LineEnding?
    }

    private static func lineIDs(
        in document: TextDocument, options: CompareOptions, identifiers: inout Identifiers<LineKey>
    ) -> [Int] {
        document.lines.enumerated().map { index, line in
            let content = TextKey(normalize(line, options: options))
            let ending = options.ignoreLineEndings ? nil : document.lineEnding(at: index)
            return identifiers.id(for: LineKey(content: content, ending: ending))
        }
    }

    private static let caseFoldingLocale = Locale(identifier: "en_US_POSIX")

    private static func normalize(_ line: Substring, options: CompareOptions) -> Substring {
        var normalized = line
        switch options.whitespace {
        case .exact:
            break
        case .ignoreTrailing:
            while normalized.last?.isWhitespace == true { normalized.removeLast() }
        case .ignoreAmount:
            var collapsed = ""
            var pendingSpace = false
            for character in line {
                if character.isWhitespace {
                    pendingSpace = true
                } else {
                    if pendingSpace { collapsed.append(" ") }
                    collapsed.append(character)
                    pendingSpace = false
                }
            }
            normalized = collapsed[...]
        case .ignoreAll:
            normalized = line.filter { !$0.isWhitespace }
        }
        if options.ignoreCase {
            return normalized.folding(options: .caseInsensitive, locale: caseFoldingLocale)[...]
        }
        return normalized
    }

    private static func slidingBoundaries(
        in changes: [Change], left: TextDocument, right: TextDocument, leftIDs: [Int], rightIDs: [Int]
    ) -> [Change] {
        var result = changes
        for (index, change) in changes.enumerated() {
            // Keep at least one unchanged row between neighboring changes.
            let minStart = index == 0 ? 0 : result[index - 1].left.upperBound + 1
            let maxEnd = index + 1 == changes.count ? left.lines.count : changes[index + 1].left.lowerBound - 1
            var best = change
            var bestScore = boundaryScore(change, left: left, right: right)
            var candidate = change
            while candidate.left.lowerBound > minStart,
                  leftIDs[candidate.left.upperBound - 1] == rightIDs[candidate.right.upperBound - 1] {
                candidate = candidate.shifted(by: -1)
                let score = boundaryScore(candidate, left: left, right: right)
                if score < bestScore {
                    best = candidate
                    bestScore = score
                }
            }

            candidate = change
            while candidate.left.upperBound < maxEnd,
                  leftIDs[candidate.left.lowerBound] == rightIDs[candidate.right.lowerBound] {
                candidate = candidate.shifted(by: 1)
                let score = boundaryScore(candidate, left: left, right: right)
                if score < bestScore {
                    best = candidate
                    bestScore = score
                }
            }
            result[index] = best
        }
        return result
    }

    private static func boundaryScore(_ change: Change, left: TextDocument, right: TextDocument) -> (Int, Int) {
        let boundaries = [indentation(in: left, at: change.left.lowerBound),
                          indentation(in: left, at: change.left.upperBound),
                          indentation(in: right, at: change.right.lowerBound),
                          indentation(in: right, at: change.right.upperBound)].compactMap { $0 }
        return (boundaries.count, boundaries.reduce(0, +))
    }

    private static func indentation(in document: TextDocument, at index: Int) -> Int? {
        guard index < document.lines.count else { return nil }
        var width = 0
        for character in document.lines[index] {
            guard character.isWhitespace else { return width }
            width += character == "\t" ? 4 : 1
        }
        return nil
    }
}

private extension LineDiff.Change {
    func shifted(by offset: Int) -> Self {
        Self(left: (left.lowerBound + offset)..<(left.upperBound + offset),
             right: (right.lowerBound + offset)..<(right.upperBound + offset))
    }
}

struct TextKey: Hashable {
    private let text: Substring
    private let fingerprint: Int

    init(_ text: Substring) {
        self.text = text
        var hasher = Hasher()
        if text.utf8.withContiguousStorageIfAvailable({ hasher.combine(bytes: UnsafeRawBufferPointer($0)) }) == nil {
            Array(text.utf8).withUnsafeBytes { hasher.combine(bytes: $0) }
        }
        self.fingerprint = hasher.finalize()
    }

    static func == (left: Self, right: Self) -> Bool {
        left.fingerprint == right.fingerprint && left.text.utf8.elementsEqual(right.text.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(fingerprint)
    }
}

struct Identifiers<Key: Hashable> {
    private var values: [Key: Int] = [:]

    init(capacity: Int) {
        values.reserveCapacity(capacity)
    }

    mutating func id(for key: Key) -> Int {
        if let id = values[key] { return id }
        let id = values.count
        values[key] = id
        return id
    }
}
