import AppKit
import SwiftUI
import SvnDockFeatures

struct WorkingCopySidebar: View {
    let model: AppModel
    let chooseFolders: () -> Void
    @State private var query = ""
    @Environment(\.svndockTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            if model.workingCopies.count > 8 {
                TextField("筛选工作副本", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, DesignMetrics.normal)
                    .padding(.vertical, DesignMetrics.small)
            }
            List(selection: Binding(get: { model.selectedID }, set: model.select)) {
                Section {
                    ForEach(visibleCopies) { copy in
                        WorkingCopyRow(copy: copy, selected: copy.id == model.selectedID)
                            .tag(copy.id)
                            .listRowInsets(.init(top: 0, leading: DesignMetrics.small,
                                                 bottom: 0, trailing: DesignMetrics.small))
                            .listRowSeparator(.hidden)
                            .contextMenu { actions(for: copy) }
                    }
                    .onMove { source, destination in
                        model.move(source, to: destination, among: visibleCopies.map(\.id))
                    }
                } header: {
                    Text("工作副本")
                        .font(DesignType.secondaryHeading)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(theme.isNative ? .automatic : .hidden)
            .background(theme.isNative ? Color.clear : theme.window)
            .accessibilityLabel("工作副本")
            HStack {
                Menu {
                    Button(WorkspaceCopy.add, action: chooseFolders).disabled(!model.canManageCopies)
                    Button(WorkspaceCopy.checkout) { model.presentManagementSheet(.checkout) }.disabled(!model.canCheckout)
                } label: {
                    DesignIcon("plus", label: "添加工作副本")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer()
                Button(WorkspaceCopy.updateAll) { model.updateAll() }
                    .disabled(model.workingCopies.isEmpty || model.isUpdatingAll)
            }
            .buttonStyle(.borderless)
            .font(DesignType.toolbar)
            .padding(.horizontal, DesignMetrics.normal)
            .padding(.vertical, DesignMetrics.small)
        }
        .dropDestination(for: URL.self) { urls, _ in model.addExistingCopies(urls) != nil }
    }

    private var visibleCopies: [WorkingCopyModel] {
        guard model.workingCopies.count > 8, !query.isEmpty else { return model.workingCopies }
        return model.workingCopies.filter { $0.name.localizedStandardContains(query)
            || WorkspaceCopy.branch($0.info).localizedStandardContains(query) }
    }

    @ViewBuilder
    private func actions(for copy: WorkingCopyModel) -> some View {
        Button(WorkspaceCopy.update) { copy.update() }.disabled(!copy.canUpdate)
        Button(WorkspaceCopy.checkServer) { copy.checkServer() }
        Button("查看历史") {
            model.select(copy.id)
            copy.setMode(.history)
        }
        Divider()
        CopyLocationActions(model: model, copy: copy, includeLocalPath: true)
        Divider()
        Button(WorkspaceCopy.rename) { model.presentManagementSheet(.rename(copy.id)) }
            .disabled(!model.canManageCopies)
        Button(WorkspaceCopy.stopManaging) { model.presentManagementSheet(.stopManaging(copy.id)) }
            .disabled(!model.canManageCopies || !copy.canStopManaging)
    }
}

private struct WorkingCopyRow: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    let selected: Bool

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            Image(systemName: "folder")
                .font(.system(size: DesignMetrics.sidebarIconSize))
                .foregroundStyle(selected ? theme.accent : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignMetrics.groupSpacing) {
                Text(copy.name).font(DesignType.rowTitle).foregroundStyle(Color(nsColor: .labelColor))
                    .truncationMode(.middle)
                Text(WorkspaceCopy.branch(copy.info)).font(DesignType.secondary).foregroundStyle(.secondary)
                    .truncationMode(.head)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DesignMetrics.tight) {
                if let incoming = copy.incoming, incoming.count > 0 { CountPill(.incoming(incoming.count)) }
                if let count = copy.counts?.conflicts, count > 0 { CountPill(.conflict(count)) }
                changesPill
            }
        }
        .frame(height: DesignMetrics.sidebarRowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("working-copy-\(copy.id.uuidString)")
        .help(tooltip)
    }

    private var changesPill: some View {
        let busy = copy.isRefreshing || copy.isCheckingServer || copy.operation != nil
        let count = copy.counts.map { CountPill.Kind.count($0.changes) } ?? .unread
        return ZStack(alignment: .trailing) {
            CountPill(count).opacity(busy ? 0 : 1).accessibilityHidden(busy)
            OperationSpinner(running: busy)
                .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
                .accessibilityLabel("正在执行操作")
                .accessibilityHidden(!busy)
        }
    }

    private var tooltip: String {
        guard let count = copy.counts?.lineEndings, count > 0 else { return copy.name }
        return "另有 \(DesignFormat.count(count)) 个文件仅换行符不同"
    }
}
