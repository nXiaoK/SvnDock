import AppKit
import SwiftUI

struct StatusListView: View {
    @Bindable var store: SvnDockStore
    @Environment(\.openWindow) private var openWindow
    @State private var collapsedPaths = Set<String>()
    @State private var compactDirectories = true
    @State private var showsFlatList = false
    @State private var hidesConflictNotice = false
    @State private var hidesMissingNotice = false

    private var counts: [SvnDockStatusFilter: Int] {
        [.all: store.entries.count, .changed: store.statusCounts.changed,
         .conflicts: store.statusCounts.conflicts, .unversioned: store.statusCounts.unversioned,
         .ignored: store.ignoredEntries.count]
    }

    var body: some View {
        VStack(spacing: 0) {
            filterToolbar
            Divider()
            notices
            listContent
            footer
        }
        .background(SvnDockTheme.surface)
        .onChange(of: store.selectedWorkingCopyID) {
            collapsedPaths = []
            hidesConflictNotice = false
            hidesMissingNotice = false
        }
        .onChange(of: store.statusFilter) { collapsedPaths = []; store.selectedPresentationGroupPath = nil }
        .onChange(of: store.searchQuery) { collapsedPaths = []; store.selectedPresentationGroupPath = nil }
        .onChange(of: showsFlatList) { store.selectedPresentationGroupPath = nil }
        .onChange(of: compactDirectories) { store.selectedPresentationGroupPath = nil }
        .onChange(of: store.statusListPresentation.revision) {
            if let path = store.selectedPresentationGroupPath,
               !store.statusListPresentation.tree(compact: compactDirectories).directoryPaths.contains(path) {
                store.selectedPresentationGroupPath = nil
            }
        }
    }

    private var filterToolbar: some View {
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                SvnDockSegmentedControl(values: SvnDockStatusFilter.allCases, selection: $store.statusFilter) {
                    let count = counts[$0, default: 0]
                    return $0.displayName + ($0 == .ignored && !store.hasLoadedIgnoredEntries ? "" : " \(count)")
                }
                Menu {
                    Picker("状态筛选", selection: $store.statusFilter) {
                        ForEach(SvnDockStatusFilter.allCases) { Text($0.displayName).tag($0) }
                    }
                } label: { Text(store.statusFilter.displayName + " \(counts[store.statusFilter, default: 0])") }
            }
            Spacer(minLength: 0)
            Menu {
                Picker("差异筛选", selection: $store.differenceFilter) {
                    ForEach(SvnDockDifferenceFilter.allCases) { Text($0 == .all ? "差异：全部" : $0.displayName).tag($0) }
                }
                .disabled(store.statusFilter == .ignored)
                if store.uncheckedDifferenceCount > 0 {
                    Button("重试未确认差异") { store.retryDifferenceClassification() }
                }
                Divider()
                Toggle("平铺列表", isOn: $showsFlatList)
                Toggle("合并连续的空目录", isOn: $compactDirectories)
                    .disabled(showsFlatList)
                Button("展开已载入的目录") { collapsedPaths = [] }
                Button("全部收起") {
                    collapsedPaths = store.statusListPresentation.tree(compact: compactDirectories).directoryPaths
                }
                Toggle("显示缺失明细", isOn: $store.showsMissingDetails)
                Divider()
                Button("推荐忽略项…") { store.requestIgnoreRecommendations() }
                    .disabled(store.isInteractionBlocked)
            } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("差异筛选、树形显示和忽略规则")
            .accessibilityLabel("列表显示选项")
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
    }

    @ViewBuilder private var notices: some View {
        if store.differenceFilter != .all && store.statusFilter != .ignored {
            HStack(spacing: 6) {
                Text(store.differenceFilter.displayName)
                if store.isCheckingDifferences { ProgressView().controlSize(.mini) }
                Text("隐藏 \(store.hiddenDifferenceCount) 项")
                Spacer(minLength: 0)
                Button("清除筛选") { store.differenceFilter = .all }.buttonStyle(.borderless)
            }
            .font(.system(size: 11)).padding(.horizontal, 10).frame(height: 28)
            .foregroundStyle(SvnDockTheme.secondaryText)
        }
        if !hidesConflictNotice && store.statusCounts.conflicts > 0 && store.statusFilter != .ignored {
            SvnDockBanner(message: "\(store.statusCounts.conflicts) 个冲突未解决", tint: SvnDockTheme.red,
                          dismiss: { hidesConflictNotice = true }) {
                Button("审阅…") { store.requestResolveAllConflicts() }.disabled(store.isInteractionBlocked)
                Button("筛选") { store.showConflicts() }
            }
        }
        if !hidesMissingNotice && store.missingEntryCount > 0 && store.statusFilter != .ignored {
            SvnDockBanner(message: "\(store.missingEntryCount) 个项目在本地缺失", dismiss: { hidesMissingNotice = true }) {
                Menu("处理…") {
                    if store.missingVersionedCount > 0 {
                        Button("标记已纳管缺失项目为删除…") { store.requestMissingDeletion(allMissing: true) }
                    }
                    if store.missingAdditionCount > 0 {
                        Button("清理缺失的添加记录…") { store.requestMissingAdditionCleanup(allMissing: true) }
                    }
                    Toggle("显示缺失明细", isOn: $store.showsMissingDetails)
                }.disabled(store.isInteractionBlocked)
            }
        }
        if let entry = store.finderTargetOutsideChangeList, store.statusFilter == .all, store.searchQuery.isEmpty {
            Button {
                store.selectedEntryIDs = [entry.id]
                store.inspectorTab = .diff
            } label: {
                Label("Finder 所选项目：" + entry.relativePath, systemImage: "cursorarrow")
                    .lineLimit(1).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8).contentShape(Rectangle())
            }.buttonStyle(.plain).help(entry.relativePath)
        }
    }

    @ViewBuilder private var listContent: some View {
        if store.selectedWorkingCopy == nil {
            SvnDockEmptyState(symbol: "sidebar.left", title: "选择工作副本", message: "从左侧选择工作副本以查看本地状态。")
        } else if let message = store.statusRecoveryMessage {
            SvnDockEmptyState(symbol: "exclamationmark.triangle", title: "本地状态待确认", message: message,
                              actionTitle: "重新读取状态") { Task { await store.reloadSelectedWorkingCopy() } }
        } else if store.statusFilter == .ignored && store.isLoadingIgnoredEntries {
            ProgressView("正在读取已忽略项目…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.statusFilter == .ignored, let error = store.ignoredEntriesError {
            SvnDockEmptyState(symbol: "exclamationmark.triangle", title: "读取忽略项失败", message: error,
                              actionTitle: "重试") { store.retryIgnoredEntries() }
        } else if store.statusFilter == .ignored && !store.hasLoadedIgnoredEntries {
            SvnDockEmptyState(symbol: "eye.slash", title: "忽略项尚未读取", message: "按需读取匹配 SVN 忽略规则的项目。",
                              actionTitle: "读取已忽略项目") { store.loadIgnoredEntriesIfNeeded() }
        } else if !store.hasLoadedStatus, let id = store.selectedWorkingCopyID, store.operationsByWorkingCopyID[id] != nil {
            ProgressView("正在读取本地状态…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.displayedEntries.isEmpty && !store.statusListPresentation.isBuilding {
            SvnDockEmptyState(symbol: store.entries.isEmpty ? "checkmark.circle" : "line.3.horizontal.decrease.circle",
                              title: store.hasLoadedStatus ? "没有匹配的项目" : "本地状态尚未读取",
                              message: store.hasLoadedStatus ? "工作副本没有此类变更，或当前筛选没有匹配项目。" : "请刷新以确认本地状态。")
        } else {
            StatusOutlineView(tree: store.statusListPresentation.tree(compact: compactDirectories),
                              revision: store.statusListPresentation.revision * 4 + (compactDirectories ? 1 : 0) + (showsFlatList ? 2 : 0),
                              isFlat: showsFlatList, selectedIDs: $store.selectedEntryIDs,
                              presentationGroupPath: $store.selectedPresentationGroupPath, collapsedPaths: $collapsedPaths,
                              canExpand: store.canExpandDirectory,
                              expand: { entry in
                                  if store.canExpandDirectory(entry) && !store.isDirectoryExpanded(entry) {
                                      store.toggleDirectoryExpansion(for: entry)
                                  }
                              }, directoryNotice: directoryNotice, open: openDiffWindow, menu: contextMenu)
            .disabled(store.isReadOnlyInteractionBlocked)
        }
    }

    private func directoryNotice(_ entry: SvnDockStatusEntry) -> (String, (() -> Void)?)? {
        if store.isLoadingDirectory(entry) { return ("正在读取目录…", nil) }
        if let error = store.directoryError(for: entry) { return ("读取失败，双击重试：" + error, { store.retryDirectoryLoad(for: entry) }) }
        if store.hasMoreDirectoryChildren(for: entry) {
            return ("双击再显示 \(store.remainingDirectoryChildCount(for: entry)) 项", { store.showMoreDirectoryChildren(for: entry) })
        }
        return nil
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("\(store.filteredEntryCount) 项")
            if store.isFilteringStatusEntries || store.statusListPresentation.isBuilding { ProgressView().controlSize(.mini) }
            Spacer()
            if store.selectedPresentationGroupPath != nil {
                Text("目录分组").help("此目录只用于导航，请选择文件或真实目录执行 SVN 操作。")
            } else if !store.selectedEntryIDs.isEmpty { Text("已选择 \(store.selectedEntryIDs.count) 项") }
        }
        .font(.system(size: 11)).foregroundStyle(SvnDockTheme.secondaryText)
        .padding(.horizontal, 12).frame(height: 28).background(SvnDockTheme.subtleSurface)
    }

    private func contextMenu(for entry: SvnDockStatusEntry) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let selection = StatusActionSelection.context(for: entry, selectedEntries: store.selectedEntries,
                                                      selectedEntryIDs: store.selectedEntryIDs)
        let multiple = selection.entries.count > 1
        func add(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
            let target = StatusMenuAction(action)
            let item = NSMenuItem(title: title, action: #selector(StatusMenuAction.invoke(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = target
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let writable = !store.isInteractionBlocked
        if !selection.addableEntries.isEmpty {
            add(selection.addActionTitle, enabled: writable) {
                store.selectedEntryIDs = selection.entryIDs
                let ids = Set(selection.addableEntries.map(\.id))
                Task { await store.addSelectedEntries(entryIDs: ids) }
            }
        }
        if !selection.revertibleEntries.isEmpty {
            add("还原 \(selection.countLabel(selection.revertibleEntries.count))…", enabled: writable) {
                store.selectedEntryIDs = selection.entryIDs
                store.requestRevertConfirmation()
            }
        }
        if selection.entries.contains(where: { $0.status == .conflicted }) {
            add("审阅所选冲突…", enabled: writable) { store.requestResolveConfirmation(for: entry, preserveSelection: true) }
        }
        if entry.isMissingVersioned {
            add("标记所选缺失项目为 SVN 删除…", enabled: store.canScheduleMissingDeletion(for: entry)) {
                store.requestMissingDeletion(for: entry)
            }
        }
        if entry.isMissingScheduledAddition {
            add("清理缺失的添加记录…", enabled: store.canCleanupMissingAdditions(for: entry)) {
                store.requestMissingAdditionCleanup(for: entry)
            }
        }
        if entry.status == .added {
            add("取消添加…", enabled: writable) { store.requestUnscheduleAddConfirmation(for: entry) }
        }
        if !selection.ignorableEntries.isEmpty {
            add("按名称忽略所选未纳管项目…", enabled: writable) { store.requestIgnoreConfirmation(for: selection.ignorableEntries, mode: .name) }
            if !selection.extensionIgnorableEntries.isEmpty {
                add("按扩展名忽略所选未纳管项目…", enabled: writable) {
                    store.requestIgnoreConfirmation(for: selection.extensionIgnorableEntries, mode: .fileExtension)
                }
            }
        }
        if entry.status == .ignored {
            add("取消忽略…", enabled: writable && !store.isLoadingIgnoredEntries) { Task { await store.requestIgnoreRemoval(for: entry) } }
        }
        menu.addItem(.separator())
        if entry.nodeKind == .file && ![.unversioned, .ignored, .missing, .external].contains(entry.status) {
            add("在窗口中查看差异") { openDiffWindow(entry) }
        }
        if entry.status != .unversioned && entry.status != .ignored {
            if entry.nodeKind == .file {
                add("还原此文件至指定版本前…", enabled: writable) { store.requestFileRestore(for: entry) }
            }
            add("查看此项目的提交历史…") {
                store.selectedEntryIDs = [entry.id]
                Task { await store.showHistoryForSelection() }
            }
        }
        if multiple {
            let item = NSMenuItem(title: "以下操作针对：" + entry.fileName, action: nil, keyEquivalent: "")
            menu.addItem(item)
        }
        add("推荐忽略项…", enabled: writable) { store.requestIgnoreRecommendations() }
        add("在 Finder 中显示") {
            if let root = store.selectedWorkingCopy?.rootURL { SvnDockFileActions.reveal(root.appending(path: entry.relativePath)) }
        }
        add("复制相对路径") { SvnDockFileActions.copy(entry.relativePath) }
        return menu
    }

    private func openDiffWindow(_ entry: SvnDockStatusEntry) {
        guard entry.nodeKind == .file, ![.unversioned, .ignored, .missing, .external].contains(entry.status) else { return }
        store.selectedEntryIDs = [entry.id]
        openWindow(value: SvnDockDiffRequest(workingCopyID: entry.workingCopyID, relativePath: entry.relativePath))
    }
}

@MainActor
private final class StatusMenuAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke(_ sender: NSMenuItem) { action() }
}
