import AppKit
import SwiftUI
import SvnDockFeatures

struct ChangesOutline: NSViewRepresentable {
    let copy: WorkingCopyModel
    private var model: ChangesModel { copy.changes }
    let projection: ChangesProjection
    let phase: ChangesModel.Phase
    let selection: Set<ChangePath>
    let expansion: [ChangeNodeID: Bool]
    let sectionReveal: ChangeSectionReveal?
    var checksEnabled = true
    var onFocusChanged: (Bool) -> Void = { _ in }
    @UsesIncreasedContrast private var increasedContrast

    func makeCoordinator() -> Coordinator { Coordinator(copy: copy) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(projection, phase: phase, selection: selection, expansion: expansion,
                                   tree: model.style == .tree, sectionReveal: sectionReveal, checksEnabled: checksEnabled,
                                   increasedContrast: increasedContrast, onFocusChanged: onFocusChanged)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private final class Item: NSObject {
            let id: ChangeNodeID
            var content: ChangeOutlineNode.Content
            weak var parent: Item?
            var children: [Item] = []

            init(_ node: ChangeOutlineNode, parent: Item?) {
                id = node.id
                content = node.content
                self.parent = parent
            }

            var isSection: Bool {
                if case .section = content { return true }
                return false
            }

            func hasAncestor(in ids: Set<ChangeNodeID>) -> Bool {
                var ancestor = parent
                while let item = ancestor {
                    if ids.contains(item.id) { return true }
                    ancestor = item.parent
                }
                return false
            }

            func collectPaths(into paths: inout Set<ChangePath>) {
                if case let .path(path) = id { paths.insert(path) }
                for child in children { child.collectPaths(into: &paths) }
            }
        }

        private let copy: WorkingCopyModel
        private var model: ChangesModel { copy.changes }
        private weak var scroll: NSScrollView?
        private weak var outline: ChangesOutlineTable?
        private var roots: [Item] = []
        private var items: [ChangeNodeID: Item] = [:]
        private var projectionID: UUID?
        private var currentFilter = ""
        private var phase: ChangesModel.Phase = .idle
        private var checksEnabled = true
        private var increasedContrast: Bool?
        private var appliedSelection: Set<ChangePath> = []
        private var appliedExpansion: [ChangeNodeID: Bool] = [:]
        private var updating = false
        private var collapsing = false

        init(copy: WorkingCopyModel) { self.copy = copy }

        func makeScrollView() -> NSScrollView {
            let table = ChangesOutlineTable()
            table.autoresizingMask = [.width]
            table.style = .plain
            table.headerView = nil
            table.allowsMultipleSelection = true
            table.allowsEmptySelection = true
            table.allowsColumnReordering = false
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.floatsGroupRows = false
            table.intercellSpacing = .zero
            table.rowHeight = DesignMetrics.fileRowHeight
            table.backgroundColor = .textBackgroundColor
            table.setAccessibilityLabel("变更列表")
            table.setAccessibilityIdentifier("changes-outline")
            let column = NSTableColumn(identifier: .init("changes"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.outlineTableColumn = column
            table.autoresizesOutlineColumn = false
            table.dataSource = self
            table.delegate = self
            table.rowMenu = { [weak self] row in self?.makeMenu(for: row) }
            table.onResolve = { [weak copy] in
                guard let copy, copy.changes.selection.count == 1,
                      let path = copy.changes.selection.first, copy.changes.isConflicted(path),
                      !copy.merge.isPresented else { return false }
                copy.openConflictResolution()
                return true
            }

            let scroll = NSScrollView()
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.automaticallyAdjustsContentInsets = false
            scroll.backgroundColor = .textBackgroundColor
            scroll.documentView = table
            scroll.contentView.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification,
                               object: scroll.contentView)
            center.addObserver(self, selector: #selector(didEndScrolling), name: NSScrollView.didEndLiveScrollNotification,
                               object: scroll)
            self.scroll = scroll
            outline = table
            return scroll
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            // The stored anchor may already belong to a newer filter or pane.
            if currentFilter == model.outline.filter { model.rememberScroll(anchor, persist: true) }
        }

        func update(_ projection: ChangesProjection, phase: ChangesModel.Phase,
                    selection: Set<ChangePath>, expansion: [ChangeNodeID: Bool], tree: Bool,
                    sectionReveal: ChangeSectionReveal?, checksEnabled: Bool, increasedContrast: Bool? = nil,
                    onFocusChanged: @escaping (Bool) -> Void) {
            guard let outline else { return }
            outline.onFocusChanged = onFocusChanged
            updating = true
            defer { updating = false }
            let targetAnchor = model.scrollAnchor
            let filterChanged = currentFilter != projection.filter
            currentFilter = projection.filter
            let indentation = tree ? DesignMetrics.medium : 0
            let indentationChanged = outline.indentationPerLevel != indentation
            if indentationChanged { outline.indentationPerLevel = indentation }

            let classificationChanged = (self.phase == .classifying) != (phase == .classifying)
            let presentationChanged = self.checksEnabled != checksEnabled || self.increasedContrast != increasedContrast
            self.checksEnabled = checksEnabled
            self.increasedContrast = increasedContrast
            self.phase = phase
            let projectionChanged = projectionID != projection.id
            if projectionChanged {
                apply(projection.roots, to: outline)
                projectionID = projection.id
            }
            if presentationChanged {
                let rows = outline.rows(in: outline.visibleRect)
                if rows.length > 0 {
                    for index in rows.location..<(rows.location + rows.length) {
                        if let item = outline.item(atRow: index) as? Item,
                           let cell = outline.view(atColumn: 0, row: index, makeIfNecessary: false) as? OutlineCellView {
                            cell.render(cellContent(item, selected: outline.isRowSelected(index), flat: indentation == 0))
                        }
                    }
                }
            }
            if classificationChanged, let changes = items[.section(.changes)] {
                let row = outline.row(forItem: changes)
                if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? OutlineCellView {
                    cell.render(cellContent(changes, selected: false, flat: indentation == 0))
                }
            }

            let needsOutlineSync = projectionChanged || indentationChanged
                || selection != appliedSelection || expansion != appliedExpansion
            if needsOutlineSync {
                let movedExpansion = syncExpansion(outline, selection: selection, expansion: expansion)
                if indentationChanged {
                    let rows = outline.rows(in: outline.visibleRect)
                    if rows.length > 0 {
                        outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)),
                                           columnIndexes: IndexSet(integer: 0))
                    }
                }
                let indexes = IndexSet(selection.compactMap { path in
                    guard let item = items[.path(path)] else { return nil }
                    let row = outline.row(forItem: item)
                    return row >= 0 ? row : nil
                })
                if indexes != outline.selectedRowIndexes { outline.selectRowIndexes(indexes, byExtendingSelection: false) }
                if filterChanged || projectionChanged || movedExpansion { restoreScroll(targetAnchor) }
                appliedSelection = selection
                appliedExpansion = expansion
            }
            if projection.filter.isEmpty, let sectionReveal, let item = items[.section(sectionReveal.section)],
               outline.row(forItem: item) >= 0 {
                restoreScroll(.init(node: item.id, offset: 0))
                model.rememberScroll(anchor)
                model.didRevealSection(sectionReveal)
            }
        }

        /// Keep AppKit item identities when paths survive. Replace only the
        /// affected child lists, then restore any visible selection and anchor.
        private func apply(_ nodes: [ChangeOutlineNode], to outline: NSOutlineView) {
            let oldRoots = roots.map(\.id)
            var changedLists: [Item] = []
            var changedRows: [Item] = []
            var nextItems: [ChangeNodeID: Item] = [:]
            func merge(_ node: ChangeOutlineNode, parent: Item?) -> Item {
                // AppKit can still reference the old branch during a reload.
                // Give a moved path a new item while keeping its model identity.
                let reused = items[node.id].flatMap { $0.parent?.id == parent?.id ? $0 : nil }
                let item = reused ?? Item(node, parent: parent)
                item.parent = parent
                if item.content != node.content {
                    item.content = node.content
                    changedRows.append(item)
                }
                if reused != nil, !item.children.map(\.id).elementsEqual(node.children.lazy.map(\.id)) {
                    changedLists.append(item)
                }
                item.children = node.children.map { merge($0, parent: item) }
                nextItems[node.id] = item
                return item
            }
            roots = nodes.map { merge($0, parent: nil) }
            items = nextItems

            if oldRoots != roots.map(\.id) {
                outline.reloadData()
            } else {
                let replaced = Set(changedLists.map(\.id))
                for item in changedLists where outline.row(forItem: item) >= 0 && !item.hasAncestor(in: replaced) {
                    outline.reloadItem(item, reloadChildren: true)
                }
                for item in changedRows where outline.row(forItem: item) >= 0
                    && !replaced.contains(item.id) && !item.hasAncestor(in: replaced) {
                    outline.reloadItem(item)
                }
            }
        }

        private func syncExpansion(_ outline: NSOutlineView, selection: Set<ChangePath>,
                                   expansion: [ChangeNodeID: Bool]) -> Bool {
            var visibleAncestors: Set<ChangeNodeID> = []
            let selected = selection.map(ChangeNodeID.path)
            let expanded = expansion.compactMap { $0.value ? $0.key : nil }
            for id in selected + expanded {
                var parent = items[id]?.parent
                while let item = parent {
                    visibleAncestors.insert(item.id)
                    parent = item.parent
                }
            }
            var changed = false
            func visit(_ items: [Item]) {
                for item in items where !item.children.isEmpty {
                    let open: Bool
                    if let explicit = expansion[item.id] {
                        open = explicit
                    } else if !currentFilter.isEmpty {
                        open = true
                    } else if case let .section(section, count, _) = item.content {
                        open = section.opensByDefault(count: count)
                    } else {
                        open = visibleAncestors.contains(item.id)
                    }
                    if outline.isItemExpanded(item) != open {
                        changed = true
                        if open { outline.expandItem(item) }
                        else { outline.collapseItem(item) }
                    }
                    if open { visit(item.children) }
                }
            }
            visit(roots)
            return changed
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            ((item as? Item)?.children ?? roots).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            ((item as? Item)?.children ?? roots)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Item)?.children.isEmpty == false
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            (item as? Item)?.isSection == true ? DesignMetrics.sectionHeight : DesignMetrics.fileRowHeight
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            guard let item = item as? Item, case .path = item.id else { return false }
            return true
        }

        func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?,
                         item: Any) -> String? {
            guard let item = item as? Item, case .path = item.id,
                  case .row(let row) = item.content else { return nil }
            return row.name
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let row = OutlineRowView()
            if (item as? Item)?.isSection == true { row.backgroundColor = .windowBackgroundColor }
            return row
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            let id = NSUserInterfaceItemIdentifier(item.isSection ? "change-section" : "change-file")
            let rowIndex = outlineView.row(forItem: item)
            let content = cellContent(item, selected: rowIndex >= 0 && outlineView.isRowSelected(rowIndex),
                                      flat: outlineView.indentationPerLevel == 0)
            if let cell = outlineView.makeView(withIdentifier: id, owner: self) as? OutlineCellView {
                cell.render(content)
                return cell
            }
            let cell = OutlineCellView(content)
            cell.identifier = id
            return cell
        }

        private func cellContent(_ item: Item, selected: Bool, flat: Bool) -> OutlineCellContent {
            let toggle: (() -> Void)?
            if !checksEnabled || model.outline.provisional || isRequiredLeaf(item) {
                toggle = nil
            } else {
                toggle = { [weak self, weak item] in
                    guard let self, let item else { return }
                    var paths: Set<ChangePath> = []
                    item.collectPaths(into: &paths)
                    model.toggleCommitPaths(paths)
                }
            }
            let actions: [FileRowAction]
            if case let .row(row) = item.content, let change = row.change {
                let path = change.path
                let pairs: [(LocalCopyAction, String)] = change.status == .unversioned
                    ? [(.add, "添加"), (.ignoreItem, "忽略")] : [(.revert, "还原…")]
                actions = pairs.compactMap { action, title in
                    guard !copy.localTargets(action, at: [path]).isEmpty else { return nil }
                    return FileRowAction(title: title) { [weak copy] in copy?.performLocal(action, at: [path]) }
                }
            } else {
                actions = []
            }
            return OutlineCellContent(content: item.content, phase: phase, selected: selected, flat: flat,
                                      toggle: toggle, quickActions: actions,
                                      resolveInOrder: { [weak copy] in copy?.resolveConflictsInOrder() },
                                      increasedContrast: increasedContrast)
        }

        private func isRequiredLeaf(_ item: Item) -> Bool {
            if item.children.isEmpty, case .row(let row) = item.content { return row.requiredParent }
            return false
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, !collapsing, let outline else { return }
            var selected = Set(outline.selectedRowIndexes.compactMap { index -> ChangePath? in
                guard let item = outline.item(atRow: index) as? Item, case let .path(path) = item.id else { return nil }
                return path
            })
            // AppKit may deselect hidden rows after the collapse notification.
            // Keep their paths until the user selects a different visible row.
            let previous = model.selection
            if selected.isSubset(of: previous) {
                selected.formUnion(previous.filter { path in
                    guard let item = items[.path(path)] else { return true }
                    return outline.row(forItem: item) < 0
                })
            }
            model.setSelection(selected)
        }

        func outlineViewItemDidExpand(_ notification: Notification) { rememberExpansion(notification, opened: true) }

        func outlineViewItemWillCollapse(_ notification: Notification) { collapsing = !updating }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            collapsing = false
            rememberExpansion(notification, opened: false)
        }

        private func rememberExpansion(_ notification: Notification, opened: Bool) {
            guard !updating, let item = notification.userInfo?["NSObject"] as? Item else { return }
            model.setExpanded(item.id, to: opened)
            model.rememberScroll(anchor)
        }

        @objc private func didScroll() {
            if !updating, !collapsing { model.rememberScroll(anchor) }
        }

        @objc private func didEndScrolling() {
            if !updating { model.rememberScroll(anchor, persist: true) }
        }

        private var anchor: ChangeScrollAnchor? {
            guard let outline, let scroll else { return nil }
            let top = scroll.documentVisibleRect.minY
            let row = outline.row(at: NSPoint(x: 0, y: max(0, top)))
            guard row >= 0, let item = outline.item(atRow: row) as? Item else { return nil }
            return .init(node: item.id, offset: top - outline.rect(ofRow: row).minY)
        }

        private func restoreScroll(_ anchor: ChangeScrollAnchor?) {
            guard let scroll, let outline else { return }
            var target = scroll.contentView.bounds
            if let anchor {
                guard let item = items[anchor.node] else { return }
                let row = outline.row(forItem: item)
                guard row >= 0 else { return }
                target.origin.y = outline.rect(ofRow: row).minY + anchor.offset
            } else {
                target.origin.y = 0
            }
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        private func makeMenu(for row: Int) -> NSMenu? {
            guard let outline, let item = outline.item(atRow: row) as? Item, case let .path(path) = item.id else { return nil }
            let paths = outline.selectedRowIndexes.contains(row) ? model.selection : [path]
            let menu = NSMenu()
            if paths.count == 1, model.isConflicted(path) {
                menu.addItem(menuItem(ConflictCopy.resolve, action: #selector(showConflict(_:)), value: path))
            }
            if let includes = model.toggleIncludes(paths) {
                menu.addItem(menuItem(includes ? "勾选" : "取消勾选", action: #selector(togglePaths(_:)), value: paths))
                menu.addItem(menuItem("仅提交所选…", action: #selector(onlyPaths(_:)), value: paths))
            }
            let local: [LocalCopyAction] = [.revert, .add, .markDeleted, .restoreMissing, .clearMissingAddition, .restoreLineEndings]
            for action in local where !copy.localTargets(action, at: paths).isEmpty {
                menu.addItem(localItem(action, paths: paths))
            }
            if !copy.localTargets(.ignoreItem, at: paths).isEmpty {
                let ignore = NSMenu(title: "忽略")
                ignore.autoenablesItems = false
                for action in [LocalCopyAction.ignoreItem, .ignoreExtension, .ignoreDirectory] {
                    let item = localItem(action, paths: paths)
                    item.isEnabled = !copy.localTargets(action, at: paths).isEmpty
                    ignore.addItem(item)
                }
                let item = NSMenuItem(title: "忽略", action: nil, keyEquivalent: "")
                item.submenu = ignore
                menu.addItem(item)
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(menuItem("复制相对路径", action: #selector(copyPaths(_:)),
                                  value: paths.map(\.value).sorted().joined(separator: "\n")))
            if paths.count == 1 {
                if let target = model.historyRow(for: path) {
                    menu.addItem(menuItem("查看历史", action: #selector(showHistory(_:)), value: target))
                }
                if case let .row(row) = item.content, row.change?.status != .missing, row.change?.status != .deleted {
                    let file = copy.localURL.appendingPathComponent(path.value)
                    menu.addItem(menuItem("在 Finder 中显示", action: #selector(reveal(_:)), value: file))
                    menu.addItem(menuItem("用默认应用打开", action: #selector(open(_:)), value: file))
                }
            }
            return menu
        }

        private struct LocalMenuRequest {
            let action: LocalCopyAction
            let paths: Set<ChangePath>
        }

        private func localItem(_ action: LocalCopyAction, paths: Set<ChangePath>) -> NSMenuItem {
            menuItem(LocalEditCopy.title(action), action: #selector(performLocal(_:)),
                     value: LocalMenuRequest(action: action, paths: paths))
        }

        @objc private func performLocal(_ item: NSMenuItem) {
            if let request = item.representedObject as? LocalMenuRequest {
                copy.performLocal(request.action, at: request.paths)
            }
        }

        @objc private func togglePaths(_ item: NSMenuItem) {
            if let paths = item.representedObject as? Set<ChangePath> { model.toggleCommitPaths(paths) }
        }

        @objc private func onlyPaths(_ item: NSMenuItem) {
            guard let paths = item.representedObject as? Set<ChangePath> else { return }
            model.setSelection(paths)
            model.onlyCommitPaths(paths)
        }

        private func menuItem(_ title: String, action: Selector, value: Any) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            return item
        }

        @objc private func copyPaths(_ item: NSMenuItem) {
            if let paths = item.representedObject as? String { WorkspaceCopy.copyToPasteboard(paths) }
        }

        @objc private func showHistory(_ item: NSMenuItem) {
            if let row = item.representedObject as? ChangeRow {
                copy.showFileHistory(row.path, isDirectory: row.isDirectory)
            }
        }

        @objc private func showConflict(_ item: NSMenuItem) {
            if let path = item.representedObject as? ChangePath {
                copy.showConflict(path)
                copy.openConflictResolution()
            }
        }

        @objc private func reveal(_ item: NSMenuItem) {
            if let file = item.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }

        @objc private func open(_ item: NSMenuItem) {
            if let file = item.representedObject as? URL { NSWorkspace.shared.open(file) }
        }
    }
}

final class ChangesOutlineTable: NSOutlineView {
    var rowMenu: ((Int) -> NSMenu?)?
    var onFocusChanged: ((Bool) -> Void)?
    var onResolve: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
           onResolve?() == true { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocusChanged?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusChanged?(false)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? rowMenu?(row) : nil
    }
}
