import AppKit
import CompareKit
import SvnDockFeatures

typealias GridCell = CompareDisplay.Cell
typealias GridRowKind = CompareDisplay.RowKind

struct GridTheme: Equatable, Sendable {
    let dark: Bool
    let increased: Bool
    let foldLabel: NSColor = .labelColor
    var design = DesignTheme.native

    var chrome: NSColor { design.chromeSwatch.ns }
    var accent: NSColor { design.accentSwatch.ns }

    func surface(_ role: DesignColor.ComparisonSurface) -> NSColor {
        NSColor(DesignColor.comparison(role, dark: dark, increased: increased))
    }

    func ink(_ kind: StatusBadge.Kind) -> NSColor {
        NSColor(DesignColor.badge(kind, dark: dark, increased: increased).foreground)
    }

    func rowFill(_ kind: GridRowKind) -> NSColor? {
        switch kind {
        case .added: surface(.added)
        case .removed: surface(.deleted)
        case .fold: surface(.folded)
        case .merge(.automatic, _): surface(.automatic)
        case .merge(.conflict, _): surface(.conflict)
        case .merge(.resolved, _): surface(.resolved)
        case .equal, .placeholder: nil
        }
    }

    func drawPlaceholder(_ row: NSRect, clip: NSRect, horizontalOffset: CGFloat = 0) {
        let clipped = row.intersection(clip)
        guard !clipped.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: clipped).addClip()
        surface(.alignment).setStroke()
        let path = NSBezierPath()
        path.lineWidth = DesignMetrics.hatchStroke
        let step = DesignMetrics.hatchStep
        var x = floor((clipped.minX - row.height + horizontalOffset) / step) * step - horizontalOffset
        while x < clipped.maxX {
            path.move(to: NSPoint(x: x, y: row.maxY))
            path.line(to: NSPoint(x: x + row.height, y: row.minY))
            x += step
        }
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor
final class GridTextView: NSTextView {
    private var storage: NSTextStorage
    private var ranges: [NSRange]
    private var cells: [GridCell]
    private(set) var rowHeight: CGFloat
    private(set) var neededWidth: CGFloat
    private(set) var wraps: Bool
    private(set) var theme: GridTheme
    private var layoutWidth: CGFloat = 0
    private var rowDrawingCount = 0
    var onExpand: ((Int, Int?) -> Void)?
    var onRowClick: ((Int) -> Void)?
    var onRowEdit: ((Int) -> Void)?
    var canCollapse: ((Int) -> Bool)?
    var onCollapse: ((Int) -> Void)?
    var hatchOrigin: CGFloat = 0

    var logicalRowCount: Int { cells.count }
    var visibleBackgroundRowCount: Int { rowDrawingCount }

    init(_ prepared: PreparedGridText) {
        storage = prepared.storage
        ranges = prepared.ranges
        cells = prepared.column.cells
        rowHeight = prepared.rowHeight
        neededWidth = prepared.neededWidth
        wraps = prepared.wraps
        theme = prepared.theme
        super.init(frame: .zero, textContainer: prepared.container)
        clipsToBounds = true
        backgroundColor = .textBackgroundColor
        drawsBackground = false
        isEditable = false
        isSelectable = true
        isRichText = false
        allowsUndo = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = NSSize(width: DesignMetrics.tight, height: 0)
        maxSize = PreparedGridText.unlimitedSize
        setAccessibilityLabel(CompareContext.changes.label(prepared.column.side))
        setAccessibilityIdentifier("compare-text-\(prepared.column.side)")
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "展开或折叠光标所在行") { [weak self] in
            self?.toggleFoldAtSelection() == true
        }])
    }

    required init?(coder: NSCoder) { nil }

    func installText(_ prepared: PreparedGridText) {
        // Attach the pre-laid-out stack through the container's textView setter.
        // The scroll view, text view, and gutter stay mounted during file changes.
        textContainer?.textView = nil
        storage = prepared.storage
        ranges = prepared.ranges
        cells = prepared.column.cells
        rowHeight = prepared.rowHeight
        neededWidth = prepared.neededWidth
        wraps = prepared.wraps
        theme = prepared.theme
        layoutWidth = 0
        prepared.container.textView = self
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }

    func updateMergeRows(_ updates: [MergeDisplay.RowUpdate], text: [PreparedGridText.Fragment], column: CompareDisplay.Column) {
        let oldRanges = ranges
        let oldLength = storage.length
        var nextRanges: [NSRange] = []
        nextRanges.reserveCapacity(column.cells.count)
        var edits: [(range: NSRange, replacement: NSAttributedString)] = []
        var oldRow = 0
        var offset = 0
        for (update, fragment) in zip(updates, text) {
            nextRanges.append(contentsOf: oldRanges[oldRow..<update.before.lowerBound].map { $0.offset(by: offset) })
            let start = oldRanges[update.before.lowerBound].location
            let end = update.before.upperBound < oldRanges.count ? oldRanges[update.before.upperBound].location : oldLength
            nextRanges.append(contentsOf: fragment.ranges.map { $0.offset(by: start + offset) })

            // Keep the common text at the edges of a block in TextKit. A decision often only
            // removes the controls above otherwise identical source text.
            let original = storage.mutableString
            let replacement = fragment.text.string as NSString
            var prefix = 0
            let common = min(end - start, replacement.length)
            while prefix < common, original.character(at: start + prefix) == replacement.character(at: prefix) {
                prefix += 1
            }
            var suffix = 0
            while suffix < common - prefix,
                  original.character(at: end - suffix - 1) == replacement.character(at: replacement.length - suffix - 1) {
                suffix += 1
            }
            // Avoid splitting a surrogate pair or joining grapheme clusters across an edit boundary.
            if prefix < common, prefix > 0 {
                prefix = original.rangeOfComposedCharacterSequence(at: start + prefix).location - start
            }
            if suffix > 0, end - suffix < original.length {
                let boundary = original.rangeOfComposedCharacterSequence(at: end - suffix)
                if boundary.location != end - suffix { suffix = max(0, end - NSMaxRange(boundary)) }
            }
            let removed = NSRange(location: start + prefix, length: end - start - prefix - suffix)
            let inserted = NSRange(location: prefix, length: replacement.length - prefix - suffix)
            if removed.length > 0 || inserted.length > 0 {
                edits.append((removed, fragment.text.attributedSubstring(from: inserted)))
            }
            offset += fragment.text.length - (end - start)
            oldRow = update.before.upperBound
            neededWidth = max(neededWidth, fragment.neededWidth)
        }
        nextRanges.append(contentsOf: oldRanges[oldRow...].map { $0.offset(by: offset) })
        let selection = selectedRanges
        if !edits.isEmpty {
            storage.beginEditing()
            for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.replacement) }
            storage.endEditing()
        }
        cells = column.cells
        ranges = nextRanges
        if !edits.isEmpty {
            func translate(_ index: Int) -> Int {
                var delta = 0
                for edit in edits {
                    if index < edit.range.location { break }
                    if index < NSMaxRange(edit.range) {
                        return edit.range.location + delta + min(index - edit.range.location, edit.replacement.length)
                    }
                    delta += edit.replacement.length - edit.range.length
                }
                return index + delta
            }
            selectedRanges = selection.map { value in
                let range = value.rangeValue
                let start = translate(range.location)
                return NSValue(range: NSRange(location: start, length: translate(NSMaxRange(range)) - start))
            }
        }
        needsDisplay = true
    }

    func sizeDocument(width: CGFloat, viewportHeight: CGFloat) {
        guard let container = textContainer, let manager = layoutManager else { return }
        var height = CGFloat(cells.count) * rowHeight
        if wraps {
            if layoutWidth != width {
                container.containerSize = NSSize(width: max(1, width - 2 * textContainerInset.width),
                                                 height: PreparedGridText.unlimitedSize.height)
                manager.ensureLayout(for: container)
                layoutWidth = width
            }
            height = manager.usedRect(for: container).maxY
        } else if container.containerSize != PreparedGridText.unlimitedSize {
            container.containerSize = PreparedGridText.unlimitedSize
        }
        let size = NSSize(width: width, height: max(height, viewportHeight))
        if frame.size != size { setFrameSize(size) }
    }

    func layoutFrame(at row: Int) -> NSRect? {
        guard ranges.indices.contains(row), let manager = layoutManager, let container = textContainer else { return nil }
        let characters = ranges[row]
        manager.ensureLayout(forCharacterRange: characters)
        let glyphs = manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let first = manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        if !wraps { return first }
        let last = manager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
        return first.union(last).intersection(NSRect(origin: .zero, size: container.containerSize))
    }

    func lastGlyph(in row: Int) -> NSRect? {
        guard ranges.indices.contains(row), let manager = layoutManager, let container = textContainer else { return nil }
        let range = ranges[row]
        manager.ensureLayout(forCharacterRange: range)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: NSMaxRange(glyphs) - 1, length: 1), in: container)
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func rows(in rect: NSRect) -> Range<Int> {
        guard !cells.isEmpty, rect.height > 0 else { return 0..<0 }
        if !wraps {
            let first = min(cells.count, max(0, Int(floor(rect.minY / rowHeight))))
            let last = min(cells.count, max(first, Int(ceil(rect.maxY / rowHeight))))
            return first..<last
        }
        guard let manager = layoutManager, let container = textContainer else { return 0..<0 }
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: container)
        guard glyphs.length > 0 else { return 0..<0 }
        let first = row(atCharacter: manager.characterIndexForGlyph(at: glyphs.location))
        let last = row(atCharacter: manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1))
        return first..<(last + 1)
    }

    func rowFrame(_ row: Int) -> NSRect {
        if wraps, let frame = layoutFrame(at: row) {
            return NSRect(x: 0, y: frame.minY, width: bounds.width, height: frame.height)
        }
        return NSRect(x: 0, y: CGFloat(row) * rowHeight, width: bounds.width, height: rowHeight)
    }

    private func row(atCharacter offset: Int) -> Int {
        var low = 0
        var high = ranges.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if ranges[mid].location <= offset { low = mid } else { high = mid }
        }
        return low
    }

    override func draw(_ dirtyRect: NSRect) {
        let dirty = dirtyRect.intersection(visibleRect)
        guard !dirty.isEmpty else { return }
        let rows = rows(in: dirty)
        drawGridBackground(in: dirty, rows: rows)
        if !wraps, let first = rows.first, let last = rows.last, let manager = layoutManager {
            let start = ranges[first].location
            let end = NSMaxRange(ranges[last])
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: start, length: end - start),
                                            actualCharacterRange: nil)
            manager.drawBackground(forGlyphRange: glyphs, at: textContainerOrigin)
            manager.drawGlyphs(forGlyphRange: glyphs, at: textContainerOrigin)
        } else {
            super.draw(dirty)
        }
    }

    private func drawGridBackground(in dirty: NSRect, rows: Range<Int>) {
        let visible = visibleRect
        rowDrawingCount = rows.count
        for row in rows {
            let frame = rowFrame(row)
            let changed = frame.intersection(dirty)
            let kind = cells[row].kind
            if let fill = theme.rowFill(kind) {
                fill.setFill()
                changed.fill()
            }
            if kind.isPlaceholder { theme.drawPlaceholder(frame, clip: changed, horizontalOffset: hatchOrigin) }
            if case let .fold(count) = kind {
                let label = CompareCopy.fold(count)
                let attrs: [NSAttributedString.Key: Any] = [.font: DesignType.appKitSecondary,
                                                            .foregroundColor: theme.foldLabel]
                let width = (label as NSString).size(withAttributes: attrs).width
                let x = max(visible.minX + DesignMetrics.small, visible.midX - width / 2)
                let height = (label as NSString).size(withAttributes: attrs).height
                let symbol = NSImage.SymbolConfiguration(pointSize: DesignType.secondarySize, weight: .medium)
                    .applying(.init(paletteColors: [theme.foldLabel]))
                if let image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                    .withSymbolConfiguration(symbol) {
                    let icon = NSRect(x: x - image.size.width - DesignMetrics.tight, y: frame.midY - image.size.height / 2,
                                      width: image.size.width, height: image.size.height)
                    image.draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                (label as NSString).draw(at: NSPoint(x: x, y: frame.midY - height / 2), withAttributes: attrs)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let row = foldedRow(for: event) {
            onExpand?(row, event.modifierFlags.contains(.option) ? 20 : nil)
        } else {
            let point = convert(event.locationInWindow, from: nil)
            if let row = rows(in: NSRect(origin: point, size: .init(width: 1, height: 1))).first {
                onRowClick?(row)
            }
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let row = foldedRow(for: event) else {
            let menu = super.menu(for: event) ?? NSMenu()
            let point = convert(event.locationInWindow, from: nil)
            if onRowEdit != nil, let row = rows(in: NSRect(origin: point, size: .init(width: 1, height: 1))).first {
                let item = NSMenuItem(title: MergeCopy.edit, action: #selector(editMergeRow(_:)), keyEquivalent: "")
                item.target = self
                item.tag = row
                menu.insertItem(item, at: 0)
                if canCollapse?(row) == true {
                    let collapse = NSMenuItem(title: "折叠未更改行", action: #selector(collapseMergeRow(_:)), keyEquivalent: "")
                    collapse.target = self
                    collapse.tag = row
                    menu.insertItem(collapse, at: 0)
                }
            }
            return menu.items.isEmpty ? nil : menu
        }
        let menu = NSMenu()
        for (title, action) in [("展开全部", #selector(expandAll)), ("展开 20 行", #selector(expandTwenty))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = row
            menu.addItem(item)
        }
        return menu
    }

    override func insertNewline(_ sender: Any?) { _ = toggleFoldAtSelection() }

    private func toggleFoldAtSelection() -> Bool {
        guard !cells.isEmpty else { return false }
        let row = row(atCharacter: selectedRange().location)
        if case .fold = cells[row].kind, let onExpand {
            onExpand(row, nil)
            return true
        }
        if canCollapse?(row) == true, let onCollapse {
            onCollapse(row)
            return true
        }
        return false
    }

    private func foldedRow(for event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let probe = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        guard let row = rows(in: probe).first, case .fold = cells[row].kind else { return nil }
        return row
    }

    @objc private func expandAll(_ item: NSMenuItem) { onExpand?(item.tag, nil) }
    @objc private func expandTwenty(_ item: NSMenuItem) { onExpand?(item.tag, 20) }
    @objc private func editMergeRow(_ item: NSMenuItem) { onRowEdit?(item.tag) }
    @objc private func collapseMergeRow(_ item: NSMenuItem) { onCollapse?(item.tag) }

    override func copy(_ sender: Any?) {
        let selections = selectedRanges.map { copyText(in: $0.rangeValue) }.filter { !$0.isEmpty }
        if !selections.isEmpty { WorkspaceCopy.copyToPasteboard(selections.joined(separator: "\n")) }
    }

    func copyText(in selection: NSRange) -> String {
        guard !cells.isEmpty, selection.length > 0, NSMaxRange(selection) <= storage.length else { return "" }
        let first = row(atCharacter: selection.location)
        let last = row(atCharacter: NSMaxRange(selection) - 1)
        var result = ""
        for row in first...last {
            guard let source = cells[row].text else { continue }
            let original = String(source) as NSString
            let textRange = NSRange(location: ranges[row].location, length: original.length)
            let overlap = NSIntersectionRange(selection, textRange)
            if overlap.length > 0 {
                result += original.substring(with: NSRange(location: overlap.location - textRange.location, length: overlap.length))
            }
            if NSMaxRange(selection) > NSMaxRange(ranges[row]) {
                switch cells[row].ending {
                case .crlf: result += "\r\n"
                case .cr: result += "\r"
                case .lf: result += "\n"
                case nil: if row < last { result += "\n" }
                }
            }
        }
        return result
    }
}

private extension NSRange {
    func offset(by amount: Int) -> NSRange { .init(location: location + amount, length: length) }
}
