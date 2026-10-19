import AppKit
import SwiftUI
import SvnDockCore

enum DiffDisplayMode: String, CaseIterable, Identifiable {
    case unified, sideBySide, raw

    var id: Self { self }
    var title: String {
        switch self {
        case .unified: "合并"
        case .sideBySide: "并排"
        case .raw: "原文"
        }
    }
}

struct DiffPresentation: Sendable {
    let id = UUID()
    /// Bound work before parsing and before handing raw output to NSTextView.
    /// A directory patch or a huge single line must not trigger unbounded main
    /// thread text layout. The view retains the original for explicit copying.
    private static func previewText(_ text: String) -> (text: String, limited: Bool) {
        var bytes = 0
        var lines = 0
        var lineBytes = 0
        var limited = false
        for byte in text.utf8 {
            bytes += 1
            lineBytes += 1
            if byte == 10 { lines += 1; lineBytes = 0 }
            if bytes > 1_024 * 1_024 || lines > 10_000 || lineBytes > 16 * 1_024 {
                limited = true
                break
            }
            if bytes.isMultiple(of: 4_096), Task.isCancelled { return ("", true) }
        }
        guard limited else { return (text, false) }
        var excerpt = Data()
        var excerptLines = 0
        for byte in text.utf8.prefix(32 * 1_024) {
            excerpt.append(byte)
            if byte == 10 { excerptLines += 1 }
            if excerptLines >= 200 { break }
        }
        // The byte bound may split a UTF-8 scalar; remove only its incomplete
        // suffix instead of introducing a replacement character into the text.
        while String(data: excerpt, encoding: .utf8) == nil { excerpt.removeLast() }
        return ((String(data: excerpt, encoding: .utf8) ?? "") + "\n…（预览已截断）", true)
    }

    struct Item: Identifiable, Sendable {
        enum ID: Hashable, Sendable {
            case hunk(Int)
            case line(Int)
        }
        enum Content: Sendable {
            case hunk(Int)
            case line(hunk: Int, row: Int, kind: UnifiedDiffRowKind)
        }
        let id: ID
        let content: Content
    }

    let document: UnifiedDiffDocument
    let displayText: String
    let isPreviewLimited: Bool
    let unifiedItems: [Item]
    let sideBySideItems: [Item]
    let additions: Int
    let deletions: Int
    let unifiedText: DiffTextDocument
    let oldText: DiffTextDocument
    let newText: DiffTextDocument

    init(text: String) {
        let preview = Self.previewText(text)
        displayText = preview.text
        isPreviewLimited = preview.limited
        document = preview.limited
            ? UnifiedDiffDocument(oldFilePath: nil, newFilePath: nil, hunks: [], fallbackText: preview.text)
            : UnifiedDiffParser.parse(text)
        var unified: [Item] = []
        var sideBySide: [Item] = []
        var added = 0
        var deleted = 0
        var highlights: [[DiffInlineChanges]] = []
        var highlightBudget = 2_000_000
        for (index, hunk) in document.hunks.enumerated() {
            guard !Task.isCancelled else { break }
            let header = Item(id: .hunk(index), content: .hunk(index))
            unified.append(header)
            sideBySide.append(header)
            var hunkHighlights: [DiffInlineChanges] = []
            for (rowIndex, row) in hunk.rows.enumerated() {
                if row.kind == .change, let old = row.oldText, let new = row.newText {
                    hunkHighlights.append(DiffInlineChanges.compare(old: old, new: new, budget: &highlightBudget))
                } else { hunkHighlights.append(DiffInlineChanges()) }
                sideBySide.append(Item(id: .line(sideBySide.count),
                    content: .line(hunk: index, row: rowIndex, kind: row.kind)))
                if row.kind != .context {
                    if row.oldText != nil { deleted += 1 }
                    if row.newText != nil { added += 1 }
                }
            }
            highlights.append(hunkHighlights)
            // Store coordinates into the parsed document, not another two
            // arrays of full row values. Unified blocks still list every
            // deletion before their additions, as in the original patch.
            var rowIndex = 0
            while rowIndex < hunk.rows.count {
                if hunk.rows[rowIndex].kind == .context {
                    unified.append(Item(id: .line(unified.count),
                        content: .line(hunk: index, row: rowIndex, kind: .context)))
                    rowIndex += 1
                    continue
                }
                let start = rowIndex
                while rowIndex < hunk.rows.count, hunk.rows[rowIndex].kind != .context {
                    rowIndex += 1
                }
                for offset in start..<rowIndex where hunk.rows[offset].oldText != nil {
                    unified.append(Item(id: .line(unified.count),
                        content: .line(hunk: index, row: offset, kind: .deletion)))
                }
                for offset in start..<rowIndex where hunk.rows[offset].newText != nil {
                    unified.append(Item(id: .line(unified.count),
                        content: .line(hunk: index, row: offset, kind: .addition)))
                }
            }
        }
        unifiedItems = unified
        sideBySideItems = sideBySide
        additions = added
        deletions = deleted
        unifiedText = DiffTextDocument(document: document, items: unified, oldSide: nil, highlights: highlights)
        oldText = DiffTextDocument(document: document, items: sideBySide, oldSide: true, highlights: highlights)
        newText = DiffTextDocument(document: document, items: sideBySide, oldSide: false, highlights: highlights)
    }

    func row(hunk: Int, index: Int, kind: UnifiedDiffRowKind) -> UnifiedDiffRow {
        let row = document.hunks[hunk].rows[index]
        guard kind != row.kind else { return row }
        return UnifiedDiffRow(
            oldLineNumber: kind == .deletion ? row.oldLineNumber : nil,
            newLineNumber: kind == .addition ? row.newLineNumber : nil,
            oldText: kind == .deletion ? row.oldText : nil,
            newText: kind == .addition ? row.newText : nil,
            kind: kind,
            oldHasTrailingNewline: kind == .deletion ? row.oldHasTrailingNewline : true,
            newHasTrailingNewline: kind == .addition ? row.newHasTrailingNewline : true
        )
    }
}

struct DiffStatistics: Equatable, Sendable {
    let additions: Int
    let deletions: Int
    let hunks: Int
}

/// One parsed document supplies both the code view and the inspector summary.
@MainActor
final class DiffPresentationModel: ObservableObject {
    @Published private(set) var presentation: DiffPresentation?
    private var generation = 0
    private var worker: Task<DiffPresentation, Never>?

    deinit { worker?.cancel() }

    var statistics: DiffStatistics? {
        presentation.flatMap {
            guard !$0.isPreviewLimited else { return nil }
            return DiffStatistics(additions: $0.additions, deletions: $0.deletions, hunks: $0.document.hunks.count)
        }
    }

    func clear() {
        worker?.cancel()
        worker = nil
        generation += 1
        presentation = nil
    }

    func load(text: String) async {
        guard !Task.isCancelled else { return }
        clear()
        let requestGeneration = generation
        let worker = Task.detached(priority: .userInitiated) {
            DiffPresentation(text: text)
        }
        self.worker = worker
        await withTaskCancellationHandler {
            let result = await worker.value
            guard !Task.isCancelled, generation == requestGeneration else { return }
            presentation = result
            self.worker = nil
        } onCancel: {
            worker.cancel()
        }
    }
}

struct SvnDockDiffActions {
    let previousChange: () -> Void
    let nextChange: () -> Void
    let canPreviousChange: Bool
    let canNextChange: Bool
    let increaseFont: () -> Void
    let decreaseFont: () -> Void
    let resetFont: () -> Void
}

private struct SvnDockDiffActionsKey: FocusedValueKey {
    typealias Value = SvnDockDiffActions
}

extension FocusedValues {
    var svnDockDiffActions: SvnDockDiffActions? {
        get { self[SvnDockDiffActionsKey.self] }
        set { self[SvnDockDiffActionsKey.self] = newValue }
    }
}

struct DiffContentView: View {
    let text: String
    let oldTitle: String
    let newTitle: String
    @AppStorage("diff.displayMode") private var storedMode = DiffDisplayMode.unified.rawValue
    @AppStorage("diff.fontSize") private var storedFontSize = 12.0
    @AppStorage("diff.wraps") private var wraps = true
    @StateObject private var presentationModel: DiffPresentationModel
    @State private var selectedHunk = 0

    private var mode: DiffDisplayMode {
        get { DiffDisplayMode(rawValue: storedMode) ?? .unified }
        nonmutating set { storedMode = newValue.rawValue }
    }

    private var fontSize: CGFloat {
        get { storedFontSize.isFinite ? CGFloat(min(20, max(10, storedFontSize))) : 12 }
        nonmutating set { storedFontSize = Double(newValue) }
    }

    init(text: String, initialMode: DiffDisplayMode = .unified,
         oldTitle: String = "BASE · 基础版本", newTitle: String = "工作副本 · 本地修改",
         presentationModel: DiffPresentationModel? = nil) {
        self.text = text
        self.oldTitle = oldTitle
        self.newTitle = newTitle
        _storedMode = AppStorage(wrappedValue: initialMode.rawValue, "diff.displayMode")
        _presentationModel = StateObject(wrappedValue: presentationModel ?? DiffPresentationModel())
    }

    var body: some View {
        Group {
            if let presentation = presentationModel.presentation {
                content(presentation)
                    .focusedValue(\.svnDockDiffActions, actions(presentation))
            } else {
                ProgressView("正在整理差异…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SvnDockTheme.surface)
        .task(id: text) {
            selectedHunk = 0
            await presentationModel.load(text: text)
        }
    }

    private func content(_ presentation: DiffPresentation) -> some View {
        VStack(spacing: 0) {
            controls(presentation)
            Divider()
            if presentation.isPreviewLimited || mode == .raw || presentation.document.hunks.isEmpty {
                if presentation.isPreviewLimited {
                    notice("差异较大，仅显示开头的部分原文。显示菜单可复制本次读取的完整差异；预览限制不影响提交范围。")
                } else if mode != .raw {
                    notice("以下为 SVN 原文，可能包含属性或二进制变更。")
                }
                DiffRawTextView(text: presentation.displayText, fontSize: fontSize, wraps: wraps)
            } else {
                if mode == .sideBySide {
                    columnHeaders
                    Divider()
                }
                DiffNativeTextView(presentation: presentation, sideBySide: mode == .sideBySide,
                                   fontSize: fontSize, wraps: wraps, selectedHunk: selectedHunk)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func controls(_ presentation: DiffPresentation) -> some View {
        ViewThatFits(in: .horizontal) {
            controlRow(presentation, counts: true)
            controlRow(presentation, counts: false)
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(SvnDockTheme.surface)
    }

    private func controlRow(_ presentation: DiffPresentation, counts: Bool) -> some View {
        HStack(spacing: 6) {
            SvnDockSegmentedControl(values: DiffDisplayMode.allCases,
                selection: Binding(get: { mode }, set: { mode = $0; selectedHunk = 0 })) { $0.title }
                .accessibilityLabel("差异显示方式")
            Spacer(minLength: 0)
            if counts, !presentation.document.hunks.isEmpty {
                HStack(spacing: 3) {
                    Text("+\(presentation.additions)").foregroundStyle(SvnDockTheme.green)
                    Text("−\(presentation.deletions)").foregroundStyle(SvnDockTheme.red)
                }
                .font(.system(size: 11, design: .monospaced))
                .fixedSize()
            }
            if !presentation.document.hunks.isEmpty {
                SvnDockToolbarIconButton(title: "上一处变更（⌥⌘↑）", symbol: "arrow.up") { jump(selectedHunk - 1, in: presentation) }
                    .disabled(!actions(presentation).canPreviousChange)
                    .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                Text("\(selectedHunk + 1)/\(presentation.document.hunks.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(SvnDockTheme.secondaryText)
                    .fixedSize()
                SvnDockToolbarIconButton(title: "下一处变更（⌥⌘↓）", symbol: "arrow.down") { jump(selectedHunk + 1, in: presentation) }
                    .disabled(!actions(presentation).canNextChange)
                    .keyboardShortcut(.downArrow, modifiers: [.option, .command])
            }
            Menu {
                Toggle("自动换行", isOn: $wraps)
                Divider()
                Button("放大字号") { fontSize = min(20, fontSize + 1) }.disabled(fontSize >= 20)
                Button("缩小字号") { fontSize = max(10, fontSize - 1) }.disabled(fontSize <= 10)
                Button("恢复 12 pt") { fontSize = 12 }
                Text("当前字号：\(Int(fontSize)) pt")
                Divider()
                Button("复制完整差异") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12)).frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("差异显示选项")
            .help("自动换行、字号与复制完整差异")
        }
    }

    private func actions(_ presentation: DiffPresentation) -> SvnDockDiffActions {
        let navigable = mode != .raw && !presentation.isPreviewLimited
        return SvnDockDiffActions(
            previousChange: { jump(selectedHunk - 1, in: presentation) },
            nextChange: { jump(selectedHunk + 1, in: presentation) },
            canPreviousChange: navigable && selectedHunk > 0,
            canNextChange: navigable && selectedHunk + 1 < presentation.document.hunks.count,
            increaseFont: { fontSize = min(20, fontSize + 1) },
            decreaseFont: { fontSize = max(10, fontSize - 1) }, resetFont: { fontSize = 12 })
    }

    private func jump(_ index: Int, in presentation: DiffPresentation) {
        guard mode != .raw, presentation.document.hunks.indices.contains(index) else { return }
        selectedHunk = index
    }

    private var columnHeaders: some View {
        HStack(spacing: 0) {
            Text(mode == .sideBySide ? oldTitle : "\(oldTitle) → \(newTitle)")
                .frame(maxWidth: .infinity, alignment: .leading)
            if mode == .sideBySide {
                Text(newTitle).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(SvnDockTheme.secondaryText)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 8)
        .frame(height: 23)
        .background(SvnDockTheme.subtleSurface)
    }

    private func notice(_ message: String) -> some View {
        Text(message).font(.system(size: 11)).foregroundStyle(SvnDockTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(SvnDockTheme.subtleSurface)
    }
}

/// Raw patches and local previews retain the same native multiline selection.
struct DiffRawTextView: NSViewRepresentable {
    let text: String
    var fontSize: CGFloat = 12
    var wraps = true

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.textContainer?.lineFragmentPadding = 2
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.setAccessibilityIdentifier("diff.raw")
        view.setAccessibilityLabel("文本预览")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView,
              let manager = view.layoutManager, let container = view.textContainer else { return }
        let changed = view.string != text
        let selection = view.selectedRanges
        let origin = scroll.contentView.bounds.origin
        if changed { view.string = text }
        view.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        view.textColor = NSColor(SvnDockTheme.text)
        view.backgroundColor = NSColor(SvnDockTheme.surface)
        view.isHorizontallyResizable = !wraps
        view.autoresizingMask = wraps ? [.width] : []
        scroll.hasHorizontalScroller = !wraps
        container.widthTracksTextView = wraps
        let width = max(1, scroll.contentSize.width)
        view.setFrameSize(NSSize(width: width, height: max(view.bounds.height, scroll.contentSize.height)))
        container.containerSize = NSSize(width: wraps ? max(1, width - 12) : 1_000_000, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        view.setFrameSize(NSSize(width: wraps ? width : max(width, used.maxX + 12),
                                 height: max(scroll.contentSize.height, used.maxY + 12)))
        if changed { view.scrollToBeginningOfDocument(nil) }
        else {
            view.selectedRanges = selection
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}
