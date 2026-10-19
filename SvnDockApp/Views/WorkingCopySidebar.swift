import AppKit
import SwiftUI

struct WorkingCopySidebar: View {
    @Bindable var store: SvnDockStore
    @State private var query = ""

    private var copies: [SvnDockWorkingCopy] {
        guard !query.isEmpty else { return store.workingCopies }
        return store.workingCopies.filter { $0.name.localizedStandardContains(query) || $0.branchDisplayName.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("工作副本").font(.system(size: 12, weight: .semibold))
                Spacer()
                Menu {
                    Button("添加已有工作副本…") { store.requestDirectoryImport() }
                    Button("从 SVN 仓库检出…") { store.requestCheckout() }
                } label: { Image(systemName: "plus").frame(width: 28, height: 28) }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(store.isInteractionBlocked)
                .help("添加或检出工作副本")
                .accessibilityLabel("添加工作副本")
            }
            .foregroundStyle(SvnDockTheme.secondaryText)
            .padding(.horizontal, 14).frame(height: 38)
            if store.workingCopies.count > 8 {
                TextField("筛选工作副本", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.bottom, 8)
            }
            if store.workingCopies.isEmpty {
                Text("通过 ＋ 添加已有工作副本，或将文件夹拖到这里。")
                    .font(.system(size: 12)).foregroundStyle(SvnDockTheme.secondaryText).padding(16)
                Spacer()
            } else {
                List(selection: $store.selectedWorkingCopyID) {
                    ForEach(copies) { copy in
                        WorkingCopyRow(workingCopy: copy, operation: store.operationsByWorkingCopyID[copy.id],
                                       cancel: store.canCancelActiveOperation(for: copy.id)
                                           ? { store.cancelActiveOperation(for: copy.id) } : nil)
                            .tag(copy.id)
                            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                            .listRowSeparator(.hidden)
                            .contextMenu { workingCopyMenu(copy) }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .disabled(store.isSidebarNavigationBlocked)
            }
            if let error = store.finderIntegrationError {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Finder 集成不可用", systemImage: "exclamationmark.triangle")
                    Button("重试") { Task { await store.retryFinderIntegration() } }
                }
                .font(.system(size: 11)).foregroundStyle(SvnDockTheme.red)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12).help(error)
            }
            if let copy = store.selectedWorkingCopy, let warning = store.metadataWarningsByWorkingCopyID[copy.id] {
                Label("仓库信息刷新失败", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(SvnDockTheme.modified).padding(12).help(warning)
            }
            HStack {
                SettingsLink { Image(systemName: "gearshape").frame(width: 28, height: 28) }
                    .help("设置（⌘,）").accessibilityLabel("设置")
                Spacer()
                Text("\(store.workingCopies.count) 个副本").font(.system(size: 11)).foregroundStyle(SvnDockTheme.secondaryText)
            }
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 6)
        }
        .background(SvnDockTheme.sidebar)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !store.isInteractionBlocked, urls.allSatisfy(\.isFileURL) else { return false }
            Task { await store.registerDroppedWorkingCopies(at: urls) }
            return true
        }
    }

    @ViewBuilder private func workingCopyMenu(_ copy: SvnDockWorkingCopy) -> some View {
        Button("还原文件至指定版本前…") { store.requestFileRestoreImporter(for: copy) }.disabled(store.isInteractionBlocked)
        Button("查看提交历史…") { Task { await store.showHistory(for: copy) } }
        Button("更新") { Task { await store.update(workingCopyIDs: [copy.id]) } }.disabled(store.isInteractionBlocked)
        Divider()
        Button("在 Finder 中显示") { SvnDockFileActions.reveal(copy.rootURL) }
        Button("复制本地路径") { SvnDockFileActions.copy(copy.rootURL.path(percentEncoded: false)) }
        if let url = copy.repositoryURL { Button("复制仓库地址") { SvnDockFileActions.copy(url.absoluteString) } }
        Button("在终端中打开") { NSWorkspace.shared.open([copy.rootURL], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), configuration: .init()) }
        Divider()
        Button("停止管理…", role: .destructive) { store.requestRemoval(of: copy) }.disabled(store.isInteractionBlocked)
    }
}

private struct WorkingCopyRow: View {
    let workingCopy: SvnDockWorkingCopy
    var operation: SvnDockOperationState?
    var cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive").font(.system(size: 19)).foregroundStyle(SvnDockTheme.secondaryText)
            VStack(alignment: .leading, spacing: 3) {
                Text(workingCopy.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(workingCopy.branchDisplayName).font(.system(size: 11)).foregroundStyle(SvnDockTheme.secondaryText).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 0)
            if let operation {
                ProgressView().controlSize(.mini).help(operation.kind.displayName)
                if let cancel {
                    Button(action: cancel) { Image(systemName: "stop.circle").font(.system(size: 13)) }
                        .buttonStyle(.plain).help("停止此副本的操作；已完成的修改不会自动回滚")
                        .accessibilityLabel("停止 " + workingCopy.name + " 的操作")
                }
            }
            if workingCopy.lastRefreshedAt == nil {
                Text("–").foregroundStyle(.secondary).help("本地状态尚未读取")
            } else {
                if workingCopy.counts.conflicts > 0 {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(SvnDockTheme.red)
                }
                let count = workingCopy.counts.changed + workingCopy.counts.unversioned
                if count > 0 { Text(String(count)).font(.system(size: 11, weight: .medium)).monospacedDigit() }
            }
        }
        .frame(height: 48)
        .help((workingCopy.rootURL.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
              + " · \(workingCopy.counts.changed) 个变更，\(workingCopy.counts.conflicts) 个冲突")
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workingCopy." + workingCopy.id.uuidString)
    }
}
