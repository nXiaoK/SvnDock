import AppKit
import SvnDockFeatures

@MainActor
final class MergeGridControls {
    var resolve: ((Int, MergeChoice) -> Void)?
    var currentBlock: Int?
    weak var model: MergeModel?
    private(set) var rows: [Int: ConflictRowControls] = [:]
    private var marks: [Int: (MergeDisplay.BlockKind, NSView)] = [:]
    private(set) var editor: InlineMergeEditor?
    private var editingSession: UUID?
    private let resolvedSymbol = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "已解决") ?? NSImage()

    func layout(_ display: MergeDisplay, in grid: AlignedTextGridView) {
        guard grid.panes.count == 3 else { return }
        let (mine, result, theirs) = (grid.panes[0], grid.panes[1], grid.panes[2])
        let visible = result.scrollView.documentVisibleRect
        placeEditor(display, result: result, visible: visible, in: grid)
        guard let top = result.textView.rows(in: visible).first,
              let bottom = result.textView.rows(in: visible).last else {
            removeRows(except: [])
            return
        }
        var retained: Set<Int> = []
        for block in display.blocks(in: top..<(bottom + 1)) {
            let row = block.rows.lowerBound
            guard (top...bottom).contains(row) else { continue }
            let frame = result.textView.convert(result.textView.rowFrame(row), to: grid)
            guard frame.minY >= grid.bounds.minY, frame.maxY <= grid.bounds.maxY else { continue }
            retained.insert(block.id)
            let center = NSRect(x: result.frame.minX, y: frame.minY, width: contentWidth(of: result), height: frame.height)
            let left = NSRect(x: mine.frame.maxX, y: frame.minY, width: result.frame.minX - mine.frame.maxX, height: frame.height)
            let right = NSRect(x: result.frame.maxX, y: frame.minY, width: theirs.frame.minX - result.frame.maxX, height: frame.height)
            switch block.kind {
            case .unresolved(let ordinal):
                removeMark(block.id)
                let controls = rowControls(block.id, ordinal: ordinal, in: grid)
                controls.bar.frame = center
                controls.bar.setCurrent(currentBlock == block.id)
                controls.setEnabled(model?.canChooseBlocks == true, editing: block.editorRows != nil)
                controls.bar.needsLayout = true
                position(controls.mine, in: left)
                position(controls.theirs, in: right)
            case .local, .incoming, .shared:
                rows.removeValue(forKey: block.id)?.remove()
                let mark = mark(block, in: grid)
                position(mark, in: center, leading: result.gutter.width + DesignMetrics.tight)
            case .resolved:
                rows.removeValue(forKey: block.id)?.remove()
                let check = mark(block, in: grid)
                (check as? NSImageView)?.contentTintColor = currentBlock == block.id ? .controlAccentColor : .labelColor
                position(check, in: left)
            case .unchanged:
                rows.removeValue(forKey: block.id)?.remove()
                removeMark(block.id)
            }
        }
        removeRows(except: retained)
    }

    private func rowControls(_ block: Int, ordinal: Int, in grid: AlignedTextGridView) -> ConflictRowControls {
        if let current = rows[block], current.ordinal == ordinal { return current }
        rows.removeValue(forKey: block)?.remove()
        let controls = ConflictRowControls(ordinal: ordinal,
                                           choose: { [weak self] choice in self?.resolve?(block, choice) },
                                           edit: { [weak self] in self?.model?.editBlock(block) })
        for view in [controls.bar, controls.mine, controls.theirs] { grid.addSubview(view, positioned: .above, relativeTo: nil) }
        rows[block] = controls
        return controls
    }

    private func mark(_ block: MergeDisplay.Block, in grid: AlignedTextGridView) -> NSView {
        if let existing = marks[block.id], existing.0 == block.kind { return existing.1 }
        removeMark(block.id)
        let view: NSView
        if block.kind == .resolved {
            let check = NSImageView(image: resolvedSymbol)
            check.contentTintColor = .labelColor
            check.imageScaling = .scaleNone
            view = check
        } else {
            let source = switch block.kind {
            case .local: "我的"
            case .incoming: "他们的"
            default: "双方"
            }
            let label = NSTextField(labelWithString: "自动合并 · 来自" + source)
            label.font = DesignType.appKitSecondaryHeading
            label.textColor = .labelColor
            view = label
        }
        grid.addSubview(view, positioned: .above, relativeTo: nil)
        marks[block.id] = (block.kind, view)
        return view
    }

    private func removeRows(except retained: Set<Int>) {
        for id in Set(rows.keys).subtracting(retained) { rows.removeValue(forKey: id)?.remove() }
        for id in Set(marks.keys).subtracting(retained) { removeMark(id) }
    }

    private func removeMark(_ id: Int) { marks.removeValue(forKey: id)?.1.removeFromSuperview() }

    private func placeEditor(_ display: MergeDisplay, result: TextGridPane, visible: NSRect, in grid: AlignedTextGridView) {
        guard let model, let edit = model.blockEdit, display.blocks.indices.contains(edit.block),
              let rows = display.blocks[edit.block].editorRows else {
            editor?.removeFromSuperview()
            editor = nil
            editingSession = nil
            return
        }
        let first = result.textView.rowFrame(rows.lowerBound)
        let last = result.textView.rowFrame(rows.upperBound - 1)
        let frame = first.union(last)
        let native: InlineMergeEditor
        if let editor, editingSession == display.session, editor.block == edit.block {
            native = editor
        } else {
            editor?.removeFromSuperview()
            native = InlineMergeEditor(block: edit.block, apply: { [weak model] in model?.finishBlockEdit() },
                                       cancel: { [weak model] in model?.cancelBlockEdit() })
            grid.addSubview(native, positioned: .above, relativeTo: nil)
            editor = native
            editingSession = display.session
            if visible.intersects(frame), grid.window?.isKeyWindow == true {
                grid.window?.makeFirstResponder(native.text)
            }
        }
        native.isHidden = frame.minY < visible.minY || frame.maxY > visible.maxY
        native.frame = NSRect(x: result.frame.minX + DesignMetrics.small, y: frame.minY - visible.minY,
                              width: max(0, contentWidth(of: result) - 2 * DesignMetrics.small), height: frame.height)
        native.editor.update(edit.text) { [weak model] in model?.setBlockText($0) }
    }

    private func contentWidth(of pane: TextGridPane) -> CGFloat {
        let scroll = pane.scrollView
        return scroll.scrollerStyle == .legacy ? pane.gutter.width + scroll.contentSize.width : pane.frame.width
    }

    private func position(_ view: NSView, in rect: NSRect, leading: CGFloat? = nil) {
        let width = min(rect.width, view.fittingSize.width)
        let height = min(rect.height, view.fittingSize.height)
        view.frame = NSRect(x: leading.map { rect.minX + $0 } ?? rect.midX - width / 2,
                            y: rect.midY - height / 2, width: width, height: height)
    }
}

@MainActor
final class ConflictRowControls {
    let ordinal: Int
    let bar: MergeActionBar
    let mine: NSButton
    let theirs: NSButton

    init(ordinal: Int, choose: @escaping (MergeChoice) -> Void, edit: @escaping () -> Void) {
        self.ordinal = ordinal
        bar = MergeActionBar(ordinal: ordinal, choose: choose, edit: edit)
        mine = Self.gutterButton("chevron.right.2", title: MergeCopy.choice(.mine)) { choose(.mine) }
        theirs = Self.gutterButton("chevron.left.2", title: MergeCopy.choice(.theirs)) { choose(.theirs) }
    }

    func remove() {
        for view in [bar, mine, theirs] { view.removeFromSuperview() }
    }

    func setEnabled(_ enabled: Bool, editing: Bool) {
        mine.isEnabled = enabled
        theirs.isEnabled = enabled
        mine.isHidden = editing
        theirs.isHidden = editing
        for control in bar.controls where control is NSButton {
            control.isEnabled = enabled
            control.isHidden = editing
        }
    }

    private static func gutterButton(_ symbol: String, title: String, action: @escaping () -> Void) -> NSButton {
        let button = MergeButton(title: "", action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }
}

@MainActor
final class MergeActionBar: NSView {
    let controls: [NSControl]
    let edit: NSButton
    private let label: NSTextField
    private let choose: (MergeChoice) -> Void
    private let both: NSPopUpButton
    private var wasCurrent: Bool?

    init(ordinal: Int, choose: @escaping (MergeChoice) -> Void, edit: @escaping () -> Void) {
        self.choose = choose
        label = NSTextField(labelWithString: "冲突 " + DesignFormat.count(ordinal))
        label.font = DesignType.appKitSecondaryHeading
        label.textColor = .labelColor
        let mine = MergeButton(title: MergeCopy.choice(.mine)) { choose(.mine) }
        let theirs = MergeButton(title: MergeCopy.choice(.theirs)) { choose(.theirs) }
        both = NSPopUpButton(frame: .zero, pullsDown: true)
        both.controlSize = .mini
        both.font = DesignType.appKitSecondary
        both.setAccessibilityLabel("采用两者并选择顺序")
        both.toolTip = "采用两者并选择顺序"
        both.addItem(withTitle: "两者")
        self.edit = MergeButton(title: MergeCopy.edit, action: edit)
        controls = [label, mine, theirs, both, self.edit]
        super.init(frame: .zero)
        clipsToBounds = true
        for (index, choice) in [MergeChoice.mineThenTheirs, .theirsThenMine].enumerated() {
            let item = NSMenuItem(title: MergeCopy.choice(choice), action: #selector(chooseBoth(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            both.menu?.addItem(item)
        }
        for control in controls { addSubview(control) }
    }

    required init?(coder: NSCoder) { nil }

    func setCurrent(_ current: Bool) {
        guard current != wasCurrent else { return }
        wasCurrent = current
        label.font = current ? DesignType.appKitSecondaryHeading : DesignType.appKitSecondary
        label.setAccessibilityValue(current ? "当前冲突" : "")
    }

    override func layout() {
        super.layout()
        var x = DesignMetrics.small
        for control in controls {
            let size = control.fittingSize
            control.frame = NSRect(x: x, y: bounds.midY - min(size.height, bounds.height) / 2,
                                   width: ceil(size.width), height: min(size.height, bounds.height))
            x += ceil(size.width) + DesignMetrics.tight
        }
    }

    @objc private func chooseBoth(_ item: NSMenuItem) { choose(item.tag == 0 ? .mineThenTheirs : .theirsThenMine) }
}

@MainActor
final class MergeButton: NSButton {
    private let perform: () -> Void

    init(title: String, action: @escaping () -> Void) {
        perform = action
        super.init(frame: .zero)
        self.title = title
        font = DesignType.appKitSecondary
        controlSize = .mini
        bezelStyle = .rounded
        target = self
        self.action = #selector(activate)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func activate() { perform() }
}
