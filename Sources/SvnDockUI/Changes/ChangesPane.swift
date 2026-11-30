import SwiftUI
import SvnDockFeatures

struct ChangesPane: View {
    let copy: WorkingCopyModel
    private var model: ChangesModel { copy.changes }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(WorkspaceCopy.changes, subtitle: summary) { options }
            CopyIssueBanner(copy: copy)
            if model.outline.roots.isEmpty {
                empty
            } else {
                ChangesOutline(model: model, projection: model.outline, phase: model.phase,
                               selection: model.selection, expansion: model.expansion,
                               sectionReveal: model.pendingSectionReveal, workingCopyURL: copy.localURL)
            }
            Color.clear
                .frame(height: DesignMetrics.composerMinimumHeight)
                .overlay(alignment: .top) { Divider() }
                .accessibilityHidden(true)
        }
    }

    private var summary: String? {
        guard let counts = model.counts else { return nil }
        let changes = "\(DesignFormat.count(counts.changes)) 个实际变更"
        guard counts.conflicts > 0 else { return changes }
        return changes + " · \(DesignFormat.count(counts.conflicts)) 个冲突"
    }

    private var options: some View {
        Menu {
            Picker("布局", selection: Binding(get: { model.style }, set: { model.setStyle($0) })) {
                Text("平铺").tag(ChangeViewStyle.flat)
                Text("树形").tag(ChangeViewStyle.tree)
            }
            Toggle("显示已忽略", isOn: Binding(get: { model.showIgnored }, set: model.setShowIgnored))
            Picker("排序", selection: Binding(get: { model.sort }, set: { model.setSort($0) })) {
                Text("按路径").tag(ChangeSortOrder.path)
                Text("按文件名").tag(ChangeSortOrder.name)
            }
        } label: {
            DesignIcon("ellipsis", label: "变更视图选项")
                .font(DesignType.body)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private var empty: some View {
        if !model.outline.filter.isEmpty {
            EmptyState("没有匹配“\(model.outline.filter)”的文件", symbol: "magnifyingglass",
                       actionTitle: "清除筛选", action: { model.setFilter("") })
        } else if model.counts != nil {
            EmptyState("没有本地更改", symbol: "checkmark.circle")
        } else if model.phase == .failed {
            EmptyState("无法读取变更", symbol: "exclamationmark.triangle",
                       actionTitle: WorkspaceCopy.refresh, action: copy.requestRefresh)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("正在读取变更")
        }
    }
}

extension ChangeSectionKind {
    var title: String {
        switch self {
        case .conflicts: "冲突"
        case .changes: "变更"
        case .lineEndings: "仅换行符不同"
        case .unversioned: "未纳管"
        case .missing: "缺失"
        case .ignored: "已忽略"
        }
    }
}
