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
    var onOpenFile: (ChangePath) -> Void = { _ in }
    @UsesIncreasedContrast private var increasedContrast
    @Environment(\.svndockTheme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator(copy: copy, onOpenFile: onOpenFile) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.apply(theme)
        context.coordinator.update(projection, phase: phase, selection: selection, expansion: expansion,
                                   tree: model.style == .tree, sectionReveal: sectionReveal, checksEnabled: checksEnabled,
                                   increasedContrast: increasedContrast, onFocusChanged: onFocusChanged)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private typealias Item = ChangeOutlineNode

        private let copy: WorkingCopyModel
        var onOpenFile: (ChangePath) -> Void
        private var model: ChangesModel { copy.changes }
        private weak var scroll: NSScrollView?
        private weak var outline: ChangesOutlineTable?
        private var theme = DesignTheme.native
        private var presentation: ChangesProjection?
        private var roots: [Item] = []
        private var currentFilter = ""
        private var phase: ChangesModel.Phase = .idle
        private var checksEnabled = true
        private var increasedContrast: Bool?
        private var themeChanged = false
        private var appliedSelection: Set<ChangePath> = []
        private var appliedExpansion: [ChangeNodeID: Bool] = [:]
        private var updating = false
        private var collapsing = false
        var measuresPresentationWork = false
        private(set) var updateWork: Duration = .zero
        private(set) var cellWork: Duration = .zero
        private(set) var createdCells = 0

        init(copy: WorkingCopyModel, onOpenFile: @escaping (ChangePath) -> Void = { _ in }) {
            self.copy = copy
            self.onOpenFile = onOpenFile
        }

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
            table.target = self
            table.doubleAction = #selector(didDoubleClick)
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

        func apply(_ theme: DesignTheme) {
            let heightChanged = self.theme.fileRowHeight != theme.fileRowHeight
            themeChanged = themeChanged || self.theme != theme
            self.theme = theme
            outline?.applyDesignTheme(theme)
            if heightChanged, let outline {
                outline.rowHeight = theme.fileRowHeight
                outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
            }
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
            let started = measuresPresentationWork ? ContinuousClock.now : nil
            var appKitWork = Duration.zero
            func updateNativeView(_ change: () -> Void) {
                let nativeStart = started.map { _ in ContinuousClock.now }
                change()
                if let nativeStart { appKitWork += nativeStart.duration(to: .now) }
            }
            defer {
                if let started { updateWork = started.duration(to: .now) - appKitWork }
            }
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
                || themeChanged
            themeChanged = false
            self.checksEnabled = checksEnabled
            self.increasedContrast = increasedContrast
            self.phase = phase
            let projectionChanged = presentation?.id != projection.id
            if projectionChanged {
                presentation = projection
                roots = projection.roots
                updateNativeView { outline.reloadData() }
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
            if classificationChanged, let changes = presentation?.node(.section(.changes)) {
                let row = outline.row(forItem: changes)
                if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? OutlineCellView {
                    cell.render(cellContent(changes, selected: false, flat: indentation == 0))
                }
            }

            let needsOutlineSync = projectionChanged || indentationChanged
                || selection != appliedSelection || expansion != appliedExpansion
            if needsOutlineSync {
                let movedExpansion = syncExpansion(outline, selection: selection, expansion: expansion) { item, open in
                    updateNativeView {
                        if open { outline.expandItem(item) }
                        else { outline.collapseItem(item) }
                    }
                }
                if indentationChanged {
                    let rows = outline.rows(in: outline.visibleRect)
                    if rows.length > 0 {
                        updateNativeView {
                            outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)),
                                               columnIndexes: IndexSet(integer: 0))
                        }
                    }
                }
                let indexes = IndexSet(selection.compactMap { path in
                    guard let item = presentation?.node(.path(path)) else { return nil }
                    let row = outline.row(forItem: item)
                    return row >= 0 ? row : nil
                })
                if indexes != outline.selectedRowIndexes {
                    updateNativeView { outline.selectRowIndexes(indexes, byExtendingSelection: false) }
                }
                if filterChanged || projectionChanged || movedExpansion { restoreScroll(targetAnchor) }
                appliedSelection = selection
                appliedExpansion = expansion
            }
            if projection.filter.isEmpty, let sectionReveal, let item = presentation?.node(.section(sectionReveal.section)),
               outline.row(forItem: item) >= 0 {
                restoreScroll(.init(node: item.id, offset: 0))
                model.rememberScroll(anchor)
                model.didRevealSection(sectionReveal)
            }
        }

        private func syncExpansion(_ outline: NSOutlineView, selection: Set<ChangePath>,
                                   expansion: [ChangeNodeID: Bool], apply: (Item, Bool) -> Void) -> Bool {
            var visibleAncestors: Set<ChangeNodeID> = []
            let selected = selection.map(ChangeNodeID.path)
            let expanded = expansion.compactMap { $0.value ? $0.key : nil }
            for id in selected + expanded {
                var parent = presentation?.parent(of: id)
                while let ancestor = parent {
                    visibleAncestors.insert(ancestor)
                    parent = presentation?.parent(of: ancestor)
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
                        apply(item, open)
                    }
                    if open { visit(item.expandableChildren) }
                }
            }
            visit(roots)
            return changed
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Item)?.childCount ?? roots.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            (item as? Item)?.child(at: index) ?? roots[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            ((item as? Item)?.childCount ?? 0) > 0
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            (item as? Item)?.isSection == true ? DesignMetrics.sectionHeight : theme.fileRowHeight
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
            row.theme = theme
            if (item as? Item)?.isSection == true { row.backgroundColor = theme.windowSwatch.ns }
            return row
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            let started = measuresPresentationWork ? ContinuousClock.now : nil
            defer { if let started { cellWork += started.duration(to: .now) } }
            let id = NSUserInterfaceItemIdentifier(item.isSection ? "change-section" : "change-file")
            let rowIndex = outlineView.row(forItem: item)
            let content = cellContent(item, selected: rowIndex >= 0 && outlineView.isRowSelected(rowIndex),
                                      flat: outlineView.indentationPerLevel == 0)
            if let cell = outlineView.makeView(withIdentifier: id, owner: self) as? OutlineCellView {
                cell.render(content)
                return cell
            }
            let cell = OutlineCellView(content)
            if measuresPresentationWork { createdCells += 1 }
            cell.identifier = id
            return cell
        }

        func resetCellWork() { cellWork = .zero }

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
                                      increasedContrast: increasedContrast, theme: theme)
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
                    guard let item = presentation?.node(.path(path)) else { return true }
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
                guard let item = presentation?.node(anchor.node) else { return }
                let row = outline.row(forItem: item)
                guard row >= 0 else { return }
                target.origin.y = outline.rect(ofRow: row).minY + anchor.offset
            } else {
                target.origin.y = 0
            }
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        @objc private func didDoubleClick() {
            guard let outline else { return }
            let row = outline.clickedRow
            guard row >= 0, let item = outline.item(atRow: row) as? Item, case let .path(path) = item.id else { return }
            if model.isConflicted(path) {
                copy.openConflictResolution()
            } else {
                onOpenFile(path)
            }
        }

        @objc private func openInNewWindow(_ sender: NSMenuItem) {
            guard let path = sender.representedObject as? ChangePath else { return }
            onOpenFile(path)
        }

        private func makeMenu(for row: Int) -> NSMenu? {
            guard let outline, let item = outline.item(atRow: row) as? Item, case let .path(path) = item.id else { return nil }
            let paths = outline.selectedRowIndexes.contains(row) ? model.selection : [path]
            let menu = NSMenu()
            if paths.count == 1, model.isConflicted(path) {
                menu.addItem(menuItem(ConflictCopy.resolve, action: #selector(showConflict(_:)), value: path))
            } else if paths.count == 1 {
                menu.addItem(menuItem("在新窗口中查看差异", action: #selector(openInNewWindow(_:)), value: path))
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
            if paths.count == 1, copy.canEditParentIgnoreRules(of: path) {
                menu.addItem(menuItem(IgnoreRulesSheet.parentTitle, action: #selector(editParentIgnoreRules(_:)), value: path))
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
            menuItem(LocalEditCopy.title(action, multiple: paths.count > 1), action: #selector(performLocal(_:)),
                     value: LocalMenuRequest(action: action, paths: paths))
        }

        @objc private func performLocal(_ item: NSMenuItem) {
            if let request = item.representedObject as? LocalMenuRequest {
                copy.performLocal(request.action, at: request.paths)
            }
        }

        @objc private func editParentIgnoreRules(_ item: NSMenuItem) {
            if let path = item.representedObject as? ChangePath { copy.openIgnoreRules(parentOf: path) }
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

private extension ChangeOutlineNode {
    func collectPaths(into paths: inout Set<ChangePath>) {
        if case let .path(path) = id { paths.insert(path) }
        for child in children { child.collectPaths(into: &paths) }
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
