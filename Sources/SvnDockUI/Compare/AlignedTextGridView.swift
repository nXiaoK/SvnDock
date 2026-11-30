import AppKit
import SwiftUI
import SvnDockFeatures

struct AlignedTextGrid: NSViewRepresentable {
    let display: CompareDisplay
    let model: CompareModel
    let options: ComparisonOptions
    let loading: Bool
    var showingUpdate = false
    var revertHunk: ((Int) -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> AlignedTextGridView { AlignedTextGridView() }

    func updateNSView(_ grid: AlignedTextGridView, context: Context) {
        grid.setHunkAction(revertHunk)
        if loading {
            grid.beginLoad()
            return
        }
        grid.present(display, from: model, options: options,
                     theme: GridTheme(dark: scheme == .dark, increased: contrast == .increased),
                     showingUpdate: showingUpdate)
    }
}

@MainActor
final class AlignedTextGridView: NSView {
    private(set) var panes: [TextGridPane] = []
    private let ruler = CompareRulerView()
    private var display: CompareDisplay?
    private var pendingID: UUID?
    private var pendingStyle: Style?
    private var preparation: Task<Void, Never>?
    private var pendingScroll: CompareModel.ScrollRequest?
    private var scrollRequest: UUID?
    private var isSynchronizing = false
    private var bodyWidth: CGFloat = 0
    private var hunkAction: ((Int) -> Void)?
    private var hunkTracking: NSTrackingArea?
    private var pointer: NSPoint?
    private var hoveredHunk: Int?
    private(set) var hunkRevertButton: NSButton?
    var onExpand: ((Int, Int?) -> Void)?
    var onScroll: ((CompareDisplay.Anchor?, Int) -> Void)?
    var onPresented: ((UUID) -> Void)?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        ruler.clipsToBounds = true
        ruler.onJump = { [weak self] fraction in self?.jump(to: fraction) }
        addSubview(ruler)
    }

    required init?(coder: NSCoder) { nil }

    func beginLoad() {
        preparation?.cancel()
        pendingID = nil
        updateHunkHover(at: nil)
        hideContent()
    }

    func setHunkAction(_ action: ((Int) -> Void)?) {
        let changed = (hunkAction == nil) != (action == nil)
        hunkAction = action
        if changed { updateTrackingAreas() }
        if action == nil { updateHunkHover(at: nil) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hunkTracking { removeTrackingArea(hunkTracking) }
        hunkTracking = nil
        if hunkAction != nil {
            let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                      owner: self)
            addTrackingArea(area)
            hunkTracking = area
        }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { updateHunkHover(at: nil) }
    override func mouseMoved(with event: NSEvent) { updateHunkHover(at: convert(event.locationInWindow, from: nil)) }

    func updateHunkHover(at point: NSPoint?) {
        pointer = point
        guard hunkAction != nil, let point, let pane = panes.last, let display, !isHidden,
              bounds.contains(point), point.x < ruler.frame.minX else {
            hoveredHunk = nil
            hunkRevertButton?.isHidden = true
            return
        }
        let location = pane.textView.convert(point, from: self)
        let row = pane.textView.rows(in: NSRect(x: 0, y: location.y, width: pane.textView.visibleRect.width, height: 1)).first
        guard let row, let index = hunkIndex(containing: row, in: display.changes) else {
            hoveredHunk = nil
            hunkRevertButton?.isHidden = true
            return
        }
        let button = hunkRevertButton ?? makeHunkButton()
        let top = pane.textView.convert(pane.textView.rowFrame(display.changes[index].lowerBound), to: self).minY
        let bottom = pane.textView.convert(pane.textView.rowFrame(display.changes[index].upperBound - 1), to: self).maxY
        let size = button.fittingSize
        button.frame = NSRect(x: ruler.frame.minX - DesignMetrics.small - size.width,
                              y: max(0, min(max(top, bottom - size.height), bounds.height - size.height)),
                              width: size.width, height: size.height)
        hoveredHunk = index
        button.isHidden = false
    }

    private func hunkIndex(containing row: Int, in changes: [Range<Int>]) -> Int? {
        var low = 0
        var high = changes.count
        while low < high {
            let mid = (low + high) / 2
            if changes[mid].upperBound <= row { low = mid + 1 } else { high = mid }
        }
        return changes.indices.contains(low) && changes[low].contains(row) ? low : nil
    }

    private func makeHunkButton() -> NSButton {
        let button = HunkRevertButton(title: "还原此块", target: self, action: #selector(revertHoveredHunk(_:)))
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.toolTip = "把这处更改恢复为仓库版本"
        button.setAccessibilityIdentifier("revert-hunk")
        addSubview(button, positioned: .above, relativeTo: nil)
        hunkRevertButton = button
        return button
    }

    @objc private func revertHoveredHunk(_ sender: NSButton) {
        if let hoveredHunk { hunkAction?(hoveredHunk) }
    }

    private func hideContent() {
        guard !isHidden else { return }
        isHidden = true
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) {
            window?.makeFirstResponder(nil)
        }
    }

    private struct Style: Equatable {
        let fontSize: Int
        let wraps: Bool
        let invisibles: Bool
        let theme: GridTheme
        let showingUpdate: Bool
    }

    func present(_ display: CompareDisplay, from model: CompareModel, options: ComparisonOptions, theme: GridTheme,
                 showingUpdate: Bool = false) {
        let id = display.id
        onExpand = { [weak model] row, count in model?.expand(row, from: id, by: count) }
        onScroll = { [weak model] anchor, row in model?.rememberViewport(anchor, firstVisibleRow: row, from: id) }
        let anchor = model.viewport
        let style = Style(fontSize: options.fontSize,
                          wraps: display.columns.first?.side == .unified && options.wrapsUnified,
                          invisibles: options.showsInvisibles, theme: theme, showingUpdate: showingUpdate)
        pendingScroll = model.scrollRequest
        if pendingID == display.id, pendingStyle == style {
            if self.display?.id == display.id { applyScrollRequest() }
            return
        }
        if self.display?.id != display.id { hideContent() }
        pendingID = display.id
        pendingStyle = style
        preparation?.cancel()
        if display.rowCount <= DesignMetrics.synchronousGridRows {
            let prepared = display.columns.map { PreparedGridText($0, size: style.fontSize, wraps: style.wraps,
                                                                   invisibles: style.invisibles, theme: style.theme) }
            install(display, prepared: prepared, anchor: anchor)
            preparation = nil
        } else {
            preparation = Task { [weak self] in
                let columns = await withTaskGroup(of: (Int, PreparedGridText).self) { group in
                    for (index, column) in display.columns.enumerated() {
                        group.addTask {
                            let prepared = await PreparedGridText.prepare(column, size: style.fontSize, wraps: style.wraps,
                                                                          invisibles: style.invisibles, theme: style.theme)
                            return (index, prepared)
                        }
                    }
                    var columns: [(Int, PreparedGridText)] = []
                    for await column in group { columns.append(column) }
                    return columns.sorted { $0.0 < $1.0 }.map(\.1)
                }
                guard !Task.isCancelled else { return }
                self?.install(display, prepared: columns, anchor: anchor)
            }
        }
    }

    func waitForLayoutPreparation() async { await preparation?.value }

    private func install(_ display: CompareDisplay, prepared: [PreparedGridText], anchor: CompareDisplay.Anchor?) {
        let origin = panes.first?.scrollView.contentView.bounds.origin ?? .zero
        let sameContent = self.display?.id == display.id
        let selected = sameContent ? panes.map { $0.textView.selectedRanges } : []
        isSynchronizing = true
        self.display = display
        let reusesPanes = panes.count == prepared.count && zip(panes, prepared).allSatisfy { pane, column in
            pane.side == column.column.side
        }
        if reusesPanes {
            for (pane, column) in zip(panes, prepared) {
                pane.replaceDocument(with: column)
            }
        } else {
            replacePanes(with: prepared)
        }
        if pendingStyle?.showingUpdate == true {
            for pane in panes { pane.textView.setAccessibilityLabel(CompareCopy.side(pane.side, showingUpdate: true)) }
        }
        for (pane, ranges) in zip(panes, selected) {
            pane.textView.selectedRanges = ranges
        }
        bodyWidth = prepared.map(\.neededWidth).max() ?? 0
        if let first = prepared.first { ruler.update(display, rowHeight: first.rowHeight, theme: first.theme) }
        isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let anchor {
            move(to: display.row(for: anchor), fraction: anchor.fraction, x: origin.x)
        } else if reusesPanes {
            for pane in panes { scroll(pane, to: .zero) }
        }
        applyScrollRequest()
        isSynchronizing = false
        updateDecorations()
        rememberViewport()
        onPresented?(display.id)
    }

    private func replacePanes(with prepared: [PreparedGridText]) {
        for pane in panes {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification,
                                                      object: pane.scrollView.contentView)
            pane.removeFromSuperview()
        }
        panes = prepared.map { content in
            let pane = TextGridPane(content)
            pane.textView.onExpand = { [weak self] row, count in self?.onExpand?(row, count) }
            let clip = pane.scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
            addSubview(pane)
            return pane
        }
    }

    private func applyScrollRequest() {
        guard let request = pendingScroll, request.id != scrollRequest,
              let origin = panes.first?.scrollView.contentView.bounds.origin else { return }
        scrollRequest = request.id
        move(to: request.row, fraction: 0, x: origin.x)
    }

    override func layout() {
        super.layout()
        guard !panes.isEmpty else { return }
        let wasSynchronizing = isSynchronizing
        isSynchronizing = true
        let origin = panes[0].scrollView.contentView.bounds.origin
        let rulerWidth = DesignMetrics.compareRulerWidth
        let width = max(0, bounds.width - rulerWidth - CGFloat(panes.count - 1) * DesignMetrics.paneSeparator)
        let scale = window?.backingScaleFactor ?? 1
        let paneWidth = floor(width * scale / CGFloat(panes.count)) / scale
        for (index, pane) in panes.enumerated() {
            let x = CGFloat(index) * (paneWidth + DesignMetrics.paneSeparator)
            pane.frame = NSRect(x: x, y: 0, width: paneWidth, height: bounds.height)
            pane.place(sharedWidth: bodyWidth)
            scroll(pane, to: origin)
        }
        ruler.frame = NSRect(x: bounds.width - rulerWidth, y: 0, width: rulerWidth, height: bounds.height)
        isSynchronizing = wasSynchronizing
        updateDecorations()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        for pane in panes.dropLast() {
            NSRect(x: pane.frame.maxX, y: 0, width: DesignMetrics.paneSeparator,
                   height: bounds.height).intersection(dirtyRect).fill()
        }
    }

    var firstVisibleRow: Int {
        guard let pane = panes.first else { return 0 }
        return pane.textView.rows(in: pane.scrollView.documentVisibleRect).first ?? 0
    }

    func scrollTo(row: Int, fraction: Double = 0) {
        move(to: row, fraction: fraction, x: panes.first?.scrollView.contentView.bounds.minX ?? 0)
    }

    private func move(to row: Int, fraction: Double, x: CGFloat) {
        guard let pane = panes.first, (0..<pane.textView.logicalRowCount).contains(row) else { return }
        let frame = pane.textView.rowFrame(row)
        let origin = NSPoint(x: x, y: frame.minY + frame.height * fraction)
        if isSynchronizing {
            for pane in panes { scroll(pane, to: origin) }
        } else {
            scroll(pane, to: origin)
        }
    }

    private func jump(to fraction: CGFloat) {
        guard let pane = panes.first else { return }
        let visible = pane.scrollView.documentVisibleRect
        let fullHeight = pane.textView.frame.height
        let target = NSPoint(x: visible.minX, y: fraction * fullHeight - visible.height / 2)
        scroll(pane, to: target)
    }

    @objc private func scrolled(_ notification: Notification) {
        guard !isSynchronizing, let clip = notification.object as? NSClipView else { return }
        isSynchronizing = true
        for pane in panes where pane.scrollView.contentView !== clip {
            scroll(pane, to: clip.bounds.origin)
        }
        isSynchronizing = false
        updateDecorations()
        rememberViewport()
    }

    private func rememberViewport() {
        guard let pane = panes.first, let display else { return }
        let row = firstVisibleRow
        let rect = pane.textView.rowFrame(row)
        let fraction = rect.height > 0 ? (pane.scrollView.documentVisibleRect.minY - rect.minY) / rect.height : 0
        onScroll?(display.anchor(at: row, fraction: max(0, min(fraction, 1))), row)
    }

    private func scroll(_ pane: TextGridPane, to origin: NSPoint) {
        let clip = pane.scrollView.contentView
        let rect = NSRect(origin: origin, size: clip.bounds.size)
        let target = clip.constrainBoundsRect(rect).origin
        if clip.bounds.origin != target {
            clip.scroll(to: target)
            pane.scrollView.reflectScrolledClipView(clip)
        }
    }

    private func updateDecorations() {
        for pane in panes {
            pane.gutter.needsDisplay = true
            // A fold label is centered in the current horizontal viewport.
            pane.textView.needsDisplay = true
        }
        if let pane = panes.first {
            let visible = pane.scrollView.documentVisibleRect
            let height = max(1, pane.textView.frame.height)
            ruler.viewport = max(0, min(1, visible.minY / height)) ... max(0, min(1, visible.maxY / height))
        }
        if let pointer { updateHunkHover(at: pointer) }
    }
}

private final class HunkRevertButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: DesignMetrics.controlRadius, yRadius: DesignMetrics.controlRadius)
        NSColor.controlBackgroundColor.setFill()
        background.fill()
        super.draw(dirtyRect)
    }
}

@MainActor
final class TextGridPane: NSView {
    let side: CompareDisplay.Side
    let scrollView = NSScrollView()
    private(set) var textView: GridTextView
    let gutter: GridGutterView

    init(_ content: PreparedGridText) {
        side = content.column.side
        textView = GridTextView(content)
        gutter = GridGutterView(unified: side == .unified)
        gutter.install(content.column, text: textView, theme: content.theme)
        super.init(frame: .zero)
        clipsToBounds = true
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.drawsBackground = false
        let clip = CompareClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.documentView = textView
        scrollView.contentView.clipsToBounds = true
        addSubview(scrollView)
        addSubview(gutter)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func replaceDocument(with content: PreparedGridText) {
        let replacement = GridTextView(content)
        replacement.onExpand = textView.onExpand
        textView = replacement
        gutter.install(content.column, text: replacement, theme: content.theme)
        scrollView.documentView = replacement
    }

    func place(sharedWidth: CGFloat) {
        let gutterWidth = gutter.width
        let width = max(0, bounds.width - gutterWidth)
        gutter.frame = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        scrollView.frame = NSRect(x: gutterWidth, y: 0, width: width, height: bounds.height)
        let viewport = scrollView.contentSize
        textView.sizeDocument(width: textView.wraps ? viewport.width : max(viewport.width, sharedWidth),
                              viewportHeight: viewport.height)
    }
}

/// Both columns have the same document extent. Clamp against that extent
/// instead of allowing NSTextView's inset or elastic scrolling to shift a pane.
private final class CompareClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        guard let documentView else { return super.constrainBoundsRect(proposedBounds) }
        let frame = documentView.frame
        var bounds = proposedBounds
        bounds.origin.x = max(frame.minX, min(bounds.minX, frame.maxX - bounds.width))
        bounds.origin.y = max(frame.minY, min(bounds.minY, frame.maxY - bounds.height))
        return bounds
    }
}

@MainActor
final class GridGutterView: NSView {
    private weak var text: GridTextView?
    private let unified: Bool
    private var cells: [GridCell] = []
    private var theme = GridTheme(dark: false, increased: false)

    var width: CGFloat {
        DesignMetrics.compareNumberWidth * (unified ? 2 : 1) + DesignMetrics.compareSignWidth
    }

    init(unified: Bool) {
        self.unified = unified
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func install(_ column: CompareDisplay.Column, text: GridTextView, theme: GridTheme) {
        self.text = text
        cells = column.cells
        self.theme = theme
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dirty = dirtyRect.intersection(bounds)
        guard !dirty.isEmpty else { return }
        NSColor.controlBackgroundColor.setFill()
        dirty.fill()
        guard let text, let scroll = text.enclosingScrollView else { return }
        let visible = scroll.documentVisibleRect
        let numberWidth = DesignMetrics.compareNumberWidth
        for index in text.rows(in: dirty.offsetBy(dx: 0, dy: visible.minY)) {
            let cell = cells[index]
            let row = text.rowFrame(index)
            let y = row.minY - visible.minY
            let frame = NSRect(x: 0, y: y, width: width, height: row.height)
            if let fill = theme.rowFill(cell.kind) {
                fill.setFill()
                frame.fill()
            }
            if cell.kind == .placeholder { theme.drawPlaceholder(frame, clip: dirty) }
            if case .fold = cell.kind { continue }

            let ink: NSColor
            let marker: String
            switch cell.kind {
            case .added: (ink, marker) = (theme.ink(.added), "+")
            case .removed: (ink, marker) = (theme.ink(.deleted), "−")
            default: (ink, marker) = (.tertiaryLabelColor, "")
            }
            if unified {
                let base = cell.kind == .removed ? cell.line : cell.otherLine
                let working = cell.kind == .removed ? nil : cell.line
                drawNumber(base, right: numberWidth, y: y, height: text.rowHeight, ink: ink)
                drawNumber(working, right: numberWidth * 2, y: y, height: text.rowHeight, ink: ink)
            } else {
                drawNumber(cell.line, right: numberWidth, y: y, height: text.rowHeight, ink: ink)
            }
            if !marker.isEmpty {
                draw(marker, right: width, y: y, height: text.rowHeight, ink: ink)
            }
        }
    }

    private func drawNumber(_ line: Int?, right: CGFloat, y: CGFloat, height: CGFloat, ink: NSColor) {
        if let line { draw(String(line + 1), right: right, y: y, height: height, ink: ink) }
    }

    private func draw(_ value: String, right: CGFloat, y: CGFloat, height: CGFloat, ink: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: DesignType.appKitNumbers, .foregroundColor: ink]
        let string = value as NSString
        let size = string.size(withAttributes: attrs)
        string.draw(at: NSPoint(x: right - size.width - DesignMetrics.tight, y: y + (height - size.height) / 2),
                    withAttributes: attrs)
    }
}

@MainActor
private final class CompareRulerView: NSView {
    private var changes: [Range<Int>] = []
    private var rowCount = 0
    private var rowHeight: CGFloat = 0
    private var ink: NSColor = .secondaryLabelColor
    private var markers = NSBezierPath()
    private var drawnSize = NSSize.zero
    var onJump: ((CGFloat) -> Void)?
    var viewport: ClosedRange<CGFloat> = 0 ... 1 {
        didSet { if oldValue != viewport { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    func update(_ display: CompareDisplay, rowHeight: CGFloat, theme: GridTheme) {
        changes = display.changes
        rowCount = display.rowCount
        self.rowHeight = rowHeight
        ink = theme.ink(.modified)
        drawnSize = .zero
        setAccessibilityLabel("更改概览")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: DesignMetrics.paneSeparator, height: bounds.height).fill()
        if drawnSize != bounds.size { rebuildMarkers() }
        ink.setFill()
        markers.fill()

        guard viewport.upperBound - viewport.lowerBound < 1 else { return }
        let height = bounds.height
        let range = viewport.lowerBound * height ... viewport.upperBound * height
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        NSRect(x: DesignMetrics.paneSeparator, y: range.lowerBound, width: bounds.width - DesignMetrics.paneSeparator,
               height: range.upperBound - range.lowerBound).fill()
    }

    private func rebuildMarkers() {
        drawnSize = bounds.size
        markers = NSBezierPath()
        guard rowCount > 0, bounds.height > 0, bounds.width > 0 else { return }
        let scale = min(rowHeight, bounds.height / CGFloat(rowCount))
        var previous: ClosedRange<CGFloat>?
        for change in changes {
            let start = floor(CGFloat(change.lowerBound) * scale)
            let end = min(bounds.height, max(start + DesignMetrics.rulerMinimumMark, ceil(CGFloat(change.upperBound) * scale)))
            if let old = previous, old.upperBound >= start {
                previous = old.lowerBound ... max(old.upperBound, end)
            } else {
                if let old = previous { appendMarker(old) }
                previous = start ... end
            }
        }
        if let previous { appendMarker(previous) }
    }

    private func appendMarker(_ range: ClosedRange<CGFloat>) {
        let inset = DesignMetrics.groupSpacing
        let rect = NSRect(x: inset, y: range.lowerBound, width: max(0, bounds.width - 2 * inset),
                          height: range.upperBound - range.lowerBound)
        markers.appendRoundedRect(rect, xRadius: inset, yRadius: inset)
    }

    override func mouseDown(with event: NSEvent) {
        guard bounds.height > 0 else { return }
        let position = convert(event.locationInWindow, from: nil).y
        onJump?(min(1, max(0, position / bounds.height)))
    }
}
