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
                    MergeGrid(display: layout, model: model, loading: model.display == nil)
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
        .navigationTitle(MergeCopy.title(model.path))
        .navigationSubtitle([copy.name, model.details?.sources.first.map(ConflictCopy.origin)].compactMap { $0 }
            .joined(separator: " · "))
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
                .disabled(model.conflictCount == 0)
            Button(MergeCopy.allTheirs) { model.resolveAll(with: .theirs) }
                .disabled(model.conflictCount == 0)
            Divider().frame(height: DesignMetrics.chipHeight)
            Button("取消", action: model.close).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.mergeFooterHeight)
        .background(DesignColor.paneChrome)
    }
}

private struct MergeGrid: NSViewRepresentable {
    let display: MergeDisplay
    let model: MergeModel
    let loading: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> AlignedTextGridView { AlignedTextGridView() }

    func updateNSView(_ grid: AlignedTextGridView, context: Context) {
        if loading { grid.beginLoad() }
        else { grid.present(display, from: model, fontSize: 12, theme: .init(dark: scheme == .dark, increased: contrast == .increased)) }
    }
}

enum MergeCopy {
    static let previous = "上一处冲突"
    static let next = "下一处冲突"
    static let allMine = "全部采用我的"
    static let allTheirs = "全部采用他们的"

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
