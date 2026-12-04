import AppKit
import SwiftUI
import SvnDockFeatures

struct BlameTable: NSViewRepresentable {
    let rows: [BlameRow]
    let contentID: UUID
    let options: ComparisonOptions
    let follow: (BlameRow) -> Void
    @Environment(\.svndockTheme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> BlameScrollView { context.coordinator.makeScrollView() }

    func updateNSView(_ scroll: BlameScrollView, context: Context) {
        context.coordinator.update(rows, id: contentID, options: options, theme: theme, follow: follow)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var theme = DesignTheme.native
        private var rows: [BlameRow] = []
        private var id: UUID?
        private var options = ComparisonOptions()
        private var follow: ((BlameRow) -> Void)?
        private weak var scroll: BlameScrollView?
        private var measurement: Task<Void, Never>?

        func makeScrollView() -> BlameScrollView {
            let table = NSTableView()
            table.style = .plain
            table.rowHeight = DesignMetrics.fileRowHeight
            table.intercellSpacing = .zero
            table.allowsColumnReordering = false
            table.allowsColumnResizing = false
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.setAccessibilityLabel("逐行历史")
            table.setAccessibilityIdentifier("blame-lines")
            for (identifier, title, width) in [
                ("line", "行", DesignMetrics.blameLineNumberWidth), ("revision", "修订", DesignMetrics.blameRevisionWidth),
                ("author", "作者", DesignMetrics.blameAuthorWidth), ("date", "时间", DesignMetrics.blameDateWidth),
                ("code", "文件内容", DesignMetrics.minimumDirectoryWidth)
            ] {
                let column = NSTableColumn(identifier: .init(identifier))
                column.title = title
                column.minWidth = width
                column.maxWidth = PreparedGridText.unlimitedSize.width
                column.width = width
                column.resizingMask = []
                table.addTableColumn(column)
            }
            table.dataSource = self
            table.delegate = self
            let scroll = BlameScrollView()
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.setAccessibilityIdentifier("blame-scroll")
            self.scroll = scroll
            return scroll
        }

        func update(_ rows: [BlameRow], id: UUID, options: ComparisonOptions, theme: DesignTheme,
                    follow: @escaping (BlameRow) -> Void) {
            self.follow = follow
            guard self.id != id || self.options != options || self.theme != theme, let scroll else { return }
            self.id = id
            self.theme = theme
            self.options = options
            self.rows = rows
            if let table = scroll.documentView as? NSTableView {
                table.rowHeight = max(DesignMetrics.fileRowHeight, DesignType.codeHeight(options.fontSize) + DesignMetrics.tight)
                table.applyDesignTheme(theme)
                table.reloadData()
            }
            measurement?.cancel()
            if rows.count <= DesignMetrics.synchronousGridRows {
                scroll.measuredCodeWidth = Self.measure(rows, options: options)
            } else {
                measurement = Task { [weak scroll] in
                    let width = await Self.measureOffMain(rows, options: options)
                    if !Task.isCancelled { scroll?.measuredCodeWidth = width }
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView = ThemedRowView()
            rowView.theme = theme
            return rowView
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let identifier = tableColumn?.identifier else { return nil }
            let line = rows[row]
            if identifier.rawValue == "code" {
                let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? BlameCodeView ?? BlameCodeView()
                cell.identifier = identifier
                cell.show(line, options: options)
                return cell
            }
            let label = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField ?? NSTextField(labelWithString: "")
            label.identifier = identifier
            label.lineBreakMode = .byTruncatingTail
            label.font = identifier.rawValue == "line" || identifier.rawValue == "revision"
                ? DesignType.appKitNumbers : DesignType.appKitSecondary
            label.alignment = identifier.rawValue == "line" ? .right : .left
            label.textColor = identifier.rawValue == "revision" && line.revision != nil ? .linkColor : .secondaryLabelColor
            label.drawsBackground = identifier.rawValue == "revision" && line.revision != nil
            if label.drawsBackground { label.backgroundColor = NSColor(theme.blameFill(recency: line.recency)) }
            let text = switch identifier.rawValue {
            case "line": DesignFormat.count(line.number)
            case "revision": line.revision.map(DesignFormat.revision) ?? "—"
            case "author": line.author ?? "未知作者"
            default: line.date.map(DesignFormat.historyDate) ?? "未知时间"
            }
            label.stringValue = text
            label.toolTip = identifier.rawValue == "revision" && line.revision != nil ? "跳到 " + text : text
            return label
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table = notification.object as? NSTableView, rows.indices.contains(table.selectedRow) else { return }
            follow?(rows[table.selectedRow])
        }

        @concurrent private static func measureOffMain(_ rows: [BlameRow], options: ComparisonOptions) async -> CGFloat {
            measure(rows, options: options)
        }

        nonisolated private static func measure(_ rows: [BlameRow], options: ComparisonOptions) -> CGFloat {
            let metrics = BlameCodeMetrics(options)
            var width: CGFloat = 0
            for row in rows {
                let length = row.code.utf8.count
                if length * max(options.fontSize * 2, Int(metrics.tabInterval.rounded(.up))) < Int(width) { continue }
                width = max(width, metrics.width(of: row.code))
            }
            return ceil(width) + DesignMetrics.codeRightPadding
        }
    }
}

@MainActor
final class BlameScrollView: NSScrollView {
    var measuredCodeWidth: CGFloat = 0 {
        didSet { if measuredCodeWidth != oldValue { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        guard let table = documentView as? NSTableView, let code = table.tableColumns.last else { return }
        let fixed = table.tableColumns.dropLast().reduce(CGFloat.zero) { $0 + $1.width }
        let width = max(code.minWidth, measuredCodeWidth, contentSize.width - fixed)
        if code.width != width { code.width = width }
        if table.frame.width != fixed + width { table.setFrameSize(.init(width: fixed + width, height: table.frame.height)) }
    }
}

@MainActor
final class BlameCodeView: NSTextView {
    private let codeStorage: NSTextStorage

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: PreparedGridText.unlimitedSize)
        layout.usesFontLeading = false
        layout.backgroundLayoutEnabled = false
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        codeStorage = storage
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        isEditable = false
        isSelectable = true
        isRichText = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .init(width: DesignMetrics.tight, height: DesignMetrics.tight / 2)
        textContainer?.containerSize = PreparedGridText.unlimitedSize
        textContainer?.widthTracksTextView = false
        textContainer?.heightTracksTextView = false
        textContainer?.lineFragmentPadding = 0
        setAccessibilityLabel("文件内容")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: BlameRow, options: ComparisonOptions) {
        let metrics = BlameCodeMetrics(options)
        codeStorage.setAttributedString(.init(string: row.code, attributes: metrics.attributes))
        setAccessibilityIdentifier("blame-code-\(row.number)")
        setAccessibilityLabel("第 \(row.number) 行文件内容")
    }

    override func copy(_ sender: Any?) { copySelection(to: WorkspaceCopy.copyToPasteboard) }

    func copySelection(to write: (String) -> Void) {
        let source = codeStorage.mutableString
        let selections = selectedRanges.compactMap { value -> String? in
            let range = value.rangeValue
            guard range.length > 0, NSMaxRange(range) <= source.length else { return nil }
            return source.substring(with: range)
        }
        if !selections.isEmpty { write(selections.joined(separator: "\n")) }
    }
}

private struct BlameCodeMetrics {
    let attributes: [NSAttributedString.Key: Any]
    let tabInterval: CGFloat

    init(_ options: ComparisonOptions) {
        let font = DesignType.appKitCode(options.fontSize, family: options.codeFont)
        tabInterval = ("0" as NSString).size(withAttributes: [.font: font]).width * CGFloat(options.tabWidth)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        paragraph.defaultTabInterval = tabInterval
        paragraph.tabStops = []
        attributes = [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor, .ligature: 0]
    }

    func width(of code: String) -> CGFloat {
        var advance: CGFloat = 0
        for (index, segment) in code.split(separator: "\t", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { advance = (floor(advance / tabInterval) + 1) * tabInterval }
            advance += (String(segment) as NSString).size(withAttributes: attributes).width
        }
        return advance
    }
}
