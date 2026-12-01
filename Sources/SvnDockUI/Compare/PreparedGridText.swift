import AppKit
import SvnDockFeatures

// An unbound TextKit stack is prepared on one worker and transferred once.
// After transfer it is attached to its text view and used only on the main actor.
final class PreparedGridText: @unchecked Sendable {
    // Fragment text is copied to an immutable attributed string before crossing actors.
    struct Fragment: @unchecked Sendable {
        let text: NSAttributedString
        let ranges: [NSRange]
        let neededWidth: CGFloat
    }

    static let unlimitedSize = NSSize(width: 10_000_000, height: 20_000_000)
    private static let displaySeparators = CharacterSet(charactersIn: "\u{0}\u{B}\u{C}\u{85}\u{2028}\u{2029}")

    let column: CompareDisplay.Column
    let container: NSTextContainer
    let storage: NSTextStorage
    let ranges: [NSRange]
    let rowHeight: CGFloat
    let neededWidth: CGFloat
    let wraps: Bool
    let theme: GridTheme

    @concurrent static func prepare(_ column: CompareDisplay.Column, size: Int, wraps: Bool, invisibles: Bool,
                                    theme: GridTheme, font: ComparisonOptions.CodeFont = .system, tabWidth: Int = 4) async -> PreparedGridText {
        PreparedGridText(column, size: size, wraps: wraps, invisibles: invisibles, theme: theme, font: font, tabWidth: tabWidth)
    }

    init(_ column: CompareDisplay.Column, size: Int, wraps: Bool, invisibles: Bool, theme: GridTheme,
         font: ComparisonOptions.CodeFont = .system, tabWidth: Int = 4) {
        self.column = column
        self.wraps = wraps
        self.theme = theme
        rowHeight = DesignType.codeHeight(size)
        let fragment = Self.fragment(column, size: size, wraps: wraps, theme: theme, font: font, tabWidth: tabWidth)
        ranges = fragment.ranges
        neededWidth = fragment.neededWidth
        storage = NSTextStorage(attributedString: fragment.text)
        container = NSTextContainer(containerSize: Self.unlimitedSize)
        container.lineFragmentPadding = 0
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        manager.backgroundLayoutEnabled = false
        manager.usesFontLeading = false
        manager.showsInvisibleCharacters = invisibles
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        if !wraps && !Task.isCancelled { manager.ensureLayout(for: container) }
    }

    static func fragment(_ column: CompareDisplay.Column, size: Int, wraps: Bool = false, theme: GridTheme,
                         font: ComparisonOptions.CodeFont, tabWidth: Int, hasFollowingRows: Bool = false) -> Fragment {
        let cells = column.cells
        let rowHeight = DesignType.codeHeight(size)
        let codeFont = DesignType.appKitCode(size, family: font)

        let advance = ("0" as NSString).size(withAttributes: [.font: codeFont]).width
        let tabWidth = advance * CGFloat(tabWidth)
        let minimumWidth = (DesignMetrics.detailMinimum - DesignMetrics.compareRulerWidth - DesignMetrics.paneSeparator) / 2
            - DesignMetrics.compareNumberWidth - DesignMetrics.compareSignWidth - DesignMetrics.codeRightPadding
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = rowHeight
        paragraph.maximumLineHeight = rowHeight
        paragraph.lineBreakMode = wraps ? .byCharWrapping : .byClipping
        paragraph.defaultTabInterval = tabWidth
        paragraph.tabStops = []
        paragraph.baseWritingDirection = .leftToRight

        var text = ""
        var offset = 0
        var widestASCII = 0
        var widestOther: CGFloat = 0
        var indents: [(index: Int, width: CGFloat)] = []
        var ranges: [NSRange] = []
        ranges.reserveCapacity(cells.count)
        for (index, cell) in cells.enumerated() {
            let source = cell.text ?? ""
            let line: Substring
            if source.rangeOfCharacter(from: Self.displaySeparators) != nil {
                line = Substring(source.components(separatedBy: Self.displaySeparators).joined(separator: "�"))
            } else {
                line = source
            }
            let visible = line.isEmpty ? "\u{200B}"[...] : line
            text.append(contentsOf: visible)
            let length = visible.utf16.count
            ranges.append(NSRange(location: offset, length: length))
            offset += length
            if index + 1 < cells.count || cell.ending != nil || hasFollowingRows {
                text.append("\n")
                offset += 1
            }
            if wraps {
                let indent = line.prefix { $0 == " " || $0 == "\t" }
                if !indent.isEmpty {
                    let width = Self.width(of: indent, font: codeFont, tab: tabWidth)
                    indents.append((index, min(width, DesignMetrics.maximumWrapIndent)))
                }
            } else if line.utf8.allSatisfy({ (0x20..<0x7F).contains($0) }) {
                widestASCII = max(widestASCII, line.utf8.count)
            } else {
                var upperBound: CGFloat = 0
                for byte in line.utf8 {
                    if byte < 0x80 { upperBound += byte == 0x09 ? tabWidth : advance }
                    else if byte >= 0xC0 { upperBound += CGFloat(size) * 2 }
                }
                if upperBound > max(minimumWidth, CGFloat(widestASCII) * advance, widestOther) {
                    widestOther = max(widestOther, Self.width(of: line, font: codeFont, tab: tabWidth))
                }
            }
        }
        let neededWidth = ceil(max(CGFloat(widestASCII) * advance, widestOther)) + DesignMetrics.codeRightPadding
        let attributes: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: NSColor.labelColor,
                                                         .paragraphStyle: paragraph, .ligature: 0]
        let attributed = NSMutableAttributedString(string: text, attributes: attributes)
        for (index, cell) in cells.enumerated() where !cell.inline.isEmpty {
            let base = ranges[index].location
            let fill = theme.surface(cell.kind == .removed ? .deletedInline : .addedInline)
            for range in cell.inline {
                attributed.addAttribute(.backgroundColor, value: fill,
                                        range: NSRange(location: base + range.lowerBound, length: range.count))
            }
        }
        for indent in indents {
            let style = paragraph.mutableCopy() as? NSMutableParagraphStyle
            style?.headIndent = indent.width
            if let style { attributed.addAttribute(.paragraphStyle, value: style, range: ranges[indent.index]) }
        }

        return Fragment(text: NSAttributedString(attributedString: attributed), ranges: ranges, neededWidth: neededWidth)
    }

    private static func width(of line: Substring, font: NSFont, tab: CGFloat) -> CGFloat {
        var width: CGFloat = 0
        let segments = line.split(separator: "\t", omittingEmptySubsequences: false)
        for (index, segment) in segments.enumerated() {
            if index > 0 { width = (floor(width / tab) + 1) * tab }
            width += (String(segment) as NSString).size(withAttributes: [.font: font, .ligature: 0]).width
        }
        return width
    }

}
