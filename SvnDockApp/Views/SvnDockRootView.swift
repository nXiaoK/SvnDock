import AppKit
import SwiftUI

import UniformTypeIdentifiers

struct SvnDockRootView: View {
    @Bindable var store: SvnDockStore

    @State private var isRemoteStatusPresented = false
    @State private var showsWorkingCopyInfo = false
    @State private var showsOperationRecords = false
    @State private var fileWatcher = WorkingCopyWatcher()
    @AppStorage("workspace.automaticLocalRefresh") private var automaticLocalRefresh = false

    private struct WatcherID: Equatable {
        let copyID: UUID?
        let enabled: Bool
    }

    var body: some View {
        workspaceWithLifecycle
            .modifier(PresentationLifecycleModifier(store: store))
            .modifier(WorkingCopyImportModifier(store: store))
            .modifier(PrimaryPresentationsModifier(store: store))
            .modifier(WorkingCopyConfirmationsModifier(store: store))
        .modifier(FileRestorePresentationModifier(store: store))
        .modifier(UnscheduleAddPresentationModifier(store: store))
        .modifier(IgnoreRemovalPresentationModifier(store: store))
        .modifier(IgnoreRecommendationsPresentationModifier(store: store))
        .modifier(MissingDeletionPresentationModifier(store: store))
    }

    private var workspaceWithLifecycle: some View {
        workspace
        .task { await store.startIfNeeded() }
        .task(id: WatcherID(copyID: store.selectedWorkingCopyID, enabled: automaticLocalRefresh)) { configureWatcher() }
        .onDisappear { fileWatcher.stop() }
        .onChange(of: store.ignoredEntries) { updateWatcherExclusions() }
        .onChange(of: store.isInteractionBlocked) { _, blocked in
            if !blocked && automaticLocalRefresh {
                fileWatcher.retryIfNeeded()
                store.loadIgnoredEntriesIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard automaticLocalRefresh, let copy = store.selectedWorkingCopy,
                  Date().timeIntervalSince(copy.lastRefreshedAt ?? .distantPast) > 15 else { return }
            Task { await store.refreshSelectedWorkingCopyInBackground() }
        }
        .onChange(of: store.selectedWorkingCopyID) {
            isRemoteStatusPresented = false
            let selectedID = store.selectedWorkingCopyID
            Task { await store.selectedWorkingCopyDidChange(to: selectedID) }
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            if automaticLocalRefresh, let warning = fileWatcher.warning ?? store.backgroundRefreshWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(SvnDockTheme.modified)
                    .lineLimit(1).help(warning).padding(.horizontal, 12).frame(height: 28)
            }
            HSplitView {
                WorkingCopySidebar(store: store)
                    .frame(minWidth: 200, idealWidth: 232, maxWidth: 260)
                VStack(spacing: 0) {
                    HSplitView {
                        StatusListView(store: store)
                            .frame(minWidth: 300, idealWidth: 370, maxWidth: 560)
                        InspectorView(store: store)
                            .frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 760, maxWidth: .infinity, maxHeight: .infinity)
            }
            SvnDockTransferProgressView(model: store.transferProgress, workingCopyID: store.selectedWorkingCopyID,
                                        cancel: { store.cancelActiveOperation(for: $0) })
            OperationRecordBar(store: store)
        }
        .background(SvnDockTheme.surface)
        .foregroundStyle(SvnDockTheme.text)
        .tint(SvnDockTheme.accent)
        .frame(minWidth: 1080, minHeight: 680)
        .navigationTitle(store.selectedWorkingCopy?.name ?? "SvnDock")
        .navigationSubtitle(workspaceSubtitle)
        .searchable(text: $store.searchQuery, placement: .toolbar, prompt: "搜索文件或路径")
        .toolbar { workspaceToolbar }
    }

    private func configureWatcher() {
        guard automaticLocalRefresh, let copy = store.selectedWorkingCopy else { fileWatcher.stop(); return }
        let store = store
        fileWatcher.start(at: copy.rootURL) {
            guard store.selectedWorkingCopyID == copy.id, !store.isInteractionBlocked else { return false }
            await store.refreshSelectedWorkingCopyInBackground()
            return true
        }
        updateWatcherExclusions()
        store.loadIgnoredEntriesIfNeeded()
    }

    private func updateWatcherExclusions() {
        fileWatcher.exclude(Set(store.ignoredEntries.filter { $0.nodeKind == .directory }.map(\.relativePath)))
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { Task { await store.reloadSelectedWorkingCopy() } } label: {
                Label("刷新本地", systemImage: "arrow.clockwise")
            }
            .disabled(store.selectedWorkingCopy == nil || store.isInteractionBlocked)
            .help("读取本地 SVN 状态（⌘R）")
            Button {
                isRemoteStatusPresented = true
                Task { await store.checkSelectedRemoteStatus() }
            } label: { Label("检查服务器", systemImage: "network") }
            .disabled(store.selectedWorkingCopy == nil || store.isInteractionBlocked || store.selectedRemoteStatus.isChecking)
            .help(store.selectedRemoteStatus.summary + "；手动检查服务器（⇧⌘R）")
            .popover(isPresented: $isRemoteStatusPresented) { RemoteStatusPopover(store: store) }
            Button { Task { await store.updateSelectedWorkingCopy() } } label: {
                Label("更新", systemImage: "arrow.down.to.line")
            }
            .disabled(store.selectedWorkingCopy == nil || store.isInteractionBlocked)
            Button { store.requestCommit() } label: { Label("提交", systemImage: "arrow.up.to.line") }
                .disabled(!store.hasPendingChanges || store.isInteractionBlocked)
                .help(commitHelp)
                .accessibilityIdentifier("workspace.commit")
            Button { Task { await store.showHistoryForSelection() } } label: {
                Label("历史", systemImage: "clock.arrow.circlepath")
            }
            .disabled(store.selectedWorkingCopy == nil || store.selectedEntryIDs.count > 1 || store.isReadOnlyInteractionBlocked)
            .help("查看所选项目或工作副本历史（⌘Y）")
            Menu {
                Button("推荐忽略项…") { store.requestIgnoreRecommendations() }
                Button("还原文件至指定版本前…") {
                    if let copy = store.selectedWorkingCopy { store.requestFileRestoreImporter(for: copy) }
                }
                Button("清理工作副本…") { Task { await store.cleanupSelectedWorkingCopy() } }
                Button("更新全部工作副本") {
                    Task { await store.update(workingCopyIDs: Set(store.workingCopies.map(\.id))) }
                }
            } label: { Label("更多操作", systemImage: "ellipsis") }
            .disabled(store.selectedWorkingCopy == nil || store.isInteractionBlocked)
            Button { showsWorkingCopyInfo = true } label: { Label("工作副本信息", systemImage: "info.circle") }
                .disabled(store.selectedWorkingCopy == nil)
                .popover(isPresented: $showsWorkingCopyInfo) { workingCopyInformation }
            Button { showsOperationRecords = true } label: {
                Label("操作记录", systemImage: store.operationRecords.contains { $0.outcome != .success }
                      ? "exclamationmark.circle" : "clock")
            }
            .help("查看本次运行的操作记录")
            .popover(isPresented: $showsOperationRecords) { OperationRecordPopover(records: store.operationRecords) }
        }
    }

    private var workspaceSubtitle: String {
        guard let copy = store.selectedWorkingCopy else { return "添加或检出 SVN 工作副本" }
        var parts = [copy.branchDisplayName]
        if let revision = copy.revision { parts.append("r\(revision)") }
        if let date = copy.lastRefreshedAt { parts.append("本地 \(date.formatted(date: .omitted, time: .shortened))") }
        parts.append(store.selectedRemoteStatus.summary)
        return parts.joined(separator: " · ")
    }

    private var commitHelp: String {
        if store.selectedWorkingCopy == nil { return "请先选择工作副本" }
        if store.selectedPresentationGroupPath != nil { return "此目录只用于分组，请选择文件或真实目录" }
        if store.isInteractionBlocked { return "当前副本正在执行操作或等待确认" }
        if !store.hasPendingChanges {
            if !store.hasLoadedStatus { return "本地状态尚未确认，请先刷新" }
            if store.statusCounts.conflicts > 0 { return "请先审阅并处理冲突，再提交变更" }
            if store.statusCounts.unversioned > 0 { return "没有可提交的变更；未纳管文件需要先添加" }
            return "没有可提交的变更"
        }
        return "选择文件并填写提交说明（⌘↩）"
    }

    private var workingCopyInformation: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let copy = store.selectedWorkingCopy {
                Text(copy.name).font(.headline)
                Text(copy.rootURL.path(percentEncoded: false)).textSelection(.enabled)
                if let repository = copy.repositoryURL {
                    Text(repository.absoluteString).textSelection(.enabled)
                    Button("复制仓库地址") { SvnDockFileActions.copy(repository.absoluteString) }
                }
                Button("复制本地路径") { SvnDockFileActions.copy(copy.rootURL.path(percentEncoded: false)) }
                Button("在 Finder 中显示") { SvnDockFileActions.reveal(copy.rootURL) }
                if let warning = store.metadataWarningsByWorkingCopyID[copy.id] {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(SvnDockTheme.modified)
                }
            }
            if let error = store.finderIntegrationError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(SvnDockTheme.red)
                Button("重试 Finder 集成") { Task { await store.retryFinderIntegration() } }
            }
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(width: 420, alignment: .leading)
    }


}

private struct IgnoreRemovalPresentationModifier: ViewModifier {
    @Bindable var store: SvnDockStore

    func body(content: Content) -> some View {
        content
            .alert("取消 SVN 忽略？", isPresented: $store.isPresentingIgnoreRemovalConfirmation) {
                Button("保留忽略", role: .cancel) { store.cancelIgnoreRemoval() }
                Button("移除规则并取消忽略") { store.confirmIgnoreRemoval() }
            } message: {
                Text(store.pendingIgnoreRemovalMessage)
            }
            .onChange(of: store.isPresentingIgnoreRemovalConfirmation) {
                if !store.isPresentingIgnoreRemovalConfirmation {
                    store.cancelIgnoreRemoval()
                    Task { await store.processPendingFinderCommands() }
                }
            }
    }
}
private struct MissingDeletionPresentationModifier: ViewModifier {
    @Bindable var store: SvnDockStore

    func body(content: Content) -> some View {
        content
            .onChange(of: store.isPresentingMissingDeletionConfirmation) {
                if !store.isPresentingMissingDeletionConfirmation {
                    store.cancelMissingDeletionConfirmation()
                    Task { await store.processPendingFinderCommands() }
                }
            }
            .alert("标记为 SVN 删除？", isPresented: $store.isPresentingMissingDeletionConfirmation) {
                Button("取消", role: .cancel) {
                    store.cancelMissingDeletionConfirmation()
                }
                Button("标记删除", role: .destructive) {
                    store.confirmMissingDeletion()
                }
            } message: {
                Text(store.missingDeletionConfirmationMessage)
            }
    }
}

private struct UnscheduleAddPresentationModifier: ViewModifier {
    @Bindable var store: SvnDockStore

    func body(content: Content) -> some View {
        content
            .onChange(of: store.isPresentingUnscheduleAddConfirmation) {
                if !store.isPresentingUnscheduleAddConfirmation {
                    store.cancelUnscheduleAddConfirmation()
                    Task { await store.processPendingFinderCommands() }
                }
            }
            .alert(
                store.isConfirmingMissingAdditionCleanup ? "清理缺失的添加记录？" : "取消添加所选项目？",
                isPresented: $store.isPresentingUnscheduleAddConfirmation
            ) {
                Button("取消", role: .cancel) {
                    store.cancelUnscheduleAddConfirmation()
                }
                Button(store.isConfirmingMissingAdditionCleanup ? "清理记录" : "取消添加") {
                    store.confirmUnscheduleAdd()
                }
            } message: {
                Text(store.unscheduleAddConfirmationMessage)
            }
    }
}

#if DEBUG && !SWIFT_PACKAGE
#Preview("Main Window") {
    SvnDockRootView(
        store: SvnDockStore(service: MockSvnDockService.preview())
    )
}
#endif

private struct IgnoreRecommendationsPresentationModifier: ViewModifier {
    @Bindable var store: SvnDockStore
    func body(content: Content) -> some View {
        content.sheet(isPresented: $store.isPresentingIgnoreRecommendations, onDismiss: {
            Task { await store.processPendingFinderCommands() }
        }) {
            if let workingCopy = store.ignoreRecommendationWorkingCopy {
                IgnoreRecommendationsSheet(store: store, workingCopy: workingCopy)
            }
        }
    }
}

private struct PresentationLifecycleModifier: ViewModifier {
    @Bindable var store: SvnDockStore
    func body(content: Content) -> some View {
        content
        .onChange(of: store.isPresentingCommit) {
            if !store.isPresentingCommit {
                store.commitPresentationDidDismiss()
                resumeFinderQueueAfterPresentation()
            }
        }
        .onChange(of: store.isPresentingRevertConfirmation) {
            if !store.isPresentingRevertConfirmation {
                store.cancelRevertConfirmation()
                resumeFinderQueueAfterPresentation()
            }
        }
        .onChange(of: store.isPresentingRemovalConfirmation) {
            if !store.isPresentingRemovalConfirmation {
                resumeFinderQueueAfterPresentation()
            }
        }
        .onChange(of: store.isPresentingResolveConfirmation) {
            if !store.isPresentingResolveConfirmation {
                store.cancelResolveConfirmation()
                resumeFinderQueueAfterPresentation()
            }
        }
        .onChange(of: store.isPresentingIgnoreConfirmation) {
            if !store.isPresentingIgnoreConfirmation {
                store.cancelIgnoreConfirmation()
                resumeFinderQueueAfterPresentation()
            }
        }
        .onChange(of: store.presentedError) {
            if store.presentedError == nil {
                resumeFinderQueueAfterPresentation()
            }
        }
    }
    private func resumeFinderQueueAfterPresentation() {
        Task { await store.processPendingFinderCommands() }
    }
}

private struct WorkingCopyImportModifier: ViewModifier {
    @Bindable var store: SvnDockStore
    func body(content: Content) -> some View {
        let importRequest = store.fileImportRequest
        // One importer owns both purposes and freezes the picker request ID.
        return content
        .fileImporter(
            isPresented: $store.isPresentingFileImporter,
            allowedContentTypes: importRequest?.selectsDirectories == false ? [.item] : [.folder],
            allowsMultipleSelection: importRequest?.selectsDirectories != false,
            onCompletion: { result in
                guard let requestID = importRequest?.id else { return }
                Task { await store.completeFileImport(result, requestID: requestID) }
            },
            onCancellation: {
                guard let requestID = importRequest?.id else { return }
                Task { await store.completeFileImport(.success([]), requestID: requestID) }
            }
        )
    }
}

private struct PrimaryPresentationsModifier: ViewModifier {
    @Bindable var store: SvnDockStore
    func body(content: Content) -> some View {
        content
        .sheet(isPresented: $store.isPresentingCheckout) {
            CheckoutSheet(store: store).id(store.checkoutPresentationID)
        }
        .onChange(of: store.isPresentingCheckout) {
            if !store.isPresentingCheckout { store.dismissCheckout() }
        }
        .sheet(isPresented: $store.isPresentingCommit) {
            CommitSheet(store: store)
        }
        .alert(item: $store.presentedError) { error in
            if store.finderQueueRecoveryNeedsRetry {
                Alert(
                    title: Text(error.title),
                    message: Text(error.message),
                    primaryButton: .default(Text("重试")) {
                        Task { await store.retryFinderQueueRecovery() }
                    },
                    secondaryButton: .cancel(Text("稍后"))
                )
            } else {
                Alert(
                    title: Text(error.title),
                    message: Text(error.message),
                    dismissButton: .default(Text("好"))
                )
            }
        }
    }
}

private struct WorkingCopyConfirmationsModifier: ViewModifier {
    @Bindable var store: SvnDockStore
    func body(content: Content) -> some View {
        content
        .alert("停止管理工作副本？", isPresented: $store.isPresentingRemovalConfirmation) {
            Button("取消", role: .cancel) {
                store.cancelRemoval()
            }
            Button("停止管理", role: .destructive) {
                store.confirmRemoval()
            }
        } message: {
            Text("SvnDock 将从侧栏移除“\(store.pendingRemovalName)”，但不会删除磁盘上的任何文件。")
        }
        .alert("还原所选更改？", isPresented: $store.isPresentingRevertConfirmation) {
            Button("取消", role: .cancel) {
                store.cancelRevertConfirmation()
            }
            Button("还原", role: .destructive) {
                store.confirmRevert()
            }
        } message: {
            Text(store.revertConfirmationMessage)
        }
        .sheet(isPresented: $store.isPresentingResolveConfirmation) {
            if let review = store.pendingConflictReview {
                ConflictReviewSheet(store: store, review: review)
                    .id(review.id)
            }
        }
        .alert("添加 SVN 忽略规则？", isPresented: $store.isPresentingIgnoreConfirmation) {
            Button("取消", role: .cancel) {
                store.cancelIgnoreConfirmation()
            }
            Button("添加规则") {
                store.confirmIgnore()
            }
        } message: {
            Text(store.pendingIgnoreMessage)
        }
    }
}
