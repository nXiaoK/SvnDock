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
            if theme.isNative {
                List(selection: Binding(get: { model.selectedID }, set: model.select)) {
                    sidebarSection
                }
                .listStyle(.sidebar)
                .accessibilityLabel("工作副本")
            } else {
                VStack(spacing: 2) {
                    sidebarNav
                }
                .padding(.horizontal, DesignMetrics.small)
                .padding(.top, DesignMetrics.small)
                .padding(.bottom, 4)
                List {
                    sidebarSection
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .background(theme.window)
                .accessibilityLabel("工作副本")
            }
            if !theme.isNative {
                sessionSnapshotCard
                    .padding(.horizontal, DesignMetrics.small)
                    .padding(.top, DesignMetrics.small)
            }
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
            .overlay(alignment: .top) {
                if !theme.isNative { Rectangle().fill(theme.line).frame(height: 1) }
            }
        }
        .background(theme.isNative ? Color.clear : theme.window)
        .dropDestination(for: URL.self) { urls, _ in model.addExistingCopies(urls) != nil }
    }

    private var sidebarSection: some View {
        Section {
            ForEach(visibleCopies) { copy in
                let selected = copy.id == model.selectedID
                WorkingCopyRow(copy: copy, selected: selected)
                    .tag(copy.id)
                    .listRowInsets(.init(top: 0, leading: DesignMetrics.small,
                                         bottom: 0, trailing: DesignMetrics.small))
                    .listRowSeparator(.hidden)
                    .onTapGesture {
                        if !theme.isNative { model.select(copy.id) }
                    }
                    .contextMenu { actions(for: copy) }
            }
            .onMove { source, destination in
                model.move(source, to: destination, among: visibleCopies.map(\.id))
            }
        } header: {
            HStack {
                Text("工作副本")
                    .font(theme.eyebrowFont)
                    .tracking(theme.usesMonoEyebrow ? 0.5 : 0)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !theme.isNative {
                    Menu {
                        Button(WorkspaceCopy.add, action: chooseFolders).disabled(!model.canManageCopies)
                        Button(WorkspaceCopy.checkout) { model.presentManagementSheet(.checkout) }.disabled(!model.canCheckout)
                    } label: {
                        DesignIcon("plus", label: "添加工作副本")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private var sidebarNav: some View {
        let selected = model.selected
        let changesCount = selected?.counts?.changes ?? 0
        let conflictsCount = selected?.counts?.conflicts ?? 0
        let activityCount = model.activity.records.count + model.activity.running.count
        navRow(
            title: WorkspaceCopy.changes,
            symbol: "plus.square",
            count: changesCount > 0 ? DesignFormat.count(changesCount) : nil,
            selected: selected?.mode == .changes && !model.activity.isPanelPresented
        ) {
            model.activity.setPanelPresented(false)
            selected?.setMode(.changes)
        }
        .disabled(selected == nil)
        navRow(
            title: WorkspaceCopy.history,
            symbol: "clock",
            count: nil,
            selected: selected?.mode == .history && !model.activity.isPanelPresented
        ) {
            model.activity.setPanelPresented(false)
            selected?.setMode(.history)
        }
        .disabled(selected == nil)
        if conflictsCount > 0 {
            navRow(
                title: "冲突",
                symbol: "exclamationmark.triangle",
                count: DesignFormat.count(conflictsCount),
                countColor: Color(nsColor: .systemRed),
                selected: false
            ) {
                model.activity.setPanelPresented(false)
                selected?.setMode(.changes)
                selected?.changes.revealSection(.conflicts)
            }
        }
        navRow(
            title: "活动",
            symbol: "waveform.path.ecg",
            count: activityCount > 0 ? "本次 \(DesignFormat.count(activityCount))" : nil,
            selected: model.activity.isPanelPresented
        ) {
            model.activity.setPanelPresented(!model.activity.isPanelPresented)
        }
    }

    private func navRow(title: String, symbol: String, count: String?,
                        countColor: Color? = nil, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .frame(width: 16, alignment: .center)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                Spacer(minLength: 0)
                if let count {
                    Text(count)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(countColor ?? .secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(selected ? theme.selection : Color.clear, in: .rect(cornerRadius: max(4, theme.rowRadius)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var sessionSnapshotCard: some View {
        let count = model.activity.restorable.count
        return Button { model.activity.setPanelPresented(true) } label: {
            HStack(spacing: DesignMetrics.small) {
                Image(systemName: "camera")
                    .font(.system(size: 12))
                    .foregroundStyle(count > 0 ? theme.highlight : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(count > 0 ? "会话快照 \(DesignFormat.count(count)) 个" : "会话快照")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary)
                    Text("写操作前自动保存，退出后清除")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(DesignMetrics.small)
            .background(theme.surface2, in: .rect(cornerRadius: theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).strokeBorder(theme.line, lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("打开活动面板查看或恢复会话快照")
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
        Button(WorkspaceCopy.manageSparseChildren) { model.presentManagementSheet(.sparseChildren(copy.id)) }
            .disabled(!model.canManageCopies || !copy.canManageSparseChildren)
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
            if theme.isNative {
                Image(systemName: "folder")
                    .font(.system(size: DesignMetrics.sidebarIconSize))
                    .foregroundStyle(selected ? theme.accent : .secondary)
                    .accessibilityHidden(true)
            } else {
                Text(String(copy.name.prefix(1)).uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(avatarColor, in: .rect(cornerRadius: theme.usesCircularAvatar ? 11 : 6))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: DesignMetrics.groupSpacing) {
                Text(copy.name).font(DesignType.rowTitle).foregroundStyle(Color(nsColor: .labelColor))
                    .truncationMode(.middle)
                Text(WorkspaceCopy.branch(copy.info))
                    .font(theme.isNative ? DesignType.secondary : DesignType.monospacedSecondary)
                    .foregroundStyle(theme.isNative ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(nsColor: .secondaryLabelColor)))
                    .truncationMode(.head)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DesignMetrics.tight) {
                if let incoming = copy.incoming, incoming.count > 0 {
                    CountPill(incoming.pendingRevisions.map(CountPill.Kind.behind) ?? .incoming(incoming.count))
                }
                if let count = copy.counts?.conflicts, count > 0 { CountPill(.conflict(count)) }
                changesPill
            }
        }
        .padding(.horizontal, theme.isNative ? 0 : 6)
        .frame(height: DesignMetrics.sidebarRowHeight)
        .background(
            !theme.isNative && selected ? theme.selection : .clear,
            in: .rect(cornerRadius: max(4, theme.rowRadius))
        )
        .overlay(alignment: .leading) {
            if !theme.isNative && selected && theme.showsSelectionBar {
                RoundedRectangle(cornerRadius: 1)
                    .fill(theme.accent)
                    .frame(width: 2)
                    .padding(.vertical, 6)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("working-copy-\(copy.id.uuidString)")
        .help(tooltip)
    }

    private var avatarColor: Color {
        let palette: [Color] = [
            Color(red: 0x5E / 255, green: 0x6A / 255, blue: 0xD2 / 255),
            Color(red: 0xD9 / 255, green: 0x82 / 255, blue: 0x2B / 255),
            Color(red: 0x2F / 255, green: 0x9E / 255, blue: 0x6E / 255),
            Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x7A / 255),
            Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255),
            Color(red: 0x7C / 255, green: 0x3A / 255, blue: 0xED / 255)
        ]
        let hash = copy.name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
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
