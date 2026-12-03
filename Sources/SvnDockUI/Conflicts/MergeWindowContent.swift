import AppKit
import SwiftUI
import SvnDockFeatures

struct MergeWindowContent: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    private var model: MergeModel { copy.merge }

    var body: some View {
        VStack(spacing: 0) {
            if let progress = model.conflictProgress {
                Banner(.info, "第 \(progress.current) / \(progress.total) 类冲突 · 最后一步统一保存")
                    .accessibilityIdentifier("mixed-conflict-progress")
            }
            if model.otherConflict == nil {
                toolbar
                Divider()
            }
            if let problem = model.saveProblem {
                Banner(.warning, MergeCopy.saveProblem(problem))
                    .accessibilityIdentifier("merge-save-problem")
            }
            if model.otherConflict == nil {
                headers
                Divider()
            }
            ZStack {
                if let layout = model.layoutDisplay {
                    MergeGrid(display: layout, model: model, loading: model.display == nil,
                              freeEdit: model.freeEdit, options: copy.comparisonOptions)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(model.display != nil)
                        .accessibilityHidden(model.display == nil)
                }
                if let other = model.otherConflict {
                    OtherConflictPane(content: other, model: model)
                } else if model.display == nil {
                    if let issue = model.issue {
                        EmptyState("无法打开合并文档", symbol: "exclamationmark.triangle",
                                   description: IssueCopy.message(issue), actionTitle: "重试", action: { model.reload() })
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityLabel("正在读取冲突")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: DesignMetrics.windowMinimum.width, minHeight: DesignMetrics.windowMinimum.height)
        .background(theme.canvas)
        .background {
            MergeWindowCaption(title: MergeCopy.title(model.path), subtitle: [copy.name,
                model.details?.sources.first.map(ConflictCopy.origin)].compactMap { $0 }.joined(separator: " · "))
                .frame(width: 0, height: 0)
        }
        .alert(confirmationTitle, isPresented: Binding(get: { model.confirmation != nil }, set: { _ in })) {
            Button(model.confirmation == .removeTreeFile ? "删除本地文件" : "放弃更改", role: .destructive) {
                if model.confirmation == .removeTreeFile { copy.confirmTreeConflictDeletion() }
                else { model.confirmDiscard() }
            }
            Button("取消", role: .cancel, action: model.cancelConfirmation)
        } message: {
            Text(confirmationMessage)
        }
    }

    private var confirmationTitle: String {
        switch model.confirmation {
        case .close: "放弃未保存的解决决定？"
        case .removeTreeFile: "删除此文件的本地内容？"
        case .leaveFreeEditing, nil: "放弃自由编辑的更改？"
        }
    }

    private var confirmationMessage: String {
        switch model.confirmation {
        case .close: "未保存的更改将丢失。"
        case .removeTreeFile: "此路径的本地文件连同你的修改将从磁盘移除，无法撤销。重新加入仓库的记录也将撤销。"
        case .leaveFreeEditing, nil: "返回按块解决后，将保留原有的块决定。"
        }
    }

    private var toolbar: some View {
        HStack(spacing: DesignMetrics.small) {
            Spacer(minLength: 0)
            if model.display != nil {
                Text("已自动合并 \(DesignFormat.count(model.automaticCount)) 处")
                Text("已解决 \(DesignFormat.count(model.resolvedCount)) / \(DesignFormat.count(model.conflictCount))")
                Label("剩余 \(DesignFormat.count(model.remainingCount)) 处冲突",
                      systemImage: model.remainingCount == 0 ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(.primary)
            }
            HStack(spacing: DesignMetrics.tight) {
                Button { model.navigate(-1) } label: { DesignIcon("chevron.up", label: MergeCopy.previous) }
                    .disabled(!model.canNavigate(-1))
                Button { model.navigate(1) } label: { DesignIcon("chevron.down", label: MergeCopy.next) }
                    .disabled(!model.canNavigate(1))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            Picker("解决方式", selection: Binding(get: { model.mode }, set: model.setMode)) {
                Text("按块解决").tag(MergeModel.Mode.blocks)
                Text("自由编辑").tag(MergeModel.Mode.free)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(!model.isEditable || model.display == nil || model.blockEdit != nil)
        }
        .font(DesignType.toolbar.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.toolbarHeight)
        .background(theme.paneChrome)
    }

    private var headers: some View {
        HStack(spacing: 0) {
            header("我的", detail: "工作副本中的本地修改")
            gutterHeader
            header("结果", detail: model.path.map { "将写入 " + $0.name })
            gutterHeader
            header("他们的", detail: model.details?.sources.first?.incomingRevision.map { "仓库 " + DesignFormat.revision($0) })
            Color.clear.frame(width: DesignMetrics.compareRulerWidth)
        }
        .frame(height: DesignMetrics.comparePaneHeaderHeight)
    }

    private var gutterHeader: some View {
        theme.paneChrome.frame(width: DesignMetrics.mergeGutterWidth)
    }

    private func header(_ title: String, detail: String?) -> some View {
        HStack(spacing: DesignMetrics.small) {
            Text(title).font(DesignType.secondaryHeading).fixedSize()
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(DesignType.secondary).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, DesignMetrics.normal)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: DesignMetrics.small) {
            if let format = model.outputFormat {
                Text(MergeCopy.format(format)).font(DesignType.secondary).foregroundStyle(.secondary)
            }
            if model.isSaving {
                OperationSpinner(running: true)
                    .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
                    .accessibilityLabel("正在保存合并结果")
            }
            Spacer(minLength: 0)
            if model.otherConflict == nil {
                Button(MergeCopy.allMine) { model.resolveAll(with: .mine) }
                    .disabled(!model.canChooseBlocks || model.conflictCount == 0)
                Button(MergeCopy.allTheirs) { model.resolveAll(with: .theirs) }
                    .disabled(!model.canChooseBlocks || model.conflictCount == 0)
                Divider().frame(height: DesignMetrics.chipHeight)
            }
            Button("取消", action: model.requestClose).keyboardShortcut(.cancelAction)
                .disabled(model.isSaving)
            Button(MergeCopy.saveTitle(model)) { copy.saveConflict() }
                .buttonStyle(.borderedProminent)
                .disabled(!copy.canSaveConflict)
                .accessibilityIdentifier("save-merge")
        }
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.mergeFooterHeight)
        .background(theme.paneChrome)
    }
}

private struct MergeWindowCaption: NSViewRepresentable {
    let title: String
    let subtitle: String

    func makeNSView(context: Context) -> CaptionView { CaptionView() }

    func updateNSView(_ view: CaptionView, context: Context) {
        view.caption = (title, subtitle)
        view.updateWindow()
    }

    final class CaptionView: NSView {
        var caption = ("", "")

        override func viewDidMoveToWindow() { updateWindow() }

        func updateWindow() {
            if let window, window.title != caption.0 || window.subtitle != caption.1 {
                window.title = caption.0
                window.subtitle = caption.1
            }
        }
    }
}

private struct MergeGrid: NSViewRepresentable {
    let display: MergeDisplay
    let model: MergeModel
    let loading: Bool
    let freeEdit: MergeModel.FreeEdit?
    let options: ComparisonOptions
    @Environment(\.colorScheme) private var scheme
    @Environment(\.svndockTheme) private var theme
    @UsesIncreasedContrast private var increasedContrast

    func makeNSView(context: Context) -> MergeSurface { MergeSurface() }

    func updateNSView(_ surface: MergeSurface, context: Context) {
        let change: ((String) -> Void)? = model.isEditable ? { [weak model] in model?.setFreeText($0) } : nil
        surface.showFreeEdit(freeEdit, onChange: change)
        if loading { surface.grid.beginLoad() }
        else if freeEdit == nil {
            surface.grid.present(display, from: model, fontSize: options.fontSize,
                                 theme: .init(dark: scheme == .dark, increased: increasedContrast, design: theme),
                                 font: options.codeFont, tabWidth: options.tabWidth)
        }
    }
}

@MainActor
private final class MergeSurface: NSView {
    let grid = AlignedTextGridView()
    private var free: FreeMergePanes?
    private var presentation: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        grid.autoresizingMask = [.width, .height]
        addSubview(grid)
    }

    required init?(coder: NSCoder) { nil }

    func showFreeEdit(_ value: MergeModel.FreeEdit?, onChange: ((String) -> Void)?) {
        presentation?.cancel()
        guard let value else {
            if let free, !free.isHidden {
                free.isHidden = true
                grid.isHidden = false
            }
            return
        }
        if let free {
            let wasHidden = free.isHidden
            free.update(value, onChange: onChange)
            free.isHidden = false
            grid.isHidden = true
            if wasHidden { free.focusResult() }
        } else {
            // Attach the native editors once the hosting view has finished the update transaction.
            presentation = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let panes = FreeMergePanes()
                panes.setAccessibilityIdentifier("merge-free-edit")
                panes.frame = bounds
                panes.autoresizingMask = [.width, .height]
                panes.update(value, onChange: onChange)
                addSubview(panes)
                free = panes
                grid.isHidden = true
                panes.focusResult()
            }
        }
    }
}

enum MergeCopy {
    static let previous = "上一处冲突"
    static let next = "下一处冲突"
    static let allMine = "全部采用我的"
    static let allTheirs = "全部采用他们的"
    static let edit = "编辑…"
    static let save = "保存并标记为已解决"
    static let retryMark = "重试标记为已解决"

    @MainActor static func saveTitle(_ model: MergeModel) -> String {
        if model.hasWrittenResult { return retryMark }
        if model.hasMoreConflictCategories { return "继续处理下一类" }
        return model.otherConflict == nil ? save : "应用并标记为已解决"
    }

    static func format(_ format: MergeOutputFormat) -> String {
        let encoding = CompareCopy.encoding(format.encoding)
        let ending = switch format.lineEnding {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case nil: "沿用我的换行符"
        }
        return encoding + " · " + ending + (format.usesRepositoryLineEnding ? "（沿用仓库）" : "")
    }

    static func saveProblem(_ problem: MergeSaveProblem) -> String {
        switch problem {
        case .conflictMarkers: "结果中仍有冲突标记。请删除它们后再保存。"
        case .cannotEncode: "结果包含无法用原编码保存的字符。"
        case .changedOnDisk: "工作文件或冲突副本已在磁盘上更改。请重新打开冲突。"
        case .command(let issue): issue.map(IssueCopy.message) ?? "无法保存合并结果。"
        case .writtenNeedsMark(let issue):
            "内容已是合并结果，还需要标记已解决。" + (issue.map { " " + IssueCopy.message($0) } ?? "")
        }
    }

    static func title(_ path: ChangePath?) -> String {
        path.map { "解决冲突 — " + $0.name } ?? "解决冲突"
    }

    static func choice(_ choice: MergeChoice) -> String {
        switch choice {
        case .mine: "采用我的"
        case .theirs: "采用他们的"
        case .mineThenTheirs: "两者（我的在前）"
        case .theirsThenMine: "两者（他们的在前）"
        }
    }

    static func shortcut(_ choice: MergeChoice) -> KeyboardShortcut? {
        switch choice {
        case .mine: KeyboardShortcut("1")
        case .theirs: KeyboardShortcut("2")
        case .mineThenTheirs: KeyboardShortcut("3")
        case .theirsThenMine: nil
        }
    }
}
