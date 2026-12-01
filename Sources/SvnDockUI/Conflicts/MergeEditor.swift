import AppKit
import SvnDockFeatures

@MainActor
final class MergeEditorScrollView: NSScrollView, NSTextViewDelegate {
    let text = NSTextView(frame: .zero)
    private var onChange: ((String) -> Void)?

    init(label: String) {
        super.init(frame: .zero)
        scrollerStyle = .overlay
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        borderType = .noBorder
        backgroundColor = .textBackgroundColor
        contentView.clipsToBounds = true
        text.isRichText = false
        text.isSelectable = true
        text.allowsUndo = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.font = DesignType.appKitCode(12)
        text.textColor = .labelColor
        text.backgroundColor = .textBackgroundColor
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: DesignMetrics.small, height: DesignMetrics.tight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = DesignMetrics.codeLineHeight
        paragraph.maximumLineHeight = DesignMetrics.codeLineHeight
        text.defaultParagraphStyle = paragraph
        text.typingAttributes[.paragraphStyle] = paragraph
        text.setAccessibilityLabel(label)
        text.delegate = self
        documentView = text
    }

    required init?(coder: NSCoder) { nil }

    func update(_ value: String, onChange: ((String) -> Void)?) {
        text.isEditable = onChange != nil
        if text.string != value {
            self.onChange = nil
            let previous = text.selectedRange()
            text.textStorage?.setAttributedString(NSAttributedString(string: value, attributes: text.typingAttributes))
            text.setSelectedRange(NSRange(location: min(previous.location, (value as NSString).length), length: 0))
        }
        self.onChange = onChange
    }

    func textDidChange(_ notification: Notification) { onChange?(text.string) }
}

@MainActor
final class InlineMergeEditor: NSView {
    let block: Int
    let editor = MergeEditorScrollView(label: "编辑块结果")
    let apply: NSButton
    private let cancel: NSButton
    var text: NSTextView { editor.text }

    init(block: Int, apply: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.block = block
        self.apply = MergeButton(title: "应用", action: apply)
        self.cancel = MergeButton(title: "取消编辑", action: cancel)
        super.init(frame: .zero)
        clipsToBounds = true
        editor.borderType = .lineBorder
        for view in [editor, self.apply, self.cancel] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let footer = DesignMetrics.comparePaneHeaderHeight
        editor.frame = NSRect(x: 0, y: DesignMetrics.tight, width: bounds.width,
                              height: max(0, bounds.height - footer - DesignMetrics.tight))
        var right = bounds.maxX
        for control in [apply, cancel] {
            let size = control.fittingSize
            control.frame = NSRect(x: right - size.width, y: bounds.maxY - (footer + size.height) / 2,
                                   width: size.width, height: size.height)
            right -= size.width + DesignMetrics.tight
        }
    }
}

@MainActor
final class FreeMergePanes: NSView {
    private let mine = MergeEditorScrollView(label: "我的")
    private let result = MergeEditorScrollView(label: "结果")
    private let theirs = MergeEditorScrollView(label: "他们的")

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        for pane in [mine, result, theirs] { addSubview(pane) }
    }

    required init?(coder: NSCoder) { nil }

    func update(_ value: MergeModel.FreeEdit, onChange: ((String) -> Void)?) {
        mine.update(value.mine, onChange: nil)
        result.update(value.result, onChange: onChange)
        theirs.update(value.theirs, onChange: nil)
    }

    func focusResult() {
        if result.text.isEditable, window?.isKeyWindow == true { window?.makeFirstResponder(result.text) }
    }

    override func layout() {
        super.layout()
        let available = max(0, bounds.width - 2 * DesignMetrics.mergeGutterWidth - DesignMetrics.compareRulerWidth)
        let scale = window?.backingScaleFactor ?? 1
        let width = floor(available * scale / 3) / scale
        for (index, pane) in [mine, result, theirs].enumerated() {
            let x = CGFloat(index) * (width + DesignMetrics.mergeGutterWidth)
            pane.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        for (pane, next) in [(mine, result), (result, theirs)] {
            for x in [pane.frame.maxX, next.frame.minX - DesignMetrics.paneSeparator] {
                NSRect(x: x, y: 0, width: DesignMetrics.paneSeparator, height: bounds.height)
                    .intersection(dirtyRect).fill()
            }
        }
    }
}
