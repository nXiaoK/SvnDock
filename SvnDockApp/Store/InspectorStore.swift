import Foundation
import Observation
import SvnDockCore

/// Diff and history requests own their cancellation, generations and paging
/// state independently of the workspace and operation coordinator.
@MainActor
@Observable
final class InspectorStore {
    private static let historyPageSize = 100
    @ObservationIgnored private unowned let workspace: SvnDockStore
    @ObservationIgnored private let service: any SvnDockServicing

    init(workspace: SvnDockStore, service: any SvnDockServicing) {
        self.workspace = workspace
        self.service = service
    }

    var inspectorTab: SvnDockInspectorTab = .diff {
        didSet {
            if oldValue == .diff, inspectorTab != .diff { clearDiff() }
            if oldValue == .history, inspectorTab != .history {
                cancelHiddenHistoryLoad()
            }
            if oldValue != inspectorTab { selectionDidChange() }
        }
    }
    var diffText = ""
    var diffLoadError: String?
    private(set) var diffEncoding: SVNTextEncoding?
    private(set) var diffEncodingOverride: SVNTextEncoding?
    @ObservationIgnored private var diffOriginalData: Data?
    var isLoadingDiff = false
    var historyEntries: [SvnDockLogEntry] = []
    var historyTarget: SvnDockHistoryTarget?
    var historyHasMore = false
    var historyHasLoaded = false
    var historyIsStale = false
    var isLoadingMoreHistory = false
    var isLoadingHistory = false
    var historyErrorMessage: String?

    private var historyLoadGeneration: UUID?
    private var diffLoadGeneration = UUID()
    @ObservationIgnored private var diffLoadTask: Task<SVNDecodedText, Error>?
    @ObservationIgnored private var historyLoadTask: Task<Void, Never>?
    @ObservationIgnored private var automaticLoadTask: Task<Void, Never>?
    @ObservationIgnored private var automaticLoadingEnabled = false

    func enableAutomaticLoading() {
        automaticLoadingEnabled = true
        selectionDidChange()
    }

    func selectionDidChange() {
        guard automaticLoadingEnabled else { return }
        automaticLoadTask?.cancel()
        automaticLoadTask = Task { [weak workspace = workspace] in
            await Task.yield()
            guard !Task.isCancelled, let workspace else { return }
            switch workspace.inspectorTab {
            case .diff:
                guard !workspace.isLoadingDiff, workspace.diffText.isEmpty,
                      workspace.inspector.diffOriginalData == nil else { return }
                _ = await workspace.loadDiffForSelection()
            case .history:
                await workspace.ensureHistoryForSelection()
            case .information: break
            }
        }
    }

    private var historyNeedsReload = false
    private var historyPageRequest: HistoryPageRequest = .refresh
    private var historyRetryRequest: HistoryPageRequest?

    private enum HistoryPageRequest: Equatable {
        case refresh
        case older(beforeRevision: Int)

        var beforeRevision: Int? {
            switch self {
            case .refresh: nil
            case .older(let revision): revision
            }
        }
    }
    var needsReload: Bool { historyNeedsReload }

    var canLoadMoreHistory: Bool {
        !isLoadingHistory && historyTarget != nil && historyHasMore && !historyIsStale
            && (historyEntries.last?.revision ?? 0) > 1
    }

    @discardableResult
    func loadDiffForSelection(
        allowDuringFinderRouting: Bool = false,
        preservingContent: Bool = false
    ) async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return false
        }
        guard !Task.isCancelled else { return false }
        if preservingContent {
            diffLoadTask?.cancel()
            diffLoadError = nil
        } else {
            clearDiff()
        }
        let generation = UUID()
        diffLoadGeneration = generation
        guard
            workspace.selectedEntryIDs.count == 1,
            let workingCopy = workspace.selectedWorkingCopy,
            let entry = workspace.primarySelectedEntry,
            entry.status != .unversioned,
            entry.status != .ignored,
            entry.status != .missing
        else {
            diffText = ""
            isLoadingDiff = false
            return false
        }

        let expectedEntryID = entry.id
        isLoadingDiff = true
        if !preservingContent { diffText = "" }
        defer {
            if diffLoadGeneration == generation {
                isLoadingDiff = false
                diffLoadTask = nil
            }
        }

        func isCurrentRequest() -> Bool {
            !Task.isCancelled && diffLoadGeneration == generation
                && workspace.selectedWorkingCopyID == workingCopy.id
                && workspace.selectedEntryIDs.count == 1
                && workspace.primarySelectedEntry?.id == expectedEntryID
        }

        do {
            let service = service
            let task = Task {
                if entry.isDirectoryDeletion {
                    return SVNDecodedText(text: entry.directoryDeletionSummary, encoding: .utf8,
                                          originalData: Data(entry.directoryDeletionSummary.utf8))
                }
                return try await service.decodedDiff(relativePath: entry.relativePath, in: workingCopy,
                                                     encoding: nil)
            }
            diffLoadTask = task
            let loadedDiff = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard isCurrentRequest() else { return false }
            diffText = loadedDiff.text
            diffEncoding = loadedDiff.encoding
            diffOriginalData = loadedDiff.originalData
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard isCurrentRequest() else { return false }
            if !preservingContent { diffText = "" }
            diffLoadError = error.localizedDescription
            return false
        }
    }

    func clearDiff() {
        diffLoadTask?.cancel()
        diffLoadTask = nil
        diffLoadGeneration = UUID()
        diffLoadError = nil
        diffEncoding = nil
        diffEncodingOverride = nil
        diffOriginalData = nil
        if !diffText.isEmpty { diffText = "" }
        if isLoadingDiff { isLoadingDiff = false }
    }

    func setDiffEncoding(_ encoding: SVNTextEncoding?) throws {
        guard let data = diffOriginalData else { return }
        let decoded = try SVNTextDecoder.decodeDiff(data, encoding: encoding)
        diffEncodingOverride = encoding
        diffEncoding = decoded.encoding
        diffText = decoded.text
    }

    func diffText(for request: SvnDockDiffRequest) async throws -> String {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        try Task.checkCancellation()
        guard let workingCopy = workspace.workingCopies.first(where: {
            $0.id == request.workingCopyID
        }) else {
            throw SvnDockServiceError.unavailable(
                "该工作副本已不在 SvnDock 的登记列表中。"
            )
        }
        if let entry = workspace.statusSnapshot.entry(withID: "\(workingCopy.id.uuidString)::\(request.relativePath)"),
           entry.isDirectoryDeletion {
            return entry.directoryDeletionSummary
        }
        return try await service.diff(
            relativePath: request.relativePath,
            in: workingCopy
        )
    }

    func revisionDetails(for request: SvnDockRevisionRequest) async throws -> SVNRevisionDetails {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let copy = workspace.workingCopies.first(where: { $0.id == request.workingCopyID }) else {
            throw SvnDockServiceError.unavailable("该工作副本已不在登记列表中。")
        }
        return try await service.revisionDetails(revision: request.revision, in: copy)
    }

    func revisionDiff(for request: SvnDockRevisionRequest, change: SVNChangedPath,
                      repositoryRoot: URL) async throws -> String {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let copy = workspace.workingCopies.first(where: { $0.id == request.workingCopyID }) else {
            throw SvnDockServiceError.unavailable("该工作副本已不在登记列表中。")
        }
        return try await service.revisionDiff(revision: request.revision, change: change,
                                              repositoryRoot: repositoryRoot, in: copy)
    }

    func decodedRevisionDiff(for request: SvnDockRevisionRequest, change: SVNChangedPath,
                             repositoryRoot: URL) async throws -> SVNDecodedText {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let copy = workspace.workingCopies.first(where: { $0.id == request.workingCopyID }) else {
            throw SvnDockServiceError.unavailable("该工作副本已不在登记列表中。")
        }
        return try await service.decodedRevisionDiff(revision: request.revision, change: change,
                                                     repositoryRoot: repositoryRoot, in: copy, encoding: nil)
    }

    func showHistoryForSelection(
        allowDuringFinderRouting: Bool = false
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let workingCopy = workspace.selectedWorkingCopy else {
            clearHistory()
            return
        }
        guard workspace.selectedEntryIDs.count <= 1 else {
            clearHistory()
            historyErrorMessage = "一次只能查看一个项目的提交历史。"
            inspectorTab = .history
            return
        }

        if let entry = workspace.primarySelectedEntry {
            guard entry.status != .ignored && entry.status != .unversioned else {
                clearHistory()
                historyErrorMessage = "此项目尚未纳入 SVN，无法查看提交历史。"
                inspectorTab = .history
                return
            }
            await showHistory(
                for: workingCopy,
                relativePaths: [entry.relativePath],
                title: entry.fileName,
                source: .selection,
                preferredRepositoryPath: workspace.finderSelectedTarget?.entry.id == entry.id
                    ? workspace.finderSelectedTarget?.repositoryRelativePath : nil,
                allowDuringFinderRouting: allowDuringFinderRouting
            )
        } else {
            await showHistory(
                for: workingCopy,
                relativePaths: [],
                title: workingCopy.name,
                source: .selection,
                allowDuringFinderRouting: allowDuringFinderRouting
            )
        }
    }

    func showHistory(for workingCopy: SvnDockWorkingCopy) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard await workspace.waitForFinderRoutingToFinish() else { return }
        if workspace.selectedWorkingCopyID != workingCopy.id {
            clearHistory()
            workspace.clearStatusEntries()
            workspace.selectedEntryIDs = []
            diffText = ""
            workspace.suppressedSelectionReloadID = workingCopy.id
            workspace.selectedWorkingCopyID = workingCopy.id
            await workspace.reloadSelectedWorkingCopy()
        }
        guard workspace.selectedWorkingCopyID == workingCopy.id else { return }
        // A sidebar/root-history action is explicit and must not inherit a
        // stale file selection from the diff or information inspector.
        workspace.selectedEntryIDs = []
        await showHistory(
            for: workingCopy,
            relativePaths: [],
            title: workingCopy.name,
            source: .workingCopy,
            allowDuringFinderRouting: false
        )
    }

    func ensureHistoryForSelection() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard inspectorTab == .history,
              let workingCopy = workspace.selectedWorkingCopy else { return }

        if historyNeedsReload,
           let target = historyTarget,
           target.workingCopy.id == workingCopy.id,
           historyTargetMatchesCurrentSelection(target) {
            await loadHistory(target: target, request: historyRetryRequest ?? .refresh)
            return
        }

        // Explicit Finder and sidebar targets can have no corresponding
        // changed status row. Preserve only those sources while selection is
        // empty; a normal selection target should return to WC history when
        // the user clears the row selection.
        if workspace.selectedEntryIDs.isEmpty,
           historyTarget?.workingCopy.id == workingCopy.id,
           historyTarget?.source != .selection {
            return
        }
        await showHistoryForSelection()
    }

    private func historyTargetMatchesCurrentSelection(
        _ target: SvnDockHistoryTarget
    ) -> Bool {
        guard workspace.selectedEntryIDs.count <= 1 else { return false }

        switch target.source {
        case .selection:
            if workspace.selectedEntryIDs.isEmpty {
                return target.relativePaths.isEmpty
            }
            guard let entry = workspace.primarySelectedEntry else { return false }
            return target.relativePaths == [entry.relativePath]
        case .finderExplicit, .workingCopy:
            return workspace.selectedEntryIDs.isEmpty
        }
    }

    func refreshHistory() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let target = historyTarget else {
            await showHistoryForSelection()
            return
        }
        await loadHistory(target: target, request: .refresh)
    }

    func retryHistory() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let target = historyTarget else {
            await showHistoryForSelection()
            return
        }
        await loadHistory(target: target, request: historyRetryRequest ?? .refresh)
    }

    func loadMoreHistory() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let target = historyTarget, canLoadMoreHistory,
              let revision = historyEntries.last?.revision else { return }
        await loadHistory(target: target, request: .older(beforeRevision: revision))
    }

    func showHistory(
        for workingCopy: SvnDockWorkingCopy,
        relativePaths: [String],
        title: String,
        source: SvnDockHistoryTargetSource,
        preferredRepositoryPath: String? = nil,
        allowDuringFinderRouting: Bool
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return
        }
        let target = SvnDockHistoryTarget(
            workingCopy: workingCopy,
            relativePaths: relativePaths,
            title: title,
            source: source,
            preferredRepositoryPath: preferredRepositoryPath
        )
        inspectorTab = .history
        // Returning to the same target keeps its loaded pages. The explicit
        // refresh action starts a new first page at HEAD.
        if historyTarget?.id == target.id, historyHasLoaded, !historyNeedsReload {
            return
        }
        let request = historyTarget?.id == target.id ? historyRetryRequest ?? .refresh : .refresh
        // Publish the target before InspectorView can launch its matching task.
        await loadHistory(target: target, request: request, allowDuringFinderRouting: true)
    }

    private func loadHistory(
        target: SvnDockHistoryTarget,
        request: HistoryPageRequest,
        allowDuringFinderRouting: Bool = false
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return
        }
        guard !Task.isCancelled, workspace.selectedWorkingCopyID == target.workingCopy.id else { return }
        if isLoadingHistory,
           historyTarget?.id == target.id,
           historyPageRequest == request,
           let existingTask = historyLoadTask {
            let existingGeneration = historyLoadGeneration
            await existingTask.value
            guard !Task.isCancelled else { return }
            // Restart a cancelled shared request only if a newer caller has
            // not already taken ownership of its target and page.
            guard existingTask.isCancelled,
                  historyLoadGeneration == existingGeneration,
                  historyTarget?.id == target.id,
                  historyPageRequest == request,
                  !isLoadingHistory else { return }
        }

        historyLoadTask?.cancel()
        if historyTarget?.id != target.id {
            historyEntries = []
            historyHasLoaded = false
            historyHasMore = false
            historyIsStale = false
        }
        let generation = UUID()
        historyLoadGeneration = generation
        historyNeedsReload = false
        historyTarget = target
        historyPageRequest = request
        historyRetryRequest = nil
        historyErrorMessage = nil
        isLoadingHistory = true
        isLoadingMoreHistory = request.beforeRevision != nil
        if request == .refresh { historyIsStale = historyHasLoaded }

        let task = Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            guard let self else { return }
            await self.performHistoryLoad(target: target, request: request, generation: generation)
        }
        historyLoadTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performHistoryLoad(
        target: SvnDockHistoryTarget,
        request: HistoryPageRequest,
        generation: UUID
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        do {
            // One look-ahead row distinguishes a full final page from a page
            // with more visible history, even when revision numbers have gaps.
            let loaded = try await service.historyPage(
                for: target.workingCopy,
                relativePaths: target.relativePaths,
                limit: Self.historyPageSize + 1,
                beforeRevision: request.beforeRevision
            )
            try Task.checkCancellation()
            guard historyLoadGeneration == generation,
                  historyTarget?.id == target.id,
                  workspace.selectedWorkingCopyID == target.workingCopy.id else { return }
            guard loaded.allSatisfy({ entry in
                entry.revision > 0 && request.beforeRevision.map { entry.revision < $0 } != false
            }) else {
                throw SvnDockServiceError.unavailable("返回的历史记录超出了请求版本范围，请重试。")
            }
            var seen = Set<Int>()
            let unique = loaded.sorted { $0.revision > $1.revision }
                .filter { seen.insert($0.revision).inserted }
            let page = Array(unique.prefix(Self.historyPageSize))
            if request == .refresh {
                historyEntries = page
            } else {
                let existing = Set(historyEntries.map(\.revision))
                historyEntries.append(contentsOf: page.filter { !existing.contains($0.revision) })
            }
            historyHasMore = loaded.count > Self.historyPageSize
                && (historyEntries.last?.revision ?? 0) > 1
            historyHasLoaded = true
            historyIsStale = false
            finishHistoryLoad()
            historyNeedsReload = false
            historyRetryRequest = nil
        } catch is CancellationError {
            guard historyLoadGeneration == generation else { return }
            finishHistoryLoad()
            historyNeedsReload = true
            historyRetryRequest = request
        } catch {
            guard historyLoadGeneration == generation,
                  historyTarget?.id == target.id else { return }
            // A failed page must never advance its cursor or discard useful
            // rows. Retrying repeats this exact page, including failed refreshes.
            historyErrorMessage = error.localizedDescription
            historyRetryRequest = request
            finishHistoryLoad()
            historyNeedsReload = false
        }
    }

    private func finishHistoryLoad() {
        isLoadingHistory = false
        isLoadingMoreHistory = false
        historyLoadTask = nil
    }

    private func cancelHiddenHistoryLoad() {
        guard let task = historyLoadTask else { return }
        historyRetryRequest = historyPageRequest
        historyLoadGeneration = nil
        historyNeedsReload = true
        finishHistoryLoad()
        task.cancel()
    }

    func clearHistory() {
        historyLoadTask?.cancel()
        historyLoadGeneration = nil
        historyNeedsReload = false
        historyPageRequest = .refresh
        historyRetryRequest = nil
        historyTarget = nil
        historyEntries = []
        historyHasMore = false
        historyHasLoaded = false
        historyIsStale = false
        historyErrorMessage = nil
        finishHistoryLoad()
    }

    func invalidateHistory(for workingCopyID: UUID) {
        guard historyTarget?.workingCopy.id == workingCopyID else { return }
        historyLoadTask?.cancel()
        historyLoadGeneration = nil
        historyRetryRequest = .refresh
        historyNeedsReload = true
        historyIsStale = historyHasLoaded
        historyErrorMessage = nil
        finishHistoryLoad()
    }

    deinit {
        diffLoadTask?.cancel()
        historyLoadTask?.cancel()
        automaticLoadTask?.cancel()
    }
}
