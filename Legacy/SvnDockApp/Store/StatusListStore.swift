import AppKit
import Foundation
import Observation
import SvnDockCore

/// Own authoritative status snapshots, filtering, lazy directory state and cached tree inputs.
@MainActor
@Observable
final class StatusListStore {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) { self.workspace = workspace }

    var statusFilter: SvnDockStatusFilter = .all {
        didSet {
            if oldValue != statusFilter {
                if oldValue == .ignored || statusFilter == .ignored { workspace.selectedEntryIDs = [] }
                rebuildStatusPresentation(resetLimit: true, debounce: false)
                if statusFilter == .ignored { loadIgnoredEntriesIfNeeded() }
            }
        }
    }

    var searchQuery = "" {
        didSet {
            if oldValue != searchQuery { rebuildStatusPresentation(resetLimit: true, debounce: true) }
        }
    }

    var showsMissingDetails = false {
        didSet {
            if oldValue != showsMissingDetails { rebuildStatusPresentation(resetLimit: true, debounce: false) }
        }
    }

    var displayedEntries: [SvnDockStatusEntry] = [] {
        didSet { rebuildStatusTree() }
    }

    var hasLoadedStatus = false

    var statusRecoveryMessage: String?

    var backgroundRefreshWarning: String?

    @ObservationIgnored var isRefreshingStatusInBackground = false

    var filteredEntryCount = 0

    var isFilteringStatusEntries = false

    var ignoredEntries: [SvnDockStatusEntry] = []

    var hasLoadedIgnoredEntries = false

    var isLoadingIgnoredEntries = false

    var ignoredEntriesError: String?

    var expandedDirectoryIDs: Set<SvnDockStatusEntry.ID> = [] {
        didSet { rebuildStatusTree() }
    }

    var directoryChildrenByID: [
        SvnDockStatusEntry.ID: [SvnDockStatusEntry]
    ] = [:] {
        didSet {
            rebuildStatusTree()
            workspace.selection.reconcile(workspace.selectedEntryIDs, resolving: statusEntry(withID:))
        }
    }

    var loadingDirectoryIDs: Set<SvnDockStatusEntry.ID> = []

    var directoryErrorsByID: [SvnDockStatusEntry.ID: String] = [:]

    var directoryVisibleLimits: [SvnDockStatusEntry.ID: Int] = [:] {
        didSet { rebuildStatusTree() }
    }

    var ignoredEntryIndex: [SvnDockStatusEntry.ID: SvnDockStatusEntry] = [:]

    @ObservationIgnored var ignoredLoadTask: Task<Void, Never>?

    var ignoredLoadGeneration = UUID()

    var statusSnapshot = SvnDockStatusSnapshot.empty

    var filteredStatusEntries: [SvnDockStatusEntry] = []

    var visibleEntryLimit = SvnDockStore.initialVisibleEntryLimit

    var statusLoadGeneration = UUID()

    @ObservationIgnored var activeStatusLoadTask: Task<SvnDockStatusSnapshot, Error>?

    var statusPresentationGeneration = UUID()

    @ObservationIgnored var statusPresentationTask: Task<Void, Never>?

    var discoveredEntryIndex: [SvnDockStatusEntry.ID: SvnDockStatusEntry] = [:]

    @ObservationIgnored var directoryLoadTasks: [SvnDockStatusEntry.ID: Task<Void, Never>] = [:]

    var directoryLoadGenerations: [SvnDockStatusEntry.ID: UUID] = [:]

    var entries: [SvnDockStatusEntry] { statusSnapshot.entries }

    var finderBadgeWarning: String? { statusSnapshot.finderBadgeWarning }

    var statusCounts: SvnDockStatusCounts { statusSnapshot.counts }

    var missingEntryCount: Int { statusSnapshot.missingEntries.count }

    var missingAdditionCount: Int { statusSnapshot.missingAdditionCount }

    var missingVersionedCount: Int { statusSnapshot.missingVersionedCount }

    var groupedMissingCount: Int { statusSnapshot.groupedMissingCount }

    var hasMoreFilteredEntries: Bool {
        displayedEntries.count < filteredEntryCount
    }

    var nextVisibleEntryCount: Int {
        min(SvnDockStore.visibleEntryBatchSize, filteredEntryCount - displayedEntries.count)
    }

    var primarySelectedEntry: SvnDockStatusEntry? {
        guard let id = workspace.selectedEntryIDs.min() else { return nil }
        return statusEntry(withID: id)
    }

    var committableEntries: [SvnDockStatusEntry] {
        statusSnapshot.committableEntries
    }

    var finderTargetOutsideChangeList: SvnDockStatusEntry? {
        guard let entry = workspace.finderSelectedTarget?.entry,
              entry.workingCopyID == workspace.selectedWorkingCopyID,
              !statusSnapshot.containsEntry(withID: entry.id) else { return nil }
        return entry
    }

    var hasPendingChanges: Bool {
        workspace.selectedPresentationGroupPath == nil && !statusSnapshot.committableEntries.isEmpty
    }

    func loadIgnoredEntriesIfNeeded() {
        guard statusFilter == .ignored, !hasLoadedIgnoredEntries,
              !isLoadingIgnoredEntries, let workingCopy = workspace.selectedWorkingCopy else { return }
        let generation = UUID()
        ignoredLoadGeneration = generation
        isLoadingIgnoredEntries = true
        ignoredEntriesError = nil
        ignoredLoadTask = Task { [weak self, weak workspace = workspace, service = workspace.service] in
            do {
                let entries = try await service.ignoredEntries(for: workingCopy)
                try Task.checkCancellation()
                guard let self, let workspace, self.ignoredLoadGeneration == generation,
                      workspace.selectedWorkingCopyID == workingCopy.id else { return }
                self.ignoredEntries = entries.filter {
                    $0.workingCopyID == workingCopy.id && $0.status == .ignored
                }.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
                self.ignoredEntryIndex = Dictionary(
                    self.ignoredEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
                )
                self.hasLoadedIgnoredEntries = true
                self.isLoadingIgnoredEntries = false
                self.ignoredLoadTask = nil
                if self.statusFilter == .ignored {
                    self.rebuildStatusPresentation(resetLimit: true, debounce: false)
                }
            } catch {
                guard let self, let workspace, self.ignoredLoadGeneration == generation,
                      workspace.selectedWorkingCopyID == workingCopy.id else { return }
                self.isLoadingIgnoredEntries = false
                self.ignoredLoadTask = nil
                if !(error is CancellationError) {
                    self.ignoredEntriesError = error.localizedDescription
                }
            }
        }
    }

    func retryIgnoredEntries() {
        guard !workspace.isInteractionBlocked else { return }
        invalidateIgnoredEntries()
        loadIgnoredEntriesIfNeeded()
    }

    func invalidateIgnoredEntries() {
        ignoredLoadTask?.cancel()
        ignoredLoadTask = nil
        ignoredLoadGeneration = UUID()
        workspace.selectedEntryIDs.subtract(ignoredEntryIndex.keys)
        ignoredEntries = []
        ignoredEntryIndex = [:]
        hasLoadedIgnoredEntries = false
        isLoadingIgnoredEntries = false
        ignoredEntriesError = nil
        if statusFilter == .ignored {
            rebuildStatusPresentation(resetLimit: true, debounce: false)
        }
    }

    func showMoreStatusEntries() {
        displayedEntries = filteredStatusEntries
    }

    func selectAllFilteredStatusEntries() {
        guard !isFilteringStatusEntries else { return }
        var entryIDs = Set<SvnDockStatusEntry.ID>()
        entryIDs.reserveCapacity(filteredStatusEntries.count)
        for entry in filteredStatusEntries {
            entryIDs.insert(entry.id)
        }
        workspace.selectedEntryIDs = entryIDs
    }

    func canExpandDirectory(_ entry: SvnDockStatusEntry) -> Bool {
        entry.nodeKind == .directory
            && !entry.isSymbolicLink
            && (entry.status == .unversioned || entry.status == .added)
    }

    func isDirectoryExpanded(_ entry: SvnDockStatusEntry) -> Bool {
        expandedDirectoryIDs.contains(entry.id)
    }

    func isLoadingDirectory(_ entry: SvnDockStatusEntry) -> Bool {
        loadingDirectoryIDs.contains(entry.id)
    }

    func directoryError(for entry: SvnDockStatusEntry) -> String? {
        directoryErrorsByID[entry.id]
    }

    func visibleDirectoryChildren(
        for entry: SvnDockStatusEntry
    ) -> [SvnDockStatusEntry] {
        let children = directoryChildrenByID[entry.id, default: []]
        let limit = directoryVisibleLimits[
            entry.id,
            default: SvnDockStore.initialDirectoryChildLimit
        ]
        return Array(children.prefix(limit))
    }

    func hasMoreDirectoryChildren(for entry: SvnDockStatusEntry) -> Bool {
        directoryVisibleLimits[entry.id, default: SvnDockStore.initialDirectoryChildLimit]
            < directoryChildrenByID[entry.id, default: []].count
    }

    func remainingDirectoryChildCount(for entry: SvnDockStatusEntry) -> Int {
        let total = directoryChildrenByID[entry.id, default: []].count
        let visible = directoryVisibleLimits[entry.id, default: SvnDockStore.initialDirectoryChildLimit]
        return min(SvnDockStore.directoryChildBatchSize, max(0, total - visible))
    }

    func toggleDirectoryExpansion(for entry: SvnDockStatusEntry) {
        guard canExpandDirectory(entry),
              entry.workingCopyID == workspace.selectedWorkingCopyID else { return }

        if expandedDirectoryIDs.remove(entry.id) != nil {
            return
        }

        expandedDirectoryIDs.insert(entry.id)
        if directoryChildrenByID[entry.id] == nil,
           !loadingDirectoryIDs.contains(entry.id) {
            startLoadingDirectory(entry)
        }
    }

    func retryDirectoryLoad(for entry: SvnDockStatusEntry) {
        guard canExpandDirectory(entry),
              entry.workingCopyID == workspace.selectedWorkingCopyID else { return }
        directoryLoadTasks[entry.id]?.cancel()
        directoryChildrenByID[entry.id] = nil
        directoryErrorsByID[entry.id] = nil
        expandedDirectoryIDs.insert(entry.id)
        startLoadingDirectory(entry)
    }

    func showMoreDirectoryChildren(for entry: SvnDockStatusEntry) {
        let current = directoryVisibleLimits[
            entry.id,
            default: SvnDockStore.initialDirectoryChildLimit
        ]
        let total = directoryChildrenByID[entry.id, default: []].count
        directoryVisibleLimits[entry.id] = min(
            current + SvnDockStore.directoryChildBatchSize,
            total
        )
    }

    func startLoadingDirectory(_ entry: SvnDockStatusEntry) {
        guard let workingCopy = workspace.workingCopies.first(where: {
            $0.id == entry.workingCopyID
        }) else { return }

        let generation = UUID()
        directoryLoadGenerations[entry.id] = generation
        directoryErrorsByID[entry.id] = nil
        loadingDirectoryIDs.insert(entry.id)
        directoryVisibleLimits[entry.id] = SvnDockStore.initialDirectoryChildLimit

        let task = Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            guard let self else { return }
            let retainedWorkspace = workspace
            defer { withExtendedLifetime(retainedWorkspace) {} }
            await self.loadDirectoryChildren(
                of: entry,
                in: workingCopy,
                generation: generation
            )
        }
        directoryLoadTasks[entry.id] = task
    }

    func loadDirectoryChildren(
        of entry: SvnDockStatusEntry,
        in workingCopy: SvnDockWorkingCopy,
        generation: UUID
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        defer {
            if directoryLoadGenerations[entry.id] == generation {
                loadingDirectoryIDs.remove(entry.id)
                directoryLoadTasks[entry.id] = nil
                directoryLoadGenerations[entry.id] = nil
            }
        }
        do {
            let loadedChildren = try await workspace.service.directoryChildren(
                relativePath: entry.relativePath,
                in: workingCopy
            )
            try Task.checkCancellation()
            guard directoryLoadGenerations[entry.id] == generation,
                  workspace.selectedWorkingCopyID == workingCopy.id else { return }

            if let previousChildren = directoryChildrenByID[entry.id] {
                for child in previousChildren {
                    discoveredEntryIndex[child.id] = nil
                }
            }
            let children = loadedChildren.map { child in
                statusSnapshot.entry(withID: child.id) ?? child
            }
            for child in children {
                discoveredEntryIndex[child.id] = child
            }
            directoryChildrenByID[entry.id] = children
            directoryErrorsByID[entry.id] = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled,
                  directoryLoadGenerations[entry.id] == generation,
                  workspace.selectedWorkingCopyID == workingCopy.id else { return }
            directoryErrorsByID[entry.id] = error.localizedDescription
        }
    }

    func resetDirectoryTree() {
        for task in directoryLoadTasks.values {
            task.cancel()
        }
        directoryLoadTasks = [:]
        directoryLoadGenerations = [:]
        discoveredEntryIndex = [:]
        expandedDirectoryIDs = []
        directoryChildrenByID = [:]
        loadingDirectoryIDs = []
        directoryErrorsByID = [:]
        directoryVisibleLimits = [:]
    }

    func statusEntry(
        withID id: SvnDockStatusEntry.ID
    ) -> SvnDockStatusEntry? {
        statusSnapshot.entry(withID: id) ?? ignoredEntryIndex[id] ?? discoveredEntryIndex[id]
            ?? (workspace.finderSelectedTarget?.entry.id == id ? workspace.finderSelectedTarget?.entry : nil)
    }

    func selectedStatusEntries(
        where predicate: (SvnDockStatusEntry) -> Bool
    ) -> [SvnDockStatusEntry] {
        workspace.selection.entries.filter(predicate)
    }

    func rebuildStatusTree() {
        var entries = displayedEntries
        var seen = Set(entries.map(\.id))
        func collect(_ entry: SvnDockStatusEntry) {
            guard expandedDirectoryIDs.contains(entry.id) else { return }
            for child in visibleDirectoryChildren(for: entry) {
                if seen.insert(child.id).inserted { entries.append(child) }
                collect(child)
            }
        }
        for entry in displayedEntries { collect(entry) }
        workspace.statusListPresentation.update(entries: entries)
    }

    func apply(
        _ loadedSnapshot: SvnDockStatusSnapshot,
        to workingCopyID: UUID
    ) {
        workspace.cancelDifferenceClassification(clearResults: true)
        workspace.differenceSnapshotWorkingCopyID = workingCopyID
        hasLoadedStatus = true
        statusRecoveryMessage = nil
        resetDirectoryTree()
        statusSnapshot = loadedSnapshot
        let retainedSelection = Set(workspace.selectedEntryIDs.filter {
            loadedSnapshot.containsEntry(withID: $0)
        })
        workspace.selectedEntryIDs = retainedSelection
        workspace.selection.reconcile(retainedSelection, resolving: statusEntry(withID:))
        filteredStatusEntries = []
        filteredEntryCount = 0
        displayedEntries = []
        rebuildStatusPresentation(resetLimit: true, debounce: false)

        applyStatusSummary(loadedSnapshot, to: workingCopyID)
        if statusFilter == .ignored { loadIgnoredEntriesIfNeeded() }
        workspace.startDifferenceClassificationIfNeeded()
        workspace.inspector.selectionDidChange()
    }

    func applyStatusSummary(_ loadedSnapshot: SvnDockStatusSnapshot, to workingCopyID: UUID) {
        guard let index = workspace.workingCopies.firstIndex(where: { $0.id == workingCopyID }) else { return }
        workspace.workingCopies[index].counts = loadedSnapshot.counts
        workspace.workingCopies[index].lastRefreshedAt = .now
    }

    func clearStatusEntries() {
        workspace.cancelDifferenceClassification(clearResults: true)
        workspace.differenceSnapshotWorkingCopyID = nil
        hasLoadedStatus = false
        statusRecoveryMessage = nil
        workspace.clearDiff()
        workspace.finderSelectedTarget = nil
        invalidateIgnoredEntries()
        resetDirectoryTree()
        activeStatusLoadTask?.cancel()
        activeStatusLoadTask = nil
        statusLoadGeneration = UUID()
        statusPresentationTask?.cancel()
        statusPresentationTask = nil
        statusPresentationGeneration = UUID()
        statusSnapshot = .empty
        filteredStatusEntries = []
        visibleEntryLimit = SvnDockStore.initialVisibleEntryLimit
        filteredEntryCount = 0
        displayedEntries = []
        isFilteringStatusEntries = false
    }

    func invalidateStatusSummary(for workingCopyID: UUID) {
        guard let index = workspace.workingCopies.firstIndex(where: { $0.id == workingCopyID }) else { return }
        workspace.workingCopies[index].counts = .zero
        workspace.workingCopies[index].lastRefreshedAt = nil
    }

    func loadStatusSnapshot(
        for workingCopy: SvnDockWorkingCopy
    ) async throws -> SvnDockStatusSnapshot {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        workspace.cancelDifferenceClassification(clearResults: true)
        rebuildStatusPresentation(resetLimit: false, debounce: false)
        workspace.finderSelectedTarget = nil
        invalidateIgnoredEntries()
        activeStatusLoadTask?.cancel()
        let generation = UUID()
        statusLoadGeneration = generation
        let service = workspace.service
        let task = Task {
            try await service.status(for: workingCopy)
        }
        activeStatusLoadTask = task

        defer {
            if statusLoadGeneration == generation {
                activeStatusLoadTask = nil
            }
        }

        do {
            let snapshot = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard statusLoadGeneration == generation else {
                throw CancellationError()
            }
            return snapshot
        } catch {
            // A failed scan is not evidence of a clean working copy. In
            // particular, mutations may already have changed every old row.
            // An obsolete request must never invalidate a newer selection.
            if statusLoadGeneration == generation, workspace.selectedWorkingCopyID == workingCopy.id {
                clearStatusEntries()
                workspace.selectedEntryIDs = []
                invalidateStatusSummary(for: workingCopy.id)
                workspace.invalidateRemoteStatus(for: workingCopy.id)
                workspace.invalidateHistory(for: workingCopy.id)
                let detail = error is CancellationError ? "状态读取已取消。" : error.localizedDescription
                statusRecoveryMessage = "无法确认当前本地状态，旧变更列表已失效。请重新读取成功后再操作。\n" + detail
            }
            throw error
        }
    }

    func rebuildStatusPresentation(resetLimit: Bool, debounce: Bool) {
        statusPresentationTask?.cancel()
        statusPresentationTask = nil
        let generation = UUID()
        statusPresentationGeneration = generation

        if resetLimit {
            visibleEntryLimit = SvnDockStore.initialVisibleEntryLimit
        }

        let normalizedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = statusFilter
        let hiddenIDs: Set<SvnDockStatusEntry.ID> = filter == .ignored ? [] : workspace.hiddenDifferenceEntryIDs
        let sourceEntries = filter == .ignored ? ignoredEntries
            : (showsMissingDetails || !normalizedQuery.isEmpty
                ? statusSnapshot.entries : statusSnapshot.groupedEntries)

        if filter == .all, normalizedQuery.isEmpty, hiddenIDs.isEmpty {
            applyFilteredStatusEntries(sourceEntries, generation: generation)
            return
        }

        isFilteringStatusEntries = true
        statusPresentationTask = Task.detached(priority: .userInitiated) { [weak workspace = workspace] in
            do {
                if debounce {
                    try await Task.sleep(for: .milliseconds(200))
                }

                var matchingEntries: [SvnDockStatusEntry] = []
                matchingEntries.reserveCapacity(min(sourceEntries.count, 1_000))
                for (index, entry) in sourceEntries.enumerated() {
                    if index.isMultiple(of: 256) {
                        try Task.checkCancellation()
                    }
                    guard filter.includes(entry) else { continue }
                    guard !hiddenIDs.contains(entry.id) else { continue }
                    if normalizedQuery.isEmpty
                        || entry.relativePath.localizedStandardContains(normalizedQuery)
                        || entry.status.displayName.localizedStandardContains(normalizedQuery) {
                        matchingEntries.append(entry)
                    }
                }
                try Task.checkCancellation()
                await workspace?.applyFilteredStatusEntries(
                    matchingEntries,
                    generation: generation
                )
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    func applyFilteredStatusEntries(
        _ entries: [SvnDockStatusEntry],
        generation: UUID
    ) {
        guard statusPresentationGeneration == generation else { return }
        filteredStatusEntries = entries
        filteredEntryCount = entries.count
        displayedEntries = entries
        isFilteringStatusEntries = false
        statusPresentationTask = nil
    }

    deinit {
        ignoredLoadTask?.cancel()
        activeStatusLoadTask?.cancel()
        statusPresentationTask?.cancel()
    }
}
