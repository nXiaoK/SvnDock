import AppKit
import Foundation
import Observation
import SvnDockCore
import SwiftUI

@MainActor
@Observable
final class SvnDockStore {
    private static let initialVisibleEntryLimit = 500
    private static let visibleEntryBatchSize = 500
    private static let initialDirectoryChildLimit = 250
    private static let directoryChildBatchSize = 250
    private static let historyPageSize = 100

    private static let finderHandoffNotification = Notification.Name(
        "com.svndock.command-handoff"
    )

    private(set) var workingCopies: [SvnDockWorkingCopy] = []
    var selectedWorkingCopyID: UUID? {
        didSet {
            if oldValue != selectedWorkingCopyID {
                cancelDifferenceClassification(clearResults: true)
                clearDiff()
                clearHistory()
                finderSelectedTarget = nil
                invalidateIgnoredEntries()
            }
        }
    }
    var selectedEntryIDs: Set<SvnDockStatusEntry.ID> = [] {
        didSet {
            selection.reconcile(selectedEntryIDs, resolving: statusEntry(withID:))
            if oldValue != selectedEntryIDs {
                clearDiff()
                if !selectedEntryIDs.isEmpty, let target = finderSelectedTarget,
                   !selectedEntryIDs.contains(target.entry.id) {
                    finderSelectedTarget = nil
                }
            }
        }
    }

    var statusFilter: SvnDockStatusFilter = .all {
        didSet {
            if oldValue != statusFilter {
                if oldValue == .ignored || statusFilter == .ignored { selectedEntryIDs = [] }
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
    var differenceFilter: SvnDockDifferenceFilter = .all {
        didSet {
            guard oldValue != differenceFilter else { return }
            if differenceFilter == .all { cancelDifferenceClassification(clearResults: false) }
            updateDifferenceVisibility()
            startDifferenceClassificationIfNeeded()
        }
    }
    private(set) var isCheckingDifferences = false
    private(set) var hiddenDifferenceCount = 0
    private(set) var uncheckedDifferenceCount = 0
    var showsMissingDetails = false {
        didSet {
            if oldValue != showsMissingDetails { rebuildStatusPresentation(resetLimit: true, debounce: false) }
        }
    }
    private(set) var displayedEntries: [SvnDockStatusEntry] = [] {
        didSet { rebuildStatusTree() }
    }
    private(set) var hasLoadedStatus = false
    private(set) var statusRecoveryMessage: String?
    private(set) var filteredEntryCount = 0
    private(set) var isFilteringStatusEntries = false
    private(set) var ignoredEntries: [SvnDockStatusEntry] = []
    private(set) var hasLoadedIgnoredEntries = false
    private(set) var isLoadingIgnoredEntries = false
    private(set) var ignoredEntriesError: String?
    private(set) var finderSelectedTarget: SvnDockFinderTarget?
    private(set) var commitInitialSelectedEntryIDs: Set<SvnDockStatusEntry.ID>?
    private(set) var commitInitiallyExcludedEntryIDs: Set<SvnDockStatusEntry.ID> = []
    private(set) var finderBadgeRefreshError: String?
    private(set) var finderIntegrationError: String?
    private(set) var metadataWarningsByWorkingCopyID: [UUID: String] = [:]
    private(set) var finderBadgesLastRefreshedAt: Date?
    private var expandedDirectoryIDs: Set<SvnDockStatusEntry.ID> = [] {
        didSet { rebuildStatusTree() }
    }
    private var directoryChildrenByID: [
        SvnDockStatusEntry.ID: [SvnDockStatusEntry]
    ] = [:] {
        didSet {
            rebuildStatusTree()
            selection.reconcile(selectedEntryIDs, resolving: statusEntry(withID:))
        }
    }
    private var loadingDirectoryIDs: Set<SvnDockStatusEntry.ID> = []
    private var directoryErrorsByID: [SvnDockStatusEntry.ID: String] = [:]
    private var directoryVisibleLimits: [SvnDockStatusEntry.ID: Int] = [:] {
        didSet { rebuildStatusTree() }
    }
    var inspectorTab: SvnDockInspectorTab = .diff {
        didSet {
            if oldValue == .diff, inspectorTab != .diff { clearDiff() }
            if oldValue == .history, inspectorTab != .history {
                cancelHiddenHistoryLoad()
            }
        }
    }
    private(set) var diffText = ""
    private(set) var diffLoadError: String?
    private(set) var isLoadingDiff = false
    private(set) var historyEntries: [SvnDockLogEntry] = []
    private(set) var historyTarget: SvnDockHistoryTarget?
    private(set) var historyHasMore = false
    private(set) var historyHasLoaded = false
    private(set) var historyIsStale = false
    private(set) var isLoadingMoreHistory = false
    private(set) var isLoadingHistory = false
    private(set) var historyErrorMessage: String?

    private(set) var activeOperation: SvnDockOperationState? {
        didSet {
            if let activeOperation, activeOperation.kind != .checkingRemote {
                cancelDifferenceClassification(clearResults: true)
                rebuildStatusPresentation(resetLimit: false, debounce: false)
            } else if activeOperation == nil {
                startDifferenceClassificationIfNeeded()
            }
        }
    }
    private(set) var operationRecords: [SvnDockOperationRecord] = []
    private var remoteStatusByWorkingCopyID: [UUID: SvnDockRemoteStatusState] = [:]
    private var remoteStatusGeneration: [UUID: UUID] = [:]
    var presentedError: SvnDockUserFacingError?
    var isPresentingCommit = false {
        didSet {
            if isPresentingCommit { cancelDifferenceClassification(clearResults: false) }
            else { startDifferenceClassificationIfNeeded() }
        }
    }
    var isPresentingCheckout = false
    private(set) var checkoutPresentationID = UUID()
    private(set) var checkoutError: String?
    private(set) var isCancellingCheckout = false
    private var checkoutTask: Task<Void, Never>?
    var isPresentingFileImporter = false
    private(set) var fileImportRequest: SvnDockFileImportRequest?
    private var isCompletingFileImport = false
    var isPresentingUnscheduleAddConfirmation = false
    var isPresentingMissingDeletionConfirmation = false
    var isPresentingFileRestore = false
    private(set) var pendingFileRestore: SvnDockFileRestoreRequest?
    var isPresentingRevertConfirmation = false
    var isPresentingRemovalConfirmation = false
    var isPresentingResolveConfirmation = false
    var isPresentingIgnoreRecommendations = false
    private(set) var ignoreRecommendationWorkingCopy: SvnDockWorkingCopy?
    var isPresentingIgnoreConfirmation = false
    var isPresentingIgnoreRemovalConfirmation = false

    private let service: any SvnDockServicing
    let transferProgress = SvnDockTransferProgressModel()
    let selection = SelectionStore()
    let statusListPresentation = StatusListPresentationModel()
    let commitDraftStore: SvnDockCommitDraftStore
    private let finderSharedDirectoryURL: URL?
    private var finderQueueCoordinator: FinderCommandQueueCoordinator?
    private var finderBadgeRequestStore: FinderBadgeRefreshRequestStore?
    @ObservationIgnored private var finderBadgeRefreshTask: Task<Void, Never>?
    private var isRefreshingFinderBadges = false
    private var nextFinderBadgeRefreshByID: [UUID: Date] = [:]
    private var finderConsumerLease: FinderCommandConsumerLease?
    @ObservationIgnored private nonisolated(unsafe) var finderHandoffObserver: NSObjectProtocol?
    private var didRecoverFinderClaims = false
    private var isPreparingFinderQueue = false
    private var processingFinderCommandIDs: Set<UUID> = []
    private var finalizingFinderCommandIDs: Set<UUID> = [] {
        didSet {
            if finalizingFinderCommandIDs.isEmpty { startDifferenceClassificationIfNeeded() }
        }
    }
    private var rejectedFinderCommandIDs: Set<UUID> = []
    private var suppressedSelectionReloadID: UUID?
    private var startupTask: Task<Void, Never>?
    private var hasStarted = false
    private var pendingUnscheduleAdd: PendingUnscheduleAdd?
    private var pendingMissingDeletion: PendingMissingDeletion?
    private var pendingRevert: PendingRevert?
    private var pendingRemoval: SvnDockWorkingCopy?
    private var pendingResolve: PendingResolve?
    private var pendingIgnore: PendingIgnore?
    private var pendingIgnoreRemoval: PendingIgnoreRemoval?
    private var ignoredEntryIndex: [SvnDockStatusEntry.ID: SvnDockStatusEntry] = [:]
    private var ignoredLoadTask: Task<Void, Never>?
    private var ignoredLoadGeneration = UUID()
    private var statusSnapshot = SvnDockStatusSnapshot.empty
    private var differenceSnapshotWorkingCopyID: UUID?
    private var differenceKindsByID: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind] = [:]
    private var hiddenDifferenceEntryIDs: Set<SvnDockStatusEntry.ID> = []
    @ObservationIgnored private var differenceClassificationTask: Task<Void, Never>?
    private var differenceClassificationGeneration = UUID()
    private var filteredStatusEntries: [SvnDockStatusEntry] = []
    private var visibleEntryLimit = SvnDockStore.initialVisibleEntryLimit
    private var statusLoadGeneration = UUID()
    private var activeStatusLoadTask: Task<SvnDockStatusSnapshot, Error>?
    private var statusPresentationGeneration = UUID()
    private var statusPresentationTask: Task<Void, Never>?
    private var discoveredEntryIndex: [SvnDockStatusEntry.ID: SvnDockStatusEntry] = [:]
    private var directoryLoadTasks: [SvnDockStatusEntry.ID: Task<Void, Never>] = [:]
    private var directoryLoadGenerations: [SvnDockStatusEntry.ID: UUID] = [:]
    private var historyLoadGeneration: UUID?
    private var diffLoadGeneration = UUID()
    private var diffLoadTask: Task<String, Error>?
    private var historyLoadTask: Task<Void, Never>?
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
    private var isFinderQueueRecoveryPaused = false
    private var finderQueueRecoveryErrorID: UUID?
    private var isDrainingFinderQueue = false
    private var pendingCommitClaim: FinderCommandClaim?
    private(set) var commitWorkingCopy: SvnDockWorkingCopy?
    private var activeFinderCommandID: UUID? {
        didSet {
            if activeFinderCommandID == nil { startDifferenceClassificationIfNeeded() }
        }
    }

    init(
        service: any SvnDockServicing,
        finderSharedStore: FinderSharedStore? = nil,
        commitDraftStore: SvnDockCommitDraftStore? = nil
    ) {
        self.service = service
        self.commitDraftStore = commitDraftStore ?? SvnDockCommitDraftStore()
        self.finderSharedDirectoryURL = finderSharedStore?.directoryURL
        if let directoryURL = finderSharedDirectoryURL {
            do {
                self.finderQueueCoordinator = try FinderCommandQueueCoordinator(directoryURL: directoryURL)
                self.finderBadgeRequestStore = try FinderBadgeRefreshRequestStore(baseDirectoryURL: directoryURL)
            } catch {
                self.finderIntegrationError = error.localizedDescription
            }
        }
        self.finderHandoffObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.finderHandoffNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isFinderQueueRecoveryPaused = false
                await self.processPendingFinderCommands()
            }
        }
    }

    deinit {
        differenceClassificationTask?.cancel()
        finderBadgeRefreshTask?.cancel()
        if let finderHandoffObserver {
            DistributedNotificationCenter.default().removeObserver(finderHandoffObserver)
        }
    }

    var selectedWorkingCopy: SvnDockWorkingCopy? {
        workingCopies.first { $0.id == selectedWorkingCopyID }
    }

    var selectedRemoteStatus: SvnDockRemoteStatusState {
        guard let id = selectedWorkingCopyID else { return SvnDockRemoteStatusState() }
        return remoteStatusByWorkingCopyID[id] ?? SvnDockRemoteStatusState()
    }

    func checkSelectedRemoteStatus() async {
        guard !isInteractionBlocked, let copy = selectedWorkingCopy else { return }
        let generation = UUID()
        remoteStatusGeneration[copy.id] = generation
        var state = remoteStatusByWorkingCopyID[copy.id] ?? SvnDockRemoteStatusState()
        state.isChecking = true
        state.lastError = nil
        remoteStatusByWorkingCopyID[copy.id] = state
        activeOperation = SvnDockOperationState(kind: .checkingRemote, detail: copy.name)
        do {
            let snapshot = try await service.checkRemoteStatus(for: copy)
            try Task.checkCancellation()
            guard remoteStatusGeneration[copy.id] == generation,
                  workingCopies.contains(where: { $0.id == copy.id && $0.rootURL == copy.rootURL }) else {
                activeOperation = nil
                return
            }
            state.snapshot = snapshot
            state.isStale = false
        } catch {
            state.isStale = state.snapshot != nil
            state.lastError = error is CancellationError ? "检查已取消。" : error.localizedDescription
        }
        state.isChecking = false
        if remoteStatusGeneration[copy.id] == generation {
            remoteStatusByWorkingCopyID[copy.id] = state
        }
        activeOperation = nil
        await processPendingFinderCommands()
    }

    private func invalidateRemoteStatus(for id: UUID) {
        guard var state = remoteStatusByWorkingCopyID[id] else { return }
        state.isStale = state.snapshot != nil
        remoteStatusByWorkingCopyID[id] = state
    }

    private func recordOperation(_ record: SvnDockOperationRecord) {
        operationRecords = SvnDockOperationRecord.prepending(record, to: operationRecords)
    }

    var entries: [SvnDockStatusEntry] { statusSnapshot.entries }
    var finderBadgeWarning: String? { statusSnapshot.finderBadgeWarning }
    var selectedEntries: [SvnDockStatusEntry] { selection.entries }
    var statusCounts: SvnDockStatusCounts { statusSnapshot.counts }
    var missingEntryCount: Int { statusSnapshot.missingEntries.count }
    var missingAdditionCount: Int { statusSnapshot.missingAdditionCount }
    var missingVersionedCount: Int { statusSnapshot.missingVersionedCount }
    var groupedMissingCount: Int { statusSnapshot.groupedMissingCount }

    var hasMoreFilteredEntries: Bool {
        displayedEntries.count < filteredEntryCount
    }

    var nextVisibleEntryCount: Int {
        min(Self.visibleEntryBatchSize, filteredEntryCount - displayedEntries.count)
    }

    var primarySelectedEntry: SvnDockStatusEntry? {
        guard let id = selectedEntryIDs.min() else { return nil }
        return statusEntry(withID: id)
    }

    var committableEntries: [SvnDockStatusEntry] {
        statusSnapshot.committableEntries
    }

    var finderTargetOutsideChangeList: SvnDockStatusEntry? {
        guard let entry = finderSelectedTarget?.entry,
              entry.workingCopyID == selectedWorkingCopyID,
              !statusSnapshot.containsEntry(withID: entry.id) else { return nil }
        return entry
    }

    var hasPendingChanges: Bool {
        !statusSnapshot.committableEntries.isEmpty
    }

    /// Status scans and presentation building are read-only. Keeping the
    /// sidebar navigable during those operations lets users leave a large
    /// working copy while SVN is still walking the disk.
    var isSidebarNavigationBlocked: Bool {
        if hasBlockingPresentation
            || activeFinderCommandID != nil
            || !finalizingFinderCommandIDs.isEmpty {
            return true
        }
        guard let kind = activeOperation?.kind else { return false }
        switch kind {
        case .refreshing, .checkingRemote:
            return false
        case .loading, .checkingOut, .updating, .committing, .adding, .unschedulingAdd, .deleting,
             .reverting, .cleaning, .resolving, .ignoring, .unignoring:
            return true
        }
    }

    var isBusy: Bool {
        activeOperation != nil
            || activeFinderCommandID != nil
            || !finalizingFinderCommandIDs.isEmpty
    }

    var isInteractionBlocked: Bool {
        isBusy || hasBlockingPresentation
    }

    var isReadOnlyInteractionBlocked: Bool { hasBlockingPresentation }

    var finderQueueRecoveryNeedsRetry: Bool {
        isFinderQueueRecoveryPaused
            && presentedError?.id == finderQueueRecoveryErrorID
    }

    var pendingRemovalName: String {
        pendingRemoval?.name ?? "所选目录"
    }

    var pendingConflictReview: SvnDockConflictReview? { pendingResolve?.review }

    var pendingResolveName: String {
        pendingResolve?.displayName ?? "所选项目"
    }

    var pendingResolveAllowsReplacement: Bool {
        pendingResolve?.allowsFileReplacement == true
    }

    var pendingIgnoreMessage: String {
        pendingIgnore?.message
            ?? "该规则会写入父目录的 svn:ignore 属性，并需要提交后才能与团队共享。"
    }

    var canLoadMoreHistory: Bool {
        !isLoadingHistory
            && historyTarget != nil
            && historyHasMore
            && !historyIsStale
            && (historyEntries.last?.revision ?? 0) > 1
    }

    private var hasBlockingPresentation: Bool {
        isPresentingCommit
            || isPresentingCheckout
            || fileImportRequest != nil
            || isPresentingUnscheduleAddConfirmation
            || isPresentingMissingDeletionConfirmation
            || isPresentingFileRestore
            || isPresentingRevertConfirmation
            || isPresentingRemovalConfirmation
            || isPresentingResolveConfirmation
            || isPresentingIgnoreRecommendations
            || isPresentingIgnoreConfirmation
            || isPresentingIgnoreRemovalConfirmation
            || presentedError != nil
    }

    func selectedWorkingCopyDidChange(to expectedID: UUID?) async {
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
        if historyTarget?.workingCopy.id != selectedWorkingCopyID {
            clearHistory()
        }
        clearStatusEntries()
        selectedEntryIDs = []
        diffText = ""
        await reloadSelectedWorkingCopy()
    }

    /// Menu actions also work when the main window and its selection observer
    /// are absent. Suppress that observer if a window opens during this scan.
    func selectWorkingCopyFromMenu(_ id: UUID) async {
        guard !isSidebarNavigationBlocked,
              workingCopies.contains(where: { $0.id == id }),
              selectedWorkingCopyID != id else { return }

        suppressedSelectionReloadID = id
        selectedWorkingCopyID = id
        clearHistory()
        clearStatusEntries()
        selectedEntryIDs = []
        await reloadSelectedWorkingCopy()
    }

    func requestDirectoryImport() {
        guard !isBusy, !hasBlockingPresentation else { return }
        fileImportRequest = .init(purpose: .workingCopies)
        isPresentingFileImporter = true
    }

    func retryFinderQueueRecovery() async {
        isFinderQueueRecoveryPaused = false
        finderQueueRecoveryErrorID = nil
        presentedError = nil
        await processPendingFinderCommands()
    }

    func retryFinderIntegration() async {
        guard let directoryURL = finderSharedDirectoryURL else { return }
        do {
            if finderQueueCoordinator == nil {
                finderQueueCoordinator = try FinderCommandQueueCoordinator(directoryURL: directoryURL)
            }
            if finderBadgeRequestStore == nil {
                finderBadgeRequestStore = try FinderBadgeRefreshRequestStore(baseDirectoryURL: directoryURL)
            }
            await retryFinderQueueRecovery()
            if finderConsumerLease != nil, didRecoverFinderClaims {
                finderIntegrationError = nil
                startFinderBadgeRefreshIfNeeded()
            }
        } catch {
            finderIntegrationError = error.localizedDescription
        }
    }

    /// Establishes the App's process-lifetime queue lease before recovering
    /// only App-owned claims. A second App instance stays read-only for Finder
    /// requests while the live owner retains the advisory lock.
    private func prepareFinderQueueIfNeeded() async -> Bool {
        guard let coordinator = finderQueueCoordinator else { return false }
        if finderConsumerLease != nil, didRecoverFinderClaims {
            return true
        }
        if isPreparingFinderQueue {
            while isPreparingFinderQueue {
                do {
                    try await Task.sleep(for: .milliseconds(20))
                } catch {
                    return false
                }
            }
            return finderConsumerLease != nil && didRecoverFinderClaims
        }

        isPreparingFinderQueue = true
        defer { isPreparingFinderQueue = false }

        do {
            if finderConsumerLease == nil {
                finderConsumerLease = try await coordinator.acquireConsumerLease(
                    for: .application
                )
            }
            guard let lease = finderConsumerLease else {
                // Another live App owns this consumer role. Launch Services
                // normally routes the URL to that process, so this instance
                // must not recover or claim its files.
                finderIntegrationError = "另一个 SvnDock 实例正在处理 Finder 操作，请使用该实例。"
                return false
            }
            if !didRecoverFinderClaims {
                _ = try await coordinator.recoverOrphanedClaims(
                    for: .application,
                    lease: lease
                )
                didRecoverFinderClaims = true
            }
            finderIntegrationError = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            pauseFinderQueueRecovery(
                for: error,
                title: "无法恢复 Finder 操作"
            )
            return false
        }
    }

    /// Loading belongs to the shared store rather than any one window. An
    /// unstructured task survives SwiftUI cancelling a disappearing view's
    /// task, and reopening a window preserves the current selection and draft.
    func startIfNeeded() async {
        if let startupTask {
            await startupTask.value
            return
        }
        guard !hasStarted else { return }

        let task = Task { [self] in
            defer { startupTask = nil }
            guard await load() else { return }
            hasStarted = true
            startFinderBadgeRefreshIfNeeded()
            await processPendingFinderCommands()
        }
        startupTask = task
        await task.value
    }

    @discardableResult
    func load() async -> Bool {
        guard await waitForFinderRoutingToFinish() else { return false }
        _ = await prepareFinderQueueIfNeeded()
        if presentedError?.id == finderQueueRecoveryErrorID {
            // The persistent integration warning keeps this failure visible
            // while ordinary working-copy loading remains available.
            presentedError = nil
        }
        return await perform(kind: .loading) { [self] in
            let loadedCopies = try await service.loadRegisteredWorkingCopies()
            workingCopies = loadedCopies.sorted(by: Self.copySort)

            if !workingCopies.contains(where: { $0.id == selectedWorkingCopyID }) {
                let nextID = workingCopies.first?.id
                if selectedWorkingCopyID != nextID {
                    suppressedSelectionReloadID = nextID
                    selectedWorkingCopyID = nextID
                }
            }

            guard let workingCopy = selectedWorkingCopy else {
                clearStatusEntries()
                return
            }

            let loadedEntries = try await loadStatusSnapshot(for: workingCopy)
            guard selectedWorkingCopyID == workingCopy.id else { return }
            apply(loadedEntries, to: workingCopy.id)
        }
    }

    var finderBadgeStatusMessage: String {
        if let error = finderIntegrationError { return "Finder 集成不可用：\(error)" }
        if let error = finderBadgeRefreshError { return "Finder 状态更新失败：\(error)" }
        if let refreshed = finderBadgesLastRefreshedAt {
            return "最近刷新 Finder 状态：\(refreshed.formatted(date: .omitted, time: .standard))"
        }
        return "等待 Finder 打开已登记的工作副本。"
    }

    private func startFinderBadgeRefreshIfNeeded() {
        guard finderBadgeRequestStore != nil, finderBadgeRefreshTask == nil else { return }
        finderBadgeRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self else { return }
                await self.refreshFinderBadgesIfNeeded()
            }
        }
    }

    /// Finder only supplies bounded directory hints. The trusted service
    /// validates each target and reads SVN while retaining the WC lease.
    /// Background reads never change the user's selection or open error sheets.
    func refreshFinderBadgesIfNeeded(now: Date = .now) async {
        guard let requestStore = finderBadgeRequestStore, finderConsumerLease != nil, !isInteractionBlocked,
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
                guard !Task.isCancelled, !isInteractionBlocked else { return }
                guard now >= nextFinderBadgeRefreshByID[copy.id, default: .distantPast] else { continue }
                let directories = Array(Set(grouped[copy.id, default: []].map(\.directoryPath))).sorted()
                let preferredPaths = Array(Set(grouped[copy.id, default: []].flatMap(\.itemPaths))).sorted()
                do {
                    try await service.refreshFinderBadges(for: copy, directoryPaths: Array(directories.prefix(32)),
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
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return
        }

        guard let workingCopy = selectedWorkingCopy else {
            clearStatusEntries()
            selectedEntryIDs = []
            diffText = ""
            clearHistory()
            return
        }

        let expectedID = workingCopy.id
        await perform(
            kind: .refreshing,
            detail: workingCopy.name,
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            guard selectedWorkingCopyID == expectedID else { return }
            selectedEntryIDs = []
            diffText = ""
            let loadedEntries = try await loadStatusSnapshot(for: workingCopy)
            guard selectedWorkingCopyID == expectedID else { return }
            apply(loadedEntries, to: expectedID)
            invalidateRemoteStatus(for: expectedID)
            invalidateHistory(for: expectedID)
            await refreshMetadata(for: workingCopy)
        }
    }

    private func registerImportedWorkingCopies(at urls: [URL]) async {
        guard !urls.isEmpty else { return }
        // The captured importer request owns the interaction gate until the
        // registration and refresh finish, so no Finder request can interleave.
        await perform(kind: .loading, detail: "登记工作副本", allowDuringFinderRouting: true) { [self] in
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
                    let copy = try await service.registerWorkingCopy(at: url)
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
                presentedError = SvnDockUserFacingError(
                    title: "部分目录无法添加",
                    message: registrationErrors.joined(separator: "\n")
                )
            }
        }

        await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
    }

    func registerDroppedWorkingCopies(at urls: [URL]) async {
        guard !isInteractionBlocked, !urls.isEmpty else { return }
        let directories = urls.filter { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return url.isFileURL && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        guard directories.count == urls.count else {
            present(SvnDockServiceError.unavailable("请拖入本地 SVN 工作副本文件夹。"), title: "无法登记工作副本")
            return
        }
        await registerImportedWorkingCopies(at: directories)
    }

    func requestRemoval(of workingCopy: SvnDockWorkingCopy? = nil) {
        guard !isInteractionBlocked,
              let requestedCopy = workingCopy ?? selectedWorkingCopy else { return }
        pendingRemoval = requestedCopy
        isPresentingRemovalConfirmation = true
    }

    func cancelRemoval() {
        pendingRemoval = nil
        isPresentingRemovalConfirmation = false
    }

    func confirmRemoval() {
        guard let workingCopy = pendingRemoval, activeOperation == nil else {
            cancelRemoval()
            return
        }

        pendingRemoval = nil
        activeOperation = SvnDockOperationState(
            kind: .loading,
            detail: "移除 \(workingCopy.name)"
        )
        isPresentingRemovalConfirmation = false

        Task { [weak self] in
            await self?.executeConfirmedRemoval(workingCopy)
        }
    }

    private func executeConfirmedRemoval(_ workingCopy: SvnDockWorkingCopy) async {
        var succeeded = false
        do {
            try await service.unregisterWorkingCopy(id: workingCopy.id)
            commitDraftStore.remove(for: workingCopy)
            metadataWarningsByWorkingCopyID[workingCopy.id] = nil
            workingCopies.removeAll { $0.id == workingCopy.id }
            if historyTarget?.workingCopy.id == workingCopy.id {
                clearHistory()
            }
            if selectedWorkingCopyID == workingCopy.id {
                let nextID = workingCopies.first?.id
                if let nextID {
                    suppressedSelectionReloadID = nextID
                }
                selectedWorkingCopyID = nextID
                clearStatusEntries()
                selectedEntryIDs = []
                diffText = ""
            }
            succeeded = true
        } catch is CancellationError {
            // A cancelled removal leaves the registry unchanged.
        } catch {
            present(error, title: operationFailureTitle(for: .loading))
        }

        activeOperation = nil
        if succeeded, selectedWorkingCopyID != nil {
            await reloadSelectedWorkingCopy()
        }
        await processPendingFinderCommands()
    }

    func updateSelectedWorkingCopy(
        allowDuringFinderRouting: Bool = false
    ) async {
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return
        }
        guard let workingCopy = selectedWorkingCopy else {
            present(SvnDockServiceError.noWorkingCopySelected, title: "无法更新")
            return
        }
        await update(
            workingCopyIDs: [workingCopy.id],
            allowDuringFinderRouting: allowDuringFinderRouting
        )
    }

    @discardableResult
    func update(
        workingCopyIDs: Set<UUID>,
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return false
        }
        let copies = workingCopies.filter { workingCopyIDs.contains($0.id) }
        guard !copies.isEmpty else { return false }
        for copy in copies {
            invalidateRemoteStatus(for: copy.id)
            invalidateHistory(for: copy.id)
        }

        let detail = copies.count == 1 ? copies[0].name : "\(copies.count) 个工作副本"
        var allSucceeded = true
        let succeeded = await perform(
            kind: .updating,
            detail: detail,
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            let progressID = beginTransferProgress(kind: .updating, workingCopy: copies[0], totalWorkingCopies: copies.count)
            defer { endTransferProgress(id: progressID) }
            for (copyIndex, copy) in copies.enumerated() {
                try Task.checkCancellation()
                selectTransferWorkingCopy(copy, index: copyIndex, id: progressID)
                let startedAt = Date()
                var mutationError: Error?
                do {
                    try await withReportedTransferProgress(id: progressID) { report in
                        try await self.service.update(workingCopies: [copy], progress: report)
                    }
                    try Task.checkCancellation()
                } catch {
                    mutationError = error
                }
                // Every attempted update can change disk state, even on error
                // or cancellation. Keep the operation gate until an independent
                // read refreshes this copy's summary, not just the selected one.
                setTransferProgressPhase("正在核验本地状态…", id: progressID)
                let verificationError = await refreshAfterMutation(in: copy, operationTitle: "更新", refreshMetadata: true)
                completeTransferWorkingCopy(copyIndex + 1, id: progressID)
                let cancelled = Task.isCancelled || mutationError is CancellationError
                let outcome: SvnDockOperationRecord.Outcome = cancelled || verificationError != nil
                    ? .uncertain : mutationError == nil ? .success : .failure
                if outcome != .success { allSucceeded = false }
                let conflicts = workingCopies.first { $0.id == copy.id }?.counts.conflicts ?? 0
                let summary: String
                switch outcome {
                case .success:
                    summary = conflicts > 0 ? "更新命令完成，发现 \(conflicts) 项冲突需要处理" : "更新命令完成，已刷新本地状态"
                case .failure:
                    summary = "更新未完成，已重新读取本地状态；未自动重试"
                case .uncertain:
                    summary = "更新结果待确认，本地文件可能已部分更新；未自动重试"
                }
                let detail = [mutationError?.localizedDescription, verificationError].compactMap { $0 }.joined(separator: "\n")
                recordOperation(.init(workingCopy: copy, actionTitle: "更新", startedAt: startedAt,
                                      outcome: outcome, summary: summary, detail: detail.isEmpty ? nil : detail))
                if cancelled { throw CancellationError() }
            }
        }
        return succeeded && allSucceeded
    }

    func requestCommit(
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !isInteractionBlocked else { return }
        guard hasPendingChanges else { return }
        commitWorkingCopy = selectedWorkingCopy
        pendingCommitClaim = finderClaim
        commitInitialSelectedEntryIDs = finderClaim == nil ? nil
            : Set(committableEntries.filter { selectedEntryIDs.contains($0.id) }.map(\.id))
        commitInitiallyExcludedEntryIDs = finderClaim == nil ? hiddenDifferenceEntryIDs : []
        isPresentingCommit = true
    }

    func cancelCommit() {
        isPresentingCommit = false
        commitPresentationDidDismiss()
    }

    /// Handles both the explicit Cancel button and native sheet dismissal.
    /// A successful commit clears the claim before dismissing, so this method
    /// cannot accidentally turn a completed request into a cancellation.
    func commitPresentationDidDismiss() {
        guard !isPresentingCommit else { return }
        commitInitialSelectedEntryIDs = nil
        commitInitiallyExcludedEntryIDs = []
        commitWorkingCopy = nil
        guard let claim = pendingCommitClaim else { return }
        pendingCommitClaim = nil
        finalizeAwaitingFinderClaim(claim, outcome: .cancelled)
    }

    /// Captures the exact commit request and publishes busy state before the
    /// button action returns. This closes the double-click/cancel window in
    /// which two Tasks could otherwise race the same awaiting-user claim.
    func commit(message: String, entryIDs: Set<SvnDockStatusEntry.ID>) {
        guard activeOperation == nil else { return }
        let selection: SvnDockCommitCommandRequest
        do { selection = try commitSelection(message: message, entryIDs: entryIDs, allowEmptyMessage: false) }
        catch { present(error, title: "无法提交"); return }
        let workingCopy = selection.workingCopy
        let request = PendingCommitExecution(
            workingCopy: workingCopy,
            relativePaths: selection.relativePaths,
            message: selection.message,
            finderClaim: pendingCommitClaim
        )
        pendingCommitClaim = nil
        invalidateRemoteStatus(for: workingCopy.id)
        invalidateHistory(for: workingCopy.id)
        activeOperation = SvnDockOperationState(
            kind: .committing,
            detail: workingCopy.name
        )
        let progressID = beginTransferProgress(kind: .committing, workingCopy: workingCopy,
                                              selectedItemCount: selection.relativePaths.count)

        Task { [weak self] in
            await self?.executeCommit(request, progressID: progressID)
        }
    }

    func captureCommitCommandPreview(message: String, entryIDs: Set<SvnDockStatusEntry.ID>) throws -> SvnDockCommitCommandRequest {
        guard isPresentingCommit, !isBusy else { throw CancellationError() }
        return try commitSelection(message: message, entryIDs: entryIDs, allowEmptyMessage: true)
    }

    func loadCommitCommandPreview(_ request: SvnDockCommitCommandRequest) async throws -> SvnDockCommitCommandPreview {
        try Task.checkCancellation()
        let preview = try await service.commitCommandPreview(workingCopy: request.workingCopy,
            relativePaths: request.relativePaths, message: request.message)
        try Task.checkCancellation()
        return preview
    }

    /// The preview and actual commit capture exactly the same eligible subset,
    /// independent of the diff row being inspected or the current path filter.
    private func commitSelection(message: String, entryIDs: Set<SvnDockStatusEntry.ID>,
                                 allowEmptyMessage: Bool) throws -> SvnDockCommitCommandRequest {
        guard let copy = commitWorkingCopy ?? selectedWorkingCopy, copy.id == selectedWorkingCopyID else {
            throw SvnDockServiceError.noWorkingCopySelected
        }
        let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmptyMessage || !normalized.isEmpty else { throw SvnDockServiceError.emptyCommitMessage }
        let selected = entries.filter { entryIDs.contains($0.id) && $0.status.canCommit }
        guard !selected.isEmpty else { throw SvnDockServiceError.noCommittableFiles }
        return .init(workingCopy: copy, relativePaths: selected.map(\.relativePath), message: normalized)
    }

    private func executeCommit(_ request: PendingCommitExecution, progressID: UUID) async {
        defer { endTransferProgress(id: progressID) }
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            activeOperation = nil
            present(error, title: "无法开始 Finder 提交")
            return
        }

        var succeeded = false
        var commitError: Error?
        do {
            try Task.checkCancellation()
            try await withReportedTransferProgress(id: progressID) { report in
                try await self.service.commit(
                    workingCopy: request.workingCopy,
                    relativePaths: request.relativePaths,
                    message: request.message,
                    progress: report
                )
            }
            succeeded = true
        } catch is CancellationError {
            commitError = CancellationError()
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            commitError = error
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
            present(error, title: operationFailureTitle(for: .committing))
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }

        if succeeded, !Task.isCancelled {
            commitDraftStore.remove(for: request.workingCopy)
        }
        let outcome: SvnDockOperationRecord.Outcome
        if succeeded, !Task.isCancelled {
            outcome = .success
        } else if let error = commitError as? SVNSelectedCommitError,
                  Self.isPreflightFailure(error) {
            outcome = .failure
        } else if commitError is SVNCommandBuilderError {
            outcome = .failure
        } else {
            outcome = .uncertain
        }
        let summary = outcome == .success ? "提交完成，可在历史中查看"
            : outcome == .failure ? "提交前检查未通过，草稿已保留"
            : "提交结果待确认，草稿已保留"
        recordOperation(.init(workingCopy: request.workingCopy, actionTitle: "提交", startedAt: startedAt,
                              outcome: outcome, summary: summary,
                              detail: outcome == .uncertain
                                ? "请先检查仓库历史与本地状态，确认是否已提交，再决定是否重试。\n\(commitError?.localizedDescription ?? "操作已中断。")"
                                : commitError?.localizedDescription))
        activeOperation = nil
        if succeeded {
            setTransferProgressPhase("提交命令已完成，正在刷新本地状态…", id: progressID)
            await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
            isPresentingCommit = false
            await processPendingFinderCommands()
        }
    }

    private static func isPreflightFailure(_ error: SVNSelectedCommitError) -> Bool {
        switch error {
        case .changedSelection, .missingParent, .externalWorkingCopy, .switchedTarget, .repositoryIdentityChanged: true
        case .commandFailed: false
        }
    }

    @discardableResult
    func addSelectedEntries(
        entryIDs: Set<SvnDockStatusEntry.ID>? = nil,
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        guard let workingCopy = selectedWorkingCopy else { return false }
        let targetIDs = entryIDs ?? selectedEntryIDs
        let selected = targetIDs.compactMap { statusEntry(withID: $0) }
        guard selected.count == targetIDs.count, !selected.isEmpty,
              selected.allSatisfy({ entry in
                  entry.workingCopyID == workingCopy.id
                      && (entry.status == .unversioned
                          || (entry.status == .added && entry.nodeKind == .directory))
              }) else { return false }
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return false
        }
        guard selectedWorkingCopyID == workingCopy.id else { return false }

        let succeeded = await perform(
            kind: .adding,
            detail: "\(selected.count) 个项目",
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            try await service.add(
                relativePaths: selected.map(\.relativePath),
                in: workingCopy
            )
        }
        await reloadSelectedWorkingCopy(
            allowDuringFinderRouting: allowDuringFinderRouting
        )
        return succeeded
    }

    func requestUnscheduleAddConfirmation(
        for entry: SvnDockStatusEntry? = nil,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !isInteractionBlocked else { return }
        guard let workingCopy = selectedWorkingCopy else { return }

        let selected: [SvnDockStatusEntry]
        if let entry,
           let currentEntry = statusEntry(withID: entry.id),
           currentEntry.status == .added {
            selected = [currentEntry]
        } else if entry == nil {
            selected = selectedStatusEntries { $0.status == .added }
        } else {
            selected = []
        }
        guard !selected.isEmpty else {
            present(
                SvnDockServiceError.noScheduledAdditions,
                title: "无法取消添加"
            )
            return
        }

        pendingUnscheduleAdd = PendingUnscheduleAdd(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath),
            finderClaim: finderClaim,
            missingOnly: false
        )
        isPresentingUnscheduleAddConfirmation = true
    }

    func requestMissingAdditionCleanup(for entry: SvnDockStatusEntry? = nil, allMissing: Bool = false) {
        guard !isInteractionBlocked, let workingCopy = selectedWorkingCopy else { return }
        let selected: [SvnDockStatusEntry]
        if allMissing {
            selected = statusSnapshot.missingEntries.filter {
                $0.workingCopyID == workingCopy.id && $0.isMissingScheduledAddition
            }
        } else {
            selected = missingActionEntries(for: entry)
        }
        guard !selected.isEmpty, selected.allSatisfy(\.isMissingScheduledAddition) else { return }
        pendingUnscheduleAdd = PendingUnscheduleAdd(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath),
            finderClaim: nil,
            missingOnly: true
        )
        isPresentingUnscheduleAddConfirmation = true
    }

    // A context action applies to the selection only when its row belongs to
    // it. Never fall back to unrelated selected paths for a stale context row.
    private func missingActionEntries(for entry: SvnDockStatusEntry?) -> [SvnDockStatusEntry] {
        guard let workingCopy = selectedWorkingCopy else { return [] }
        if let entry {
            guard entry.workingCopyID == workingCopy.id,
                  let current = statusEntry(withID: entry.id),
                  current.workingCopyID == workingCopy.id else { return [] }
            if !selectedEntryIDs.contains(current.id) { return [current] }
        }
        let selected = selectedEntryIDs.compactMap(statusEntry(withID:))
        guard selected.count == selectedEntryIDs.count,
              selected.allSatisfy({ $0.workingCopyID == workingCopy.id }) else { return [] }
        return selected.sorted { $0.relativePath < $1.relativePath }
    }

    func canScheduleMissingDeletion(for entry: SvnDockStatusEntry) -> Bool {
        let selected = missingActionEntries(for: entry)
        return !selected.isEmpty && selected.allSatisfy { $0.isMissingVersioned && $0.relativePath != "." }
    }

    func canCleanupMissingAdditions(for entry: SvnDockStatusEntry) -> Bool {
        let selected = missingActionEntries(for: entry)
        return !selected.isEmpty && selected.allSatisfy(\.isMissingScheduledAddition)
    }

    func requestMissingDeletion(for entry: SvnDockStatusEntry? = nil, allMissing: Bool = false) {
        guard !isInteractionBlocked, let workingCopy = selectedWorkingCopy else { return }
        let selected = allMissing
            ? statusSnapshot.missingEntries.filter { $0.workingCopyID == workingCopy.id && $0.isMissingVersioned }
            : missingActionEntries(for: entry)
        guard !selected.isEmpty,
              selected.allSatisfy({ $0.isMissingVersioned && $0.relativePath != "." }) else { return }
        pendingMissingDeletion = PendingMissingDeletion(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath)
        )
        isPresentingMissingDeletionConfirmation = true
    }

    var missingDeletionConfirmationMessage: String {
        guard let request = pendingMissingDeletion else { return "" }
        let paths = request.relativePaths.prefix(5).joined(separator: "\n")
        let summary = request.relativePaths.count > 5 ? paths + "\n等 \(request.relativePaths.count) 个项目" : paths
        return "将这些已纳管且本地缺失的项目标记为 SVN 删除，目录包含其子项。标记后请在提交窗口中提交删除，仓库中的文件才会移除。提交前可通过还原撤销。\n\n\(summary)"
    }

    func cancelMissingDeletionConfirmation() {
        pendingMissingDeletion = nil
        isPresentingMissingDeletionConfirmation = false
    }

    func confirmMissingDeletion() {
        guard let request = pendingMissingDeletion, activeOperation == nil else {
            cancelMissingDeletionConfirmation()
            return
        }
        pendingMissingDeletion = nil
        activeOperation = SvnDockOperationState(kind: .deleting, detail: "\(request.relativePaths.count) 个项目")
        isPresentingMissingDeletionConfirmation = false
        Task { [weak self] in
            await self?.executeConfirmedMissingDeletion(request)
        }
    }

    private func executeConfirmedMissingDeletion(_ request: PendingMissingDeletion) async {
        do {
            try Task.checkCancellation()
            try await service.scheduleMissingDeletion(relativePaths: request.relativePaths, in: request.workingCopy)
        } catch is CancellationError {
            // Do not retry a mutation automatically after cancellation.
        } catch {
            present(error, title: operationFailureTitle(for: .deleting))
        }
        activeOperation = nil
        // SVN can fail after changing some targets. Refresh even on failure so
        // the user sees the actual schedules before deciding what to do next.
        if selectedWorkingCopyID == request.workingCopy.id {
            await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
        }
        await processPendingFinderCommands()
    }

    var isConfirmingMissingAdditionCleanup: Bool { pendingUnscheduleAdd?.missingOnly == true }

    var unscheduleAddConfirmationMessage: String {
        guard let request = pendingUnscheduleAdd else { return "" }
        let paths = request.relativePaths.prefix(3).joined(separator: "\n")
        let summary = request.relativePaths.count > 3 ? paths + "\n等 \(request.relativePaths.count) 个项目" : paths
        if request.missingOnly {
            return "将取消缺失项目尚未提交的添加计划，目录包含其子项。不会恢复文件、删除磁盘内容或提交仓库变更。若发现已纳管或状态已变化的项目，本次清理将停止。\n\n\(summary)"
        }
        return "普通新增文件和目录会保留在磁盘上，并恢复为未纳管状态。若范围内包含 SVN 复制、移动或冲突，整个操作将停止，以保护本地内容。\n\n\(summary)"
    }

    func cancelUnscheduleAddConfirmation() {
        let finderClaim = pendingUnscheduleAdd?.finderClaim
        pendingUnscheduleAdd = nil
        isPresentingUnscheduleAddConfirmation = false
        finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    /// Captures the confirmed paths before closing the alert so Finder cannot
    /// replace the selection while cancellation is being scheduled.
    func confirmUnscheduleAdd() {
        guard let request = pendingUnscheduleAdd, activeOperation == nil else {
            cancelUnscheduleAddConfirmation()
            return
        }

        pendingUnscheduleAdd = nil
        activeOperation = SvnDockOperationState(
            kind: .unschedulingAdd,
            detail: "\(request.relativePaths.count) 个项目"
        )
        isPresentingUnscheduleAddConfirmation = false

        Task { [weak self] in
            await self?.executeConfirmedUnscheduleAdd(request)
        }
    }

    private func executeConfirmedUnscheduleAdd(
        _ request: PendingUnscheduleAdd
    ) async {
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            activeOperation = nil
            present(error, title: "无法开始 Finder 取消添加")
            await processPendingFinderCommands()
            return
        }

        var succeeded = false
        do {
            try Task.checkCancellation()
            if request.missingOnly {
                try await service.cleanupMissingAdditions(relativePaths: request.relativePaths, in: request.workingCopy)
            } else {
                try await service.unscheduleAdd(relativePaths: request.relativePaths, in: request.workingCopy)
            }
            succeeded = true
        } catch is CancellationError {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
            present(error, title: operationFailureTitle(for: .unschedulingAdd))
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        activeOperation = nil
        if selectedWorkingCopyID == request.workingCopy.id {
            await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
        }
        await processPendingFinderCommands()
    }

    func requestRevertConfirmation(
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !isInteractionBlocked else { return }
        guard let workingCopy = selectedWorkingCopy else { return }
        let selected = selectedStatusEntries { $0.status.isChange }
        guard !selected.isEmpty else { return }

        pendingRevert = PendingRevert(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath),
            finderClaim: finderClaim
        )
        isPresentingRevertConfirmation = true
    }

    func cancelRevertConfirmation() {
        let finderClaim = pendingRevert?.finderClaim
        pendingRevert = nil
        isPresentingRevertConfirmation = false
        finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    var revertConfirmationMessage: String {
        guard let request = pendingRevert else { return "请重新选择需要还原的项目。" }
        let paths = request.relativePaths.sorted()
        let preview = paths.prefix(10).joined(separator: "\n")
        let remaining = paths.count > 10 ? "\n另有 \(paths.count - 10) 项" : ""
        return "工作副本：\(request.workingCopy.name)\n将还原 \(paths.count) 项：\n\(preview)\(remaining)\n\n普通目录仅还原自身属性；缺失、待删除或待添加目录可能递归恢复内容或取消添加计划。所选项目的未提交修改会丢弃，SvnDock 无法撤销。"
    }

    /// Captures the exact working copy and paths before dismissing the alert,
    /// then publishes the busy state synchronously. A waiting Finder request
    /// therefore cannot replace the selection before the revert starts.
    func confirmRevert() {
        guard let request = pendingRevert, activeOperation == nil else {
            cancelRevertConfirmation()
            return
        }

        pendingRevert = nil
        activeOperation = SvnDockOperationState(
            kind: .reverting,
            detail: "\(request.relativePaths.count) 个项目"
        )
        isPresentingRevertConfirmation = false

        Task { [weak self] in
            await self?.executeConfirmedRevert(request)
        }
    }

    private func executeConfirmedRevert(_ request: PendingRevert) async {
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            activeOperation = nil
            present(error, title: "无法开始 Finder 还原")
            await processPendingFinderCommands()
            return
        }

        var succeeded = false
        var mutationError: Error?
        do {
            try Task.checkCancellation()
            try await service.revert(
                relativePaths: request.relativePaths,
                in: request.workingCopy
            )
            succeeded = true
        } catch {
            mutationError = error
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        // Revert groups are not one transaction. Keep the operation gate until
        // an independent read finishes, even if the mutation task was cancelled.
        let verificationError = await refreshAfterMutation(in: request.workingCopy, operationTitle: "还原")
        let cancelled = Task.isCancelled || mutationError is CancellationError
            || (mutationError as? SvnDockRevertFailure)?.wasCancelled == true
        let outcome: SvnDockOperationRecord.Outcome = verificationError != nil || cancelled
            ? .uncertain : succeeded ? .success : .failure
        let detail = [mutationError?.localizedDescription, verificationError].compactMap { $0 }.joined(separator: "\n")
        recordOperation(.init(workingCopy: request.workingCopy, actionTitle: "还原", startedAt: startedAt,
            outcome: outcome,
            summary: outcome == .success ? "还原命令完成，已刷新本地状态" : "还原可能已部分生效，请检查当前状态；未自动重试",
            detail: detail.isEmpty ? nil : detail))
        if !succeeded || verificationError != nil || cancelled {
            presentedError = SvnDockUserFacingError(title: "还原结果需要检查",
                message: "还原可能已部分生效，未自动重试。\n" + (detail.isEmpty ? "操作已中断，已重新读取本地状态。" : detail))
        }
        activeOperation = nil
        await processPendingFinderCommands()
    }

    private func refreshAfterMutation(in workingCopy: SvnDockWorkingCopy, operationTitle: String,
                                      refreshMetadata: Bool = false) async -> String? {
        invalidateRemoteStatus(for: workingCopy.id)
        invalidateHistory(for: workingCopy.id)
        invalidateStatusSummary(for: workingCopy.id)
        if selectedWorkingCopyID == workingCopy.id {
            clearStatusEntries()
            selectedEntryIDs = []
        }
        let service = self.service
        let result = await Task.detached { () -> Result<SvnDockStatusSnapshot, Error> in
            do { return .success(try await service.status(for: workingCopy)) }
            catch { return .failure(error) }
        }.value
        guard workingCopies.contains(where: { $0.id == workingCopy.id && $0.rootURL == workingCopy.rootURL }) else { return nil }
        switch result {
        case let .success(snapshot):
            if selectedWorkingCopyID == workingCopy.id {
                apply(snapshot, to: workingCopy.id)
            } else {
                applyStatusSummary(snapshot, to: workingCopy.id)
            }
            if refreshMetadata {
                await Task.detached { [self] in await self.refreshMetadata(for: workingCopy) }.value
            }
            return nil
        case let .failure(error):
            invalidateStatusSummary(for: workingCopy.id)
            let message = "无法确认\(operationTitle)后的状态，旧变更列表已失效。请刷新成功后再选择项目执行操作。\n\(error.localizedDescription)"
            if selectedWorkingCopyID == workingCopy.id { statusRecoveryMessage = message }
            return message
        }
    }

    private func refreshMetadata(for workingCopy: SvnDockWorkingCopy) async {
        do {
            let metadata = try await service.refreshWorkingCopyMetadata(for: workingCopy)
            guard let index = workingCopies.firstIndex(where: {
                $0.id == workingCopy.id && $0.rootURL == workingCopy.rootURL
            }) else { return }
            workingCopies[index].repositoryURL = metadata.repositoryURL
            workingCopies[index].repositoryRootURL = metadata.repositoryRootURL
            workingCopies[index].repositoryUUID = metadata.repositoryUUID
            workingCopies[index].revision = metadata.revision
            metadataWarningsByWorkingCopyID[workingCopy.id] = nil
        } catch {
            guard workingCopies.contains(where: {
                $0.id == workingCopy.id && $0.rootURL == workingCopy.rootURL
            }) else { return }
            metadataWarningsByWorkingCopyID[workingCopy.id] =
                "仓库信息刷新失败，保留上次读取的信息：\(error.localizedDescription)"
        }
    }

    func showConflicts() {
        guard !isInteractionBlocked else { return }
        searchQuery = ""
        statusFilter = .conflicts
        inspectorTab = .diff
        selectedEntryIDs = Set(entries.first(where: { $0.status == .conflicted }).map { [$0.id] } ?? [])
    }

    func requestResolveAllConflicts() {
        guard !isInteractionBlocked, let workingCopy = selectedWorkingCopy else { return }
        presentConflictReview(
            for: workingCopy, candidates: entries.filter { $0.status == .conflicted }, finderClaim: nil
        )
    }

    func requestResolveConfirmation(
        for entry: SvnDockStatusEntry? = nil,
        preserveSelection: Bool = false,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !isInteractionBlocked else { return }
        guard let workingCopy = selectedWorkingCopy else { return }
        let candidates: [SvnDockStatusEntry]
        if let entry {
            if preserveSelection && selectedEntryIDs.contains(entry.id) {
                candidates = selectedEntries
            } else {
                candidates = statusEntry(withID: entry.id).map { [$0] } ?? []
            }
        } else {
            candidates = selectedEntries
        }
        presentConflictReview(for: workingCopy, candidates: candidates, finderClaim: finderClaim)
    }

    private func presentConflictReview(
        for workingCopy: SvnDockWorkingCopy,
        candidates: [SvnDockStatusEntry],
        finderClaim: FinderCommandClaim?
    ) {
        let conflicts = candidates.filter { $0.status == .conflicted }
            .sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        guard !conflicts.isEmpty else {
            present(SvnDockServiceError.noConflictedFiles, title: "无法解决冲突")
            return
        }
        pendingResolve = PendingResolve(
            review: SvnDockConflictReview(
                workingCopy: workingCopy, entries: conflicts,
                excludedSelectionCount: candidates.count - conflicts.count
            ),
            finderClaim: finderClaim
        )
        isPresentingResolveConfirmation = true
    }

    func conflictDiff(for entry: SvnDockStatusEntry, in review: SvnDockConflictReview) async throws -> String {
        guard pendingResolve?.review.id == review.id,
              review.entries.contains(where: { $0.id == entry.id && $0.relativePath == entry.relativePath }),
              workingCopies.contains(where: { $0.id == review.workingCopy.id && $0.rootURL == review.workingCopy.rootURL }) else {
            throw SvnDockServiceError.unavailable("冲突审阅范围已变化，请重新打开。")
        }
        return try await service.diff(relativePath: entry.relativePath, in: review.workingCopy)
    }

    func cancelResolveConfirmation() {
        let finderClaim = pendingResolve?.finderClaim
        pendingResolve = nil
        isPresentingResolveConfirmation = false
        finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    func confirmResolve(
        using resolution: SvnDockConflictResolution,
        reviewed: Bool = false,
        reviewID: UUID? = nil,
        selectedEntryIDs: Set<String>? = nil
    ) {
        guard reviewed, let request = pendingResolve,
              reviewID == request.review.id,
              activeOperation == nil else { return }
        let selectedIDs = selectedEntryIDs ?? Set(request.review.entries.map(\.id))
        let selectedEntries = request.review.entries.filter { selectedIDs.contains($0.id) }
        guard !selectedEntries.isEmpty, selectedEntries.count == selectedIDs.count,
              resolution == .working || selectedIDs.isSubset(of: request.review.replaceableEntryIDs) else { return }
        guard workingCopies.contains(where: {
            $0.id == request.workingCopy.id && $0.rootURL == request.workingCopy.rootURL
        }) else {
            cancelResolveConfirmation()
            present(SvnDockServiceError.unavailable("该工作副本已不在登记列表中，请重新选择。"), title: "无法解决冲突")
            return
        }

        let selectedRequest = PendingResolve(
            review: SvnDockConflictReview(
                workingCopy: request.workingCopy, entries: selectedEntries,
                excludedSelectionCount: request.review.excludedSelectionCount
            ),
            finderClaim: request.finderClaim
        )
        pendingResolve = nil
        invalidateRemoteStatus(for: request.workingCopy.id)
        invalidateHistory(for: request.workingCopy.id)
        activeOperation = SvnDockOperationState(
            kind: .resolving,
            detail: selectedRequest.displayName
        )
        isPresentingResolveConfirmation = false

        Task { [weak self] in
            await self?.executeConfirmedResolve(selectedRequest, resolution: resolution)
        }
    }

    private func executeConfirmedResolve(
        _ request: PendingResolve,
        resolution: SvnDockConflictResolution
    ) async {
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            activeOperation = nil
            present(error, title: "无法开始 Finder 冲突处理")
            await processPendingFinderCommands()
            return
        }

        var succeeded = false
        var resolutionError: Error?
        do {
            try Task.checkCancellation()
            try await service.resolve(
                relativePaths: request.relativePaths,
                using: resolution,
                in: request.workingCopy
            )
            succeeded = true
        } catch is CancellationError {
            resolutionError = CancellationError()
            // A conflict strategy is never retried without fresh confirmation.
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            resolutionError = error
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
            present(error, title: operationFailureTitle(for: .resolving))
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        let outcome: SvnDockOperationRecord.Outcome
        let summary: String
        if succeeded, !Task.isCancelled {
            outcome = .success
            summary = "已核实 \(request.relativePaths.count) 项冲突标记清除；如有本地变更仍需提交"
        } else if let verification = resolutionError as? SvnDockResolveVerificationError,
                  case .remainingConflicts(let paths) = verification {
            outcome = .failure
            summary = "处理后仍有 \(paths.count) 项冲突，请刷新检查"
        } else if resolutionError is SVNCommandBuilderError {
            outcome = .failure
            summary = "冲突处理未开始，请检查所选范围"
        } else if let serviceError = resolutionError as? SvnDockServiceError,
                  case .noConflictedFiles = serviceError {
            outcome = .failure
            summary = "所选冲突状态已变化，请刷新检查"
        } else {
            outcome = .uncertain
            summary = "冲突处理结果待确认，请刷新检查"
        }
        recordOperation(.init(
            workingCopy: request.workingCopy, actionTitle: "解决冲突", startedAt: startedAt,
            outcome: outcome, summary: summary,
            detail: "策略：\(resolution.displayName)\n范围：\n\(request.relativePaths.joined(separator: "\n"))"
                + (resolutionError.map { "\n" + $0.localizedDescription } ?? "")
                + (outcome == .uncertain ? "\n当前文件或冲突标记可能已改变。请先刷新核实，再决定后续操作；未自动重试。" : "")
        ))
        activeOperation = nil
        if !Task.isCancelled, selectedWorkingCopyID == request.workingCopy.id {
            // Even a failed multi-path command can have changed some paths.
            // Refresh behind the error alert without waiting for its dismissal.
            await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
            if statusFilter == .conflicts {
                selectedEntryIDs = Set(entries.first(where: { $0.status == .conflicted }).map { [$0.id] } ?? [])
            }
        }
        await processPendingFinderCommands()
    }

    func loadIgnoredEntriesIfNeeded() {
        guard statusFilter == .ignored, !hasLoadedIgnoredEntries,
              !isLoadingIgnoredEntries, let workingCopy = selectedWorkingCopy else { return }
        let generation = UUID()
        ignoredLoadGeneration = generation
        isLoadingIgnoredEntries = true
        ignoredEntriesError = nil
        ignoredLoadTask = Task { [weak self, service] in
            do {
                let entries = try await service.ignoredEntries(for: workingCopy)
                try Task.checkCancellation()
                guard let self, self.ignoredLoadGeneration == generation,
                      self.selectedWorkingCopyID == workingCopy.id else { return }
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
                guard let self, self.ignoredLoadGeneration == generation,
                      self.selectedWorkingCopyID == workingCopy.id else { return }
                self.isLoadingIgnoredEntries = false
                self.ignoredLoadTask = nil
                if !(error is CancellationError) {
                    self.ignoredEntriesError = error.localizedDescription
                }
            }
        }
    }

    func retryIgnoredEntries() {
        guard !isInteractionBlocked else { return }
        invalidateIgnoredEntries()
        loadIgnoredEntriesIfNeeded()
    }

    private func invalidateIgnoredEntries() {
        ignoredLoadTask?.cancel()
        ignoredLoadTask = nil
        ignoredLoadGeneration = UUID()
        selectedEntryIDs.subtract(ignoredEntryIndex.keys)
        ignoredEntries = []
        ignoredEntryIndex = [:]
        hasLoadedIgnoredEntries = false
        isLoadingIgnoredEntries = false
        ignoredEntriesError = nil
        if statusFilter == .ignored {
            rebuildStatusPresentation(resetLimit: true, debounce: false)
        }
    }

    var pendingIgnoreRemovalMessage: String {
        guard let request = pendingIgnoreRemoval else { return "" }
        let plan = request.plan
        let rules = plan.patterns.map { "• \($0)" }.joined(separator: "\n")
        return "项目：\(plan.targetRelativePath)\n将从“\(plan.parentRelativePath)”的 svn:ignore 移除：\n\(rules)\n\n"
            + plan.scopeSummary
            + "\n\n保留磁盘文件和其他忽略配置。父目录的属性变更需要提交后才能与团队共享。"
    }

    func requestIgnoreRemoval(for entry: SvnDockStatusEntry) async {
        guard !isInteractionBlocked, !isLoadingIgnoredEntries,
              let workingCopy = selectedWorkingCopy,
              let currentEntry = ignoredEntryIndex[entry.id],
              currentEntry.workingCopyID == workingCopy.id else { return }
        activeOperation = SvnDockOperationState(kind: .refreshing, detail: "正在核对忽略规则…")
        do {
            let plan = try await service.prepareIgnoreRemoval(for: currentEntry, in: workingCopy)
            try Task.checkCancellation()
            guard selectedWorkingCopyID == workingCopy.id,
                  ignoredEntryIndex[entry.id] != nil else {
                activeOperation = nil
                return
            }
            pendingIgnoreRemoval = PendingIgnoreRemoval(workingCopy: workingCopy, plan: plan)
            isPresentingIgnoreRemovalConfirmation = true
        } catch {
            if selectedWorkingCopyID == workingCopy.id, !(error is CancellationError) {
                present(error, title: "无法取消忽略")
            }
        }
        activeOperation = nil
        await processPendingFinderCommands()
    }

    func cancelIgnoreRemoval() {
        pendingIgnoreRemoval = nil
        isPresentingIgnoreRemovalConfirmation = false
    }

    func confirmIgnoreRemoval() {
        guard let request = pendingIgnoreRemoval, activeOperation == nil,
              selectedWorkingCopyID == request.workingCopy.id else {
            cancelIgnoreRemoval()
            return
        }
        pendingIgnoreRemoval = nil
        activeOperation = SvnDockOperationState(kind: .unignoring, detail: request.plan.targetRelativePath)
        isPresentingIgnoreRemovalConfirmation = false
        Task { [weak self] in
            await self?.executeIgnoreRemoval(request)
        }
    }

    private func executeIgnoreRemoval(_ request: PendingIgnoreRemoval) async {
        let startedAt = Date()
        var removalError: Error?
        do {
            try Task.checkCancellation()
            try await service.removeIgnoreRule(request.plan, in: request.workingCopy)
        } catch {
            removalError = error
            present(error, title: "取消忽略未完成")
        }
        recordOperation(.init(
            workingCopy: request.workingCopy, actionTitle: "取消忽略", startedAt: startedAt,
            outcome: removalError == nil ? .success : .uncertain,
            summary: removalError == nil ? "已取消忽略，父目录属性变更需要提交" : "请刷新核对忽略规则和文件状态",
            detail: "项目：\(request.plan.targetRelativePath)\n规则：\(request.plan.patterns.joined(separator: "、"))"
                + (removalError.map { "\n" + $0.localizedDescription } ?? "")
        ))
        activeOperation = nil
        if selectedWorkingCopyID == request.workingCopy.id {
            await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
            if removalError == nil, selectedWorkingCopyID == request.workingCopy.id {
                searchQuery = ""
                statusFilter = .unversioned
                if let restored = entries.first(where: { $0.relativePath == request.plan.targetRelativePath }),
                   restored.status == .unversioned {
                    selectedEntryIDs = [restored.id]
                }
            }
        }
        await processPendingFinderCommands()
    }

    func requestIgnoreRecommendations() {
        guard !isInteractionBlocked, let workingCopy = selectedWorkingCopy else { return }
        ignoreRecommendationWorkingCopy = workingCopy
        isPresentingIgnoreRecommendations = true
    }

    func prepareIgnoreRecommendations(in workingCopy: SvnDockWorkingCopy) async throws -> SvnDockIgnoreRecommendationPlan {
        guard activeOperation == nil, workingCopy.id == selectedWorkingCopyID else { throw CancellationError() }
        let plan = try await service.prepareIgnoreRecommendations(in: workingCopy)
        try Task.checkCancellation()
        guard workingCopy.id == selectedWorkingCopyID, isPresentingIgnoreRecommendations else { throw CancellationError() }
        return plan
    }

    func confirmIgnoreRecommendations(_ plan: SvnDockIgnoreRecommendationPlan, selectedIDs: Set<String>) {
        guard isPresentingIgnoreRecommendations, activeOperation == nil,
              plan.workingCopy.id == selectedWorkingCopyID,
              !selectedIDs.isEmpty, selectedIDs.isSubset(of: Set(plan.items.map(\.id))) else { return }
        activeOperation = .init(kind: .ignoring, detail: "添加 \(selectedIDs.count) 项推荐忽略规则")
        isPresentingIgnoreRecommendations = false
        Task { [weak self] in
            guard let self else { return }
            let start = Date()
            var failure: Error?
            do { try await service.applyIgnoreRecommendations(plan, selectedIDs: selectedIDs) }
            catch { failure = error }
            let verification = await refreshAfterMutation(in: plan.workingCopy, operationTitle: "添加忽略规则")
            let outcome: SvnDockOperationRecord.Outcome = verification != nil || failure is CancellationError
                ? .uncertain : failure == nil ? .success : .failure
            let detail = [failure?.localizedDescription, verification].compactMap { $0 }.joined(separator: "\n")
            recordOperation(.init(workingCopy: plan.workingCopy, actionTitle: "添加推荐忽略项", startedAt: start,
                outcome: outcome,
                summary: outcome == .success ? "已添加 \(selectedIDs.count) 项规则，文件保留在本地，待提交属性变更"
                    : "部分目录可能已经更新，请检查当前状态；未自动重试",
                detail: detail.isEmpty ? nil : detail))
            if !detail.isEmpty {
                presentedError = .init(title: "推荐忽略项结果需要检查", message: detail)
            }
            activeOperation = nil
            await processPendingFinderCommands()
        }
    }

    func requestIgnoreConfirmation(
        for entry: SvnDockStatusEntry,
        mode: SvnDockIgnoreMode,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        let selection = StatusActionSelection.context(for: entry, selectedEntries: selectedEntries)
        requestIgnoreConfirmation(
            for: mode == .name ? selection.ignorableEntries : selection.extensionIgnorableEntries,
            mode: mode, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim
        )
    }

    func requestIgnoreConfirmation(
        for entries: [SvnDockStatusEntry],
        mode: SvnDockIgnoreMode,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !isInteractionBlocked else { return }
        guard let workingCopy = selectedWorkingCopy, !entries.isEmpty else { return }
        do {
            let currentEntries = try entries.map { entry in
                guard entry.workingCopyID == workingCopy.id,
                      let current = statusEntry(withID: entry.id), current.status == .unversioned else {
                    throw SvnDockServiceError.invalidIgnoreTarget("所选项目已经不再是未纳管状态，请刷新后重试。")
                }
                return current
            }
            // Ignoring a selected directory already covers its descendants.
            // Writing a child's ignore property would add that parent to SVN
            // and undo the intended effect of ignoring the directory itself.
            let directories = Set(currentEntries.filter { $0.nodeKind == .directory }.map(\.relativePath))
            let targets = currentEntries.filter { entry in
                guard mode == .name else { return true }
                var parent = (entry.relativePath as NSString).deletingLastPathComponent
                while !parent.isEmpty {
                    if directories.contains(parent) { return false }
                    parent = (parent as NSString).deletingLastPathComponent
                }
                return true
            }
            let rules = try targets.map { try makeIgnoreRule(for: $0, mode: mode) }
            let preview = rules.prefix(10).map { "\($0.targetRelativePath) → \($0.parentRelativePath) / \($0.pattern)" }.joined(separator: "\n")
            let remaining = rules.count > 10 ? "\n另有 \(rules.count - 10) 项" : ""
            pendingIgnore = PendingIgnore(
                workingCopy: workingCopy, rules: rules,
                message: "工作副本：\(workingCopy.name)\n将按\(mode == .name ? "名称" : "扩展名")忽略 \(currentEntries.count) 项，生成 \(rules.count) 条规则：\n\(preview)\(remaining)\n\n规则写入各自父目录的 svn:ignore 属性；文件保留在本地。按名称忽略目录会包含其子项。扩展名规则会匹配同目录下所有同类文件。需要提交属性变更后才能与团队共享。",
                finderClaim: finderClaim
            )
            isPresentingIgnoreConfirmation = true
        } catch {
            present(error, title: "无法添加忽略规则")
        }
    }

    func cancelIgnoreConfirmation() {
        let finderClaim = pendingIgnore?.finderClaim
        pendingIgnore = nil
        isPresentingIgnoreConfirmation = false
        finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    func confirmIgnore() {
        guard let request = pendingIgnore, activeOperation == nil else {
            cancelIgnoreConfirmation()
            return
        }

        pendingIgnore = nil
        activeOperation = SvnDockOperationState(
            kind: .ignoring,
            detail: request.rules.first?.pattern
        )
        isPresentingIgnoreConfirmation = false

        Task { [weak self] in
            await self?.executeConfirmedIgnore(request)
        }
    }

    private func executeConfirmedIgnore(_ request: PendingIgnore) async {
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            activeOperation = nil
            present(error, title: "无法开始 Finder 忽略操作")
            await processPendingFinderCommands()
            return
        }

        var succeeded = false
        do {
            try Task.checkCancellation()
            try await service.addIgnoreRules(request.rules, in: request.workingCopy)
            succeeded = true
        } catch is CancellationError {
            // Ignore mutations are not retried without another confirmation.
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
            present(
                error,
                title: "添加忽略规则失败（部分目录可能已经更新）"
            )
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        activeOperation = nil
        if selectedWorkingCopyID == request.workingCopy.id {
            // Refresh even after failure because a multi-directory property
            // update can only provide best-effort partial completion.
            await reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
        }
        await processPendingFinderCommands()
    }

    private func makeIgnoreRule(
        for entry: SvnDockStatusEntry,
        mode: SvnDockIgnoreMode
    ) throws -> SvnDockIgnoreRule {
        guard entry.relativePath != "." else {
            throw SvnDockServiceError.invalidIgnoreTarget("不能忽略工作副本根目录。")
        }

        let path = entry.relativePath as NSString
        let parent = path.deletingLastPathComponent
        let name = path.lastPathComponent
        let pattern: String

        switch mode {
        case .name:
            pattern = name
        case .fileExtension:
            guard entry.nodeKind == .file else {
                throw SvnDockServiceError.invalidIgnoreTarget("只有文件可以按扩展名忽略。")
            }
            let fileExtension = path.pathExtension
            guard !fileExtension.isEmpty else {
                throw SvnDockServiceError.invalidIgnoreTarget("这个文件没有可用于忽略的扩展名。")
            }
            pattern = "*.\(fileExtension)"
        }

        let literalComponent = mode == .name ? pattern : path.pathExtension
        let unsafeCharacters = CharacterSet(charactersIn: "*?[]\\\n\r\0")
        guard !literalComponent.isEmpty,
              literalComponent.rangeOfCharacter(from: unsafeCharacters) == nil else {
            throw SvnDockServiceError.invalidIgnoreTarget(
                "名称包含 SVN 通配符或控制字符，无法安全生成忽略规则。"
            )
        }

        return SvnDockIgnoreRule(
            targetRelativePath: entry.relativePath,
            parentRelativePath: parent.isEmpty ? "." : parent,
            pattern: pattern,
            mode: mode
        )
    }

    @discardableResult
    func cleanupSelectedWorkingCopy(
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return false
        }
        guard let workingCopy = selectedWorkingCopy else { return false }
        let succeeded = await perform(
            kind: .cleaning,
            detail: workingCopy.name,
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            try await service.cleanup(workingCopy: workingCopy)
        }
        await reloadSelectedWorkingCopy(
            allowDuringFinderRouting: allowDuringFinderRouting
        )
        return succeeded
    }

    /// Resolves one opaque request ID written by the Finder extension. Paths
    /// remain in the App Group queue and never travel through the custom URL.
    func handleFinderURL(_ url: URL) async {
        guard url.scheme?.lowercased() == "svndock",
              url.host == "finder-command",
              finderQueueCoordinator != nil else { return }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let idText = components?.queryItems?.first(where: { $0.name == "request" })?.value,
              let requestID = UUID(uuidString: idText) else {
            return
        }

        // A fresh Finder action is an explicit retry signal after a prior
        // shared-directory enumeration failure in this app session.
        isFinderQueueRecoveryPaused = false
        guard await prepareFinderQueueIfNeeded() else { return }
        await processFinderCommand(id: requestID, waitForAgentHandoff: true)
        await processPendingFinderCommands()
    }

    /// Recovers valid requests left behind when Finder successfully wrote the
    /// queue file but the custom-URL wake-up was dropped by Launch Services.
    /// Stop after presenting interactive UI so a later request cannot replace
    /// the user's current confirmation context.
    func processPendingFinderCommands() async {
        guard let coordinator = finderQueueCoordinator,
              !isFinderQueueRecoveryPaused,
              !isDrainingFinderQueue else { return }
        guard await prepareFinderQueueIfNeeded() else { return }

        isDrainingFinderQueue = true
        defer { isDrainingFinderQueue = false }

        do {
            let commandIDs = try await coordinator.availableCommandIDs(for: .application)
            for commandID in commandIDs {
                await processFinderCommand(id: commandID)
                if hasBlockingPresentation {
                    break
                }
            }
        } catch is CancellationError {
            return
        } catch {
            pauseFinderQueueRecovery(
                for: error,
                title: "无法恢复 Finder 操作"
            )
        }
    }

    private func processFinderCommand(
        id requestID: UUID,
        waitForAgentHandoff: Bool = false
    ) async {
        guard let coordinator = finderQueueCoordinator else { return }
        guard !rejectedFinderCommandIDs.contains(requestID) else { return }
        guard processingFinderCommandIDs.insert(requestID).inserted else { return }
        defer { processingFinderCommandIDs.remove(requestID) }

        // Finder routes mutate the app's shared selection state. MainActor
        // prevents simultaneous instructions, but it is re-entrant across
        // `await`, so a separate gate is required to keep different requests
        // from switching roots underneath one another.
        while activeFinderCommandID != nil
            || activeOperation != nil
            || !finalizingFinderCommandIDs.isEmpty
            || hasBlockingPresentation {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
        activeFinderCommandID = requestID
        defer {
            if activeFinderCommandID == requestID {
                activeFinderCommandID = nil
            }
        }

        let claimed: FinderCommandClaim
        do {
            guard let result = try await claimFinderCommand(
                id: requestID,
                waitForAgentHandoff: waitForAgentHandoff
            ) else { return }
            claimed = result
        } catch is CancellationError {
            return
        } catch {
            rejectedFinderCommandIDs.insert(requestID)
            present(error, title: "无法读取 Finder 操作")
            return
        }

        let command = claimed.command
        do {
            try Task.checkCancellation()
            try validateFinderCommand(command)
        } catch is CancellationError {
            _ = await acknowledgeFinderClaim(claimed, outcome: .cancelled)
            return
        } catch {
            rejectedFinderCommandIDs.insert(requestID)
            if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                present(error, title: "无法处理 Finder 操作")
            }
            return
        }

        let commandAge = Date().timeIntervalSince(command.createdAt)
        guard commandAge <= 5 * 60, commandAge >= -60 else {
            rejectedFinderCommandIDs.insert(requestID)
            if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                present(
                    SvnDockServiceError.unavailable(
                        commandAge > 5 * 60
                            ? "这个 Finder 操作已经过期，请重新执行。"
                            : "这个 Finder 操作的创建时间无效，请重新执行。"
                    ),
                    title: commandAge > 5 * 60 ? "操作已过期" : "操作时间无效"
                )
            }
            return
        }

        if Self.finderCommandRequiresUserInteraction(command.kind) {
            let awaitingClaim: FinderCommandClaim
            do {
                awaitingClaim = try await coordinator.markAwaitingUser(claimed)
            } catch {
                rejectedFinderCommandIDs.insert(requestID)
                if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                    present(error, title: "无法准备 Finder 操作")
                }
                return
            }

            do {
                try await routeFinderCommand(command, interactiveClaim: awaitingClaim)
            } catch is CancellationError {
                _ = await acknowledgeFinderClaim(awaitingClaim, outcome: .cancelled)
            } catch {
                rejectedFinderCommandIDs.insert(requestID)
                if await acknowledgeFinderClaim(awaitingClaim, outcome: .rejected) {
                    presentFinderRoutingError(error)
                }
            }
            return
        }

        let executingClaim: FinderCommandClaim
        do {
            executingClaim = try await coordinator.markExecuting(claimed)
        } catch {
            rejectedFinderCommandIDs.insert(requestID)
            if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                present(error, title: "无法开始 Finder 操作")
            }
            return
        }

        do {
            try await routeFinderCommand(command)
            try Task.checkCancellation()
        } catch is CancellationError {
            await quarantineExecutedFinderClaim(executingClaim)
            return
        } catch {
            await quarantineExecutedFinderClaim(executingClaim)
            presentFinderRoutingError(error)
            return
        }

        _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
    }

    @discardableResult
    func loadDiffForSelection(
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return false
        }
        guard !Task.isCancelled else { return false }
        clearDiff()
        let generation = UUID()
        diffLoadGeneration = generation
        guard
            selectedEntryIDs.count == 1,
            let workingCopy = selectedWorkingCopy,
            let entry = primarySelectedEntry,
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
        diffText = ""
        defer {
            if diffLoadGeneration == generation {
                isLoadingDiff = false
                diffLoadTask = nil
            }
        }

        func isCurrentRequest() -> Bool {
            !Task.isCancelled && diffLoadGeneration == generation
                && selectedWorkingCopyID == workingCopy.id
                && selectedEntryIDs.count == 1
                && primarySelectedEntry?.id == expectedEntryID
        }

        do {
            let service = service
            let task = Task {
                if entry.isDirectoryDeletion { return entry.directoryDeletionSummary }
                return try await service.diff(relativePath: entry.relativePath, in: workingCopy)
            }
            diffLoadTask = task
            let loadedDiff = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard isCurrentRequest() else { return false }
            diffText = loadedDiff
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard isCurrentRequest() else { return false }
            diffText = ""
            diffLoadError = error.localizedDescription
            return false
        }
    }

    private func clearDiff() {
        diffLoadTask?.cancel()
        diffLoadTask = nil
        diffLoadGeneration = UUID()
        diffLoadError = nil
        if !diffText.isEmpty { diffText = "" }
        if isLoadingDiff { isLoadingDiff = false }
    }

    func diffText(for request: SvnDockDiffRequest) async throws -> String {
        try Task.checkCancellation()
        guard let workingCopy = workingCopies.first(where: {
            $0.id == request.workingCopyID
        }) else {
            throw SvnDockServiceError.unavailable(
                "该工作副本已不在 SvnDock 的登记列表中。"
            )
        }
        if let entry = statusSnapshot.entry(withID: "\(workingCopy.id.uuidString)::\(request.relativePath)"),
           entry.isDirectoryDeletion {
            return entry.directoryDeletionSummary
        }
        return try await service.diff(
            relativePath: request.relativePath,
            in: workingCopy
        )
    }

    func revisionDetails(for request: SvnDockRevisionRequest) async throws -> SVNRevisionDetails {
        guard let copy = workingCopies.first(where: { $0.id == request.workingCopyID }) else {
            throw SvnDockServiceError.unavailable("该工作副本已不在登记列表中。")
        }
        return try await service.revisionDetails(revision: request.revision, in: copy)
    }

    func revisionDiff(for request: SvnDockRevisionRequest, change: SVNChangedPath,
                      repositoryRoot: URL) async throws -> String {
        guard let copy = workingCopies.first(where: { $0.id == request.workingCopyID }) else {
            throw SvnDockServiceError.unavailable("该工作副本已不在登记列表中。")
        }
        return try await service.revisionDiff(revision: request.revision, change: change,
                                              repositoryRoot: repositoryRoot, in: copy)
    }

    func showHistoryForSelection(
        allowDuringFinderRouting: Bool = false
    ) async {
        guard let workingCopy = selectedWorkingCopy else {
            clearHistory()
            return
        }
        guard selectedEntryIDs.count <= 1 else {
            clearHistory()
            historyErrorMessage = "一次只能查看一个项目的提交历史。"
            inspectorTab = .history
            return
        }

        if let entry = primarySelectedEntry {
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
                preferredRepositoryPath: finderSelectedTarget?.entry.id == entry.id
                    ? finderSelectedTarget?.repositoryRelativePath : nil,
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
        guard await waitForFinderRoutingToFinish() else { return }
        if selectedWorkingCopyID != workingCopy.id {
            clearHistory()
            clearStatusEntries()
            selectedEntryIDs = []
            diffText = ""
            suppressedSelectionReloadID = workingCopy.id
            selectedWorkingCopyID = workingCopy.id
            await reloadSelectedWorkingCopy()
        }
        guard selectedWorkingCopyID == workingCopy.id else { return }
        // A sidebar/root-history action is explicit and must not inherit a
        // stale file selection from the diff or information inspector.
        selectedEntryIDs = []
        await showHistory(
            for: workingCopy,
            relativePaths: [],
            title: workingCopy.name,
            source: .workingCopy,
            allowDuringFinderRouting: false
        )
    }

    func ensureHistoryForSelection() async {
        guard inspectorTab == .history,
              let workingCopy = selectedWorkingCopy else { return }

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
        if selectedEntryIDs.isEmpty,
           historyTarget?.workingCopy.id == workingCopy.id,
           historyTarget?.source != .selection {
            return
        }
        await showHistoryForSelection()
    }

    private func historyTargetMatchesCurrentSelection(
        _ target: SvnDockHistoryTarget
    ) -> Bool {
        guard selectedEntryIDs.count <= 1 else { return false }

        switch target.source {
        case .selection:
            if selectedEntryIDs.isEmpty {
                return target.relativePaths.isEmpty
            }
            guard let entry = primarySelectedEntry else { return false }
            return target.relativePaths == [entry.relativePath]
        case .finderExplicit, .workingCopy:
            return selectedEntryIDs.isEmpty
        }
    }

    func refreshHistory() async {
        guard let target = historyTarget else {
            await showHistoryForSelection()
            return
        }
        await loadHistory(target: target, request: .refresh)
    }

    func retryHistory() async {
        guard let target = historyTarget else {
            await showHistoryForSelection()
            return
        }
        await loadHistory(target: target, request: historyRetryRequest ?? .refresh)
    }

    func loadMoreHistory() async {
        guard let target = historyTarget, canLoadMoreHistory,
              let revision = historyEntries.last?.revision else { return }
        await loadHistory(target: target, request: .older(beforeRevision: revision))
    }

    private func showHistory(
        for workingCopy: SvnDockWorkingCopy,
        relativePaths: [String],
        title: String,
        source: SvnDockHistoryTargetSource,
        preferredRepositoryPath: String? = nil,
        allowDuringFinderRouting: Bool
    ) async {
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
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
        if !allowDuringFinderRouting,
           !(await waitForFinderRoutingToFinish()) {
            return
        }
        guard !Task.isCancelled, selectedWorkingCopyID == target.workingCopy.id else { return }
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

        let task = Task { [weak self] in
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
                  selectedWorkingCopyID == target.workingCopy.id else { return }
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

    private func clearHistory() {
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

    private func invalidateHistory(for workingCopyID: UUID) {
        guard historyTarget?.workingCopy.id == workingCopyID else { return }
        historyLoadTask?.cancel()
        historyLoadGeneration = nil
        historyRetryRequest = .refresh
        historyNeedsReload = true
        historyIsStale = historyHasLoaded
        historyErrorMessage = nil
        finishHistoryLoad()
    }

    @discardableResult
    private func perform(
        kind: SvnDockOperationKind,
        detail: String? = nil,
        allowDuringFinderRouting: Bool = false,
        operation: @MainActor () async throws -> Void
    ) async -> Bool {
        while activeOperation != nil
            || (!allowDuringFinderRouting && (
                activeFinderCommandID != nil
                    || hasBlockingPresentation
            )) {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return false
            }
        }
        activeOperation = SvnDockOperationState(kind: kind, detail: detail)
        defer { activeOperation = nil }

        do {
            try await operation()
            return true
        } catch is CancellationError {
            return false
        } catch {
            present(error, title: operationFailureTitle(for: kind))
            return false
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
        selectedEntryIDs = entryIDs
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
            default: Self.initialDirectoryChildLimit
        ]
        return Array(children.prefix(limit))
    }

    func hasMoreDirectoryChildren(for entry: SvnDockStatusEntry) -> Bool {
        directoryVisibleLimits[entry.id, default: Self.initialDirectoryChildLimit]
            < directoryChildrenByID[entry.id, default: []].count
    }

    func remainingDirectoryChildCount(for entry: SvnDockStatusEntry) -> Int {
        let total = directoryChildrenByID[entry.id, default: []].count
        let visible = directoryVisibleLimits[entry.id, default: Self.initialDirectoryChildLimit]
        return min(Self.directoryChildBatchSize, max(0, total - visible))
    }

    func toggleDirectoryExpansion(for entry: SvnDockStatusEntry) {
        guard canExpandDirectory(entry),
              entry.workingCopyID == selectedWorkingCopyID else { return }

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
              entry.workingCopyID == selectedWorkingCopyID else { return }
        directoryLoadTasks[entry.id]?.cancel()
        directoryChildrenByID[entry.id] = nil
        directoryErrorsByID[entry.id] = nil
        expandedDirectoryIDs.insert(entry.id)
        startLoadingDirectory(entry)
    }

    func showMoreDirectoryChildren(for entry: SvnDockStatusEntry) {
        let current = directoryVisibleLimits[
            entry.id,
            default: Self.initialDirectoryChildLimit
        ]
        let total = directoryChildrenByID[entry.id, default: []].count
        directoryVisibleLimits[entry.id] = min(
            current + Self.directoryChildBatchSize,
            total
        )
    }

    private func startLoadingDirectory(_ entry: SvnDockStatusEntry) {
        guard let workingCopy = workingCopies.first(where: {
            $0.id == entry.workingCopyID
        }) else { return }

        let generation = UUID()
        directoryLoadGenerations[entry.id] = generation
        directoryErrorsByID[entry.id] = nil
        loadingDirectoryIDs.insert(entry.id)
        directoryVisibleLimits[entry.id] = Self.initialDirectoryChildLimit

        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadDirectoryChildren(
                of: entry,
                in: workingCopy,
                generation: generation
            )
        }
        directoryLoadTasks[entry.id] = task
    }

    private func loadDirectoryChildren(
        of entry: SvnDockStatusEntry,
        in workingCopy: SvnDockWorkingCopy,
        generation: UUID
    ) async {
        defer {
            if directoryLoadGenerations[entry.id] == generation {
                loadingDirectoryIDs.remove(entry.id)
                directoryLoadTasks[entry.id] = nil
                directoryLoadGenerations[entry.id] = nil
            }
        }
        do {
            let loadedChildren = try await service.directoryChildren(
                relativePath: entry.relativePath,
                in: workingCopy
            )
            try Task.checkCancellation()
            guard directoryLoadGenerations[entry.id] == generation,
                  selectedWorkingCopyID == workingCopy.id else { return }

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
                  selectedWorkingCopyID == workingCopy.id else { return }
            directoryErrorsByID[entry.id] = error.localizedDescription
        }
    }

    private func resetDirectoryTree() {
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

    private func statusEntry(
        withID id: SvnDockStatusEntry.ID
    ) -> SvnDockStatusEntry? {
        statusSnapshot.entry(withID: id) ?? ignoredEntryIndex[id] ?? discoveredEntryIndex[id]
            ?? (finderSelectedTarget?.entry.id == id ? finderSelectedTarget?.entry : nil)
    }

    private func selectedStatusEntries(
        where predicate: (SvnDockStatusEntry) -> Bool
    ) -> [SvnDockStatusEntry] {
        selection.entries.filter(predicate)
    }

    private func rebuildStatusTree() {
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
        statusListPresentation.update(entries: entries)
    }

    private func apply(
        _ loadedSnapshot: SvnDockStatusSnapshot,
        to workingCopyID: UUID
    ) {
        cancelDifferenceClassification(clearResults: true)
        differenceSnapshotWorkingCopyID = workingCopyID
        hasLoadedStatus = true
        statusRecoveryMessage = nil
        resetDirectoryTree()
        statusSnapshot = loadedSnapshot
        selectedEntryIDs = Set(selectedEntryIDs.filter {
            loadedSnapshot.containsEntry(withID: $0)
        })
        filteredStatusEntries = []
        filteredEntryCount = 0
        displayedEntries = []
        rebuildStatusPresentation(resetLimit: true, debounce: false)

        applyStatusSummary(loadedSnapshot, to: workingCopyID)
        if statusFilter == .ignored { loadIgnoredEntriesIfNeeded() }
        startDifferenceClassificationIfNeeded()
    }

    private func applyStatusSummary(_ loadedSnapshot: SvnDockStatusSnapshot, to workingCopyID: UUID) {
        guard let index = workingCopies.firstIndex(where: { $0.id == workingCopyID }) else { return }
        workingCopies[index].counts = loadedSnapshot.counts
        workingCopies[index].lastRefreshedAt = .now
    }

    private func clearStatusEntries() {
        cancelDifferenceClassification(clearResults: true)
        differenceSnapshotWorkingCopyID = nil
        hasLoadedStatus = false
        statusRecoveryMessage = nil
        clearDiff()
        finderSelectedTarget = nil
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
        visibleEntryLimit = Self.initialVisibleEntryLimit
        filteredEntryCount = 0
        displayedEntries = []
        isFilteringStatusEntries = false
    }

    private func invalidateStatusSummary(for workingCopyID: UUID) {
        guard let index = workingCopies.firstIndex(where: { $0.id == workingCopyID }) else { return }
        workingCopies[index].counts = .zero
        workingCopies[index].lastRefreshedAt = nil
    }

    private func loadStatusSnapshot(
        for workingCopy: SvnDockWorkingCopy
    ) async throws -> SvnDockStatusSnapshot {
        cancelDifferenceClassification(clearResults: true)
        rebuildStatusPresentation(resetLimit: false, debounce: false)
        finderSelectedTarget = nil
        invalidateIgnoredEntries()
        activeStatusLoadTask?.cancel()
        let generation = UUID()
        statusLoadGeneration = generation
        let service = service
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
            if statusLoadGeneration == generation, selectedWorkingCopyID == workingCopy.id {
                clearStatusEntries()
                selectedEntryIDs = []
                invalidateStatusSummary(for: workingCopy.id)
                invalidateRemoteStatus(for: workingCopy.id)
                invalidateHistory(for: workingCopy.id)
                let detail = error is CancellationError ? "状态读取已取消。" : error.localizedDescription
                statusRecoveryMessage = "无法确认当前本地状态，旧变更列表已失效。请重新读取成功后再操作。\n" + detail
            }
            throw error
        }
    }

    /// Classification belongs to a single authoritative status snapshot. Only
    /// confirmed text-only results can hide rows; errors remain reviewable.
    private func cancelDifferenceClassification(clearResults: Bool) {
        differenceClassificationTask?.cancel()
        differenceClassificationTask = nil
        differenceClassificationGeneration = UUID()
        isCheckingDifferences = false
        if clearResults {
            differenceKindsByID = [:]
            hiddenDifferenceEntryIDs = []
            hiddenDifferenceCount = 0
            uncheckedDifferenceCount = 0
        }
    }

    func retryDifferenceClassification() {
        guard !isCheckingDifferences else { return }
        differenceKindsByID = differenceKindsByID.filter { $0.value != .unknown }
        updateDifferenceVisibility()
        startDifferenceClassificationIfNeeded()
    }

    private func updateDifferenceVisibility() {
        hiddenDifferenceEntryIDs = Set(differenceKindsByID.compactMap { id, kind in
            switch (differenceFilter, kind) {
            case (.hideLineEndings, .lineEndingsOnly),
                 (.hideWhitespace, .lineEndingsOnly), (.hideWhitespace, .whitespaceOnly): id
            default: nil
            }
        })
        hiddenDifferenceCount = hiddenDifferenceEntryIDs.count
        uncheckedDifferenceCount = differenceFilter == .all ? 0
            : differenceKindsByID.values.filter { $0 == .unknown }.count
        selectedEntryIDs.subtract(hiddenDifferenceEntryIDs)
        rebuildStatusPresentation(resetLimit: false, debounce: false)
    }

    private func canContinueDifferenceClassification(generation: UUID, copy: SvnDockWorkingCopy) -> Bool {
        differenceClassificationGeneration == generation
            && differenceFilter != .all && hasLoadedStatus
            && differenceSnapshotWorkingCopyID == copy.id && selectedWorkingCopyID == copy.id
            && selectedWorkingCopy?.rootURL == copy.rootURL
            && !isBusy && !isPresentingCommit
    }

    private func startDifferenceClassificationIfNeeded() {
        guard differenceFilter != .all, hasLoadedStatus, !isBusy, !isPresentingCommit,
              differenceClassificationTask == nil, let copy = selectedWorkingCopy,
              differenceSnapshotWorkingCopyID == copy.id else { return }
        let candidates = entries.filter {
            $0.workingCopyID == copy.id && $0.status == .modified && $0.nodeKind == .file
                && !$0.isSymbolicLink && $0.conflictKinds.isEmpty && $0.repositoryStatus != .conflicted
                && differenceKindsByID[$0.id] == nil
        }
        guard !candidates.isEmpty else { return }
        let generation = UUID()
        differenceClassificationGeneration = generation
        isCheckingDifferences = true
        let service = service
        differenceClassificationTask = Task.detached(priority: .utility) { [weak self] in
            var batch: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind] = [:]
            let clock = ContinuousClock()
            var lastPublication = clock.now
            for entry in candidates {
                guard !Task.isCancelled,
                      await self?.canContinueDifferenceClassification(generation: generation, copy: copy) == true else {
                    await self?.finishDifferenceClassification(generation: generation)
                    return
                }
                let kind: SVNLocalDifferenceKind
                do {
                    kind = try await service.classifyLocalDifference(relativePath: entry.relativePath, in: copy)
                } catch {
                    guard !Task.isCancelled else { return }
                    kind = .unknown
                }
                guard !Task.isCancelled else { return }
                batch[entry.id] = kind
                // Bound SVN concurrency and UI updates independently. Large
                // working copies stay navigable and display partial results.
                if batch.count >= 16 || lastPublication.duration(to: clock.now) >= .milliseconds(150) {
                    await self?.publishDifferenceKinds(batch, generation: generation, copy: copy)
                    batch = [:]
                    lastPublication = clock.now
                }
            }
            await self?.publishDifferenceKinds(batch, generation: generation, copy: copy)
            await self?.finishDifferenceClassification(generation: generation)
        }
    }

    private func publishDifferenceKinds(_ kinds: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind],
                                        generation: UUID, copy: SvnDockWorkingCopy) {
        guard canContinueDifferenceClassification(generation: generation, copy: copy), !kinds.isEmpty else { return }
        differenceKindsByID.merge(kinds) { _, new in new }
        updateDifferenceVisibility()
    }

    private func finishDifferenceClassification(generation: UUID) {
        guard differenceClassificationGeneration == generation else { return }
        differenceClassificationTask = nil
        isCheckingDifferences = false
        // A short read operation can finish between the task observing its
        // busy gate and this cleanup. Resume any still-unchecked candidates.
        startDifferenceClassificationIfNeeded()
    }

    private func rebuildStatusPresentation(resetLimit: Bool, debounce: Bool) {
        statusPresentationTask?.cancel()
        statusPresentationTask = nil
        let generation = UUID()
        statusPresentationGeneration = generation

        if resetLimit {
            visibleEntryLimit = Self.initialVisibleEntryLimit
        }

        let normalizedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = statusFilter
        let hiddenIDs: Set<SvnDockStatusEntry.ID> = filter == .ignored ? [] : hiddenDifferenceEntryIDs
        let sourceEntries = filter == .ignored ? ignoredEntries
            : (showsMissingDetails || !normalizedQuery.isEmpty
                ? statusSnapshot.entries : statusSnapshot.groupedEntries)

        if filter == .all, normalizedQuery.isEmpty, hiddenIDs.isEmpty {
            applyFilteredStatusEntries(sourceEntries, generation: generation)
            return
        }

        isFilteringStatusEntries = true
        statusPresentationTask = Task.detached(priority: .userInitiated) { [weak self] in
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
                await self?.applyFilteredStatusEntries(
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

    private func applyFilteredStatusEntries(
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

    private func present(_ error: Error, title: String) {
        presentedError = SvnDockUserFacingError(title: title, message: error.localizedDescription)
    }

    private func operationFailureTitle(for kind: SvnDockOperationKind) -> String {
        switch kind {
        case .loading: "载入失败"
        case .refreshing: "刷新失败"
        case .checkingRemote: "检查服务器失败"
        case .checkingOut: "检出失败"
        case .updating: "更新失败"
        case .committing: "提交失败"
        case .adding: "添加失败"
        case .unschedulingAdd: "取消添加失败"
        case .deleting: "标记删除失败"
        case .reverting: "还原失败"
        case .cleaning: "清理失败"
        case .resolving: "解决冲突失败"
        case .ignoring: "添加忽略规则失败"
        case .unignoring: "取消忽略失败"
        }
    }

    private static func copySort(_ lhs: SvnDockWorkingCopy, _ rhs: SvnDockWorkingCopy) -> Bool {
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private func claimFinderCommand(
        id: UUID,
        waitForAgentHandoff: Bool
    ) async throws -> FinderCommandClaim? {
        guard let coordinator = finderQueueCoordinator else { return nil }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))

        while true {
            try Task.checkCancellation()
            if let claim = try await coordinator.claimCommand(id: id, as: .application) {
                return claim
            }

            let location = try await coordinator.location(of: id)
            switch location {
            case .processing(owner: .agent, phase: let phase):
                guard waitForAgentHandoff,
                      phase != .executing,
                      clock.now < deadline else { return nil }
                // The Agent first owns the file, then publishes an interactive
                // request to command-app-inbox. Observe durable state rather
                // than assuming the handoff completes within a fixed attempt.
                try await Task.sleep(for: .milliseconds(80))
            case .pending, .applicationInbox:
                guard clock.now < deadline else { return nil }
                // A rename may have raced the failed claim. Re-read the state
                // on the next turn; another App claimant will become visible
                // as application processing.
                await Task.yield()
            case .processing, .completed, .uncertain, .absent:
                return nil
            }
        }
    }

    private func markFinderClaimExecuting(
        _ claim: FinderCommandClaim?
    ) async throws -> FinderCommandClaim? {
        guard let claim else { return nil }
        guard let coordinator = finderQueueCoordinator else {
            throw SvnDockServiceError.unavailable("Finder 队列协调器不可用。")
        }
        return try await coordinator.markExecuting(claim)
    }

    /// Returns true once the command has a durable terminal receipt. If the
    /// receipt write succeeded but claim cleanup failed, `location` still
    /// reports completed and startup recovery will finish that cleanup.
    private func acknowledgeFinderClaim(
        _ claim: FinderCommandClaim,
        outcome: FinderCommandReceiptOutcome
    ) async -> Bool {
        guard let coordinator = finderQueueCoordinator else { return false }
        do {
            try await coordinator.acknowledge(claim, outcome: outcome)
            return true
        } catch {
            if (try? await coordinator.hasMatchingReceipt(
                for: claim,
                outcome: outcome
            )) == true {
                return true
            }

            // Never release a command after an ambiguous terminal write. A
            // non-executing claim is also quarantined here so a cancellation
            // cannot unexpectedly reappear after the next launch.
            try? await coordinator.quarantine(claim)
            pauseFinderQueueRecovery(
                for: error,
                title: "无法保存 Finder 操作结果"
            )
            return false
        }
    }

    private func quarantineExecutedFinderClaim(_ claim: FinderCommandClaim) async {
        guard let coordinator = finderQueueCoordinator else { return }
        do {
            try await coordinator.quarantine(claim)
        } catch {
            if let location = try? await coordinator.location(of: claim.command.id) {
                switch location {
                case .uncertain, .completed:
                    return
                default:
                    break
                }
            }
            pauseFinderQueueRecovery(
                for: error,
                title: "无法隔离未确认的 Finder 操作"
            )
        }
    }

    /// UI cancellation entry points are synchronous. Publish the finalization
    /// gate before starting asynchronous receipt I/O so the next Finder item
    /// cannot replace the selection in the intervening MainActor turn.
    private func finalizeAwaitingFinderClaim(
        _ claim: FinderCommandClaim?,
        outcome: FinderCommandReceiptOutcome
    ) {
        guard let claim,
              finalizingFinderCommandIDs.insert(claim.command.id).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.acknowledgeFinderClaim(claim, outcome: outcome)
            self.finalizingFinderCommandIDs.remove(claim.command.id)
            await self.processPendingFinderCommands()
        }
    }

    private func pauseFinderQueueRecovery(for error: Error, title: String) {
        isFinderQueueRecoveryPaused = true
        finderIntegrationError = error.localizedDescription
        let recoveryError = SvnDockUserFacingError(
            title: title,
            message: error.localizedDescription
        )
        finderQueueRecoveryErrorID = recoveryError.id
        presentedError = recoveryError
    }

    private func presentFinderRoutingError(_ error: Error) {
        if error is FinderCommandRouteError { return }
        present(error, title: "无法处理 Finder 操作")
    }

    private static func finderCommandRequiresUserInteraction(
        _ kind: FinderCommandKind
    ) -> Bool {
        switch kind {
        case .commit, .revert, .restoreBeforeRevision, .resolve, .ignoreName, .ignoreExtension:
            true
        case .openApp, .refresh, .update, .diff, .add, .cleanup, .log,
             .copyRepositoryURL:
            false
        }
    }

    private func waitForFinderRoutingToFinish() async -> Bool {
        while activeFinderCommandID != nil
            || !finalizingFinderCommandIDs.isEmpty
            || hasBlockingPresentation {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return false
            }
        }
        return true
    }

    private func routeFinderCommand(
        _ command: FinderCommand,
        interactiveClaim: FinderCommandClaim? = nil
    ) async throws {
        let workingCopy = try await selectWorkingCopy(forRootPath: command.workingCopyRoot)
        if [.openApp, .commit, .diff, .log, .restoreBeforeRevision].contains(command.kind) {
            searchQuery = ""
            statusFilter = .all
        }
        selectEntries(forAbsolutePaths: command.paths, in: workingCopy)

        switch command.kind {
        case .openApp:
            if command.paths.count == 1, let path = command.paths.first,
               let relative = Self.relativePath(for: URL(fileURLWithPath: path), under: workingCopy.rootURL),
               relative != "." {
                if let entry = exactEntry(for: URL(fileURLWithPath: path), in: workingCopy) {
                    // A directory selection expands to descendants for commit
                    // and revert, but opening an item should locate that item.
                    // Known unversioned rows remain valid navigation targets.
                    selectedEntryIDs = [entry.id]
                } else {
                    let target = try await service.finderTarget(relativePath: relative, in: workingCopy)
                    finderSelectedTarget = target
                    selectedEntryIDs = [target.entry.id]
                }
                inspectorTab = .information
            }
        case .refresh:
            // `selectWorkingCopy` has already reloaded authoritative status
            // and rewritten the Finder badge snapshot.
            break
        case .update:
            let succeeded = await update(
                workingCopyIDs: [workingCopy.id],
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .commit:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 提交缺少交互式队列声明。")
            }
            let selectedRoot = command.paths.count == 1
                && URL(fileURLWithPath: command.paths[0]).standardizedFileURL
                    == workingCopy.rootURL.standardizedFileURL
            let selectedCommittable = entries.contains {
                selectedEntryIDs.contains($0.id) && $0.status.canCommit
            }
            guard !committableEntries.isEmpty,
                  selectedRoot || selectedCommittable else {
                throw SvnDockServiceError.unavailable(
                    "所选文件已经没有可提交的本地更改，请刷新后重试。"
                )
            }
            requestCommit(
                allowDuringFinderRouting: true,
                finderClaim: interactiveClaim
            )
            guard isPresentingCommit else {
                throw FinderCommandRouteError.alreadyReported
            }
        case .diff:
            guard command.paths.count == 1,
                  let path = command.paths.first,
                  let relative = Self.relativePath(for: URL(fileURLWithPath: path), under: workingCopy.rootURL) else {
                throw SvnDockServiceError.unavailable("一次只能查看一个项目的本地差异。")
            }
            let target = try await service.finderTarget(relativePath: relative, in: workingCopy)
            guard target.entry.status != .missing else {
                throw SvnDockServiceError.unavailable("文件在本地缺失。可从 Finder 的历史入口查看已提交版本。")
            }
            finderSelectedTarget = target
            selectedEntryIDs = [target.entry.id]
            inspectorTab = .diff
            let succeeded = await loadDiffForSelection(allowDuringFinderRouting: true)
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .add:
            guard entries.contains(where: {
                selectedEntryIDs.contains($0.id) && $0.status == .unversioned
            }) else {
                throw SvnDockServiceError.unavailable("所选文件已经不再是未纳管状态。")
            }
            let succeeded = await addSelectedEntries(
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .restoreBeforeRevision:
            guard let interactiveClaim, command.paths.count == 1,
                  let path = command.paths.first,
                  let relative = Self.relativePath(for: URL(fileURLWithPath: path), under: workingCopy.rootURL),
                  relative != "." else {
                throw SvnDockServiceError.unavailable("一次只能还原一个文件的历史版本。")
            }
            let target = try await service.finderTarget(relativePath: relative, in: workingCopy)
            finderSelectedTarget = target
            selectedEntryIDs = [target.entry.id]
            requestFileRestore(for: target.entry, allowDuringFinderRouting: true, finderClaim: interactiveClaim)
            guard isPresentingFileRestore else { throw FinderCommandRouteError.alreadyReported }
        case .revert:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 还原缺少交互式队列声明。")
            }
            let selectedChanges = entries.filter {
                selectedEntryIDs.contains($0.id) && $0.status.isChange
            }
            guard !selectedChanges.isEmpty else {
                throw SvnDockServiceError.unavailable("所选文件已经没有可还原的本地更改。")
            }
            if selectedChanges.allSatisfy({ $0.status == .added }) {
                requestUnscheduleAddConfirmation(
                    allowDuringFinderRouting: true,
                    finderClaim: interactiveClaim
                )
                guard isPresentingUnscheduleAddConfirmation else {
                    throw FinderCommandRouteError.alreadyReported
                }
            } else if selectedChanges.contains(where: { $0.status == .added }) {
                throw SvnDockServiceError.unavailable(
                    "请将待添加项目与其他本地更改分开还原，以免误操作文件内容。"
                )
            } else {
                requestRevertConfirmation(
                    allowDuringFinderRouting: true,
                    finderClaim: interactiveClaim
                )
                guard isPresentingRevertConfirmation else {
                    throw FinderCommandRouteError.alreadyReported
                }
            }
        case .cleanup:
            let succeeded = await cleanupSelectedWorkingCopy(
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .copyRepositoryURL:
            guard let repositoryURL = workingCopy.repositoryURL?.absoluteString else {
                throw SvnDockServiceError.unavailable("无法读取这个工作副本的仓库地址。")
            }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(repositoryURL, forType: .string) else {
                throw SvnDockServiceError.unavailable("无法将仓库地址写入剪贴板。")
            }
        case .log:
            guard command.paths.count == 1,
                  let selectedURL = command.paths.first.map({
                      URL(fileURLWithPath: $0).standardizedFileURL
                  }),
                  let relativePath = Self.relativePath(
                      for: selectedURL,
                      under: workingCopy.rootURL
                  ) else {
                throw SvnDockServiceError.unavailable("一次只能查看一个项目的提交历史。")
            }
            let target = try await service.finderTarget(relativePath: relativePath, in: workingCopy)
            finderSelectedTarget = target
            // Finder supplied an explicit history target. A directory may
            // contain many changed status rows, but those rows must not cause
            // InspectorView's selection task to replace the requested target.
            selectedEntryIDs = []
            let isRoot = relativePath == "."
            await showHistory(
                for: workingCopy,
                relativePaths: isRoot ? [] : [relativePath],
                title: isRoot ? workingCopy.name : selectedURL.lastPathComponent,
                source: .finderExplicit,
                preferredRepositoryPath: isRoot ? nil : target.repositoryRelativePath,
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard historyErrorMessage == nil, !historyNeedsReload else {
                throw FinderCommandRouteError.alreadyReported
            }
        case .resolve:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 冲突处理缺少交互式队列声明。")
            }
            guard command.paths.count == 1,
                  let selectedURL = command.paths.first.map({
                      URL(fileURLWithPath: $0).standardizedFileURL
                  }),
                  let entry = exactEntry(for: selectedURL, in: workingCopy),
                  entry.status == .conflicted else {
                throw SvnDockServiceError.noConflictedFiles
            }
            selectedEntryIDs = [entry.id]
            requestResolveConfirmation(
                for: entry,
                allowDuringFinderRouting: true,
                finderClaim: interactiveClaim
            )
            guard isPresentingResolveConfirmation else {
                throw FinderCommandRouteError.alreadyReported
            }
        case .ignoreName, .ignoreExtension:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 忽略操作缺少交互式队列声明。")
            }
            guard command.paths.count == 1,
                  let selectedURL = command.paths.first.map({
                      URL(fileURLWithPath: $0).standardizedFileURL
                  }),
                  let entry = exactEntry(for: selectedURL, in: workingCopy),
                  entry.status == .unversioned else {
                throw SvnDockServiceError.invalidIgnoreTarget(
                    "所选项目已经不再是未纳管状态。"
                )
            }
            selectedEntryIDs = [entry.id]
            requestIgnoreConfirmation(
                for: entry,
                mode: command.kind == .ignoreName ? .name : .fileExtension,
                allowDuringFinderRouting: true,
                finderClaim: interactiveClaim
            )
            guard isPresentingIgnoreConfirmation else {
                throw FinderCommandRouteError.alreadyReported
            }
        }
    }

    private func validateFinderCommand(_ command: FinderCommand) throws {
        guard command.source == "finder-extension" else {
            throw SvnDockServiceError.unavailable("Finder 请求来源无效。")
        }
        guard !command.paths.isEmpty, command.paths.count <= 4_096 else {
            throw SvnDockServiceError.unavailable("Finder 选择项目的数量无效。")
        }
        guard command.workingCopyRoot.hasPrefix("/"),
              !command.workingCopyRoot.contains("\0") else {
            throw SvnDockServiceError.unavailable("Finder 请求中的工作副本路径无效。")
        }

        let root = URL(
            fileURLWithPath: command.workingCopyRoot,
            isDirectory: true
        ).standardizedFileURL
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        var seenPaths = Set<String>()

        for path in command.paths {
            guard path.hasPrefix("/"), !path.contains("\0") else {
                throw SvnDockServiceError.unavailable("Finder 请求包含无效路径。")
            }
            let selectedURL = URL(fileURLWithPath: path).standardizedFileURL
            guard Self.path(selectedURL.path, isInside: root.path) else {
                throw SvnDockServiceError.unavailable("Finder 所选项目不属于该工作副本。")
            }
            let resolvedURL = selectedURL.resolvingSymlinksInPath().standardizedFileURL
            guard Self.path(resolvedURL.path, isInside: resolvedRoot.path) else {
                throw SvnDockServiceError.unavailable("Finder 所选项目通过符号链接越出了工作副本。")
            }
            guard seenPaths.insert(selectedURL.path).inserted else {
                throw SvnDockServiceError.unavailable("Finder 请求包含重复路径。")
            }
        }
    }

    private static func path(_ candidate: String, isInside root: String) -> Bool {
        candidate == root || candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private static func relativePath(for url: URL, under root: URL) -> String? {
        let rootComponents = root.standardizedFileURL.pathComponents
        let urlComponents = url.standardizedFileURL.pathComponents
        guard urlComponents.starts(with: rootComponents) else { return nil }
        let relative = urlComponents.dropFirst(rootComponents.count).joined(separator: "/")
        return relative.isEmpty ? "." : relative
    }

    private func exactEntry(
        for url: URL,
        in workingCopy: SvnDockWorkingCopy
    ) -> SvnDockStatusEntry? {
        entries.first { entry in
            workingCopy.rootURL
                .appendingPathComponent(entry.relativePath)
                .standardizedFileURL == url.standardizedFileURL
        }
    }

    private func selectWorkingCopy(forRootPath rootPath: String) async throws -> SvnDockWorkingCopy {
        let normalizedRoot = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
        if !workingCopies.contains(where: { $0.rootURL.standardizedFileURL == normalizedRoot }) {
            workingCopies = try await service.loadRegisteredWorkingCopies().sorted(by: Self.copySort)
        }

        guard let workingCopy = workingCopies.first(where: {
            $0.rootURL.standardizedFileURL == normalizedRoot
        }) else {
            throw SvnDockServiceError.unavailable("这个工作副本已经不在 SvnDock 的登记列表中。")
        }

        if selectedWorkingCopyID != workingCopy.id {
            clearHistory()
            suppressedSelectionReloadID = workingCopy.id
            selectedWorkingCopyID = workingCopy.id
        }
        clearStatusEntries()
        selectedEntryIDs = []
        diffText = ""
        let loadedEntries = try await loadStatusSnapshot(for: workingCopy)
        guard selectedWorkingCopyID == workingCopy.id else {
            throw SvnDockServiceError.unavailable(
                "工作副本选择在 Finder 操作期间发生了变化，请重试。"
            )
        }
        apply(loadedEntries, to: workingCopy.id)
        return workingCopy
    }

    private func selectEntries(
        forAbsolutePaths paths: [String],
        in workingCopy: SvnDockWorkingCopy
    ) {
        let selectedPaths = Set(paths.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        })
        selectedEntryIDs = Set(entries.compactMap { entry in
            let absolutePath = workingCopy.rootURL
                .appendingPathComponent(entry.relativePath)
                .standardizedFileURL.path
            return selectedPaths.contains(where: {
                Self.path(absolutePath, isInside: $0)
            }) ? entry.id : nil
        })
    }
}

private struct PendingCommitExecution: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
    let message: String
    let finderClaim: FinderCommandClaim?
}

private struct PendingMissingDeletion: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
}

private struct PendingUnscheduleAdd: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
    let finderClaim: FinderCommandClaim?
    let missingOnly: Bool
}

private struct PendingRevert: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
    let finderClaim: FinderCommandClaim?
}

private struct PendingResolve: Sendable {
    let review: SvnDockConflictReview
    let finderClaim: FinderCommandClaim?
    var workingCopy: SvnDockWorkingCopy { review.workingCopy }
    var relativePaths: [String] { review.relativePaths }
    var displayName: String { review.displayName }
    var allowsFileReplacement: Bool { review.allowsFileReplacement }
}

private struct PendingIgnore: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let rules: [SvnDockIgnoreRule]
    let message: String
    let finderClaim: FinderCommandClaim?
}

private struct PendingIgnoreRemoval: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let plan: SvnDockIgnoreRemovalPlan
}

private enum FinderCommandRouteError: Error, Sendable {
    case alreadyReported
}

extension SvnDockStore {
    func requestFileRestoreImporter(for copy: SvnDockWorkingCopy) {
        guard !isInteractionBlocked, workingCopies.contains(where: { $0.id == copy.id }) else { return }
        fileImportRequest = .init(purpose: .historicalFile(copy))
        isPresentingFileImporter = true
    }

    /// SwiftUI dismisses its binding before delivering the result. Retain the
    /// purpose and interaction gate independently, and reject duplicate/stale
    /// callbacks from a previous presentation by their captured request ID.
    func completeFileImport(_ result: Result<[URL], Error>, requestID: UUID) async {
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
                present(error, title: request.selectsDirectories ? "无法选择目录" : "无法选择历史还原文件")
            }
        }
        fileImportRequest = nil
        isCompletingFileImport = false
        await processPendingFinderCommands()
    }

    private func selectImportedRestoreFile(_ urls: [URL], in copy: SvnDockWorkingCopy) async throws {
        guard let url = urls.first else { return }
        guard urls.count == 1, url.isFileURL,
              let relative = Self.relativePath(for: url, under: copy.rootURL), relative != "." else {
            throw SvnDockServiceError.unavailable("请选择该工作副本内的一个已纳管文件。")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let workingCopy = try await selectWorkingCopy(forRootPath: copy.rootURL.path)
        let target = try await service.finderTarget(relativePath: relative, in: workingCopy)
        searchQuery = ""
        statusFilter = .all
        finderSelectedTarget = target
        selectedEntryIDs = [target.entry.id]
        requestFileRestore(for: target.entry, allowDuringFinderRouting: true)
    }

    func requestFileRestore(for entry: SvnDockStatusEntry, allowDuringFinderRouting: Bool = false,
                            finderClaim: FinderCommandClaim? = nil) {
        guard allowDuringFinderRouting || !isInteractionBlocked else { return }
        guard let copy = selectedWorkingCopy, entry.workingCopyID == copy.id,
              entry.nodeKind == .file, entry.status == .clean else {
            present(SvnDockServiceError.unavailable("请选择本地存在且没有未提交修改的已纳管文件。请先提交或另行保存修改。"), title: "无法还原历史版本")
            return
        }
        pendingFileRestore = .init(workingCopy: copy, entry: entry, finderClaim: finderClaim)
        isPresentingFileRestore = true
    }

    func prepareFileRestore(requestID: UUID, beforeRevision: Int) async throws -> SvnDockFileRestorePlan {
        guard let request = pendingFileRestore, request.id == requestID, isPresentingFileRestore else {
            throw CancellationError()
        }
        let plan = try await service.prepareFileRestore(relativePath: request.entry.relativePath,
            beforeRevision: beforeRevision, in: request.workingCopy)
        try Task.checkCancellation()
        guard pendingFileRestore?.id == requestID, isPresentingFileRestore else { throw CancellationError() }
        return plan
    }

    func cancelFileRestore() {
        let claim = pendingFileRestore?.finderClaim
        pendingFileRestore = nil
        isPresentingFileRestore = false
        finalizeAwaitingFinderClaim(claim, outcome: .cancelled)
    }

    func confirmFileRestore(_ plan: SvnDockFileRestorePlan, requestID: UUID) {
        guard let request = pendingFileRestore, request.id == requestID, isPresentingFileRestore,
              plan.workingCopy == request.workingCopy, plan.relativePath == request.entry.relativePath,
              activeOperation == nil else { return }
        activeOperation = .init(kind: .reverting, detail: "\(plan.relativePath) → r\(plan.targetRevision)")
        pendingFileRestore = nil
        isPresentingFileRestore = false
        Task { [weak self] in
            await self?.executeFileRestore(plan, finderClaim: request.finderClaim)
        }
    }

    private func executeFileRestore(_ plan: SvnDockFileRestorePlan, finderClaim: FinderCommandClaim?) async {
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do { executingClaim = try await markFinderClaimExecuting(finderClaim) }
        catch {
            if let finderClaim { _ = await acknowledgeFinderClaim(finderClaim, outcome: .rejected) }
            activeOperation = nil
            present(error, title: "无法开始历史还原")
            await processPendingFinderCommands()
            return
        }
        var failure: Error?
        do { try await service.restoreFile(plan) }
        catch { failure = error }
        if let executingClaim {
            if failure != nil || Task.isCancelled { await quarantineExecutedFinderClaim(executingClaim) }
            else { _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed) }
        }
        let verification = await refreshAfterMutation(in: plan.workingCopy, operationTitle: "历史还原")
        let outcome: SvnDockOperationRecord.Outcome = verification != nil || failure is CancellationError || Task.isCancelled
            ? .uncertain : failure == nil ? .success : .failure
        let detail = [failure?.localizedDescription, verification].compactMap { $0 }.joined(separator: "\n")
        recordOperation(.init(workingCopy: plan.workingCopy, actionTitle: "还原至 r\(plan.beforeRevision) 前",
            startedAt: startedAt, outcome: outcome,
            summary: outcome == .success ? "\(plan.relativePath) 已还原至 r\(plan.targetRevision)，请检查差异后提交"
                : "历史还原未确认完成，请检查文件状态；未自动重试", detail: detail.isEmpty ? nil : detail))
        if !detail.isEmpty { presentedError = .init(title: "历史还原结果需要检查", message: detail) }
        activeOperation = nil
        if selectedWorkingCopyID == plan.workingCopy.id {
            inspectorTab = .diff
            await loadDiffForSelection(allowDuringFinderRouting: true)
        }
        await processPendingFinderCommands()
    }
}


extension SvnDockStore {
    var isCheckingOut: Bool { activeOperation?.kind == .checkingOut }

    func requestCheckout() {
        guard !isInteractionBlocked else { return }
        checkoutPresentationID = UUID()
        checkoutError = nil
        isCancellingCheckout = false
        isPresentingCheckout = true
    }

    func dismissCheckout() {
        guard !isCheckingOut else { return }
        isPresentingCheckout = false
        checkoutError = nil
        Task { await processPendingFinderCommands() }
    }

    func cancelCheckout() {
        guard isCheckingOut, !isCancellingCheckout else { return }
        isCancellingCheckout = true
        checkoutTask?.cancel()
    }

    func beginCheckout(repositoryAddress: String, localPath: String) {
        guard isPresentingCheckout, activeOperation == nil, checkoutTask == nil else { return }
        let request: SvnDockCheckoutRequest
        do { request = try .init(repositoryAddress: repositoryAddress, localPath: localPath) }
        catch { checkoutError = error.localizedDescription; return }
        checkoutError = nil
        isCancellingCheckout = false
        activeOperation = .init(kind: .checkingOut, detail: request.destinationURL.lastPathComponent)
        checkoutTask = Task { [weak self] in await self?.executeCheckout(request) }
    }

    private func executeCheckout(_ request: SvnDockCheckoutRequest) async {
        let started = Date()
        let placeholder = SvnDockWorkingCopy(name: request.destinationURL.lastPathComponent, rootURL: request.destinationURL)
        let progressID = beginTransferProgress(kind: .checkingOut, workingCopy: placeholder)
        var registered: SvnDockWorkingCopy?
        var failure: Error?
        do {
            try await withReportedTransferProgress(id: progressID) { progress in
                registered = try await service.checkout(request, progress: progress)
            }
        } catch { failure = error }
        if let copy = registered {
            if let index = workingCopies.firstIndex(where: { $0.id == copy.id || $0.rootURL == copy.rootURL }) {
                workingCopies[index] = copy
            } else { workingCopies.append(copy) }
            workingCopies.sort(by: Self.copySort)
            suppressedSelectionReloadID = copy.id
            selectedWorkingCopyID = copy.id
            searchQuery = ""
            statusFilter = .all
            setTransferProgressPhase("正在读取检出后的本地状态…", id: progressID)
            let verification = await refreshAfterMutation(in: copy, operationTitle: "检出")
            recordOperation(.init(workingCopy: copy, actionTitle: "检出", startedAt: started,
                outcome: verification == nil ? .success : .uncertain,
                summary: "检出完成，已加入工作副本列表", detail: verification))
            isPresentingCheckout = false
            if let verification { presentedError = .init(title: "检出完成，状态需要刷新", message: verification) }
        } else {
            let cancelled = failure is CancellationError
            checkoutError = cancelled ? "检出已取消，未自动添加工作副本。可调整信息后重试。" : failure?.localizedDescription ?? "检出未完成。"
            recordOperation(.init(workingCopy: placeholder, actionTitle: "检出", startedAt: started,
                outcome: cancelled ? .uncertain : .failure,
                summary: cancelled ? "检出已取消" : "检出失败，未自动重试", detail: checkoutError))
        }
        endTransferProgress(id: progressID)
        activeOperation = nil
        checkoutTask = nil
        isCancellingCheckout = false
        await processPendingFinderCommands()
    }
}
