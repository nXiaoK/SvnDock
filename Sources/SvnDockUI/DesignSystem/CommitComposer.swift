import AppKit
import SwiftUI
import SvnDockFeatures

struct CommitComposer: View {
    @Environment(\.svndockTheme) private var theme
    @Binding var message: String
    var checkedCount: Int
    var disabledReason: String?
    var recovery: FileRowAction?
    var recentMessages: [String] = []
    var requiredParentCount = 0
    var lineEndingPreview: CommitLineEndingPreview?
    var keepLineEndings = Binding.constant(true)
    var isEditable = true
    var progress: CopyWriteProgress?
    var stop: (() -> Void)?
    var editorHeight = DesignMetrics.messageHeight
    var resize: ((CGFloat) -> Void)?
    var focusRequest: UUID?
    var didFocus: ((UUID) -> Void)?
    var commit: () -> Void

    @GestureState private var dragOffset: CGFloat = 0
    @State private var editorFocused = false

    var body: some View {
        VStack(spacing: 0) {
            if let resize { grabber(resize) }
            VStack(alignment: .leading, spacing: DesignMetrics.small) {
                editor
                if requiredParentCount > 0 {
                    Text("自动纳入 \(DesignFormat.count(requiredParentCount)) 个新增上级目录")
                        .font(DesignType.secondary)
                        .foregroundStyle(.secondary)
                }
                lineEndings
                if let progress, let stop {
                    transfer(progress, stop: stop)
                } else {
                    controls
                }
            }
            .padding(.horizontal, DesignMetrics.normal)
            .padding(.top, resize == nil ? DesignMetrics.normal : 0)
            .padding(.bottom, DesignMetrics.normal)
        }
        .font(DesignType.body)
        .frame(minHeight: DesignMetrics.composerMinimumHeight)
        .background(theme.canvas)
        .overlay(alignment: .top) { Rectangle().fill(theme.line).frame(height: 1).allowsHitTesting(false) }
    }

    private var editor: some View {
        let radius = theme.isNative ? DesignMetrics.controlRadius : theme.cardRadius
        let fill = theme.isNative ? theme.canvas : theme.surface2
        return ZStack(alignment: .topLeading) {
            CommitMessageEditor(message: $message, focused: $editorFocused, editable: isEditable,
                                focusRequest: focusRequest, didFocus: didFocus)
            if message.isEmpty {
                Text("提交说明")
                    .foregroundStyle(.tertiary)
                    .padding(DesignMetrics.small)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: clamped(editorHeight - dragOffset))
        .background(fill, in: .rect(cornerRadius: radius))
        .clipShape(.rect(cornerRadius: radius))
        .overlay {
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(editorFocused ? (theme.kind == .raycast ? theme.highlight : theme.accent) : theme.line)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var lineEndings: some View {
        if let lineEndingPreview {
            if lineEndingPreview.eligibleCount > 0 {
                Toggle("保持仓库换行符（\(DesignFormat.count(lineEndingPreview.eligibleCount)) 个文件）",
                       isOn: keepLineEndings)
                    .toggleStyle(.checkbox)
                    .font(DesignType.secondary)
                    .disabled(!isEditable)
                    .accessibilityIdentifier("preserve-line-endings")
            }
            if lineEndingPreview.skippedCount > 0 {
                Text("另有 \(DesignFormat.count(lineEndingPreview.skippedCount)) 个文件的换行符由 SVN 处理")
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func transfer(_ progress: CopyWriteProgress, stop: @escaping () -> Void) -> some View {
        HStack(spacing: DesignMetrics.small) {
            OperationSpinner(running: true)
                .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignMetrics.groupSpacing) {
                Text(ActivityCopy.stage(progress.stage)).font(DesignType.secondaryHeading)
                if let path = progress.path {
                    Text(path).font(DesignType.secondary).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(path)
                }
            }
            Spacer(minLength: 0)
            Text(ActivityCopy.count(progress)).font(DesignType.secondary.monospacedDigit())
                .foregroundStyle(.secondary).fixedSize()
            Button("停止", action: stop)
                .controlSize(.small)
                .disabled(!progress.canStop)
        }
        .accessibilityIdentifier("commit-progress")
    }

    private func grabber(_ resize: @escaping (CGFloat) -> Void) -> some View {
        Capsule().fill(DesignColor.separator)
            .frame(width: DesignMetrics.composerGrabberWidth, height: DesignMetrics.composerGrabberHeight)
            .frame(maxWidth: .infinity)
            .frame(height: DesignMetrics.medium)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($dragOffset) { value, offset, _ in offset = value.translation.height }
                .onEnded { resize(clamped(editorHeight - $0.translation.height)) })
            .accessibilityLabel("提交区高度")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resize(clamped(editorHeight + DesignMetrics.large))
                case .decrement: resize(clamped(editorHeight - DesignMetrics.large))
                @unknown default: break
                }
            }
            .help("拖动调整提交区高度")
    }

    @ViewBuilder
    private var controls: some View {
        if let disabledReason {
            HStack(spacing: DesignMetrics.small) {
                recent
                Spacer(minLength: 0)
                checked
            }
            HStack(spacing: DesignMetrics.small) {
                Spacer(minLength: 0)
                Text(disabledReason).font(DesignType.secondary).foregroundStyle(.secondary)
                if let recovery {
                    Button(recovery.title, action: recovery.perform).buttonStyle(.themedLink)
                        .font(DesignType.secondary).fixedSize()
                }
                submitButton
            }
        } else {
            HStack(spacing: DesignMetrics.small) {
                recent
                Spacer(minLength: 0)
                checked
                submitButton
            }
        }
    }

    @ViewBuilder
    private var recent: some View {
        let disabled = !isEditable || recentMessages.isEmpty
        if theme.isNative {
            Menu("最近说明") {
                ForEach(recentMessages, id: \.self) { item in
                    Button(item.split(whereSeparator: \.isNewline).first.map(String.init) ?? item) { message = item }
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(disabled)
        } else {
            Menu {
                ForEach(recentMessages, id: \.self) { item in
                    Button(item.split(whereSeparator: \.isNewline).first.map(String.init) ?? item) { message = item }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("最近说明")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.65) : Color.primary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(theme.surface2, in: .rect(cornerRadius: theme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.line, lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(disabled)
        }
    }

    private var checked: some View {
        Text("已勾选 \(DesignFormat.count(checkedCount)) 个文件")
            .font(DesignType.secondary.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    @ViewBuilder
    private var submitButton: some View {
        let title = "提交 \(DesignFormat.count(checkedCount)) 个文件"
        if theme.isNative {
            Button(action: commit) {
                HStack(spacing: DesignMetrics.tight) {
                    Text(title)
                    Text("⌘↩").font(DesignType.secondary).accessibilityHidden(true)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
            .fixedSize()
            .disabled(disabledReason != nil)
            .accessibilityLabel(title)
            .accessibilityIdentifier("submit-commit")
        } else {
            Button(action: commit) {
                HStack(spacing: 6) {
                    Text(title)
                    Keycap("⌘↩", onAccent: true)
                }
            }
            .buttonStyle(.themedPrimary)
            .fixedSize()
            .disabled(disabledReason != nil)
            .accessibilityLabel(title)
            .accessibilityIdentifier("submit-commit")
        }
    }

    private func clamped(_ height: CGFloat) -> CGFloat {
        min(DesignMetrics.composerEditorMaximum, max(DesignMetrics.composerEditorMinimum, height))
    }
}

private struct CommitMessageEditor: NSViewRepresentable {
    @Binding var message: String
    @Binding var focused: Bool
    let editable: Bool
    let focusRequest: UUID?
    let didFocus: ((UUID) -> Void)?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: CommitMessageEditor
        var lastRequest: UUID?

        init(_ editor: CommitMessageEditor) { self.editor = editor }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { editor.message = view.string }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = CommitMessageTextView(frame: scroll.contentView.bounds)
        view.isRichText = false
        view.allowsUndo = true
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: DesignMetrics.small, height: DesignMetrics.small)
        view.font = DesignType.appKitBody
        view.drawsBackground = false
        view.delegate = context.coordinator
        view.setAccessibilityLabel("提交说明")
        view.setAccessibilityIdentifier("commit-message")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? CommitMessageTextView else { return }
        let coordinator = context.coordinator
        coordinator.editor = self
        view.onFocus = { [weak coordinator] focused in coordinator?.editor.focused = focused }
        view.isEditable = editable
        if view.string != message { view.string = message }
        if let focusRequest, focusRequest != coordinator.lastRequest {
            coordinator.lastRequest = focusRequest
            view.pendingFocus = { [weak coordinator] in coordinator?.editor.didFocus?(focusRequest) }
            view.requestFocus()
        }
    }
}

final class CommitMessageTextView: NSTextView {
    var onFocus: ((Bool) -> Void)?
    var pendingFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        DispatchQueue.main.async { [weak self] in self?.onFocus?(true) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        DispatchQueue.main.async { [weak self] in self?.onFocus?(false) }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        requestFocus()
    }

    func requestFocus() {
        guard pendingFocus != nil, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let pendingFocus, window?.makeFirstResponder(self) == true else { return }
            self.pendingFocus = nil
            pendingFocus()
        }
    }
}
