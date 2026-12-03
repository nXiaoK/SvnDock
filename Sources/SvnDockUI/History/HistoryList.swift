import AppKit
import SwiftUI
import SvnDockFeatures

struct HistoryList: NSViewRepresentable {
    let model: HistoryModel
    let items: [HistoryListItem]
    let listID: UUID
    let selection: Set<Int>
    var reveal: HistoryReveal?
    var onOpenRevision: (Int) -> Void = { _ in }
    @Environment(\.svndockTheme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator(model: model, onOpenRevision: onOpenRevision) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onOpenRevision = onOpenRevision
        context.coordinator.apply(theme)
        context.coordinator.update(items, id: listID, selection: selection, reveal: reveal)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private let model: HistoryModel
        var onOpenRevision: (Int) -> Void
        private weak var scroll: NSScrollView?
        private weak var table: HistoryListTable?
        private var theme = DesignTheme.native
        private var items: [HistoryListItem] = []
        private var indexes: [HistoryListItem.ID: Int] = [:]
        private var listID: UUID?
        private var revealedID: UUID?
        private var updating = false
        private var needsPagingCheck = false

        init(model: HistoryModel, onOpenRevision: @escaping (Int) -> Void) {
            self.model = model
            self.onOpenRevision = onOpenRevision
        }

        func makeScrollView() -> NSScrollView {
            let table = HistoryListTable()
            table.autoresizingMask = [.width]
            table.style = .plain
            table.headerView = nil
            table.intercellSpacing = .zero
            table.rowHeight = DesignMetrics.historyRowHeight
            table.backgroundColor = .textBackgroundColor
            table.allowsMultipleSelection = true
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.setAccessibilityLabel("修订列表")
            table.setAccessibilityIdentifier("history-revisions")
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("revisions"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.doubleAction = #selector(didDoubleClick)
            table.rowMenu = { [weak self] row in self?.makeMenu(for: row) }

            let scroll = NSScrollView()
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.automaticallyAdjustsContentInsets = false
            scroll.backgroundColor = .textBackgroundColor
            scroll.documentView = table
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification,
                                                   object: scroll.contentView)
            NotificationCenter.default.addObserver(self, selector: #selector(didEndScrolling), name: NSScrollView.didEndLiveScrollNotification,
                                                   object: scroll)
            self.scroll = scroll
            self.table = table
            return scroll
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            scroll = nil
            table = nil
        }

        @objc private func didDoubleClick() {
            guard let table else { return }
            let row = table.clickedRow
            guard items.indices.contains(row), case let .revision(revision) = items[row] else { return }
            onOpenRevision(revision.number)
        }

        @objc private func openInNewWindow(_ sender: NSMenuItem) {
            guard let revision = sender.representedObject as? Int else { return }
            onOpenRevision(revision)
        }

        private func makeMenu(for row: Int) -> NSMenu? {
            guard items.indices.contains(row), case let .revision(revision) = items[row] else { return nil }
            let menu = NSMenu()
            let item = NSMenuItem(title: "在新窗口中查看修订", action: #selector(openInNewWindow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = revision.number
            menu.addItem(item)
            return menu
        }

        func apply(_ theme: DesignTheme) {
            self.theme = theme
            table?.applyDesignTheme(theme)
        }

        func update(_ items: [HistoryListItem], id: UUID, selection: Set<Int>, reveal: HistoryReveal?) {
            guard let table else { return }
            updating = true
            defer { updating = false }
            let changed = listID != id
            let anchor = model.scrollAnchor
            if changed {
                let previousCount = self.items.count
                let isAppend = previousCount > 0 && items.count > previousCount && items.starts(with: self.items)
                self.items = items
                indexes = Dictionary(items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
                listID = id
                if isAppend {
                    table.insertRows(at: IndexSet(integersIn: previousCount..<items.count), withAnimation: [])
                } else {
                    table.reloadData()
                }
            }
            let selected = IndexSet(selection.compactMap { indexes[.revision($0)] })
            if table.selectedRowIndexes != selected { table.selectRowIndexes(selected, byExtendingSelection: false) }
            if changed, let scroll {
                let origin = anchor.flatMap { value in
                    indexes[value.item].map { table.rect(ofRow: $0).minY + value.offset }
                } ?? 0
                let clip = scroll.contentView
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: origin), size: clip.bounds.size)).origin)
                scroll.reflectScrolledClipView(clip)
            }
            if let reveal, revealedID != reveal.id, let index = indexes[.revision(reveal.revision)] {
                revealedID = reveal.id
                table.scrollRowToVisible(index)
                DispatchQueue.main.async { [weak self] in self?.model.didReveal(reveal) }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            items[row].id == .workingCopy ? DesignMetrics.sectionHeight : DesignMetrics.historyRowHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            items[row].id != .workingCopy
        }

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
            let proposed = IndexSet(proposedSelectionIndexes.filter { items[$0].id != .workingCopy })
            return proposed.count <= 2 ? proposed : tableView.selectedRowIndexes
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table else { return }
            let selected = Set(table.selectedRowIndexes.compactMap { index -> Int? in
                guard case let .revision(row) = items[index] else { return nil }
                return row.number
            })
            model.setSelection(selected)
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let background = HistoryListRowView()
            background.theme = theme
            if items[row].id == .workingCopy { background.backgroundColor = theme.chromeSwatch.ns }
            return background
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            switch items[row] {
            case .revision(let revision):
                let reuse = NSUserInterfaceItemIdentifier("history-revision")
                let cell = tableView.makeView(withIdentifier: reuse, owner: self) as? HistoryRevisionCell ?? HistoryRevisionCell(frame: .zero)
                cell.identifier = reuse
                cell.render(revision)
                return cell
            case .workingCopy(let revision):
                let view = NSTableCellView()
                let text = NSTextField(labelWithString: "工作副本位于 \(DesignFormat.revision(revision))")
                text.font = DesignType.appKitSecondaryHeading
                text.textColor = .secondaryLabelColor
                view.addSubview(text)
                text.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    text.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: DesignMetrics.normal),
                    text.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -DesignMetrics.normal),
                    text.centerYAnchor.constraint(equalTo: view.centerYAnchor)
                ])
                return view
            }
        }

        @objc private func didScroll() {
            guard !updating, let table, let scroll else { return }
            let y = scroll.documentVisibleRect.minY
            let row = table.row(at: NSPoint(x: 1, y: max(0, y)))
            if items.indices.contains(row) {
                model.rememberScroll(.init(item: items[row].id, offset: y - table.rect(ofRow: row).minY))
            }
            guard !needsPagingCheck, model.hasMore, !model.isLoading, !model.canRetryPage, !items.isEmpty,
                  scroll.documentVisibleRect.maxY >= table.rect(ofRow: items.count - 1).maxY - 1 else { return }
            needsPagingCheck = true
            // Bounds notifications also arrive during SwiftUI layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.table != nil else { return }
                self.needsPagingCheck = false
                self.model.loadNextPage()
            }
        }

        @objc private func didEndScrolling() { model.rememberScroll(model.scrollAnchor, persist: true) }
    }
}

final class HistoryListTable: NSTableView {
    var rowMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        return rowMenu?(row)
    }
}

private final class HistoryListRowView: ThemedRowView {
    override var isEmphasized: Bool {
        get { true }
        set { super.isEmphasized = true }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        let height = 1 / (window?.backingScaleFactor ?? 1)
        let y = isFlipped ? bounds.maxY - height : bounds.minY
        NSColor.separatorColor.setFill()
        NSBezierPath(rect: NSRect(x: bounds.minX, y: y, width: bounds.width, height: height)).fill()
    }
}

final class HistoryRevisionCell: NSTableCellView {
    private let initial = NSTextField(labelWithString: "")
    private let subject = NSTextField(labelWithString: "")
    private let revision = NSTextField(labelWithString: "")
    private let metadata = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let avatar = NSBox()
        avatar.boxType = .custom
        avatar.borderWidth = 0
        avatar.fillColor = .quaternaryLabelColor
        avatar.cornerRadius = DesignMetrics.historyAvatarSize / 2
        avatar.addSubview(initial)
        initial.translatesAutoresizingMaskIntoConstraints = false
        initial.font = DesignType.appKitSecondaryHeading
        initial.setAccessibilityElement(false)

        subject.font = DesignType.appKitBody
        subject.lineBreakMode = .byTruncatingTail
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        revision.font = DesignType.appKitCode(Int(DesignType.secondarySize))
        metadata.font = DesignType.appKitSecondary
        metadata.lineBreakMode = .byTruncatingTail
        metadata.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let byline = NSStackView(views: [revision, metadata])
        byline.spacing = DesignMetrics.tight
        let text = NSStackView(views: [subject, byline])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = DesignMetrics.historyTextSpacing
        addSubview(avatar)
        addSubview(text)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignMetrics.normal),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: DesignMetrics.historyAvatarSize),
            avatar.heightAnchor.constraint(equalTo: avatar.widthAnchor),
            initial.centerXAnchor.constraint(equalTo: avatar.centerXAnchor),
            initial.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: DesignMetrics.small),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -DesignMetrics.normal),
            text.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    func render(_ row: RevisionRow) {
        let author = row.author ?? "未知作者"
        initial.stringValue = row.author?.first.map(String.init) ?? "?"
        subject.stringValue = row.subject.isEmpty ? "无提交说明" : row.subject
        revision.stringValue = DesignFormat.revision(row.number)
        let date = row.date.map { Self.relative.localizedString(for: $0, relativeTo: .now) } ?? "未知时间"
        metadata.stringValue = "· \(author) · \(date)"
        toolTip = "\(subject.stringValue)\n\(revision.stringValue) \(metadata.stringValue)"
    }

    private func updateColors() {
        let highlighted = backgroundStyle == .emphasized
        subject.textColor = highlighted ? .alternateSelectedControlTextColor : .labelColor
        for label in [initial, revision, metadata] {
            label.textColor = highlighted ? .alternateSelectedControlTextColor : .secondaryLabelColor
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateTimeStyle = .named
        return formatter
    }()
}
