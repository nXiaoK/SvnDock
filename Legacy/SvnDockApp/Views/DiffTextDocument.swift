import Foundation
import SvnDockCore

/// UTF-16 ranges match TextKit selection and attribute coordinates.
struct DiffInlineChanges: Sendable {
    var old: [NSRange] = []
    var new: [NSRange] = []

    static func compare(old: String, new: String, budget: inout Int) -> Self {
        guard old.count <= 1_000, new.count <= 1_000 else { return Self() }
        struct Token { let text: String; let range: NSRange }
        func tokens(_ text: String) -> [Token] {
            var result: [Token] = []
            var offset = 0
            var current = ""
            var currentKind = -1
            var start = 0
            for character in text {
                let value = String(character)
                let kind = character.isWhitespace ? 0 : character.isLetter || character.isNumber || character == "_" ? 1 : 2
                if kind != currentKind || kind == 2 {
                    if !current.isEmpty { result.append(Token(text: current, range: NSRange(location: start, length: offset - start))) }
                    current = ""
                    start = offset
                    currentKind = kind
                }
                current += value
                offset += value.utf16.count
            }
            if !current.isEmpty { result.append(Token(text: current, range: NSRange(location: start, length: offset - start))) }
            return result
        }
        let lhs = tokens(old), rhs = tokens(new)
        let work = lhs.count * rhs.count
        guard !lhs.isEmpty, !rhs.isEmpty, lhs.count <= 256, rhs.count <= 256,
              work <= 40_000, work <= budget else { return Self() }
        budget -= work
        let width = rhs.count + 1
        var lengths = [UInt16](repeating: 0, count: (lhs.count + 1) * width)
        for i in lhs.indices.reversed() {
            if i.isMultiple(of: 32), Task.isCancelled { return Self() }
            for j in rhs.indices.reversed() {
                lengths[i * width + j] = lhs[i].text.utf8.elementsEqual(rhs[j].text.utf8)
                    ? lengths[(i + 1) * width + j + 1] + 1
                    : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
            }
        }
        var oldMatched = Set<Int>(), newMatched = Set<Int>()
        var i = 0, j = 0
        while i < lhs.count, j < rhs.count {
            if lhs[i].text.utf8.elementsEqual(rhs[j].text.utf8) {
                oldMatched.insert(i); newMatched.insert(j); i += 1; j += 1
            } else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
                i += 1
            } else { j += 1 }
        }
        func changed(_ tokens: [Token], matched: Set<Int>) -> [NSRange] {
            var result: [NSRange] = []
            for index in tokens.indices where !matched.contains(index) {
                let range = tokens[index].range
                if let last = result.last, NSMaxRange(last) == range.location {
                    result[result.count - 1].length += range.length
                } else { result.append(range) }
            }
            return result
        }
        return Self(old: changed(lhs, matched: oldMatched), new: changed(rhs, matched: newMatched))
    }
}

struct DiffTextDocument: Sendable {
    enum Kind: Sendable { case context, addition, deletion, header, placeholder, properties }
    struct Line: Sendable {
        let range: NSRange
        let sourceRange: NSRange
        let copiesNewline: Bool
        let kind: Kind
        let oldNumber: Int?
        let newNumber: Int?
        let highlights: [NSRange]
    }
    let text: String
    let lines: [Line]
    let hunkLocations: [Int: Int]

    init(document: UnifiedDiffDocument, items: [DiffPresentation.Item],
         oldSide: Bool?, highlights: [[DiffInlineChanges]]) {
        var text = ""
        var lines: [Line] = []
        var locations: [Int: Int] = [:]
        var offset = 0
        func append(_ value: String?, kind: Kind, old: Int? = nil, new: Int? = nil,
                    newline: Bool = true, ranges: [NSRange] = []) {
            let source = value ?? ""
            let annotation = value != nil && !newline ? "  ⟪文件末尾无换行符⟫" : ""
            let rendered = source + annotation + "\n"
            let copiesSource = value != nil && kind != .header
            lines.append(Line(range: NSRange(location: offset, length: rendered.utf16.count),
                sourceRange: NSRange(location: offset, length: copiesSource ? source.utf16.count : 0),
                copiesNewline: copiesSource && newline, kind: kind,
                oldNumber: old, newNumber: new, highlights: ranges))
            text += rendered
            offset += rendered.utf16.count
        }
        for item in items {
            switch item.content {
            case let .hunk(index):
                let hunk = document.hunks[index]
                locations[index] = offset
                append("@@ −\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@\(hunk.heading.map { "  \($0)" } ?? "")", kind: .header)
            case let .line(hunk, index, kind):
                let row = document.hunks[hunk].rows[index]
                let changes = highlights[hunk][index]
                if let oldSide {
                    let value = oldSide ? row.oldText : row.newText
                    append(value, kind: value == nil ? .placeholder : row.kind == .context ? .context : oldSide ? .deletion : .addition,
                           old: oldSide ? row.oldLineNumber : nil, new: oldSide ? nil : row.newLineNumber,
                           newline: oldSide ? row.oldHasTrailingNewline : row.newHasTrailingNewline,
                           ranges: oldSide ? changes.old : changes.new)
                } else {
                    let deletion = kind == .deletion
                    append(deletion ? row.oldText : row.newText ?? row.oldText,
                           kind: kind == .context ? .context : deletion ? .deletion : .addition,
                           old: kind == .addition ? nil : row.oldLineNumber,
                           new: deletion ? nil : row.newLineNumber,
                           newline: deletion ? row.oldHasTrailingNewline : row.newHasTrailingNewline,
                           ranges: deletion ? changes.old : changes.new)
                }
            }
        }
        if let properties = document.propertyChanges {
            for line in properties.split(separator: "\n", omittingEmptySubsequences: false) {
                append(String(line), kind: .properties)
            }
        }
        self.text = text
        self.lines = lines
        hunkLocations = locations
    }

    /// Gutters, alignment placeholders and no-newline notices are presentation
    /// metadata. Standard Copy returns only the selected side's source text.
    func selectedSourceText(in selections: [NSRange]) -> String {
        let string = text as NSString
        var result = ""
        for selection in selections {
            for line in lines where NSIntersectionRange(selection, line.range).length > 0 {
                let intersection = NSIntersectionRange(selection, line.sourceRange)
                if intersection.length > 0 { result += string.substring(with: intersection) }
                if line.copiesNewline, NSLocationInRange(NSMaxRange(line.range) - 1, selection) {
                    result += "\n"
                }
            }
        }
        return result
    }
}
