import AppKit
import SwiftUI

/// AppKit owns virtualization, disclosure, focus, and inactive selection drawing.
struct StatusOutlineView: NSViewRepresentable {
    let tree: SvnDockStatusTree
    let revision: Int
    let isFlat: Bool
    @Binding var selectedIDs: Set<SvnDockStatusEntry.ID>
    @Binding var presentationGroupPath: String?
    @Binding var collapsedPaths: Set<String>
    let canExpand: (SvnDockStatusEntry) -> Bool
    let expand: (SvnDockStatusEntry) -> Void
    let directoryNotice: (SvnDockStatusEntry) -> (String, (() -> Void)?)?
    let open: (SvnDockStatusEntry) -> Void
    let menu: (SvnDockStatusEntry) -> NSMenu

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let outline = Outline()
        outline.headerView = nil
        outline.rowHeight = 28
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.indentationPerLevel = 16
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.style = .sourceList
        outline.selectionHighlightStyle = .regular
        outline.backgroundColor = NSColor(SvnDockTheme.surface)
        let column = NSTableColumn(identifier: .init("path"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.activate(_:))
        outline.menuProvider = { [weak coordinator = context.coordinator] item in
            guard let entry = item.node?.entry else { return nil }
            return coordinator?.parent.menu(entry)
        }
        outline.setAccessibilityIdentifier("workspace.statusOutline")
        scroll.documentView = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? Outline else { return }
        context.coordinator.parent = self
        context.coordinator.update(outline)
    }

    @MainActor
    final class Item: NSObject {
        let path: String
        var node: SvnDockStatusTree.Node?
        var children: [Item] = []
        var inheritedStatus: SvnDockStatusKind?
        var notice: (String, (() -> Void)?)?
        var expandable = false
        weak var parent: Item?

        init(path: String) { self.path = path }
    }

    final class Outline: NSOutlineView {
        var menuProvider: ((Item) -> NSMenu?)?

        override func menu(for event: NSEvent) -> NSMenu? {
            let index = row(at: convert(event.locationInWindow, from: nil))
            guard index >= 0, let item = item(atRow: index) as? Item, item.node?.entry != nil else { return nil }
            if !selectedRowIndexes.contains(index) { selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
            return menuProvider?(item)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var parent: StatusOutlineView
        private var roots: [Item] = []
        private var byPath: [String: Item] = [:]
        private var lastRevision: Int?
        private var lastCollapsed: Set<String> = []
        private var updating = false
        private var selectedGroups = Set<String>()
        private var lastSelectedIDs = Set<SvnDockStatusEntry.ID>()

        init(_ parent: StatusOutlineView) { self.parent = parent }

        func update(_ outline: Outline) {
            updating = true
            defer { updating = false }
            var rebuilt = false
            if lastRevision != parent.revision {
                rebuilt = true
                lastRevision = parent.revision
                let previous = byPath
                byPath = [:]
                func item(_ node: SvnDockStatusTree.Node, ancestor: Item?, inherited: SvnDockStatusKind?) -> Item {
                    let result = previous[node.path] ?? Item(path: node.path)
                    result.node = node
                    result.parent = ancestor
                    result.notice = nil
                    result.inheritedStatus = inherited
                    let status = node.entry?.status
                    var next = inherited
                    if let status { next = [.added, .deleted, .unversioned].contains(status) ? status : nil }
                    result.children = node.children.map { item($0, ancestor: result, inherited: next) }
                    result.expandable = !node.children.isEmpty || node.entry.map(parent.canExpand) == true
                    if let entry = node.entry, let notice = parent.directoryNotice(entry) {
                        let child = Item(path: "notice::" + node.path)
                        child.notice = notice
                        child.parent = result
                        result.children.append(child)
                    }
                    byPath[node.path] = result
                    return result
                }
                if parent.isFlat {
                    func flatten(_ nodes: [SvnDockStatusTree.Node]) -> [SvnDockStatusTree.Node] {
                        nodes.flatMap { node in
                            let current = node.entry.map { entry in
                                SvnDockStatusTree.Node(path: node.path, name: entry.relativePath, entry: entry, children: [], itemCount: 1)
                            }
                            return (current.map { [$0] } ?? []) + flatten(node.children)
                        }
                    }
                    roots = flatten(parent.tree.roots).map { item($0, ancestor: nil, inherited: nil) }
                } else {
                    roots = parent.tree.roots.map { item($0, ancestor: nil, inherited: nil) }
                }
                outline.reloadData()
            }
            if rebuilt || lastCollapsed != parent.collapsedPaths || outline.numberOfRows == roots.count {
                lastCollapsed = parent.collapsedPaths
                func restore(_ items: [Item]) {
                    for item in items where item.expandable {
                        if parent.collapsedPaths.contains(item.path) || item.children.isEmpty {
                            outline.collapseItem(item)
                        } else {
                            outline.expandItem(item)
                            restore(item.children)
                        }
                    }
                }
                restore(roots)
            }
            let selected = parent.selectedIDs
            let selectionChanged = selected != lastSelectedIDs
            if selected.isEmpty {
                selectedGroups = parent.presentationGroupPath.map { Set([$0]) } ?? []
            } else if selectionChanged { selectedGroups = [] }
            lastSelectedIDs = selected
            for item in byPath.values where item.node?.entry.map({ selected.contains($0.id) }) == true {
                var ancestor = item.parent
                while let current = ancestor { outline.expandItem(current); ancestor = current.parent }
            }
            var rows = IndexSet()
            for index in 0..<outline.numberOfRows {
                guard let item = outline.item(atRow: index) as? Item else { continue }
                if let entry = item.node?.entry, selected.contains(entry.id) { rows.insert(index) }
                else if item.node?.entry == nil && selectedGroups.contains(item.path) { rows.insert(index) }
            }
            if outline.selectedRowIndexes != rows { outline.selectRowIndexes(rows, byExtendingSelection: false) }
            if selectionChanged && selected.count == 1, let row = rows.first { outline.scrollRowToVisible(row) }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Item)?.children.count ?? roots.count
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            ((item as? Item)?.children ?? roots)[index]
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Item)?.expandable == true
        }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? Item)?.node != nil
        }
        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            let cell = (outlineView.makeView(withIdentifier: .init("status"), owner: self) as? StatusCell) ?? StatusCell()
            cell.configure(item)
            cell.setSelected(outlineView.selectedRowIndexes.contains(outlineView.row(forItem: item)))
            return cell
        }
        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            guard let item = item as? Item else { return nil }
            let row = NSTableRowView()
            row.setAccessibilityIdentifier(item.node?.entry.map { "status." + $0.relativePath } ?? "group." + item.path)
            return row
        }
        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outline = notification.object as? NSOutlineView else { return }
            let visible = outline.rows(in: outline.visibleRect)
            if visible.location != NSNotFound {
                for index in visible.location..<NSMaxRange(visible) {
                    (outline.view(atColumn: 0, row: index, makeIfNecessary: false) as? StatusCell)?
                        .setSelected(outline.selectedRowIndexes.contains(index))
                }
            }
            guard !updating else { return }
            let ids = Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Item)?.node?.entry?.id })
            selectedGroups = Set(outline.selectedRowIndexes.compactMap { index in
                guard let item = outline.item(atRow: index) as? Item, item.node != nil, item.node?.entry == nil else { return nil }
                return item.path
            })
            lastSelectedIDs = ids
            if ids != parent.selectedIDs { parent.selectedIDs = ids }
            let group = ids.isEmpty ? selectedGroups.sorted().first : nil
            if parent.presentationGroupPath != group { parent.presentationGroupPath = group }
        }
        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !updating, let item = notification.userInfo?["NSObject"] as? Item else { return }
            parent.collapsedPaths.remove(item.path)
            if let entry = item.node?.entry { parent.expand(entry) }
        }
        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !updating, let item = notification.userInfo?["NSObject"] as? Item else { return }
            parent.collapsedPaths.insert(item.path)
        }
        @objc func activate(_ outline: NSOutlineView) {
            guard outline.clickedRow >= 0, let item = outline.item(atRow: outline.clickedRow) as? Item else { return }
            if let action = item.notice?.1 { action(); return }
            if item.expandable {
                if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
            } else if let entry = item.node?.entry { parent.open(entry) }
        }
    }

    final class StatusCell: NSTableCellView {
        private let icon = NSImageView()
        private let nameLabel = NSTextField(labelWithString: "")
        private let statusLabel = NSTextField(labelWithString: "")
        private let indicators = NSTextField(labelWithString: "")
        private var statusColor = NSColor.secondaryLabelColor
        private var selected = false

        init() {
            super.init(frame: .zero)
            identifier = .init("status")
            for view in [icon, nameLabel, statusLabel, indicators] { addSubview(view) }
            icon.setAccessibilityElement(false)
            statusLabel.setAccessibilityElement(false)
            textField = nameLabel
            nameLabel.lineBreakMode = .byTruncatingMiddle
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            statusLabel.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
            statusLabel.alignment = .center
            statusLabel.drawsBackground = true
            indicators.font = .systemFont(ofSize: 11)
            indicators.textColor = .secondaryLabelColor
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        override func layout() {
            super.layout()
            icon.frame = NSRect(x: 2, y: 5, width: 18, height: 18)
            nameLabel.frame = NSRect(x: 26, y: 5, width: max(0, bounds.width - 90), height: 19)
            indicators.frame = NSRect(x: max(28, bounds.width - 60), y: 5, width: 32, height: 18)
            statusLabel.frame = NSRect(x: max(28, bounds.width - 24), y: 5, width: 20, height: 18)
        }
        override var backgroundStyle: NSView.BackgroundStyle {
            didSet { applyPalette() }
        }
        func setSelected(_ selected: Bool) {
            self.selected = selected
            applyPalette()
        }
        private func applyPalette() {
            let foreground: NSColor = selected && backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
            nameLabel.textColor = foreground
            statusLabel.textColor = selected ? foreground : statusColor
            statusLabel.backgroundColor = selected ? .clear : statusColor.withAlphaComponent(0.1)
            indicators.textColor = selected ? foreground : .secondaryLabelColor
            icon.contentTintColor = selected ? foreground : .secondaryLabelColor
        }
        func configure(_ item: Item) {
            guard let node = item.node else {
                nameLabel.stringValue = item.notice?.0 ?? ""
                nameLabel.font = .systemFont(ofSize: 11)
                icon.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
                statusLabel.stringValue = ""
                statusLabel.isHidden = true
                indicators.stringValue = ""
                toolTip = item.notice?.0
                return
            }
            nameLabel.stringValue = node.name
            nameLabel.font = .systemFont(ofSize: 12, weight: node.isDirectory ? .medium : .regular)
            nameLabel.textColor = .labelColor
            icon.image = NSImage(systemSymbolName: node.isDirectory ? "folder" : "doc.text", accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            if let entry = node.entry {
                statusLabel.stringValue = entry.status == item.inheritedStatus ? "" : entry.status.letter
                statusLabel.isHidden = entry.status == item.inheritedStatus
                statusColor = NSColor(entry.status.tint)
                indicators.stringValue = (entry.switchedAncestorPath != nil ? "⑂ " : "")
                    + (entry.repositoryStatus.map { $0 != .clean ? "↓" : "" } ?? "")
                toolTip = entry.relativePath + " · " + entry.status.displayName
                setAccessibilityLabel(node.name + "，" + entry.status.displayName)
                setAccessibilityIdentifier("status." + entry.relativePath)
            } else {
                statusLabel.stringValue = ""
                statusLabel.isHidden = true
                indicators.stringValue = node.itemCount > 0 ? String(node.itemCount) : ""
                toolTip = node.path + "（目录分组，仅用于导航）"
                setAccessibilityLabel(node.name + "，目录分组")
            }
            applyPalette()
        }
    }
}
