public enum InlineDiff: Sendable {
    public struct LinePair: Sendable, Equatable {
        public let left: Int?
        public let right: Int?
    }

    public static func linePairs(left: TextDocument, right: TextDocument, change: LineDiff.Change) -> [LinePair] {
        if change.left.count == change.right.count {
            return zip(change.left, change.right).map { LinePair(left: $0, right: $1) }
        }

        var result: [LinePair] = []
        result.reserveCapacity(max(change.left.count, change.right.count))
        var leftIndex = change.left.lowerBound
        var rightIndex = change.right.lowerBound
        if !change.left.isEmpty, !change.right.isEmpty {
            let leftSamples = left.lines[change.left].map(Sample.init)
            let rightSamples = right.lines[change.right].map(Sample.init)
            let matches = leftSamples.count <= 16_384 / rightSamples.count
                ? optimalMatches(leftSamples, rightSamples)
                : nearbyMatches(leftSamples, rightSamples)
            for match in matches {
                let nextLeft = change.left.lowerBound + match.left
                let nextRight = change.right.lowerBound + match.right
                appendUnpaired(left: leftIndex..<nextLeft, right: rightIndex..<nextRight, into: &result)
                result.append(LinePair(left: nextLeft, right: nextRight))
                leftIndex = nextLeft + 1
                rightIndex = nextRight + 1
            }
        }
        appendUnpaired(left: leftIndex..<change.left.upperBound, right: rightIndex..<change.right.upperBound, into: &result)
        return result
    }

    public static func ranges(
        old: Substring, new: Substring, budget: inout Int
    ) -> (old: [Range<Int>], new: [Range<Int>]) {
        guard budget > 0 else { return (wholeLine(old), wholeLine(new)) }
        let limit = 1_000
        let oldCount = old.prefix(limit + 1).count
        let newCount = new.prefix(limit + 1).count
        let cost = oldCount + newCount
        guard oldCount <= limit, newCount <= limit, cost <= budget else {
            return (wholeLine(old), wholeLine(new))
        }
        budget -= cost

        let oldTokens = tokens(in: old)
        let newTokens = tokens(in: new)
        var identifiers = Identifiers<TextKey>(capacity: oldTokens.count + newTokens.count)
        let oldIDs = oldTokens.map { identifiers.id(for: $0.key) }
        let newIDs = newTokens.map { identifiers.id(for: $0.key) }
        guard let changes = Myers.changes(oldIDs, newIDs, maxEdits: oldIDs.count + newIDs.count) else {
            return (wholeLine(old), wholeLine(new))
        }
        return (changes.compactMap { utf16Range($0.left, in: oldTokens) },
                changes.compactMap { utf16Range($0.right, in: newTokens) })
    }

    private enum TokenKind {
        case word, whitespace, single

        init(_ character: Character) {
            if character.isWhitespace {
                self = .whitespace
            } else if character.unicodeScalars.first?.properties.isIdeographic == true {
                self = .single
            } else if character == "_" || character.isLetter || character.isNumber {
                // An emoji keycap has a numeric base, but acts as a single grapheme here.
                self = character.unicodeScalars.last?.value == 0x20E3 ? .single : .word
            } else {
                self = .single
            }
        }
    }

    private struct Token {
        let key: TextKey
        let range: Range<Int>
    }

    private static func tokens(in line: Substring) -> [Token] {
        var result: [Token] = []
        var previousKind: TokenKind?
        var start = line.startIndex
        var index = start
        var startOffset = 0
        var offset = 0
        while index < line.endIndex {
            let kind = TokenKind(line[index])
            if let previousKind, previousKind != kind || kind == .single {
                result.append(Token(key: TextKey(line[start..<index]), range: startOffset..<offset))
                start = index
                startOffset = offset
            }
            let next = line.index(after: index)
            offset += line[index..<next].utf16.count
            index = next
            previousKind = kind
        }
        if start < line.endIndex {
            result.append(Token(key: TextKey(line[start...]), range: startOffset..<offset))
        }
        return result
    }

    private static func utf16Range(_ range: Range<Int>, in tokens: [Token]) -> Range<Int>? {
        guard !range.isEmpty else { return nil }
        return tokens[range.lowerBound].range.lowerBound..<tokens[range.upperBound - 1].range.upperBound
    }

    private static func wholeLine(_ line: Substring) -> [Range<Int>] {
        line.isEmpty ? [] : [0..<line.utf16.count]
    }

    private static func appendUnpaired(left: Range<Int>, right: Range<Int>, into pairs: inout [LinePair]) {
        for index in left { pairs.append(LinePair(left: index, right: nil)) }
        for index in right { pairs.append(LinePair(left: nil, right: index)) }
    }

    private static let maximumSimilarity = 1_000
    private static let minimumSimilarity = maximumSimilarity / 2

    private struct Sample {
        let bigrams: [UInt64]

        init(_ line: Substring) {
            var previous: UInt64 = 0x243F_6A88_85A3_08D3
            var pairs: [UInt64] = []
            for character in line.prefix(96) where !character.isWhitespace {
                let current = UInt64(truncatingIfNeeded: character.hashValue)
                pairs.append((previous &* 0x9E37_79B9_7F4A_7C15) ^ current)
                previous = current
            }
            bigrams = pairs.sorted()
        }

        func similarity(to other: Self) -> Int {
            let count = bigrams.count + other.bigrams.count
            guard count > 0 else { return maximumSimilarity }
            var left = 0
            var right = 0
            var common = 0
            while left < bigrams.count, right < other.bigrams.count {
                let lhs = bigrams[left]
                let rhs = other.bigrams[right]
                if lhs <= rhs { left += 1 }
                if rhs <= lhs { right += 1 }
                if lhs == rhs { common += 1 }
            }
            return 2 * common * maximumSimilarity / count
        }
    }

    private static func optimalMatches(_ left: [Sample], _ right: [Sample]) -> [(left: Int, right: Int)] {
        // Store which next step maximizes the total similarity of ordered matches.
        enum Step { case skipLeft, skipRight, pair }
        let width = right.count + 1
        let count = (left.count + 1) * width
        var scores = Array(repeating: 0, count: count)
        var steps = Array(repeating: Step.skipLeft, count: count)
        for i in left.indices.reversed() {
            for j in right.indices.reversed() {
                let index = i * width + j
                let skipLeft = scores[index + width]
                let skipRight = scores[index + 1]
                let similarity = left[i].similarity(to: right[j])
                let paired = scores[index + width + 1] + similarity
                if similarity >= minimumSimilarity, paired >= max(skipLeft, skipRight) {
                    scores[index] = paired
                    steps[index] = .pair
                } else if skipRight > skipLeft {
                    scores[index] = skipRight
                    steps[index] = .skipRight
                } else {
                    scores[index] = skipLeft
                }
            }
        }

        var result: [(left: Int, right: Int)] = []
        var i = 0
        var j = 0
        while i < left.count, j < right.count {
            switch steps[i * width + j] {
            case .pair:
                result.append((i, j))
                i += 1
                j += 1
            case .skipLeft: i += 1
            case .skipRight: j += 1
            }
        }
        return result
    }

    private static func nearbyMatches(_ left: [Sample], _ right: [Sample]) -> [(left: Int, right: Int)] {
        var result: [(left: Int, right: Int)] = []
        var i = 0
        var j = 0
        while i < left.count, j < right.count {
            var best = (left: i, right: j, score: left[i].similarity(to: right[j]))
            for offset in 1...8 {
                if best.score == maximumSimilarity { break }
                if j + offset < right.count {
                    let score = left[i].similarity(to: right[j + offset])
                    if score > best.score { best = (i, j + offset, score) }
                }
                if i + offset < left.count {
                    let score = left[i + offset].similarity(to: right[j])
                    if score > best.score { best = (i + offset, j, score) }
                }
            }
            if best.score >= minimumSimilarity {
                result.append((best.left, best.right))
                i = best.left + 1
                j = best.right + 1
            } else {
                let leftRemaining = left.count - i
                let rightRemaining = right.count - j
                if leftRemaining >= rightRemaining { i += 1 }
                if rightRemaining >= leftRemaining { j += 1 }
            }
        }
        return result
    }
}
