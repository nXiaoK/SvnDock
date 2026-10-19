import AppKit
import Foundation
import Observation
import SvnDockCore

/// Own registration, workspace selection, metadata refresh and checkout state.
@MainActor
@Observable
final class WorkspaceStore {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) { self.workspace = workspace }

    var workingCopies: [SvnDockWorkingCopy] = []

    var selectedWorkingCopyID: UUID? {
        didSet {
            if oldValue != selectedWorkingCopyID {
                workspace.cancelDifferenceClassification(clearResults: true)
                workspace.clearDiff()
                workspace.clearHistory()
                workspace.finderSelectedTarget = nil
                workspace.selectedPresentationGroupPath = nil
                workspace.invalidateIgnoredEntries()
                scheduleSelectionReloadIfNeeded()
            }
        }
    }

    var finderBadgeRefreshError: String?

    var finderBadgesLastRefreshedAt: Date?

    var remoteStatusByWorkingCopyID: [UUID: SvnDockRemoteStatusState] = [:]

    var remoteStatusGeneration: [UUID: UUID] = [:]

    var isPresentingCheckout: Bool {
        get { workspace.presentations.active == .checkout }
        set { workspace.presentations.set(.checkout, isPresented: newValue) }
    }

    var checkoutPresentationID = UUID()

    var checkoutError: String?

    var isCancellingCheckout = false

    @ObservationIgnored var checkoutTask: Task<Void, Never>?

    var isPresentingFileImporter: Bool {
        get { workspace.presentations.active == .fileImporter }
        set { workspace.presentations.set(.fileImporter, isPresented: newValue) }
    }

    var fileImportRequest: SvnDockFileImportRequest? { didSet { workspace.interactionGate.signal() } }

    var isCompletingFileImport = false

    var isPresentingRemovalConfirmation: Bool {
        get { workspace.presentations.active == .removal }
        set { workspace.presentations.set(.removal, isPresented: newValue) }
    }

    @ObservationIgnored var finderBadgeRefreshTask: Task<Void, Never>?

    var isRefreshingFinderBadges = false

    var nextFinderBadgeRefreshByID: [UUID: Date] = [:]

    var suppressedSelectionReloadID: UUID?

    @ObservationIgnored var startupTask: Task<Void, Never>?

    var hasStarted = false
    @ObservationIgnored private var automaticSelectionLoadingEnabled = false
    @ObservationIgnored private var selectionReloadTask: Task<Void, Never>?

    private func scheduleSelectionReloadIfNeeded() {
        guard automaticSelectionLoadingEnabled else { return }
        selectionReloadTask?.cancel()
        let expectedID = selectedWorkingCopyID
        selectionReloadTask = Task { [weak workspace = workspace] in
            guard let workspace else { return }
            await workspace.selectedWorkingCopyDidChange(to: expectedID)
        }
    }

    var pendingRemoval: SvnDockWorkingCopy?

    var selectedWorkingCopy: SvnDockWorkingCopy? {
        workingCopies.first { $0.id == selectedWorkingCopyID }
    }

    var selectedRemoteStatus: SvnDockRemoteStatusState {
        guard let id = selectedWorkingCopyID else { return SvnDockRemoteStatusState() }
        return remoteStatusByWorkingCopyID[id] ?? SvnDockRemoteStatusState()
    }

    var pendingRemovalName: String {
        pendingRemoval?.name ?? "所选目录"
    }

    var finderBadgeStatusMessage: String {
        if let error = workspace.finderIntegrationError { return "Finder 集成不可用：\(error)" }
        if let error = finderBadgeRefreshError { return "Finder 状态更新失败：\(error)" }
        if let refreshed = finderBadgesLastRefreshedAt {
            return "最近刷新 Finder 状态：\(refreshed.formatted(date: .omitted, time: .standard))"
        }
        return "等待 Finder 打开已登记的工作副本。"
    }

    var isCheckingOut: Bool { workspace.operations.globalOperation?.kind == .checkingOut }

    func checkSelectedRemoteStatus() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !workspace.isInteractionBlocked, !selectedRemoteStatus.isChecking, let copy = selectedWorkingCopy else { return }
        let generation = UUID()
        remoteStatusGeneration[copy.id] = generation
        var state = remoteStatusByWorkingCopyID[copy.id] ?? SvnDockRemoteStatusState()
        state.isChecking = true
        state.lastError = nil
        remoteStatusByWorkingCopyID[copy.id] = state
        let completed = await workspace.perform(kind: .checkingRemote, detail: copy.name, workingCopyIDs: [copy.id]) { [self] in
            do {
                let snapshot = try await workspace.service.checkRemoteStatus(for: copy)
                try Task.checkCancellation()
                guard remoteStatusGeneration[copy.id] == generation,
                      workingCopies.contains(where: { $0.id == copy.id && $0.rootURL == copy.rootURL }) else { return }
                state.snapshot = snapshot
                state.isStale = false
            } catch {
                state.isStale = state.snapshot != nil
                state.lastError = error is CancellationError ? "检查已取消。" : error.localizedDescription
            }
            state.isChecking = false
            if remoteStatusGeneration[copy.id] == generation { remoteStatusByWorkingCopyID[copy.id] = state }
        }
        if !completed, remoteStatusGeneration[copy.id] == generation {
            state.isChecking = false
            state.isStale = state.snapshot != nil
            state.lastError = "检查已取消。"
            remoteStatusByWorkingCopyID[copy.id] = state
        }
        await workspace.processPendingFinderCommands()
    }

    func invalidateRemoteStatus(for id: UUID) {
        guard var state = remoteStatusByWorkingCopyID[id] else { return }
        state.isStale = state.snapshot != nil
        remoteStatusByWorkingCopyID[id] = state
    }

    func selectedWorkingCopyDidChange(to expectedID: UUID?) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard expectedID == selectedWorkingCopyID else {
            if suppressedSelectionReloadID == expectedID {
                suppressedSelectionReloadID = nil
            }
            return
        }
        if let suppressedID = suppressedSelectionReloadID {
            suppressedSelectionReloadID = nil
            if suppressedID == expectedID {
                return
            }
        }
        if workspace.historyTarget?.workingCopy.id != selectedWorkingCopyID {
            workspace.clearHistory()
        }
        workspace.clearStatusEntries()
        workspace.selectedEntryIDs = []
        workspace.diffText = ""
        await reloadSelectedWorkingCopy()
    }

    func selectWorkingCopyFromMenu(_ id: UUID) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !workspace.isSidebarNavigationBlocked,
              workingCopies.contains(where: { $0.id == id }),
              selectedWorkingCopyID != id else { return }

        suppressedSelectionReloadID = id
        selectedWorkingCopyID = id
        workspace.clearHistory()
        workspace.clearStatusEntries()
        workspace.selectedEntryIDs = []
        await reloadSelectedWorkingCopy()
    }

    func requestDirectoryImport() {
        guard !workspace.isBusy, !workspace.hasBlockingPresentation else { return }
        fileImportRequest = .init(purpose: .workingCopies)
        isPresentingFileImporter = true
    }

    func startIfNeeded() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if let startupTask {
            await startupTask.value
            return
        }
        guard !hasStarted else { return }

        let task = Task { [self] in
            defer { startupTask = nil }
            guard await load() else { return }
            hasStarted = true
            automaticSelectionLoadingEnabled = true
            workspace.inspector.enableAutomaticLoading()
            workspace.workspaceMetadata.start(workingCopies, service: workspace.service,
                apply: { [weak self] in self?.applyWorkingCopyMetadata($0) ?? false },
                isRegistered: { [weak self] in self?.containsWorkingCopy($0) ?? false })
            startFinderBadgeRefreshIfNeeded()
            await workspace.processPendingFinderCommands()
        }
        startupTask = task
        await task.value
    }

    @discardableResult
    func load() async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard await workspace.waitForFinderRoutingToFinish() else { return false }
        _ = await workspace.prepareFinderQueueIfNeeded()
        if workspace.presentedError?.id == workspace.finderQueueRecoveryErrorID {
            // The persistent integration warning keeps this failure visible
            // while ordinary working-copy loading remains available.
            if let id = workspace.finderQueueRecoveryErrorID { workspace.dismissError(id: id) }
        }
        return await workspace.perform(kind: .loading) { [self] in
            let loadedCopies = try await workspace.service.loadRegisteredWorkingCopies()
            workingCopies = loadedCopies.sorted(by: Self.copySort)
            workspace.metadataWarningsByWorkingCopyID = Dictionary(loadedCopies.compactMap { copy in
                copy.metadataWarning.map { (copy.id, $0) }
            }, uniquingKeysWith: { _, latest in latest })

            if !workingCopies.contains(where: { $0.id == selectedWorkingCopyID }) {
                let nextID = workingCopies.first?.id
                if selectedWorkingCopyID != nextID {
                    suppressedSelectionReloadID = nextID
                    selectedWorkingCopyID = nextID
                }
            }

            guard let workingCopy = selectedWorkingCopy else {
                workspace.clearStatusEntries()
                return
            }

            let loadedEntries = try await workspace.loadStatusSnapshot(for: workingCopy)
            guard selectedWorkingCopyID == workingCopy.id else { return }
            workspace.apply(loadedEntries, to: workingCopy.id)
        }
    }

    func startFinderBadgeRefreshIfNeeded() {
        guard workspace.finderBadgeRequestStore != nil, finderBadgeRefreshTask == nil else { return }
        finderBadgeRefreshTask = Task { [weak self, weak workspace = workspace] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, let retainedWorkspace = workspace else { return }
                defer { withExtendedLifetime(retainedWorkspace) {} }
                await self.refreshFinderBadgesIfNeeded()
            }
        }
    }

    func refreshFinderBadgesIfNeeded(now: Date = .now) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let requestStore = workspace.finderBadgeRequestStore, workspace.finderConsumerLease != nil, !workspace.isInteractionBlocked,
              !isRefreshingFinderBadges else { return }
        isRefreshingFinderBadges = true
        defer { isRefreshingFinderBadges = false }
        do {
            let roots = workingCopies.map {
                RegisteredRoot(id: $0.id, path: $0.rootURL.standardizedFileURL.path, displayName: $0.name)
            }
            let requests = try await requestStore.activeDirectories(registeredRoots: roots, now: now)
            let grouped = Dictionary(grouping: requests, by: \.workingCopyID)
            nextFinderBadgeRefreshByID = nextFinderBadgeRefreshByID.filter { grouped[$0.key] != nil }
            for copy in workingCopies where grouped[copy.id] != nil {
                guard !Task.isCancelled, !workspace.isInteractionBlocked else { return }
                guard now >= nextFinderBadgeRefreshByID[copy.id, default: .distantPast] else { continue }
                let directories = Array(Set(grouped[copy.id, default: []].map(\.directoryPath))).sorted()
                let preferredPaths = Array(Set(grouped[copy.id, default: []].flatMap(\.itemPaths))).sorted()
                do {
                    try await workspace.service.refreshFinderBadges(for: copy, directoryPaths: Array(directories.prefix(32)),
                                                         preferredPaths: Array(preferredPaths.prefix(2_048)))
                    guard workingCopies.contains(where: { $0.id == copy.id && $0.rootURL == copy.rootURL }) else { continue }
                    finderBadgesLastRefreshedAt = .now
                    finderBadgeRefreshError = nil
                    nextFinderBadgeRefreshByID[copy.id] = Date().addingTimeInterval(10)
                } catch is CancellationError {
                    return
                } catch {
                    guard workingCopies.contains(where: { $0.id == copy.id }) else { continue }
                    finderBadgeRefreshError = "\(copy.name)：\(error.localizedDescription)"
                    nextFinderBadgeRefreshByID[copy.id] = Date().addingTimeInterval(30)
                }
            }
        } catch {
            if !(error is CancellationError) { finderBadgeRefreshError = error.localizedDescription }
        }
    }

    func reloadSelectedWorkingCopy(
        allowDuringFinderRouting: Bool = false
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return
        }

        guard let workingCopy = selectedWorkingCopy else {
            workspace.clearStatusEntries()
            workspace.selectedEntryIDs = []
            workspace.diffText = ""
            workspace.clearHistory()
            return
        }

        let expectedID = workingCopy.id
        await workspace.perform(
            kind: .refreshing,
            detail: workingCopy.name,
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            guard selectedWorkingCopyID == expectedID else { return }
            workspace.selectedEntryIDs = []
            workspace.diffText = ""
            let loadedEntries = try await workspace.loadStatusSnapshot(for: workingCopy)
            guard selectedWorkingCopyID == expectedID else { return }
            workspace.apply(loadedEntries, to: expectedID)
            invalidateRemoteStatus(for: expectedID)
            workspace.invalidateHistory(for: expectedID)
            await refreshMetadata(for: workingCopy)
        }
    }

    func refreshSelectedWorkingCopyInBackground() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !workspace.isInteractionBlocked, !workspace.isRefreshingStatusInBackground,
              let copy = selectedWorkingCopy else { return }
        workspace.isRefreshingStatusInBackground = true
        defer { workspace.isRefreshingStatusInBackground = false }
        let generation = workspace.statusLoadGeneration
        let previousSelected = workspace.selectedEntries
        do {
            let snapshot = try await workspace.service.status(for: copy)
            try Task.checkCancellation()
            guard selectedWorkingCopyID == copy.id, workspace.statusLoadGeneration == generation,
                  !workspace.isInteractionBlocked else { return }
            workspace.apply(snapshot, to: copy.id)
            workspace.backgroundRefreshWarning = nil
            if workspace.inspectorTab == .diff, workspace.selectedEntryIDs.count == 1,
               previousSelected.first != workspace.primarySelectedEntry {
                _ = await workspace.inspector.loadDiffForSelection(allowDuringFinderRouting: true, preservingContent: true)
            }
        } catch {
            guard selectedWorkingCopyID == copy.id, workspace.statusLoadGeneration == generation else { return }
            workspace.backgroundRefreshWarning = "后台刷新未完成，当前仍显示先前状态：\(error.localizedDescription)"
        }
    }

    func registerImportedWorkingCopies(at urls: [URL]) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !urls.isEmpty else { return }
        // The captured importer request owns the interaction gate until the
        // registration and refresh finish, so no Finder request can interleave.
        await workspace.perform(kind: .loading, detail: "登记工作副本", allowDuringFinderRouting: true) { [self] in
            var newlyRegistered: [SvnDockWorkingCopy] = []
            var registrationErrors: [String] = []

            for url in urls {
                let hasScopedAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if hasScopedAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                do {
                    let copy = try await workspace.service.registerWorkingCopy(at: url)
                    newlyRegistered.append(copy)
                } catch {
                    registrationErrors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }

            for copy in newlyRegistered {
                if let index = workingCopies.firstIndex(where: { $0.id == copy.id || $0.rootURL == copy.rootURL }) {
                    workingCopies[index] = copy
                } else {
                    workingCopies.append(copy)
                }
            }
            workingCopies.sort(by: Self.copySort)

            if let first = newlyRegistered.first {
                if selectedWorkingCopyID != first.id {
                    suppressedSelectionReloadID = first.id
                    selectedWorkingCopyID = first.id
                }
            }

            if !registrationErrors.isEmpty {
                workspace.presentedError = SvnDockUserFacingError(
                    title: "部分目录无法添加",
                    message: registrationErrors.joined(separator: "\n")
                )
            }
        }

        await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
    }

    func registerDroppedWorkingCopies(at urls: [URL]) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !workspace.isInteractionBlocked, !urls.isEmpty else { return }
        let directories = urls.filter { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return url.isFileURL && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        guard directories.count == urls.count else {
            workspace.present(SvnDockServiceError.unavailable("请拖入本地 SVN 工作副本文件夹。"), title: "无法登记工作副本")
            return
        }
        await registerImportedWorkingCopies(at: directories)
    }

    func requestRemoval(of workingCopy: SvnDockWorkingCopy? = nil) {
        guard !workspace.isInteractionBlocked,
              let requestedCopy = workingCopy ?? selectedWorkingCopy else { return }
        pendingRemoval = requestedCopy
        isPresentingRemovalConfirmation = true
    }

    func cancelRemoval() {
        pendingRemoval = nil
        isPresentingRemovalConfirmation = false
        workspace.presentations.completeDismissal(.removal)
    }

    func confirmRemoval() {
        guard let workingCopy = pendingRemoval, !workspace.operations.isMutating(workingCopy.id) else {
            cancelRemoval()
            return
        }

        pendingRemoval = nil
        workspace.setManualOperation(SvnDockOperationState(
            kind: .loading,
            detail: "移除 \(workingCopy.name)"
        ), for: workingCopy.id)
        isPresentingRemovalConfirmation = false

        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeConfirmedRemoval(workingCopy)
        }
    }

    func executeConfirmedRemoval(_ workingCopy: SvnDockWorkingCopy) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(workingCopy.id) {
                await executeConfirmedRemovalBody(workingCopy)
            }
        }
    }

    func executeConfirmedRemovalBody(_ workingCopy: SvnDockWorkingCopy) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        var succeeded = false
        do {
            try await workspace.service.unregisterWorkingCopy(id: workingCopy.id)
            workspace.commitDraftStore.remove(for: workingCopy, includingMessageHistory: true)
            workspace.metadataWarningsByWorkingCopyID[workingCopy.id] = nil
            workingCopies.removeAll { $0.id == workingCopy.id }
            if workspace.historyTarget?.workingCopy.id == workingCopy.id {
                workspace.clearHistory()
            }
            if selectedWorkingCopyID == workingCopy.id {
                let nextID = workingCopies.first?.id
                if let nextID {
                    suppressedSelectionReloadID = nextID
                }
                selectedWorkingCopyID = nextID
                workspace.clearStatusEntries()
                workspace.selectedEntryIDs = []
                workspace.diffText = ""
            }
            succeeded = true
        } catch is CancellationError {
            // A cancelled removal leaves the registry unchanged.
        } catch {
            workspace.present(error, title: workspace.operationFailureTitle(for: .loading))
        }

        workspace.activeOperation = nil
        if succeeded, selectedWorkingCopyID != nil {
            await reloadSelectedWorkingCopy()
        }
        await workspace.processPendingFinderCommands()
    }

    func refreshMetadata(for workingCopy: SvnDockWorkingCopy) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.workspaceMetadata.refresh(workingCopy, service: workspace.service,
            apply: { [weak self] in self?.applyWorkingCopyMetadata($0) ?? false },
            isRegistered: { [weak self] in self?.containsWorkingCopy($0) ?? false })
    }

    func containsWorkingCopy(_ copy: SvnDockWorkingCopy) -> Bool {
        workingCopies.contains { $0.id == copy.id && $0.rootURL == copy.rootURL }
    }

    func applyWorkingCopyMetadata(_ metadata: SvnDockWorkingCopy) -> Bool {
        guard let index = workingCopies.firstIndex(where: {
            $0.id == metadata.id && $0.rootURL == metadata.rootURL
        }) else { return false }
        workingCopies[index].repositoryURL = metadata.repositoryURL
        workingCopies[index].repositoryRootURL = metadata.repositoryRootURL
        workingCopies[index].repositoryUUID = metadata.repositoryUUID
        workingCopies[index].revision = metadata.revision
        workingCopies[index].metadataWarning = metadata.metadataWarning
        return true
    }

    static func copySort(_ lhs: SvnDockWorkingCopy, _ rhs: SvnDockWorkingCopy) -> Bool {
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    func requestFileRestoreImporter(for copy: SvnDockWorkingCopy) {
        guard !workspace.isInteractionBlocked, workingCopies.contains(where: { $0.id == copy.id }) else { return }
        fileImportRequest = .init(purpose: .historicalFile(copy))
        isPresentingFileImporter = true
    }

    func completeFileImport(_ result: Result<[URL], Error>, requestID: UUID) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let request = fileImportRequest, request.id == requestID, !isCompletingFileImport else { return }
        isCompletingFileImport = true
        isPresentingFileImporter = false
        do {
            let urls = try result.get()
            try Task.checkCancellation()
            switch request.purpose {
            case .workingCopies:
                await registerImportedWorkingCopies(at: urls)
            case .historicalFile(let copy):
                try await selectImportedRestoreFile(urls, in: copy)
            }
        } catch {
            if (error as NSError).code != NSUserCancelledError, !(error is CancellationError) {
                workspace.present(error, title: request.selectsDirectories ? "无法选择目录" : "无法选择历史还原文件")
            }
        }
        fileImportRequest = nil
        isCompletingFileImport = false
        await workspace.processPendingFinderCommands()
    }

    func selectImportedRestoreFile(_ urls: [URL], in copy: SvnDockWorkingCopy) async throws {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let url = urls.first else { return }
        guard urls.count == 1, url.isFileURL,
              let relative = SvnDockStore.relativePath(for: url, under: copy.rootURL), relative != "." else {
            throw SvnDockServiceError.unavailable("请选择该工作副本内的一个已纳管文件。")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let workingCopy = try await workspace.selectWorkingCopy(forRootPath: copy.rootURL.path)
        let target = try await workspace.service.finderTarget(relativePath: relative, in: workingCopy)
        workspace.searchQuery = ""
        workspace.statusFilter = .all
        workspace.finderSelectedTarget = target
        workspace.selectedEntryIDs = [target.entry.id]
        workspace.requestFileRestore(for: target.entry, allowDuringFinderRouting: true)
    }

    func requestCheckout() {
        guard !workspace.isInteractionBlocked else { return }
        checkoutPresentationID = UUID()
        checkoutError = nil
        isCancellingCheckout = false
        isPresentingCheckout = true
    }

    func dismissCheckout() {
        guard !isCheckingOut else { return }
        isPresentingCheckout = false
        checkoutError = nil
        Task { [workspace] in await workspace.processPendingFinderCommands() }
    }

    func cancelCheckout() {
        guard isCheckingOut, !isCancellingCheckout else { return }
        isCancellingCheckout = true
        checkoutTask?.cancel()
    }

    func beginCheckout(repositoryAddress: String, localPath: String) {
        guard isPresentingCheckout, !workspace.isSelectedWorkingCopyMutating, checkoutTask == nil else { return }
        let request: SvnDockCheckoutRequest
        do { request = try .init(repositoryAddress: repositoryAddress, localPath: localPath) }
        catch { checkoutError = error.localizedDescription; return }
        checkoutError = nil
        isCancellingCheckout = false
        workspace.operations.setManualState(.init(kind: .checkingOut, detail: request.destinationURL.lastPathComponent), for: nil)
        checkoutTask = Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeCheckout(request)
        }
    }

    func executeCheckout(_ request: SvnDockCheckoutRequest) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let started = Date()
        let placeholder = SvnDockWorkingCopy(name: request.destinationURL.lastPathComponent, rootURL: request.destinationURL)
        let progressID = workspace.beginTransferProgress(kind: .checkingOut, workingCopy: placeholder)
        var registered: SvnDockWorkingCopy?
        var failure: Error?
        do {
            try await workspace.withReportedTransferProgress(id: progressID) { progress in
                registered = try await workspace.service.checkout(request, progress: progress)
            }
        } catch { failure = error }
        if let copy = registered {
            if let index = workingCopies.firstIndex(where: { $0.id == copy.id || $0.rootURL == copy.rootURL }) {
                workingCopies[index] = copy
            } else { workingCopies.append(copy) }
            workingCopies.sort(by: Self.copySort)
            suppressedSelectionReloadID = copy.id
            selectedWorkingCopyID = copy.id
            workspace.searchQuery = ""
            workspace.statusFilter = .all
            workspace.setTransferProgressPhase("正在读取检出后的本地状态…", id: progressID)
            let verification = await workspace.refreshAfterMutation(in: copy, operationTitle: "检出")
            workspace.recordOperation(.init(workingCopy: copy, actionTitle: "检出", startedAt: started,
                outcome: verification == nil ? .success : .uncertain,
                summary: "检出完成，已加入工作副本列表", detail: verification))
            isPresentingCheckout = false
            if let verification { workspace.presentedError = .init(title: "检出完成，状态需要刷新", message: verification) }
        } else {
            let cancelled = failure is CancellationError
            checkoutError = cancelled ? "检出已取消，未自动添加工作副本。可调整信息后重试。" : failure?.localizedDescription ?? "检出未完成。"
            workspace.recordOperation(.init(workingCopy: placeholder, actionTitle: "检出", startedAt: started,
                outcome: cancelled ? .uncertain : .failure,
                summary: cancelled ? "检出已取消" : "检出失败，未自动重试", detail: checkoutError))
        }
        workspace.endTransferProgress(id: progressID)
        workspace.operations.setManualState(nil, for: nil)
        checkoutTask = nil
        isCancellingCheckout = false
        await workspace.processPendingFinderCommands()
    }

    deinit {
        checkoutTask?.cancel()
        finderBadgeRefreshTask?.cancel()
        startupTask?.cancel()
        selectionReloadTask?.cancel()
    }
}
