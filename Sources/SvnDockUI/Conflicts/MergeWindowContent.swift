import AppKit
import SwiftUI
import SvnDockFeatures

struct MergeWindowContent: View {
    let copy: WorkingCopyModel
    private var model: MergeModel { copy.merge }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            headers
            Divider()
            ZStack {
                if let layout = model.layoutDisplay {
                    MergeGrid(display: layout, model: model, loading: model.display == nil,
                              freeEdit: model.freeEdit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if model.display == nil {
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
        .background(DesignColor.canvas)
        .background {
            MergeWindowCaption(title: MergeCopy.title(model.path), subtitle: [copy.name,
                model.details?.sources.first.map(ConflictCopy.origin)].compactMap { $0 }.joined(separator: " · "))
                .frame(width: 0, height: 0)
        }
        .alert(model.confirmation == .close ? "放弃未保存的解决决定？" : "放弃自由编辑的更改？",
               isPresented: Binding(get: { model.confirmation != nil }, set: { _ in })) {
            Button("放弃更改", role: .destructive, action: model.confirmDiscard)
            Button("取消", role: .cancel, action: model.cancelConfirmation)
        } message: {
            Text(model.confirmation == .close ? "未保存的更改将丢失。" : "返回按块解决后，将保留原有的块决定。")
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
            .disabled(model.display == nil || model.blockEdit != nil)
        }
        .font(DesignType.toolbar.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.toolbarHeight)
        .background(DesignColor.paneChrome)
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
        DesignColor.paneChrome.frame(width: DesignMetrics.mergeGutterWidth)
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
            Spacer(minLength: 0)
            Button(MergeCopy.allMine) { model.resolveAll(with: .mine) }
                .disabled(!model.canChooseBlocks || model.conflictCount == 0)
            Button(MergeCopy.allTheirs) { model.resolveAll(with: .theirs) }
                .disabled(!model.canChooseBlocks || model.conflictCount == 0)
            Divider().frame(height: DesignMetrics.chipHeight)
            Button("取消", action: model.requestClose).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.mergeFooterHeight)
        .background(DesignColor.paneChrome)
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> MergeSurface { MergeSurface() }

    func updateNSView(_ surface: MergeSurface, context: Context) {
        let change: (String) -> Void = { [weak model] in model?.setFreeText($0) }
        surface.showFreeEdit(freeEdit, onChange: change)
        if loading { surface.grid.beginLoad() }
        else if freeEdit == nil {
            surface.grid.present(display, from: model, fontSize: 12,
                                 theme: .init(dark: scheme == .dark, increased: contrast == .increased))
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
}
