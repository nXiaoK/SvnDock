import AppKit
import Combine
import SwiftUI

struct DiffNativeTextView: NSViewRepresentable {
    let presentation: DiffPresentation
    let sideBySide: Bool
    let fontSize: CGFloat
    let wraps: Bool
    let selectedHunk: Int

    func makeNSView(context: Context) -> DiffTextCanvas { DiffTextCanvas() }

    func updateNSView(_ view: DiffTextCanvas, context: Context) {
        view.update(presentation: presentation, sideBySide: sideBySide,
                    fontSize: fontSize, wraps: wraps, selectedHunk: selectedHunk)
    }
}

final class DiffTextCanvas: NSView {
    private let left = NSScrollView()
    private let right = NSScrollView()
    private var observations: [AnyCancellable] = []
    private var synchronizing = false
    private var presentationID: UUID?
    private var sideBySide = false
    private var fontSize: CGFloat = 12
    private var wraps = true
    private var lastWidth: CGFloat = -1
    private var selectedHunk = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (index, scroll) in [left, right].enumerated() {
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.drawsBackground = true
            scroll.backgroundColor = NSColor(SvnDockTheme.surface)
            let text = DiffSelectableTextView()
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = false
            text.drawsBackground = false
            text.isVerticallyResizable = true
            text.textContainerInset = NSSize(width: 4, height: 4)
            text.textContainer?.lineFragmentPadding = 2
            text.layoutManager?.allowsNonContiguousLayout = true
            text.setAccessibilityIdentifier(index == 0 ? "diff.old" : "diff.new")
            text.setAccessibilityHelp("拖选多行以复制此版本的代码；行号与空白对齐行不会复制。")
            scroll.documentView = text
            scroll.verticalRulerView = DiffLineRuler(scrollView: scroll, orientation: .verticalRuler)
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
            scroll.contentView.postsBoundsChangedNotifications = true
            observations.append(NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification,
                                                                       object: scroll.contentView)
                .sink { [weak self, weak scroll] _ in
                    MainActor.assumeIsolated {
                        guard let self, let scroll else { return }
                        self.synchronize(from: scroll)
                    }
                })
            addSubview(scroll)
        }
    }

    required init?(coder: NSCoder) { nil }

    func update(presentation: DiffPresentation, sideBySide: Bool, fontSize: CGFloat,
                wraps: Bool, selectedHunk: Int) {
        let changed = presentationID != presentation.id || self.sideBySide != sideBySide
        let styleChanged = self.fontSize != fontSize || self.wraps != wraps
        let origins = [left.contentView.bounds.origin, right.contentView.bounds.origin]
        self.sideBySide = sideBySide
        self.fontSize = fontSize
        self.wraps = wraps
        right.isHidden = !sideBySide
        left.hasVerticalScroller = !sideBySide
        for (scroll, document) in [(left, sideBySide ? presentation.oldText : presentation.unifiedText),
                                    (right, presentation.newText)] {
            guard let text = scroll.documentView as? DiffSelectableTextView,
                  let ruler = scroll.verticalRulerView as? DiffLineRuler else { continue }
            ruler.unified = !sideBySide
            ruler.fontSize = fontSize
            let maximum = document.lines.reduce(0) { max($0, $1.oldNumber ?? 0, $1.newNumber ?? 0) }
            ruler.digits = max(3, String(maximum).count)
            let characterWidth = ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: max(9, fontSize - 1), weight: .regular)]).width
            ruler.ruleThickness = CGFloat(sideBySide ? ruler.digits + 3 : ruler.digits * 2 + 4) * characterWidth + 8
            scroll.hasHorizontalScroller = !wraps
            if changed {
                text.document = document
                text.string = document.text
                text.setSelectedRange(NSRange(location: 0, length: 0))
            }
            if changed || styleChanged { text.applyStyle(fontSize: fontSize, wraps: wraps) }
            text.setAccessibilityIdentifier(sideBySide ? (scroll === left ? "diff.old" : "diff.new") : "diff.unified")
            text.setAccessibilityLabel(sideBySide ? (scroll === left ? "旧版本差异文本" : "新版本差异文本") : "合并差异文本")
        }
        presentationID = presentation.id
        if changed || styleChanged {
            lastWidth = -1
            needsLayout = true
            layoutSubtreeIfNeeded()
            if !changed {
                synchronizing = true
                for (scroll, origin) in zip([left, right], origins) {
                    let maximum = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentSize.height)
                    scroll.contentView.scroll(to: NSPoint(x: origin.x, y: min(maximum, origin.y)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                synchronizing = false
            }
        }
        if changed || self.selectedHunk != selectedHunk {
            self.selectedHunk = selectedHunk
            for scroll in sideBySide ? [left, right] : [left] {
                guard let text = scroll.documentView as? DiffSelectableTextView,
                      let location = text.document?.hunkLocations[selectedHunk],
                      let manager = text.layoutManager, let container = text.textContainer else { continue }
                let glyph = manager.glyphIndexForCharacter(at: location)
                let top = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + text.textContainerOrigin.y
                let maximum = max(0, text.bounds.height - scroll.contentSize.height)
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: min(maximum, max(0, top))))
                scroll.reflectScrolledClipView(scroll.contentView)
                manager.ensureLayout(for: container)
            }
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width / (sideBySide ? 2 : 1)
        left.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        right.frame = NSRect(x: width, y: 0, width: width, height: bounds.height)
        guard lastWidth != width else { return }
        lastWidth = width
        let scrolls = sideBySide ? [left, right] : [left]
        for scroll in scrolls {
            guard let text = scroll.documentView as? DiffSelectableTextView else { continue }
            text.setFrameSize(NSSize(width: max(1, scroll.contentSize.width), height: max(bounds.height, text.bounds.height)))
            text.applyStyle(fontSize: fontSize, wraps: wraps)
            text.resizeDocument(in: scroll, wraps: wraps)
        }
        if sideBySide, let old = left.documentView as? DiffSelectableTextView,
           let new = right.documentView as? DiffSelectableTextView,
           let oldDocument = old.document, let newDocument = new.document {
            let oldHeights = oldDocument.lines.indices.map { old.rowFrame(at: $0).height }
            let newHeights = newDocument.lines.indices.map { new.rowFrame(at: $0).height }
            if oldHeights.count == newHeights.count {
                old.alignRows(own: oldHeights, other: newHeights)
                new.alignRows(own: newHeights, other: oldHeights)
                old.resizeDocument(in: left, wraps: wraps)
                new.resizeDocument(in: right, wraps: wraps)
            }
        }
        for scroll in scrolls { scroll.verticalRulerView?.needsDisplay = true }
    }

    private func synchronize(from scroll: NSScrollView) {
        scroll.verticalRulerView?.needsDisplay = true
        guard sideBySide, !synchronizing else { return }
        synchronizing = true
        defer { synchronizing = false }
        let other = scroll === left ? right : left
        let maximum = max(0, (other.documentView?.bounds.height ?? 0) - other.contentSize.height)
        other.contentView.scroll(to: NSPoint(x: other.contentView.bounds.minX,
                                            y: min(maximum, max(0, scroll.contentView.bounds.minY))))
        other.reflectScrolledClipView(other.contentView)
        other.verticalRulerView?.needsDisplay = true
    }
}

final class DiffSelectableTextView: NSTextView {
    var document: DiffTextDocument?

    func applyStyle(fontSize: CGFloat, wraps: Bool) {
        guard let storage = textStorage else { return }
        let selection = selectedRanges
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: NSColor(SvnDockTheme.text)],
                              range: NSRange(location: 0, length: storage.length))
        for line in document?.lines ?? [] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.lineBreakMode = wraps ? .byCharWrapping : .byClipping
            paragraph.defaultTabInterval = space * 4
            paragraph.tabStops = []
            var columns = 0
            let source = (string as NSString).substring(with: line.sourceRange)
            for character in source.prefix(while: { $0 == " " || $0 == "\t" }) {
                columns = character == "\t" ? (columns / 4 + 1) * 4 : columns + 1
            }
            paragraph.headIndent = wraps ? min(CGFloat(columns) * space, max(0, bounds.width - space * 4)) : 0
            storage.addAttribute(.paragraphStyle, value: paragraph, range: line.range)
            if line.kind == .header {
                storage.addAttribute(.foregroundColor, value: NSColor(SvnDockTheme.secondaryText), range: line.range)
            }
            for range in line.highlights {
                let color = line.kind == .deletion ? SvnDockTheme.red : SvnDockTheme.green
                storage.addAttribute(.backgroundColor, value: NSColor(color.opacity(0.24)),
                                     range: NSRange(location: line.range.location + range.location, length: range.length))
            }
        }
        storage.endEditing()
        backgroundColor = NSColor(SvnDockTheme.surface)
        selectedRanges = selection
        needsDisplay = true
    }

    func resizeDocument(in scroll: NSScrollView, wraps: Bool) {
        guard let container = textContainer, let manager = layoutManager else { return }
        let width = max(1, scroll.contentSize.width)
        isHorizontallyResizable = !wraps
        autoresizingMask = wraps ? [.width] : []
        container.widthTracksTextView = wraps
        setFrameSize(NSSize(width: width, height: max(bounds.height, scroll.contentSize.height)))
        container.containerSize = NSSize(width: wraps ? max(1, width - textContainerInset.width * 2) : 1_000_000,
                                         height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        setFrameSize(NSSize(width: wraps ? width : max(width, ceil(used.maxX + textContainerInset.width * 2)),
                            height: max(scroll.contentSize.height, ceil(used.maxY + textContainerInset.height * 2))))
    }

    func rowFrame(at index: Int) -> NSRect {
        guard let document, let manager = layoutManager, let container = textContainer,
              document.lines.indices.contains(index), manager.numberOfGlyphs > 0 else { return .zero }
        func top(_ line: DiffTextDocument.Line) -> CGFloat {
            let glyph = manager.glyphIndexForCharacter(at: line.range.location)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        }
        let y = top(document.lines[index])
        let bottom = index + 1 < document.lines.count ? top(document.lines[index + 1]) : manager.usedRect(for: container).maxY
        return NSRect(x: 0, y: y + textContainerOrigin.y, width: bounds.width, height: max(1, bottom - y))
    }

    func alignRows(own: [CGFloat], other: [CGFloat]) {
        guard let document, let storage = textStorage else { return }
        storage.beginEditing()
        for index in own.indices where other[index] - own[index] > 0.5 {
            let range = document.lines[index].range
            guard let paragraph = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let adjusted = paragraph.mutableCopy() as? NSMutableParagraphStyle else { continue }
            adjusted.paragraphSpacing = other[index] - own[index]
            storage.addAttribute(.paragraphStyle, value: adjusted, range: range)
        }
        storage.endEditing()
    }

    var visibleLineIndices: Range<Int> {
        guard let document, let manager = layoutManager, let container = textContainer,
              !document.lines.isEmpty else { return 0..<0 }
        let glyphs = manager.glyphRange(forBoundingRect: visibleRect.offsetBy(dx: -textContainerOrigin.x,
                                                                           dy: -textContainerOrigin.y), in: container)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard characters.location != NSNotFound else { return 0..<0 }
        func firstLine(endingAfter location: Int) -> Int {
            var low = 0, high = document.lines.count
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(document.lines[middle].range) <= location { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let lower = firstLine(endingAfter: characters.location)
        return lower..<min(document.lines.count, firstLine(endingAfter: NSMaxRange(characters)) + 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let document {
            for index in visibleLineIndices {
                let color: Color?
                switch document.lines[index].kind {
                case .addition: color = SvnDockTheme.green.opacity(0.10)
                case .deletion: color = SvnDockTheme.red.opacity(0.10)
                case .header: color = SvnDockTheme.accent.opacity(0.055)
                case .placeholder: color = SvnDockTheme.subtleSurface
                default: color = nil
                }
                if let color {
                    NSColor(color).setFill()
                    let highlight = rowFrame(at: index).intersection(dirtyRect)
                    if !highlight.isNull && !highlight.isEmpty { highlight.fill() }
                }
            }
        }
        super.draw(dirtyRect)
    }

    override func copy(_ sender: Any?) {
        guard let document else { super.copy(sender); return }
        let selected = document.selectedSourceText(in: selectedRanges.map(\.rangeValue))
        guard !selected.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected, forType: .string)
    }
}

private final class DiffLineRuler: NSRulerView {
    var unified = false
    var fontSize: CGFloat = 12
    var digits = 3
    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor(SvnDockTheme.subtleSurface).setFill()
        bounds.fill()
        guard let text = scrollView?.documentView as? DiffSelectableTextView,
              let document = text.document else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: max(9, fontSize - 1), weight: .regular),
            .foregroundColor: NSColor(SvnDockTheme.secondaryText)
        ]
        for index in text.visibleLineIndices {
            let line = document.lines[index]
            let y = text.convert(NSPoint(x: 0, y: text.rowFrame(at: index).minY), to: self).y
            let old = line.oldNumber.map(String.init) ?? ""
            let new = line.newNumber.map(String.init) ?? ""
            let marker = line.kind == .addition ? "+" : line.kind == .deletion ? "−" : ""
            func number(_ value: String) -> String { String(repeating: " ", count: max(0, digits - value.count)) + value }
            let label = unified ? number(old) + " " + number(new) + " " + marker
                : (line.oldNumber ?? line.newNumber).map(String.init).map { $0 + " " + marker } ?? ""
            (label as NSString).draw(at: NSPoint(x: 5, y: y), withAttributes: attributes)
        }
    }
}
