import AppKit
import CompareKit
import SwiftUI
import SvnDockFeatures

struct RevisionPathsOutline: NSViewRepresentable {
    let copy: WorkingCopyModel
    var detailOverride: RevisionDetailModel?
    let files: RevisionFiles
    let selected: ChangePath?
    let collapsed: Set<RevisionFileNode.ID>
    let statistics: [ChangePath: LineDiff.Statistics]
    let style: ChangeViewStyle
    var onOpenFile: (RevisionFileChange) -> Void = { _ in }
    @Environment(\.svndockTheme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator(copy: copy, detailOverride: detailOverride, onOpenFile: onOpenFile) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeView() }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.detailOverride = detailOverride
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.apply(theme)
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private final class Item: NSObject {
            let node: RevisionFileNode
            let children: [Item]
            weak var parent: Item?

            init(_ node: RevisionFileNode) {
                self.node = node
                children = node.children.map(Self.init)
                super.init()
                for child in children { child.parent = self }
            }
        }

        private let copy: WorkingCopyModel
        var detailOverride: RevisionDetailModel?
        var onOpenFile: (RevisionFileChange) -> Void
        private var model: RevisionDetailModel { detailOverride ?? copy.history.detail }
        private weak var table: RevisionPathsTable?
        private var theme = DesignTheme.native
        private var roots: [Item] = []
        private var paths: [ChangePath: Item] = [:]
        private var filesID: UUID?
        private var selected: ChangePath?
        private var stats: [ChangePath: LineDiff.Statistics] = [:]
        private var updating = false

        init(copy: WorkingCopyModel, detailOverride: RevisionDetailModel?,
             onOpenFile: @escaping (RevisionFileChange) -> Void) {
            self.copy = copy
            self.detailOverride = detailOverride
            self.onOpenFile = onOpenFile
        }

        func makeView() -> NSScrollView {
            let outline = RevisionPathsTable()
            outline.style = .plain
            outline.headerView = nil
            outline.intercellSpacing = .zero
            outline.rowHeight = DesignMetrics.fileRowHeight
            outline.backgroundColor = .textBackgroundColor
            outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            outline.autoresizesOutlineColumn = false
            outline.setAccessibilityLabel("更改的文件")
            outline.setAccessibilityIdentifier("revision-paths")
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("revision-path"))
            column.resizingMask = .autoresizingMask
            outline.addTableColumn(column)
            outline.outlineTableColumn = column
            outline.dataSource = self
            outline.delegate = self
            outline.target = self
            outline.doubleAction = #selector(didDoubleClick)
            outline.rowMenu = { [weak self] row in self?.makeMenu(for: row) }
            table = outline

            let scroll = NSScrollView()
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.automaticallyAdjustsContentInsets = false
            scroll.backgroundColor = .textBackgroundColor
            scroll.documentView = outline
            return scroll
        }

        func apply(_ theme: DesignTheme) {
            let changed = self.theme != theme
            self.theme = theme
            guard let table else { return }
            if table.rowHeight != theme.fileRowHeight {
                table.rowHeight = theme.fileRowHeight
            }
            table.applyDesignTheme(theme)
            if changed {
                let range = table.rows(in: table.visibleRect)
                if range.length > 0 {
                    for row in range.location..<(range.location + range.length) {
                        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RevisionFileCell)?.applyTheme(theme)
                    }
                }
            }
        }

        func update(_ view: RevisionPathsOutline) {
            guard let table else { return }
            updating = true
            defer { updating = false }
            let statsChanged = stats != view.statistics
            stats = view.statistics
            if filesID != view.files.id {
                filesID = view.files.id
                roots = view.files.roots.map(Item.init)
                paths.removeAll(keepingCapacity: true)
                table.indentationPerLevel = view.style == .tree ? DesignMetrics.medium : 0
                table.reloadData()
                func configure(_ item: Item) {
                    if let path = item.node.change?.id { paths[path] = item }
                    if !item.children.isEmpty, !view.collapsed.contains(item.node.id) { table.expandItem(item) }
                    for child in item.children { configure(child) }
                }
                for root in roots { configure(root) }
            }
            let selectionChanged = selected != view.selected
            selected = view.selected
            let item = view.selected.flatMap { paths[$0] }
            if selectionChanged, let item, table.row(forItem: item) < 0 {
                var ancestors: [Item] = []
                var parent = item.parent
                while let group = parent { ancestors.append(group); parent = group.parent }
                for ancestor in ancestors.reversed() { table.expandItem(ancestor) }
            }
            let row = item.map { table.row(forItem: $0) } ?? -1
            let selection = row < 0 ? IndexSet() : IndexSet(integer: row)
            if table.selectedRowIndexes != selection {
                table.selectRowIndexes(selection, byExtendingSelection: false)
            }
            if selectionChanged, row >= 0 { table.scrollRowToVisible(row) }

            if statsChanged {
                let range = table.rows(in: table.visibleRect)
                guard range.length > 0 else { return }
                for row in range.location..<(range.location + range.length) {
                    guard let item = table.item(atRow: row) as? Item,
                          let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RevisionFileCell else { continue }
                    configure(cell, for: item, selected: table.isRowSelected(row))
                }
            }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            items(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            items(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !items(of: item).isEmpty
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? Item)?.node.change != nil
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let row = RevisionFileRowView()
            row.theme = theme
            return row
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            let reuse = NSUserInterfaceItemIdentifier("revision-file")
            let cell = outlineView.makeView(withIdentifier: reuse, owner: self) as? RevisionFileCell ?? RevisionFileCell(frame: .zero)
            cell.identifier = reuse
            let row = outlineView.row(forItem: item)
            configure(cell, for: item, selected: row >= 0 && outlineView.isRowSelected(row))
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table, table.selectedRow >= 0,
                  let item = table.item(atRow: table.selectedRow) as? Item else { return }
            model.selectFile(item.node.change?.id)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) { remember(notification, expanded: false) }
        func outlineViewItemDidExpand(_ notification: Notification) { remember(notification, expanded: true) }

        private func remember(_ notification: Notification, expanded: Bool) {
            guard !updating, let item = notification.userInfo?["NSObject"] as? Item else { return }
            model.setFileGroup(item.node.id, expanded: expanded)
        }

        private func items(of item: Any?) -> [Item] { (item as? Item)?.children ?? roots }

        private func configure(_ cell: RevisionFileCell, for item: Item, selected: Bool) {
            cell.render(item.node, statistics: item.node.change.flatMap { stats[$0.id] }, selected: selected, theme: theme)
        }

        @objc private func didDoubleClick() {
            guard let table else { return }
            let row = table.clickedRow
            guard row >= 0, let item = table.item(atRow: row) as? Item,
                  let file = item.node.change else { return }
            onOpenFile(file)
        }

        @objc private func openInNewWindow(_ sender: NSMenuItem) {
            guard let file = sender.representedObject as? RevisionFileChange else { return }
            onOpenFile(file)
        }

        private func makeMenu(for row: Int) -> NSMenu? {
            guard let table, row >= 0, let item = table.item(atRow: row) as? Item,
                  let file = item.node.change else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let openItem = NSMenuItem(title: "在新窗口中查看差异", action: #selector(openInNewWindow(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = file
            menu.addItem(openItem)
            guard !file.isDirectory, model.entry?.revision != nil else { return menu }
            menu.addItem(.separator())
            for before in [true, false] {
                let title = before ? HistoryWriteCopy.restoreBefore : HistoryWriteCopy.restoreAfter
                let item = NSMenuItem(title: title, action: #selector(requestRestore(_:)), keyEquivalent: "")
                item.target = self
                item.isEnabled = copy.canRestoreHistoryFile(file, before: before)
                item.representedObject = RestoreSelection(file: file, before: before)
                menu.addItem(item)
            }
            return menu
        }

        private struct RestoreSelection {
            let file: RevisionFileChange
            let before: Bool
        }

        @objc private func requestRestore(_ item: NSMenuItem) {
            if let selection = item.representedObject as? RestoreSelection {
                copy.requestHistoryRestore(selection.file, before: selection.before)
            }
        }
    }
}

final class RevisionPathsTable: NSOutlineView {
    var rowMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return rowMenu?(row)
    }
}

private final class RevisionFileRowView: ThemedRowView {
    override var isEmphasized: Bool {
        get { true }
        set { super.isEmphasized = true }
    }

    override var isSelected: Bool {
        didSet { if numberOfColumns > 0 { (view(atColumn: 0) as? RevisionFileCell)?.select(isSelected, theme: theme) } }
    }
}

final class RevisionFileCell: NSTableCellView {
    let nameField = NSTextField(labelWithString: "")
    private let directoryField = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let decorations = NSHostingView(rootView: RevisionFileDecorations())
    private var theme = DesignTheme.native
    private var isRowSelected = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        nameField.font = DesignType.appKitBody
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        directoryField.font = DesignType.appKitSecondary
        directoryField.lineBreakMode = .byTruncatingHead
        directoryField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        directoryField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        icon.setAccessibilityElement(false)
        decorations.sizingOptions = [.intrinsicContentSize]
        decorations.setContentHuggingPriority(.required, for: .horizontal)
        decorations.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [icon, nameField, directoryField, decorations])
        stack.spacing = DesignMetrics.small
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.detachesHiddenViews = false
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignMetrics.small),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignMetrics.normal),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: DesignMetrics.iconSize)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func render(_ node: RevisionFileNode, statistics: LineDiff.Statistics?, selected: Bool, theme: DesignTheme) {
        self.theme = theme
        isRowSelected = selected
        nameField.stringValue = node.name
        directoryField.stringValue = node.directory
        toolTip = node.change?.displayPath.value ?? node.name
        let isDirectory = node.change?.isDirectory ?? true
        icon.image = NSImage(systemSymbolName: isDirectory ? "folder" : "doc", accessibilityDescription: nil)
        let badge = node.change.map { $0.isMove ? StatusBadge.Kind.replaced : $0.status.badge }
        decorations.rootView = .init(badge: badge, statistics: statistics, selected: selected, theme: theme)
        updateSelectionAppearance()
    }

    func select(_ selected: Bool, theme: DesignTheme? = nil) {
        isRowSelected = selected
        if let theme { self.theme = theme }
        updateSelectionAppearance()
    }

    func applyTheme(_ theme: DesignTheme) {
        guard self.theme != theme else { return }
        self.theme = theme
        updateSelectionAppearance()
    }

    private func updateSelectionAppearance() {
        let invert = isRowSelected && !theme.usesSoftSelection
        nameField.textColor = invert ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = invert ? .alternateSelectedControlTextColor : .secondaryLabelColor
        directoryField.textColor = secondary
        icon.contentTintColor = secondary
        if decorations.rootView.selected != isRowSelected || decorations.rootView.theme != theme {
            decorations.rootView.selected = isRowSelected
            decorations.rootView.theme = theme
        }
    }
}

private struct RevisionFileDecorations: View {
    var badge: StatusBadge.Kind?
    var statistics: LineDiff.Statistics?
    var selected = false
    var theme = DesignTheme.native

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            if let statistics, statistics.added > 0 || statistics.removed > 0 {
                LineStatisticsLabel(statistics: .init(added: statistics.added, deleted: statistics.removed), selected: selected)
            }
            if let badge { StatusBadge(badge, selected: selected) }
        }
        .fixedSize()
        .environment(\.svndockTheme, theme)
    }
}
