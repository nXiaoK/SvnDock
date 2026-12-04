import AppKit
import SwiftUI
import SvnDockFeatures

struct AlignedTextGrid: NSViewRepresentable {
    let display: CompareDisplay
    let model: CompareModel
    let options: ComparisonOptions
    let loading: Bool
    var context: CompareContext = .changes
    var revertHunk: ((Int) -> Void)?
    @Binding var splitRatio: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.svndockTheme) private var design
    @UsesIncreasedContrast private var increasedContrast

    init(display: CompareDisplay, model: CompareModel, options: ComparisonOptions, loading: Bool,
         context: CompareContext = .changes, revertHunk: ((Int) -> Void)? = nil,
         splitRatio: Binding<CGFloat> = .constant(0.5)) {
        self.display = display
        self.model = model
        self.options = options
        self.loading = loading
        self.context = context
        self.revertHunk = revertHunk
        _splitRatio = splitRatio
    }

    func makeNSView(context: Context) -> AlignedTextGridView { AlignedTextGridView() }

    func updateNSView(_ grid: AlignedTextGridView, context: Context) {
        grid.setHunkAction(revertHunk)
        grid.onSplitRatioChange = { ratio in
            if abs(splitRatio - ratio) > 0.0001 {
                splitRatio = ratio
            }
        }
        grid.setSplitRatio(splitRatio)
        if loading {
            grid.beginLoad()
            return
        }
        grid.present(display, from: model, options: options,
                     theme: GridTheme(dark: scheme == .dark, increased: increasedContrast, design: design),
                     context: self.context)
    }
}

@MainActor
final class AlignedTextGridView: NSView {
    private(set) var panes: [TextGridPane] = []
    private let ruler = CompareRulerView()
    private let splitHandle = SplitDividerHandle()
    private(set) var splitRatio: CGFloat = 0.5
    var onSplitRatioChange: ((CGFloat) -> Void)?
    private var display: CompareDisplay?
    private var mergeDisplay: MergeDisplay?
    private(set) var mergeControls: MergeGridControls?
    private var pendingID: UUID?
    private var pendingStyle: Style?
    private var installedStyle: Style?
    private var preparation: Task<Void, Never>?
    private var pendingScroll: CompareModel.ScrollRequest?
    private var pendingMergeScroll: MergeModel.ScrollRequest?
    private var scrollRequest: UUID?
    private var isSynchronizing = false
    private var bodyWidth: CGFloat = 0
    private var hunkAction: ((Int) -> Void)?
    private var hunkTracking: NSTrackingArea?
    private var pointer: NSPoint?
    private var hoveredHunk: Int?
    private(set) var hunkRevertButton: NSButton?
    var onExpand: ((Int, Int?) -> Void)?
    var onRowClick: ((Int) -> Void)?
    var onRowEdit: ((Int) -> Void)?
    var canCollapse: ((Int) -> Bool)?
    var onCollapse: ((Int) -> Void)?
    var onScroll: ((CompareDisplay.Anchor?, Int) -> Void)?
    var onPresented: ((UUID) -> Void)?
    /// Main-thread time of the most recent layout installation.
    private(set) var lastInstallDuration: Duration?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        ruler.clipsToBounds = true
        ruler.onJump = { [weak self] fraction in self?.jump(to: fraction) }
        addSubview(ruler)
        splitHandle.isHidden = true
        splitHandle.onDrag = { [weak self] x in self?.dragSplit(to: x) }
        splitHandle.onReset = { [weak self] in self?.resetSplitRatio() }
        addSubview(splitHandle)
    }

    static func clampedSplitRatio(_ ratio: CGFloat, availableWidth: CGFloat) -> CGFloat {
        guard availableWidth > 0 else { return 0.5 }
        let minPane = min(140, availableWidth * 0.45)
        let minRatio = max(0.15, minPane / availableWidth)
        let maxRatio = 1 - minRatio
        return min(max(ratio, minRatio), maxRatio)
    }

    func setSplitRatio(_ ratio: CGFloat) {
        let clamped = min(max(ratio, 0.15), 0.85)
        guard abs(splitRatio - clamped) > 0.0001 else { return }
        splitRatio = clamped
        needsLayout = true
        needsDisplay = true
    }

    private func dragSplit(to x: CGFloat) {
        guard panes.count == 2, mergeDisplay == nil else { return }
        let separator = DesignMetrics.paneSeparator
        let available = max(0, bounds.width - DesignMetrics.compareRulerWidth - separator)
        guard available > 0 else { return }
        let next = Self.clampedSplitRatio((x - separator / 2) / available, availableWidth: available)
        guard abs(splitRatio - next) > 0.0001 else { return }
        splitRatio = next
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
        onSplitRatioChange?(next)
    }

    private func resetSplitRatio() {
        guard panes.count == 2, mergeDisplay == nil else { return }
        guard abs(splitRatio - 0.5) > 0.0001 else { return }
        splitRatio = 0.5
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
        onSplitRatioChange?(0.5)
    }

    required init?(coder: NSCoder) { nil }

    func beginLoad() {
        preparation?.cancel()
        pendingID = nil
        updateHunkHover(at: nil)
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

    private struct Style: Equatable, Sendable {
        let fontSize: Int
        let font: ComparisonOptions.CodeFont
        let tabWidth: Int
        let wraps: Bool
        let invisibles: Bool
        let theme: GridTheme
        let context: CompareContext
    }

    func present(_ display: CompareDisplay, from model: CompareModel, options: ComparisonOptions, theme: GridTheme,
                 context: CompareContext = .changes) {
        let id = display.id
        onExpand = { [weak model] row, count in model?.expand(row, from: id, by: count) }
        onScroll = { [weak model] anchor, row in model?.rememberViewport(anchor, firstVisibleRow: row, from: id) }
        let anchor = model.viewport
        let style = Style(fontSize: options.fontSize, font: options.codeFont, tabWidth: options.tabWidth,
                          wraps: display.columns.first?.side == .unified && options.wrapsUnified,
                          invisibles: options.showsInvisibles, theme: theme, context: context)
        pendingScroll = model.scrollRequest
        present(.comparison(display, anchor), style: style)
    }

    func present(_ display: MergeDisplay, from model: MergeModel, fontSize: Int, theme: GridTheme,
                 font: ComparisonOptions.CodeFont = .system, tabWidth: Int = 4) {
        if mergeControls == nil { mergeControls = MergeGridControls() }
        mergeControls?.resolve = { [weak model] block, choice in model?.resolve(block, with: choice) }
        mergeControls?.currentBlock = model.currentBlock
        mergeControls?.model = model
        pendingMergeScroll = model.scrollRequest
        let style = Style(fontSize: fontSize, font: font, tabWidth: tabWidth, wraps: false, invisibles: false,
                          theme: theme, context: .changes)
        present(.merge(display), style: style)
    }

    private enum Content {
        case comparison(CompareDisplay, CompareDisplay.Anchor?)
        case merge(MergeDisplay)

        var id: UUID {
            switch self {
            case .comparison(let display, _): display.id
            case .merge(let display): display.id
            }
        }

        var columns: [CompareDisplay.Column] {
            switch self {
            case .comparison(let display, _): display.columns
            case .merge(let display): display.columns
            }
        }

        var isMerge: Bool {
            if case .merge = self { return true }
            return false
        }
    }

    private func present(_ content: Content, style: Style) {
        let installed = display?.id ?? mergeDisplay?.id
        if pendingID == content.id, pendingStyle == style {
            if installed == content.id {
                applyScrollRequest()
                if let mergeDisplay { mergeControls?.layout(mergeDisplay, in: self) }
            }
            return
        }
        pendingID = content.id
        pendingStyle = style
        preparation?.cancel()
        if case .merge(let next) = content, let previous = mergeDisplay,
           installedStyle == style, let updates = next.rowUpdates(since: previous) {
            if Self.isSmallMergeUpdate(next, updates: updates) {
                let started = ContinuousClock.now
                let fragments = Self.makeMergeFragments(next, updates: updates, style: style)
                installMergeRows(next, since: previous, updates: updates, fragments: fragments, theme: style.theme,
                                 started: started)
                preparation = nil
            } else {
                preparation = Task { [weak self] in
                    let fragments = await Self.prepareMergeRows(next, updates: updates, style: style)
                    guard let self, !Task.isCancelled, pendingID == next.id, pendingStyle == style else { return }
                    installMergeRows(next, since: previous, updates: updates, fragments: fragments, theme: style.theme)
                }
            }
            return
        }
        let columns = content.columns
        if !content.isMerge, (columns.first?.cells.count ?? 0) <= DesignMetrics.synchronousGridRows {
            let prepared = columns.map { PreparedGridText($0, size: style.fontSize, wraps: style.wraps,
                                                                   invisibles: style.invisibles, theme: style.theme,
                                                                   font: style.font, tabWidth: style.tabWidth) }
            install(content, prepared: prepared)
            preparation = nil
        } else {
            preparation = Task { [weak self] in
                let columns = await withTaskGroup(of: (Int, PreparedGridText).self) { group in
                    for (index, column) in columns.enumerated() {
                        group.addTask {
                            let prepared = await PreparedGridText.prepare(column, size: style.fontSize, wraps: style.wraps,
                                                                          invisibles: style.invisibles, theme: style.theme,
                                                                          font: style.font, tabWidth: style.tabWidth)
                            return (index, prepared)
                        }
                    }
                    var columns: [(Int, PreparedGridText)] = []
                    for await column in group { columns.append(column) }
                    return columns.sorted { $0.0 < $1.0 }.map(\.1)
                }
                guard !Task.isCancelled else { return }
                self?.install(content, prepared: columns)
            }
        }
    }

    func waitForLayoutPreparation() async { await preparation?.value }

    private static func isSmallMergeUpdate(_ display: MergeDisplay, updates: [MergeDisplay.RowUpdate]) -> Bool {
        guard updates.reduce(0, { $0 + $1.after.count }) <= 12 else { return false }
        return display.columns.allSatisfy { column in
            updates.allSatisfy { update in
                column.cells[update.after].allSatisfy { ($0.text?.utf8.count ?? 0) <= 512 }
            }
        }
    }

    @concurrent private static func prepareMergeRows(_ display: MergeDisplay, updates: [MergeDisplay.RowUpdate],
                                                     style: Style) async -> [[PreparedGridText.Fragment]] {
        makeMergeFragments(display, updates: updates, style: style)
    }

    nonisolated private static func makeMergeFragments(_ display: MergeDisplay, updates: [MergeDisplay.RowUpdate],
                                                      style: Style) -> [[PreparedGridText.Fragment]] {
        display.columns.map { column in
            updates.map { update in
                PreparedGridText.fragment(column.rows(update.after), size: style.fontSize, theme: style.theme,
                                          font: style.font, tabWidth: style.tabWidth,
                                          hasFollowingRows: update.after.upperBound < column.cells.count)
            }
        }
    }

    private func installMergeRows(_ next: MergeDisplay, since previous: MergeDisplay, updates: [MergeDisplay.RowUpdate],
                                  fragments: [[PreparedGridText.Fragment]], theme: GridTheme,
                                  started: ContinuousClock.Instant = .now) {
        defer { lastInstallDuration = started.duration(to: .now) }
        guard let first = panes.first else { return }
        let origin = first.scrollView.documentVisibleRect.origin
        let oldRow = firstVisibleRow
        let rowFrame = first.textView.rowFrame(oldRow)
        let fraction = Double((origin.y - rowFrame.minY) / rowFrame.height)
        isSynchronizing = true
        mergeDisplay = next
        bindMergeHandlers(next)
        for (index, pane) in panes.enumerated() {
            pane.textView.updateMergeRows(updates, text: fragments[index], column: next.columns[index])
            pane.gutter.install(next.columns[index], text: pane.textView, theme: theme)
        }
        let width = panes.map { $0.textView.neededWidth }.max() ?? 0
        if width != bodyWidth || previous.rowCount != next.rowCount {
            bodyWidth = width
            for pane in panes { pane.place(sharedWidth: width) }
        }
        ruler.update(rows: next.rowCount, changes: next.changes, rowHeight: first.textView.rowHeight, theme: theme)
        if let oldBlock = previous.blocks(in: oldRow..<(oldRow + 1)).first {
            let rows = next.blocks[oldBlock.id].rows
            let line = previous.columns[0].cells[oldRow].line
            let matching = line.flatMap { number in next.columns[0].cells[rows].firstIndex { $0.line == number } }
            let row = matching ?? rows.lowerBound + min(rows.count - 1, oldRow - oldBlock.rows.lowerBound)
            move(to: row, fraction: fraction, x: origin.x)
        }
        applyScrollRequest()
        isSynchronizing = false
        updateDecorations()
        onPresented?(next.id)
    }

    private func bindMergeHandlers(_ display: MergeDisplay) {
        let model = mergeControls?.model
        onRowClick = { [weak model] in model?.select(row: $0, of: display.id) }
        onRowEdit = { [weak model] row in
            if let block = display.blocks(in: row..<(row + 1)).first { model?.editBlock(block.id) }
        }
        onExpand = { [weak model] row, _ in model?.expand(row: row, of: display.id) }
        canCollapse = { [weak model] row in model?.canCollapse(row: row, of: display.id) == true }
        onCollapse = { [weak model] row in model?.collapse(row: row, of: display.id) }
    }

    private func install(_ content: Content, prepared: [PreparedGridText]) {
        let started = ContinuousClock.now
        defer { lastInstallDuration = started.duration(to: .now) }
        installedStyle = pendingStyle
        let origin = panes.first?.scrollView.contentView.bounds.origin ?? .zero
        let oldMerge = mergeDisplay
        let oldRow = firstVisibleRow
        let sameContent = (display?.id ?? mergeDisplay?.id) == content.id
        let selected = sameContent ? panes.map { $0.textView.selectedRanges } : []
        isSynchronizing = true
        let changes: [Range<Int>]
        let anchor: CompareDisplay.Anchor?
        switch content {
        case .comparison(let display, let viewport):
            self.display = display
            mergeDisplay = nil
            changes = display.changes
            anchor = viewport
        case .merge(let display):
            self.display = nil
            mergeDisplay = display
            changes = display.changes
            anchor = nil
            // Rows are numbered by the layout on screen, so the handlers change with it.
            bindMergeHandlers(display)
        }
        let reusesPanes = panes.count == prepared.count && zip(panes, prepared).allSatisfy { pane, column in
            pane.side == column.column.side
        }
        if reusesPanes {
            for (pane, column) in zip(panes, prepared) {
                pane.updateDocument(with: column)
            }
        } else {
            replacePanes(with: prepared)
        }
        let context = pendingStyle?.context ?? .changes
        for pane in panes { pane.textView.setAccessibilityLabel(context.label(pane.side)) }
        for (pane, ranges) in zip(panes, selected) {
            pane.textView.selectedRanges = ranges
        }
        bodyWidth = prepared.map(\.neededWidth).max() ?? 0
        if let first = prepared.first {
            ruler.update(rows: first.column.cells.count, changes: changes, rowHeight: first.rowHeight, theme: first.theme)
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let anchor, let display {
            move(to: display.row(for: anchor), fraction: anchor.fraction, x: origin.x)
        } else if let mergeDisplay, let oldMerge, mergeDisplay.session == oldMerge.session,
                  let oldBlock = oldMerge.blocks(in: oldRow..<(oldRow + 1)).first,
                  mergeDisplay.blocks.indices.contains(oldBlock.id) {
            let range = mergeDisplay.blocks[oldBlock.id].rows
            let offset = min(range.count - 1, oldRow - oldBlock.rows.lowerBound)
            move(to: range.lowerBound + offset, fraction: 0, x: origin.x)
        } else if reusesPanes {
            for pane in panes { scroll(pane, to: .zero) }
        }
        applyScrollRequest()
        isSynchronizing = false
        updateDecorations()
        rememberViewport()
        onPresented?(content.id)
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
            pane.textView.onRowClick = { [weak self] row in self?.onRowClick?(row) }
            if mergeDisplay != nil {
                pane.textView.onRowEdit = { [weak self] row in self?.onRowEdit?(row) }
                pane.textView.canCollapse = { [weak self] row in self?.canCollapse?(row) == true }
                pane.textView.onCollapse = { [weak self] row in self?.onCollapse?(row) }
            }
            let clip = pane.scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
            addSubview(pane)
            return pane
        }
        addSubview(splitHandle, positioned: .above, relativeTo: nil)
    }

    private func applyScrollRequest() {
        if let mergeDisplay {
            guard let request = pendingMergeScroll, request.id != scrollRequest,
                  mergeDisplay.blocks.indices.contains(request.block), let pane = panes.first else { return }
            scrollRequest = request.id
            let block = mergeDisplay.blocks[request.block]
            let row = block.rows.lowerBound
            let visible = pane.scrollView.documentVisibleRect
            let target = pane.textView.rowFrame(row)
            let end = block.editorRows.map { pane.textView.rowFrame($0.upperBound - 1).maxY } ?? target.maxY
            if visible.minY > target.minY || visible.maxY < end {
                move(to: max(0, row - 3), fraction: 0, x: visible.minX)
            }
            return
        }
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
        let separator = mergeDisplay == nil ? DesignMetrics.paneSeparator : DesignMetrics.mergeGutterWidth
        let width = max(0, bounds.width - rulerWidth - CGFloat(panes.count - 1) * separator)
        let scale = window?.backingScaleFactor ?? 1
        if panes.count == 2, mergeDisplay == nil {
            let ratio = Self.clampedSplitRatio(splitRatio, availableWidth: width)
            let leftWidth: CGFloat
            let rightWidth: CGFloat
            if abs(ratio - 0.5) < 0.0001 {
                let half = floor(width * scale / 2) / scale
                leftWidth = half
                rightWidth = half
            } else {
                leftWidth = floor(width * ratio * scale) / scale
                rightWidth = max(0, width - leftWidth)
            }
            panes[0].frame = NSRect(x: 0, y: 0, width: leftWidth, height: bounds.height)
            panes[1].frame = NSRect(x: leftWidth + separator, y: 0, width: rightWidth, height: bounds.height)
            for pane in panes {
                pane.place(sharedWidth: bodyWidth)
                scroll(pane, to: origin)
            }
            splitHandle.isHidden = false
            splitHandle.frame = NSRect(x: max(0, leftWidth - 2), y: 0, width: 7, height: bounds.height)
        } else {
            splitHandle.isHidden = true
            let paneWidth = floor(width * scale / CGFloat(panes.count)) / scale
            for (index, pane) in panes.enumerated() {
                let x = CGFloat(index) * (paneWidth + separator)
                pane.frame = NSRect(x: x, y: 0, width: paneWidth, height: bounds.height)
                pane.place(sharedWidth: bodyWidth)
                scroll(pane, to: origin)
            }
        }
        let rulerX = panes.last?.frame.maxX ?? bounds.width - rulerWidth
        ruler.frame = NSRect(x: rulerX, y: 0, width: bounds.width - rulerX, height: bounds.height)
        isSynchronizing = wasSynchronizing
        updateDecorations()
    }

    override func draw(_ dirtyRect: NSRect) {
        if mergeDisplay != nil {
            (installedStyle?.theme.chrome ?? .controlBackgroundColor).setFill()
            for (pane, next) in zip(panes, panes.dropFirst()) {
                NSRect(x: pane.frame.maxX, y: 0, width: next.frame.minX - pane.frame.maxX,
                       height: bounds.height).intersection(dirtyRect).fill()
            }
            NSColor.separatorColor.setFill()
            for (pane, next) in zip(panes, panes.dropFirst()) {
                for x in [pane.frame.maxX, next.frame.minX - DesignMetrics.paneSeparator] {
                    NSRect(x: x, y: 0, width: DesignMetrics.paneSeparator, height: bounds.height)
                        .intersection(dirtyRect).fill()
                }
            }
            return
        }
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
        if let mergeDisplay {
            for pane in panes { pane.textView.hatchOrigin = pane.gutter.width - pane.scrollView.documentVisibleRect.minX }
            mergeControls?.layout(mergeDisplay, in: self)
        }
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
private final class SplitDividerHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onReset: (() -> Void)?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onReset?()
            return
        }
        guard let superview else { return }
        NSCursor.resizeLeftRight.push()
        defer { NSCursor.pop() }
        var current: NSEvent? = event
        while let active = current {
            if active.type == .leftMouseUp { break }
            let point = superview.convert(active.locationInWindow, from: nil)
            onDrag?(point.x)
            current = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp])
        }
    }
}

@MainActor
final class TextGridPane: NSView {
    let side: CompareDisplay.Side
    let scrollView = NSScrollView()
    let textView: GridTextView
    let gutter: GridGutterView

    init(_ content: PreparedGridText) {
        side = content.column.side
        textView = GridTextView(content)
        gutter = GridGutterView(unified: side == .unified)
        gutter.install(content.column, text: textView, theme: content.theme)
        super.init(frame: .zero)
        clipsToBounds = true
        scrollView.borderType = .noBorder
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

    func updateDocument(with content: PreparedGridText) {
        textView.installText(content)
        gutter.install(content.column, text: textView, theme: content.theme)
    }

    func place(sharedWidth: CGFloat) {
        let gutterWidth = gutter.width
        let width = max(0, bounds.width - gutterWidth)
        gutter.frame = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        scrollView.frame = NSRect(x: gutterWidth, y: 0, width: width, height: bounds.height)
        let autohides = scrollView.scrollerStyle == .overlay
        if scrollView.autohidesScrollers != autohides { scrollView.autohidesScrollers = autohides }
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
        theme.chrome.setFill()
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
            if cell.kind.isPlaceholder { theme.drawPlaceholder(frame, clip: dirty) }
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
final class CompareRulerView: NSView {
    private var changes: [Range<Int>] = []
    private var rowCount = 0
    private var rowHeight: CGFloat = 0
    private var ink: NSColor = .secondaryLabelColor
    private var theme = GridTheme(dark: false, increased: false)
    private var markers = NSBezierPath()
    private var drawnSize = NSSize.zero
    var onJump: ((CGFloat) -> Void)?
    var viewport: ClosedRange<CGFloat> = 0 ... 1 {
        didSet { if oldValue != viewport { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !changes.isEmpty }

    func update(rows: Int, changes: [Range<Int>], rowHeight: CGFloat, theme: GridTheme) {
        self.changes = changes
        rowCount = rows
        self.rowHeight = rowHeight
        ink = theme.ink(.modified)
        self.theme = theme
        drawnSize = .zero
        setAccessibilityElement(!changes.isEmpty)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("更改概览")
        setAccessibilityHelp("使用方向键跳到相邻更改")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.chrome.setFill()
        dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: DesignMetrics.paneSeparator, height: bounds.height).fill()
        if drawnSize != bounds.size { rebuildMarkers() }
        ink.setFill()
        markers.fill()

        guard viewport.upperBound - viewport.lowerBound < 1 else { return }
        let height = bounds.height
        let range = viewport.lowerBound * height ... viewport.upperBound * height
        theme.accent.withAlphaComponent(0.16).setFill()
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

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 126: _ = accessibilityPerformDecrement()
        case 124, 125: _ = accessibilityPerformIncrement()
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool { jumpToChange(forward: true) }

    override func accessibilityPerformDecrement() -> Bool { jumpToChange(forward: false) }

    private func jumpToChange(forward: Bool) -> Bool {
        guard rowCount > 0 else { return false }
        let center = (viewport.lowerBound + viewport.upperBound) / 2
        let row = Int((center * CGFloat(rowCount)).rounded())
        let change = forward ? changes.first { $0.lowerBound > row } : changes.last { $0.lowerBound < row }
        guard let change else { return false }
        onJump?(CGFloat(change.lowerBound) / CGFloat(rowCount))
        return true
    }
}
