import AppKit
import Foundation
import Observation
import SvnDockCore
import SwiftUI

@MainActor
@Observable
final class SvnDockStore {
    static let initialVisibleEntryLimit = 500
    static let visibleEntryBatchSize = 500
    static let initialDirectoryChildLimit = 250
    static let directoryChildBatchSize = 250

    private static let finderHandoffNotification = Notification.Name(
        "com.svndock.command-handoff"
    )

    var workingCopies: [SvnDockWorkingCopy] { get { workspaceStore.workingCopies } set { workspaceStore.workingCopies = newValue } }
    var selectedWorkingCopyID: UUID? { get { workspaceStore.selectedWorkingCopyID } set { workspaceStore.selectedWorkingCopyID = newValue } }
    var selectedEntryIDs: Set<SvnDockStatusEntry.ID> {
        get { selection.selectedEntryIDs }
        set { selection.selectedEntryIDs = newValue }
    }

    var selectedPresentationGroupPath: String? {
        get { selection.presentationGroupPath }
        set { selection.presentationGroupPath = newValue }
    }

    var statusFilter: SvnDockStatusFilter { get { statusListStore.statusFilter } set { statusListStore.statusFilter = newValue } }
    var searchQuery: String { get { statusListStore.searchQuery } set { statusListStore.searchQuery = newValue } }
    var differenceFilter: SvnDockDifferenceFilter { get { differenceController.differenceFilter } set { differenceController.differenceFilter = newValue } }
    var isCheckingDifferences: Bool { get { differenceController.isCheckingDifferences } set { differenceController.isCheckingDifferences = newValue } }
    var hiddenDifferenceCount: Int { get { differenceController.hiddenDifferenceCount } set { differenceController.hiddenDifferenceCount = newValue } }
    var uncheckedDifferenceCount: Int { get { differenceController.uncheckedDifferenceCount } set { differenceController.uncheckedDifferenceCount = newValue } }
    var showsMissingDetails: Bool { get { statusListStore.showsMissingDetails } set { statusListStore.showsMissingDetails = newValue } }
    var displayedEntries: [SvnDockStatusEntry] { get { statusListStore.displayedEntries } set { statusListStore.displayedEntries = newValue } }
    var hasLoadedStatus: Bool { get { statusListStore.hasLoadedStatus } set { statusListStore.hasLoadedStatus = newValue } }
    var statusRecoveryMessage: String? { get { statusListStore.statusRecoveryMessage } set { statusListStore.statusRecoveryMessage = newValue } }
    var backgroundRefreshWarning: String? { get { statusListStore.backgroundRefreshWarning } set { statusListStore.backgroundRefreshWarning = newValue } }
    var isRefreshingStatusInBackground: Bool { get { statusListStore.isRefreshingStatusInBackground } set { statusListStore.isRefreshingStatusInBackground = newValue } }
    var filteredEntryCount: Int { get { statusListStore.filteredEntryCount } set { statusListStore.filteredEntryCount = newValue } }
    var isFilteringStatusEntries: Bool { get { statusListStore.isFilteringStatusEntries } set { statusListStore.isFilteringStatusEntries = newValue } }
    var ignoredEntries: [SvnDockStatusEntry] { get { statusListStore.ignoredEntries } set { statusListStore.ignoredEntries = newValue } }
    var hasLoadedIgnoredEntries: Bool { get { statusListStore.hasLoadedIgnoredEntries } set { statusListStore.hasLoadedIgnoredEntries = newValue } }
    var isLoadingIgnoredEntries: Bool { get { statusListStore.isLoadingIgnoredEntries } set { statusListStore.isLoadingIgnoredEntries = newValue } }
    var ignoredEntriesError: String? { get { statusListStore.ignoredEntriesError } set { statusListStore.ignoredEntriesError = newValue } }
    var finderSelectedTarget: SvnDockFinderTarget? {
        get { selection.finderSelectedTarget }
        set { selection.finderSelectedTarget = newValue }
    }
    var commitInitialSelectedEntryIDs: Set<SvnDockStatusEntry.ID>? { get { commitStore.commitInitialSelectedEntryIDs } set { commitStore.commitInitialSelectedEntryIDs = newValue } }
    var commitInitiallyExcludedEntryIDs: Set<SvnDockStatusEntry.ID> { get { commitStore.commitInitiallyExcludedEntryIDs } set { commitStore.commitInitiallyExcludedEntryIDs = newValue } }
    var commitHistoryWarning: String? { get { commitStore.commitHistoryWarning } set { commitStore.commitHistoryWarning = newValue } }
    var finderBadgeRefreshError: String? { get { workspaceStore.finderBadgeRefreshError } set { workspaceStore.finderBadgeRefreshError = newValue } }
    var finderIntegrationError: String? { get { finderRouter.finderIntegrationError } set { finderRouter.finderIntegrationError = newValue } }
    var metadataWarningsByWorkingCopyID: [UUID: String] {
        get { workspaceMetadata.warningsByWorkingCopyID }
        set { workspaceMetadata.warningsByWorkingCopyID = newValue }
    }
    var finderBadgesLastRefreshedAt: Date? { get { workspaceStore.finderBadgesLastRefreshedAt } set { workspaceStore.finderBadgesLastRefreshedAt = newValue } }
    var expandedDirectoryIDs: Set<SvnDockStatusEntry.ID> { get { statusListStore.expandedDirectoryIDs } set { statusListStore.expandedDirectoryIDs = newValue } }
    var directoryChildrenByID: [SvnDockStatusEntry.ID : [SvnDockStatusEntry]] { get { statusListStore.directoryChildrenByID } set { statusListStore.directoryChildrenByID = newValue } }
    var loadingDirectoryIDs: Set<SvnDockStatusEntry.ID> { get { statusListStore.loadingDirectoryIDs } set { statusListStore.loadingDirectoryIDs = newValue } }
    var directoryErrorsByID: [SvnDockStatusEntry.ID : String] { get { statusListStore.directoryErrorsByID } set { statusListStore.directoryErrorsByID = newValue } }
    var directoryVisibleLimits: [SvnDockStatusEntry.ID : Int] { get { statusListStore.directoryVisibleLimits } set { statusListStore.directoryVisibleLimits = newValue } }
    var diffText: String {
        get { inspector.diffText }
        set { inspector.diffText = newValue }
    }
    private(set) var isLoadingDiff: Bool {
        get { inspector.isLoadingDiff }
        set { inspector.isLoadingDiff = newValue }
    }
    private(set) var historyHasMore: Bool {
        get { inspector.historyHasMore }
        set { inspector.historyHasMore = newValue }
    }
    private(set) var historyHasLoaded: Bool {
        get { inspector.historyHasLoaded }
        set { inspector.historyHasLoaded = newValue }
    }
    private(set) var historyIsStale: Bool {
        get { inspector.historyIsStale }
        set { inspector.historyIsStale = newValue }
    }
    private(set) var isLoadingMoreHistory: Bool {
        get { inspector.isLoadingMoreHistory }
        set { inspector.isLoadingMoreHistory = newValue }
    }
    private(set) var isLoadingHistory: Bool {
        get { inspector.isLoadingHistory }
        set { inspector.isLoadingHistory = newValue }
    }
    var inspectorTab: SvnDockInspectorTab {
        get { inspector.inspectorTab }
        set { inspector.inspectorTab = newValue }
    }
    private(set) var historyEntries: [SvnDockLogEntry] {
        get { inspector.historyEntries }
        set { inspector.historyEntries = newValue }
    }
    private(set) var diffLoadError: String? {
        get { inspector.diffLoadError }
        set { inspector.diffLoadError = newValue }
    }
    var diffEncoding: SVNTextEncoding? { inspector.diffEncoding }
    var diffEncodingOverride: SVNTextEncoding? { inspector.diffEncodingOverride }
    func setDiffEncoding(_ encoding: SVNTextEncoding?) throws { try inspector.setDiffEncoding(encoding) }
    var historyTarget: SvnDockHistoryTarget? {
        get { inspector.historyTarget }
        set { inspector.historyTarget = newValue }
    }
    var historyErrorMessage: String? {
        get { inspector.historyErrorMessage }
        set { inspector.historyErrorMessage = newValue }
    }

    var activeOperation: SvnDockOperationState? {
        get { operations.activeOperation(for: selectedWorkingCopyID) }
        set {
            let id = SvnDockOperationContext.workingCopyID ?? selectedWorkingCopyID
            setManualOperation(newValue, for: id)
        }
    }
    func setManualOperation(_ state: SvnDockOperationState?, for id: UUID?) { workingCopyActions.setManualOperation(state, for: id) }
    var operationsByWorkingCopyID: [UUID: SvnDockOperationState] { operations.operationsByWorkingCopyID }
    var isSelectedWorkingCopyMutating: Bool { operations.isMutating(selectedWorkingCopyID) }
    func cancelActiveOperation(for workingCopyID: UUID) { operations.cancelActiveOperation(for: workingCopyID) }
    func canCancelActiveOperation(for workingCopyID: UUID) -> Bool { operations.canCancelOperation(for: workingCopyID) }
    func finderCommandDiagnostics() async throws -> [FinderCommandDiagnostic] { try await finderRouter.finderCommandDiagnostics() }
    func dismissFinderCommandDiagnostic(id: String) async throws { try await finderRouter.dismissFinderCommandDiagnostic(id: id) }
    func pruneFinderCommandReceipts(olderThan cutoff: Date) async throws -> Int { try await finderRouter.pruneFinderCommandReceipts(olderThan: cutoff) }
    var operationRecords: [SvnDockOperationRecord] { get { workingCopyActions.operationRecords } set { workingCopyActions.operationRecords = newValue } }
    var remoteStatusByWorkingCopyID: [UUID : SvnDockRemoteStatusState] { get { workspaceStore.remoteStatusByWorkingCopyID } set { workspaceStore.remoteStatusByWorkingCopyID = newValue } }
    var remoteStatusGeneration: [UUID : UUID] { get { workspaceStore.remoteStatusGeneration } set { workspaceStore.remoteStatusGeneration = newValue } }
    var hasPendingErrors: Bool { workingCopyActions.hasPendingErrors }
    func dismissError(id: UUID) { workingCopyActions.dismissError(id: id) }
    var presentedError: SvnDockUserFacingError? { get { workingCopyActions.presentedError } set { workingCopyActions.presentedError = newValue } }
    var isPresentingCommit: Bool { get { commitStore.isPresentingCommit } set { commitStore.isPresentingCommit = newValue } }
    var isPresentingCheckout: Bool { get { workspaceStore.isPresentingCheckout } set { workspaceStore.isPresentingCheckout = newValue } }
    var checkoutPresentationID: UUID { get { workspaceStore.checkoutPresentationID } set { workspaceStore.checkoutPresentationID = newValue } }
    var checkoutError: String? { get { workspaceStore.checkoutError } set { workspaceStore.checkoutError = newValue } }
    var isCancellingCheckout: Bool { get { workspaceStore.isCancellingCheckout } set { workspaceStore.isCancellingCheckout = newValue } }
    var checkoutTask: Task<Void, Never>? { get { workspaceStore.checkoutTask } set { workspaceStore.checkoutTask = newValue } }
    var isPresentingFileImporter: Bool { get { workspaceStore.isPresentingFileImporter } set { workspaceStore.isPresentingFileImporter = newValue } }
    var fileImportRequest: SvnDockFileImportRequest? { get { workspaceStore.fileImportRequest } set { workspaceStore.fileImportRequest = newValue } }
    var isCompletingFileImport: Bool { get { workspaceStore.isCompletingFileImport } set { workspaceStore.isCompletingFileImport = newValue } }
    var isPresentingUnscheduleAddConfirmation: Bool { get { workingCopyActions.isPresentingUnscheduleAddConfirmation } set { workingCopyActions.isPresentingUnscheduleAddConfirmation = newValue } }
    var isPresentingMissingDeletionConfirmation: Bool { get { workingCopyActions.isPresentingMissingDeletionConfirmation } set { workingCopyActions.isPresentingMissingDeletionConfirmation = newValue } }
    var isPresentingFileRestore: Bool { get { workingCopyActions.isPresentingFileRestore } set { workingCopyActions.isPresentingFileRestore = newValue } }
    var pendingFileRestore: SvnDockFileRestoreRequest? { get { workingCopyActions.pendingFileRestore } set { workingCopyActions.pendingFileRestore = newValue } }
    var isPresentingRevertConfirmation: Bool { get { workingCopyActions.isPresentingRevertConfirmation } set { workingCopyActions.isPresentingRevertConfirmation = newValue } }
    var isPresentingRemovalConfirmation: Bool { get { workspaceStore.isPresentingRemovalConfirmation } set { workspaceStore.isPresentingRemovalConfirmation = newValue } }
    var isPresentingResolveConfirmation: Bool { get { workingCopyActions.isPresentingResolveConfirmation } set { workingCopyActions.isPresentingResolveConfirmation = newValue } }
    var isPresentingIgnoreRecommendations: Bool { get { workingCopyActions.isPresentingIgnoreRecommendations } set { workingCopyActions.isPresentingIgnoreRecommendations = newValue } }
    var ignoreRecommendationWorkingCopy: SvnDockWorkingCopy? { get { workingCopyActions.ignoreRecommendationWorkingCopy } set { workingCopyActions.ignoreRecommendationWorkingCopy = newValue } }
    var isPresentingIgnoreConfirmation: Bool { get { workingCopyActions.isPresentingIgnoreConfirmation } set { workingCopyActions.isPresentingIgnoreConfirmation = newValue } }
    var isPresentingIgnoreRemovalConfirmation: Bool { get { workingCopyActions.isPresentingIgnoreRemovalConfirmation } set { workingCopyActions.isPresentingIgnoreRemovalConfirmation = newValue } }

    let service: any SvnDockServicing
    let transferProgress = SvnDockTransferProgressModel()
    let operations = OperationCoordinator()
    let presentations = PresentationCoordinator()
    @ObservationIgnored var requestMainWindow: @MainActor () -> Void = {}
    let workspaceMetadata = WorkspaceMetadataController()
    @ObservationIgnored let interactionGate = AsyncConditionGate()
    @ObservationIgnored lazy var inspector = InspectorStore(workspace: self, service: service)
    @ObservationIgnored lazy var selection = SelectionStore(workspace: self)
    let statusListPresentation = StatusListPresentationModel()
    let commitDraftStore: SvnDockCommitDraftStore
    let finderSharedDirectoryURL: URL?
    var finderQueueCoordinator: FinderCommandQueueCoordinator? { get { finderRouter.finderQueueCoordinator } set { finderRouter.finderQueueCoordinator = newValue } }
    var finderBadgeRequestStore: FinderBadgeRefreshRequestStore? { get { finderRouter.finderBadgeRequestStore } set { finderRouter.finderBadgeRequestStore = newValue } }
    var finderBadgeRefreshTask: Task<Void, Never>? { get { workspaceStore.finderBadgeRefreshTask } set { workspaceStore.finderBadgeRefreshTask = newValue } }
    var isRefreshingFinderBadges: Bool { get { workspaceStore.isRefreshingFinderBadges } set { workspaceStore.isRefreshingFinderBadges = newValue } }
    var nextFinderBadgeRefreshByID: [UUID : Date] { get { workspaceStore.nextFinderBadgeRefreshByID } set { workspaceStore.nextFinderBadgeRefreshByID = newValue } }
    var finderConsumerLease: FinderCommandConsumerLease? { get { finderRouter.finderConsumerLease } set { finderRouter.finderConsumerLease = newValue } }
    @ObservationIgnored private nonisolated(unsafe) var finderHandoffObserver: NSObjectProtocol?
    var didRecoverFinderClaims: Bool { get { finderRouter.didRecoverFinderClaims } set { finderRouter.didRecoverFinderClaims = newValue } }
    var isPreparingFinderQueue: Bool { get { finderRouter.isPreparingFinderQueue } set { finderRouter.isPreparingFinderQueue = newValue } }
    var processingFinderCommandIDs: Set<UUID> { get { finderRouter.processingFinderCommandIDs } set { finderRouter.processingFinderCommandIDs = newValue } }
    var finalizingFinderCommandIDs: Set<UUID> { get { finderRouter.finalizingFinderCommandIDs } set { finderRouter.finalizingFinderCommandIDs = newValue } }
    var rejectedFinderCommandIDs: Set<UUID> { get { finderRouter.rejectedFinderCommandIDs } set { finderRouter.rejectedFinderCommandIDs = newValue } }
    var suppressedSelectionReloadID: UUID? { get { workspaceStore.suppressedSelectionReloadID } set { workspaceStore.suppressedSelectionReloadID = newValue } }
    var startupTask: Task<Void, Never>? { get { workspaceStore.startupTask } set { workspaceStore.startupTask = newValue } }
    var hasStarted: Bool { get { workspaceStore.hasStarted } set { workspaceStore.hasStarted = newValue } }
    var pendingUnscheduleAdd: PendingUnscheduleAdd? { get { workingCopyActions.pendingUnscheduleAdd } set { workingCopyActions.pendingUnscheduleAdd = newValue } }
    var pendingMissingDeletion: PendingMissingDeletion? { get { workingCopyActions.pendingMissingDeletion } set { workingCopyActions.pendingMissingDeletion = newValue } }
    var pendingRevert: PendingRevert? { get { workingCopyActions.pendingRevert } set { workingCopyActions.pendingRevert = newValue } }
    var pendingRemoval: SvnDockWorkingCopy? { get { workspaceStore.pendingRemoval } set { workspaceStore.pendingRemoval = newValue } }
    var pendingResolve: PendingResolve? { get { workingCopyActions.pendingResolve } set { workingCopyActions.pendingResolve = newValue } }
    var pendingIgnore: PendingIgnore? { get { workingCopyActions.pendingIgnore } set { workingCopyActions.pendingIgnore = newValue } }
    var pendingIgnoreRemoval: PendingIgnoreRemoval? { get { workingCopyActions.pendingIgnoreRemoval } set { workingCopyActions.pendingIgnoreRemoval = newValue } }
    var ignoredEntryIndex: [SvnDockStatusEntry.ID : SvnDockStatusEntry] { get { statusListStore.ignoredEntryIndex } set { statusListStore.ignoredEntryIndex = newValue } }
    var ignoredLoadTask: Task<Void, Never>? { get { statusListStore.ignoredLoadTask } set { statusListStore.ignoredLoadTask = newValue } }
    var ignoredLoadGeneration: UUID { get { statusListStore.ignoredLoadGeneration } set { statusListStore.ignoredLoadGeneration = newValue } }
    var statusSnapshot: SvnDockStatusSnapshot { get { statusListStore.statusSnapshot } set { statusListStore.statusSnapshot = newValue } }
    var differenceSnapshotWorkingCopyID: UUID? { get { differenceController.differenceSnapshotWorkingCopyID } set { differenceController.differenceSnapshotWorkingCopyID = newValue } }
    var differenceKindsByID: [SvnDockStatusEntry.ID : SVNLocalDifferenceKind] { get { differenceController.differenceKindsByID } set { differenceController.differenceKindsByID = newValue } }
    var hiddenDifferenceEntryIDs: Set<SvnDockStatusEntry.ID> { get { differenceController.hiddenDifferenceEntryIDs } set { differenceController.hiddenDifferenceEntryIDs = newValue } }
    var differenceClassificationTask: Task<Void, Never>? { get { differenceController.differenceClassificationTask } set { differenceController.differenceClassificationTask = newValue } }
    var differenceClassificationGeneration: UUID { get { differenceController.differenceClassificationGeneration } set { differenceController.differenceClassificationGeneration = newValue } }
    var filteredStatusEntries: [SvnDockStatusEntry] { get { statusListStore.filteredStatusEntries } set { statusListStore.filteredStatusEntries = newValue } }
    var visibleEntryLimit: Int { get { statusListStore.visibleEntryLimit } set { statusListStore.visibleEntryLimit = newValue } }
    var statusLoadGeneration: UUID { get { statusListStore.statusLoadGeneration } set { statusListStore.statusLoadGeneration = newValue } }
    var activeStatusLoadTask: Task<SvnDockStatusSnapshot, any Error>? { get { statusListStore.activeStatusLoadTask } set { statusListStore.activeStatusLoadTask = newValue } }
    var statusPresentationGeneration: UUID { get { statusListStore.statusPresentationGeneration } set { statusListStore.statusPresentationGeneration = newValue } }
    var statusPresentationTask: Task<Void, Never>? { get { statusListStore.statusPresentationTask } set { statusListStore.statusPresentationTask = newValue } }
    var discoveredEntryIndex: [SvnDockStatusEntry.ID : SvnDockStatusEntry] { get { statusListStore.discoveredEntryIndex } set { statusListStore.discoveredEntryIndex = newValue } }
    var directoryLoadTasks: [SvnDockStatusEntry.ID : Task<Void, Never>] { get { statusListStore.directoryLoadTasks } set { statusListStore.directoryLoadTasks = newValue } }
    var directoryLoadGenerations: [SvnDockStatusEntry.ID : UUID] { get { statusListStore.directoryLoadGenerations } set { statusListStore.directoryLoadGenerations = newValue } }
    var isFinderQueueRecoveryPaused: Bool { get { finderRouter.isFinderQueueRecoveryPaused } set { finderRouter.isFinderQueueRecoveryPaused = newValue } }
    var finderQueueRecoveryErrorID: UUID? { get { finderRouter.finderQueueRecoveryErrorID } set { finderRouter.finderQueueRecoveryErrorID = newValue } }
    var isDrainingFinderQueue: Bool { get { finderRouter.isDrainingFinderQueue } set { finderRouter.isDrainingFinderQueue = newValue } }
    var pendingCommitClaim: FinderCommandClaim? { get { commitStore.pendingCommitClaim } set { commitStore.pendingCommitClaim = newValue } }
    var commitWorkingCopy: SvnDockWorkingCopy? { get { commitStore.commitWorkingCopy } set { commitStore.commitWorkingCopy = newValue } }
    var activeFinderCommandID: UUID? { get { finderRouter.activeFinderCommandID } set { finderRouter.activeFinderCommandID = newValue } }

    @ObservationIgnored private lazy var finderRouter = FinderCommandRouter(workspace: self)

    @ObservationIgnored private lazy var workspaceStore = WorkspaceStore(workspace: self)

    @ObservationIgnored private lazy var statusListStore = StatusListStore(workspace: self)

    @ObservationIgnored private lazy var differenceController = DifferenceFilterController(workspace: self)

    @ObservationIgnored private lazy var commitStore = CommitStore(workspace: self)

    @ObservationIgnored private lazy var workingCopyActions = WorkingCopyActionStore(workspace: self)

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
        self.presentations.willPresent = { [weak self] in self?.requestMainWindow() }
        self.presentations.didDismiss = { [weak self] in self?.presentationDidDismiss($0) }
        self.presentations.stateDidChange = { [weak self] in self?.interactionGate.signal() }
        self.operations.stateDidChange = { [weak self] in self?.interactionGate.signal() }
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
        if let finderHandoffObserver {
            DistributedNotificationCenter.default().removeObserver(finderHandoffObserver)
        }
    }

    var selectedWorkingCopy: SvnDockWorkingCopy? { workspaceStore.selectedWorkingCopy }

    var selectedRemoteStatus: SvnDockRemoteStatusState { workspaceStore.selectedRemoteStatus }

    func checkSelectedRemoteStatus() async { await workspaceStore.checkSelectedRemoteStatus() }

    func invalidateRemoteStatus(for id: UUID) { workspaceStore.invalidateRemoteStatus(for: id) }

    func recordOperation(_ record: SvnDockOperationRecord) { workingCopyActions.recordOperation(record) }

    var entries: [SvnDockStatusEntry] { statusListStore.entries }
    var finderBadgeWarning: String? { statusListStore.finderBadgeWarning }
    var selectedEntries: [SvnDockStatusEntry] { selection.entries }
    var statusCounts: SvnDockStatusCounts { statusListStore.statusCounts }
    var missingEntryCount: Int { statusListStore.missingEntryCount }
    var missingAdditionCount: Int { statusListStore.missingAdditionCount }
    var missingVersionedCount: Int { statusListStore.missingVersionedCount }
    var groupedMissingCount: Int { statusListStore.groupedMissingCount }

    var hasMoreFilteredEntries: Bool { statusListStore.hasMoreFilteredEntries }

    var nextVisibleEntryCount: Int { statusListStore.nextVisibleEntryCount }

    var primarySelectedEntry: SvnDockStatusEntry? { statusListStore.primarySelectedEntry }

    var committableEntries: [SvnDockStatusEntry] { statusListStore.committableEntries }

    var finderTargetOutsideChangeList: SvnDockStatusEntry? { statusListStore.finderTargetOutsideChangeList }

    var hasPendingChanges: Bool { statusListStore.hasPendingChanges }

    /// Status scans and presentation building are read-only. Keeping the
    /// sidebar navigable during those operations lets users leave a large
    /// working copy while SVN is still walking the disk.
    var isSidebarNavigationBlocked: Bool {
        hasBlockingPresentation || activeFinderCommandID != nil || !finalizingFinderCommandIDs.isEmpty
    }

    var isBusy: Bool {
        activeOperation != nil || activeFinderCommandID != nil || !finalizingFinderCommandIDs.isEmpty
    }

    var isInteractionBlocked: Bool {
        isSelectedWorkingCopyMutating || isReadOnlyInteractionBlocked
    }

    var isReadOnlyInteractionBlocked: Bool {
        hasBlockingPresentation || activeFinderCommandID != nil || !finalizingFinderCommandIDs.isEmpty
    }

    var finderQueueRecoveryNeedsRetry: Bool { finderRouter.finderQueueRecoveryNeedsRetry }

    var pendingRemovalName: String { workspaceStore.pendingRemovalName }

    var pendingConflictReview: SvnDockConflictReview? { workingCopyActions.pendingConflictReview }

    var pendingResolveName: String { workingCopyActions.pendingResolveName }

    var pendingResolveAllowsReplacement: Bool { workingCopyActions.pendingResolveAllowsReplacement }

    var pendingIgnoreMessage: String { workingCopyActions.pendingIgnoreMessage }

    var canLoadMoreHistory: Bool {
        !isLoadingHistory
            && historyTarget != nil
            && historyHasMore
            && !historyIsStale
            && (historyEntries.last?.revision ?? 0) > 1
    }

    var hasBlockingPresentation: Bool {
        presentations.isBlocking || fileImportRequest != nil || hasPendingErrors
    }

    private func presentationDidDismiss(_ presentation: SvnDockActivePresentation) {
        switch presentation {
        case .commit: commitPresentationDidDismiss()
        case .checkout: dismissCheckout()
        case .fileImporter: break
        case .unscheduleAdd: cancelUnscheduleAddConfirmation()
        case .missingDeletion: cancelMissingDeletionConfirmation()
        case .fileRestore: cancelFileRestore()
        case .revert: cancelRevertConfirmation()
        case .removal: cancelRemoval()
        case .resolve: cancelResolveConfirmation()
        case .ignoreRecommendations: ignoreRecommendationWorkingCopy = nil
        case .ignore: cancelIgnoreConfirmation()
        case .ignoreRemoval: cancelIgnoreRemoval()
        }
        Task { [weak self] in await self?.processPendingFinderCommands() }
    }

    func selectedWorkingCopyDidChange(to expectedID: UUID?) async { await workspaceStore.selectedWorkingCopyDidChange(to: expectedID) }

    /// Menu actions also work when the main window and its selection observer
    /// are absent. Suppress that observer if a window opens during this scan.
    func selectWorkingCopyFromMenu(_ id: UUID) async { await workspaceStore.selectWorkingCopyFromMenu(id) }

    func requestDirectoryImport() { workspaceStore.requestDirectoryImport() }

    func retryFinderQueueRecovery() async { await finderRouter.retryFinderQueueRecovery() }

    func retryFinderIntegration() async { await finderRouter.retryFinderIntegration() }

    /// Establishes the App's process-lifetime queue lease before recovering
    /// only App-owned claims. A second App instance stays read-only for Finder
    /// requests while the live owner retains the advisory lock.
    func prepareFinderQueueIfNeeded() async -> Bool { await finderRouter.prepareFinderQueueIfNeeded() }

    /// Loading belongs to the shared store rather than any one window. An
    /// unstructured task survives SwiftUI cancelling a disappearing view's
    /// task, and reopening a window preserves the current selection and draft.
    func startIfNeeded() async { await workspaceStore.startIfNeeded() }

    @discardableResult
    func load() async -> Bool { await workspaceStore.load() }

    var finderBadgeStatusMessage: String { workspaceStore.finderBadgeStatusMessage }

    func startFinderBadgeRefreshIfNeeded() { workspaceStore.startFinderBadgeRefreshIfNeeded() }

    /// Finder only supplies bounded directory hints. The trusted service
    /// validates each target and reads SVN while retaining the WC lease.
    /// Background reads never change the user's selection or open error sheets.
    func refreshFinderBadgesIfNeeded(now: Date = .now) async { await workspaceStore.refreshFinderBadgesIfNeeded(now: now) }

    func reloadSelectedWorkingCopy( allowDuringFinderRouting: Bool = false ) async { await workspaceStore.reloadSelectedWorkingCopy(allowDuringFinderRouting: allowDuringFinderRouting) }

    func refreshSelectedWorkingCopyInBackground() async { await workspaceStore.refreshSelectedWorkingCopyInBackground() }

    func registerImportedWorkingCopies(at urls: [URL]) async { await workspaceStore.registerImportedWorkingCopies(at: urls) }

    func registerDroppedWorkingCopies(at urls: [URL]) async { await workspaceStore.registerDroppedWorkingCopies(at: urls) }

    func requestRemoval(of workingCopy: SvnDockWorkingCopy? = nil) { workspaceStore.requestRemoval(of: workingCopy) }

    func cancelRemoval() { workspaceStore.cancelRemoval() }

    func confirmRemoval() { workspaceStore.confirmRemoval() }

    func executeConfirmedRemoval(_ workingCopy: SvnDockWorkingCopy) async { await workspaceStore.executeConfirmedRemoval(workingCopy) }

    func executeConfirmedRemovalBody(_ workingCopy: SvnDockWorkingCopy) async { await workspaceStore.executeConfirmedRemovalBody(workingCopy) }

    func updateSelectedWorkingCopy( allowDuringFinderRouting: Bool = false ) async { await workingCopyActions.updateSelectedWorkingCopy(allowDuringFinderRouting: allowDuringFinderRouting) }

    @discardableResult
    func update( workingCopyIDs: Set<UUID>, allowDuringFinderRouting: Bool = false ) async -> Bool { await workingCopyActions.update(workingCopyIDs: workingCopyIDs, allowDuringFinderRouting: allowDuringFinderRouting) }

    func requestCommit( allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil ) { commitStore.requestCommit(allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func cancelCommit() { commitStore.cancelCommit() }

    /// Handles both the explicit Cancel button and native sheet dismissal.
    /// A successful commit clears the claim before dismissing, so this method
    /// cannot accidentally turn a completed request into a cancellation.
    func commitPresentationDidDismiss() { commitStore.commitPresentationDidDismiss() }

    /// Captures the exact commit request and publishes busy state before the
    /// button action returns. This closes the double-click/cancel window in
    /// which two Tasks could otherwise race the same awaiting-user claim.
    func commit(message: String, entryIDs: Set<SvnDockStatusEntry.ID>) { commitStore.commit(message: message, entryIDs: entryIDs) }

    func captureCommitCommandPreview(message: String, entryIDs: Set<SvnDockStatusEntry.ID>) throws -> SvnDockCommitCommandRequest { try commitStore.captureCommitCommandPreview(message: message, entryIDs: entryIDs) }

    func loadCommitCommandPreview(_ request: SvnDockCommitCommandRequest) async throws -> SvnDockCommitCommandPreview { try await commitStore.loadCommitCommandPreview(request) }

    /// The preview and actual commit capture exactly the same eligible subset,
    /// independent of the diff row being inspected or the current path filter.
    func commitSelection(message: String, entryIDs: Set<SvnDockStatusEntry.ID>, allowEmptyMessage: Bool) throws -> SvnDockCommitCommandRequest { try commitStore.commitSelection(message: message, entryIDs: entryIDs, allowEmptyMessage: allowEmptyMessage) }

    func executeCommit(_ request: PendingCommitExecution, progressID: UUID) async { await commitStore.executeCommit(request, progressID: progressID) }

    func executeCommitBody(_ request: PendingCommitExecution, progressID: UUID) async { await commitStore.executeCommitBody(request, progressID: progressID) }

    static func isPreflightFailure(_ error: SVNSelectedCommitError) -> Bool { CommitStore.isPreflightFailure(error) }

    @discardableResult
    func addSelectedEntries( entryIDs: Set<SvnDockStatusEntry.ID>? = nil, allowDuringFinderRouting: Bool = false ) async -> Bool { await workingCopyActions.addSelectedEntries(entryIDs: entryIDs, allowDuringFinderRouting: allowDuringFinderRouting) }

    func requestUnscheduleAddConfirmation( for entry: SvnDockStatusEntry? = nil, allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil ) { workingCopyActions.requestUnscheduleAddConfirmation(for: entry, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func requestMissingAdditionCleanup(for entry: SvnDockStatusEntry? = nil, allMissing: Bool = false) { workingCopyActions.requestMissingAdditionCleanup(for: entry, allMissing: allMissing) }

    // A context action applies to the selection only when its row belongs to
    // it. Never fall back to unrelated selected paths for a stale context row.
    func missingActionEntries(for entry: SvnDockStatusEntry?) -> [SvnDockStatusEntry] { workingCopyActions.missingActionEntries(for: entry) }

    func canScheduleMissingDeletion(for entry: SvnDockStatusEntry) -> Bool { workingCopyActions.canScheduleMissingDeletion(for: entry) }

    func canCleanupMissingAdditions(for entry: SvnDockStatusEntry) -> Bool { workingCopyActions.canCleanupMissingAdditions(for: entry) }

    func requestMissingDeletion(for entry: SvnDockStatusEntry? = nil, allMissing: Bool = false) { workingCopyActions.requestMissingDeletion(for: entry, allMissing: allMissing) }

    var missingDeletionConfirmationMessage: String { workingCopyActions.missingDeletionConfirmationMessage }

    func cancelMissingDeletionConfirmation() { workingCopyActions.cancelMissingDeletionConfirmation() }

    func confirmMissingDeletion() { workingCopyActions.confirmMissingDeletion() }

    func executeConfirmedMissingDeletion(_ request: PendingMissingDeletion) async { await workingCopyActions.executeConfirmedMissingDeletion(request) }

    func executeConfirmedMissingDeletionBody(_ request: PendingMissingDeletion) async { await workingCopyActions.executeConfirmedMissingDeletionBody(request) }

    var isConfirmingMissingAdditionCleanup: Bool { workingCopyActions.isConfirmingMissingAdditionCleanup }

    var unscheduleAddConfirmationMessage: String { workingCopyActions.unscheduleAddConfirmationMessage }

    func cancelUnscheduleAddConfirmation() { workingCopyActions.cancelUnscheduleAddConfirmation() }

    /// Captures the confirmed paths before closing the alert so Finder cannot
    /// replace the selection while cancellation is being scheduled.
    func confirmUnscheduleAdd() { workingCopyActions.confirmUnscheduleAdd() }

    func executeConfirmedUnscheduleAdd(_ request: PendingUnscheduleAdd) async { await workingCopyActions.executeConfirmedUnscheduleAdd(request) }

    func executeConfirmedUnscheduleAddBody( _ request: PendingUnscheduleAdd ) async { await workingCopyActions.executeConfirmedUnscheduleAddBody(request) }

    func requestRevertConfirmation( allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil ) { workingCopyActions.requestRevertConfirmation(allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func cancelRevertConfirmation() { workingCopyActions.cancelRevertConfirmation() }

    var revertConfirmationMessage: String { workingCopyActions.revertConfirmationMessage }

    /// Captures the exact working copy and paths before dismissing the alert,
    /// then publishes the busy state synchronously. A waiting Finder request
    /// therefore cannot replace the selection before the revert starts.
    func confirmRevert() { workingCopyActions.confirmRevert() }

    func executeConfirmedRevert(_ request: PendingRevert) async { await workingCopyActions.executeConfirmedRevert(request) }

    func executeConfirmedRevertBody(_ request: PendingRevert) async { await workingCopyActions.executeConfirmedRevertBody(request) }

    func refreshAfterMutation(in workingCopy: SvnDockWorkingCopy, operationTitle: String, refreshMetadata: Bool = false) async -> String? { await workingCopyActions.refreshAfterMutation(in: workingCopy, operationTitle: operationTitle, refreshMetadata: refreshMetadata) }

    func refreshAfterExternalMutation(in copy: SvnDockWorkingCopy) async { await workingCopyActions.refreshAfterExternalMutation(in: copy) }

    func refreshMetadata(for workingCopy: SvnDockWorkingCopy) async { await workspaceStore.refreshMetadata(for: workingCopy) }

    func containsWorkingCopy(_ copy: SvnDockWorkingCopy) -> Bool { workspaceStore.containsWorkingCopy(copy) }

    func applyWorkingCopyMetadata(_ metadata: SvnDockWorkingCopy) -> Bool { workspaceStore.applyWorkingCopyMetadata(metadata) }

    func showConflicts() { workingCopyActions.showConflicts() }

    func requestResolveAllConflicts() { workingCopyActions.requestResolveAllConflicts() }

    func requestResolveConfirmation( for entry: SvnDockStatusEntry? = nil, preserveSelection: Bool = false, allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil ) { workingCopyActions.requestResolveConfirmation(for: entry, preserveSelection: preserveSelection, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func presentConflictReview( for workingCopy: SvnDockWorkingCopy, candidates: [SvnDockStatusEntry], finderClaim: FinderCommandClaim? ) { workingCopyActions.presentConflictReview(for: workingCopy, candidates: candidates, finderClaim: finderClaim) }

    func conflictDiff(for entry: SvnDockStatusEntry, in review: SvnDockConflictReview) async throws -> String { try await workingCopyActions.conflictDiff(for: entry, in: review) }

    func cancelResolveConfirmation() { workingCopyActions.cancelResolveConfirmation() }

    func confirmResolve( using resolution: SvnDockConflictResolution, reviewed: Bool = false, reviewID: UUID? = nil, selectedEntryIDs: Set<String>? = nil ) { workingCopyActions.confirmResolve(using: resolution, reviewed: reviewed, reviewID: reviewID, selectedEntryIDs: selectedEntryIDs) }

    func executeConfirmedResolve(_ request: PendingResolve, resolution: SvnDockConflictResolution) async { await workingCopyActions.executeConfirmedResolve(request, resolution: resolution) }

    func executeConfirmedResolveBody( _ request: PendingResolve, resolution: SvnDockConflictResolution ) async { await workingCopyActions.executeConfirmedResolveBody(request, resolution: resolution) }

    func loadIgnoredEntriesIfNeeded() { statusListStore.loadIgnoredEntriesIfNeeded() }

    func retryIgnoredEntries() { statusListStore.retryIgnoredEntries() }

    func invalidateIgnoredEntries() { statusListStore.invalidateIgnoredEntries() }

    var pendingIgnoreRemovalMessage: String { workingCopyActions.pendingIgnoreRemovalMessage }

    func requestIgnoreRemoval(for entry: SvnDockStatusEntry) async { await workingCopyActions.requestIgnoreRemoval(for: entry) }

    func cancelIgnoreRemoval() { workingCopyActions.cancelIgnoreRemoval() }

    func confirmIgnoreRemoval() { workingCopyActions.confirmIgnoreRemoval() }

    func executeIgnoreRemoval(_ request: PendingIgnoreRemoval) async { await workingCopyActions.executeIgnoreRemoval(request) }

    func executeIgnoreRemovalBody(_ request: PendingIgnoreRemoval) async { await workingCopyActions.executeIgnoreRemovalBody(request) }

    func requestIgnoreRecommendations() { workingCopyActions.requestIgnoreRecommendations() }

    func prepareIgnoreRecommendations(in workingCopy: SvnDockWorkingCopy) async throws -> SvnDockIgnoreRecommendationPlan { try await workingCopyActions.prepareIgnoreRecommendations(in: workingCopy) }

    func confirmIgnoreRecommendations(_ plan: SvnDockIgnoreRecommendationPlan, selectedIDs: Set<String>) { workingCopyActions.confirmIgnoreRecommendations(plan, selectedIDs: selectedIDs) }
    func requestIgnoreConfirmation( for entry: SvnDockStatusEntry, mode: SvnDockIgnoreMode, allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil ) { workingCopyActions.requestIgnoreConfirmation(for: entry, mode: mode, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func requestIgnoreConfirmation( for entries: [SvnDockStatusEntry], mode: SvnDockIgnoreMode, allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil ) { workingCopyActions.requestIgnoreConfirmation(for: entries, mode: mode, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func cancelIgnoreConfirmation() { workingCopyActions.cancelIgnoreConfirmation() }

    func confirmIgnore() { workingCopyActions.confirmIgnore() }

    func executeConfirmedIgnore(_ request: PendingIgnore) async { await workingCopyActions.executeConfirmedIgnore(request) }

    func executeConfirmedIgnoreBody(_ request: PendingIgnore) async { await workingCopyActions.executeConfirmedIgnoreBody(request) }

    func makeIgnoreRule( for entry: SvnDockStatusEntry, mode: SvnDockIgnoreMode ) throws -> SvnDockIgnoreRule { try workingCopyActions.makeIgnoreRule(for: entry, mode: mode) }

    @discardableResult
    func cleanupSelectedWorkingCopy( allowDuringFinderRouting: Bool = false ) async -> Bool { await workingCopyActions.cleanupSelectedWorkingCopy(allowDuringFinderRouting: allowDuringFinderRouting) }

    /// Resolves one opaque request ID written by the Finder extension. Paths
    /// remain in the App Group queue and never travel through the custom URL.
    func handleFinderURL(_ url: URL) async { await finderRouter.handleFinderURL(url) }

    /// Recovers valid requests left behind when Finder successfully wrote the
    /// queue file but the custom-URL wake-up was dropped by Launch Services.
    /// Stop after presenting interactive UI so a later request cannot replace
    /// the user's current confirmation context.
    func processPendingFinderCommands() async { await finderRouter.processPendingFinderCommands() }

    func processFinderCommand( id requestID: UUID, waitForAgentHandoff: Bool = false ) async { await finderRouter.processFinderCommand(id: requestID, waitForAgentHandoff: waitForAgentHandoff) }

    @discardableResult
    func loadDiffForSelection(allowDuringFinderRouting: Bool = false) async -> Bool {
        await inspector.loadDiffForSelection(allowDuringFinderRouting: allowDuringFinderRouting)
    }
    func clearDiff() { inspector.clearDiff() }
    func diffText(for request: SvnDockDiffRequest) async throws -> String { try await inspector.diffText(for: request) }
    func revisionDetails(for request: SvnDockRevisionRequest) async throws -> SVNRevisionDetails { try await inspector.revisionDetails(for: request) }
    func revisionDiff(for request: SvnDockRevisionRequest, change: SVNChangedPath, repositoryRoot: URL) async throws -> String {
        try await inspector.revisionDiff(for: request, change: change, repositoryRoot: repositoryRoot)
    }
    func decodedRevisionDiff(for request: SvnDockRevisionRequest, change: SVNChangedPath,
                             repositoryRoot: URL) async throws -> SVNDecodedText {
        try await inspector.decodedRevisionDiff(for: request, change: change, repositoryRoot: repositoryRoot)
    }
    func showHistoryForSelection(allowDuringFinderRouting: Bool = false) async {
        await inspector.showHistoryForSelection(allowDuringFinderRouting: allowDuringFinderRouting)
    }
    func showHistory(for workingCopy: SvnDockWorkingCopy) async { await inspector.showHistory(for: workingCopy) }
    func ensureHistoryForSelection() async { await inspector.ensureHistoryForSelection() }
    func refreshHistory() async { await inspector.refreshHistory() }
    func retryHistory() async { await inspector.retryHistory() }
    func loadMoreHistory() async { await inspector.loadMoreHistory() }
    func showHistory(for workingCopy: SvnDockWorkingCopy, relativePaths: [String], title: String,
                             source: SvnDockHistoryTargetSource, preferredRepositoryPath: String? = nil,
                             allowDuringFinderRouting: Bool) async {
        await inspector.showHistory(for: workingCopy, relativePaths: relativePaths, title: title, source: source,
                                    preferredRepositoryPath: preferredRepositoryPath,
                                    allowDuringFinderRouting: allowDuringFinderRouting)
    }
    func clearHistory() { inspector.clearHistory() }
    func invalidateHistory(for workingCopyID: UUID) { inspector.invalidateHistory(for: workingCopyID) }

    @discardableResult
    func perform( kind: SvnDockOperationKind, detail: String? = nil, workingCopyIDs: Set<UUID>? = nil, allowDuringFinderRouting: Bool = false, operation: @escaping @MainActor () async throws -> Void ) async -> Bool { await workingCopyActions.perform(kind: kind, detail: detail, workingCopyIDs: workingCopyIDs, allowDuringFinderRouting: allowDuringFinderRouting, operation: operation) }

    func showMoreStatusEntries() { statusListStore.showMoreStatusEntries() }

    func selectAllFilteredStatusEntries() { statusListStore.selectAllFilteredStatusEntries() }

    func canExpandDirectory(_ entry: SvnDockStatusEntry) -> Bool { statusListStore.canExpandDirectory(entry) }

    func isDirectoryExpanded(_ entry: SvnDockStatusEntry) -> Bool { statusListStore.isDirectoryExpanded(entry) }

    func isLoadingDirectory(_ entry: SvnDockStatusEntry) -> Bool { statusListStore.isLoadingDirectory(entry) }

    func directoryError(for entry: SvnDockStatusEntry) -> String? { statusListStore.directoryError(for: entry) }

    func visibleDirectoryChildren( for entry: SvnDockStatusEntry ) -> [SvnDockStatusEntry] { statusListStore.visibleDirectoryChildren(for: entry) }

    func hasMoreDirectoryChildren(for entry: SvnDockStatusEntry) -> Bool { statusListStore.hasMoreDirectoryChildren(for: entry) }

    func remainingDirectoryChildCount(for entry: SvnDockStatusEntry) -> Int { statusListStore.remainingDirectoryChildCount(for: entry) }

    func toggleDirectoryExpansion(for entry: SvnDockStatusEntry) { statusListStore.toggleDirectoryExpansion(for: entry) }

    func retryDirectoryLoad(for entry: SvnDockStatusEntry) { statusListStore.retryDirectoryLoad(for: entry) }

    func showMoreDirectoryChildren(for entry: SvnDockStatusEntry) { statusListStore.showMoreDirectoryChildren(for: entry) }

    func startLoadingDirectory(_ entry: SvnDockStatusEntry) { statusListStore.startLoadingDirectory(entry) }

    func loadDirectoryChildren( of entry: SvnDockStatusEntry, in workingCopy: SvnDockWorkingCopy, generation: UUID ) async { await statusListStore.loadDirectoryChildren(of: entry, in: workingCopy, generation: generation) }

    func resetDirectoryTree() { statusListStore.resetDirectoryTree() }

    func statusEntry( withID id: SvnDockStatusEntry.ID ) -> SvnDockStatusEntry? { statusListStore.statusEntry(withID: id) }

    func selectedStatusEntries( where predicate: (SvnDockStatusEntry) -> Bool ) -> [SvnDockStatusEntry] { statusListStore.selectedStatusEntries(where: predicate) }

    func rebuildStatusTree() { statusListStore.rebuildStatusTree() }

    func apply( _ loadedSnapshot: SvnDockStatusSnapshot, to workingCopyID: UUID ) { statusListStore.apply(loadedSnapshot, to: workingCopyID) }

    func applyStatusSummary(_ loadedSnapshot: SvnDockStatusSnapshot, to workingCopyID: UUID) { statusListStore.applyStatusSummary(loadedSnapshot, to: workingCopyID) }

    func clearStatusEntries() { statusListStore.clearStatusEntries() }

    func invalidateStatusSummary(for workingCopyID: UUID) { statusListStore.invalidateStatusSummary(for: workingCopyID) }

    func loadStatusSnapshot( for workingCopy: SvnDockWorkingCopy ) async throws -> SvnDockStatusSnapshot { try await statusListStore.loadStatusSnapshot(for: workingCopy) }

    /// Classification belongs to a single authoritative status snapshot. Only
    /// confirmed text-only results can hide rows; errors remain reviewable.
    func cancelDifferenceClassification(clearResults: Bool) { differenceController.cancelDifferenceClassification(clearResults: clearResults) }

    func retryDifferenceClassification() { differenceController.retryDifferenceClassification() }

    func updateDifferenceVisibility() { differenceController.updateDifferenceVisibility() }

    func canContinueDifferenceClassification(generation: UUID, copy: SvnDockWorkingCopy) -> Bool { differenceController.canContinueDifferenceClassification(generation: generation, copy: copy) }

    func startDifferenceClassificationIfNeeded() { differenceController.startDifferenceClassificationIfNeeded() }

    func publishDifferenceKinds(_ kinds: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind], generation: UUID, copy: SvnDockWorkingCopy) { differenceController.publishDifferenceKinds(kinds, generation: generation, copy: copy) }

    func finishDifferenceClassification(generation: UUID) { differenceController.finishDifferenceClassification(generation: generation) }

    func rebuildStatusPresentation(resetLimit: Bool, debounce: Bool) { statusListStore.rebuildStatusPresentation(resetLimit: resetLimit, debounce: debounce) }

    func applyFilteredStatusEntries( _ entries: [SvnDockStatusEntry], generation: UUID ) { statusListStore.applyFilteredStatusEntries(entries, generation: generation) }

    func present(_ error: Error, title: String) { workingCopyActions.present(error, title: title) }

    func operationFailureTitle(for kind: SvnDockOperationKind) -> String { workingCopyActions.operationFailureTitle(for: kind) }

    static func copySort(_ lhs: SvnDockWorkingCopy, _ rhs: SvnDockWorkingCopy) -> Bool { WorkspaceStore.copySort(lhs, rhs) }

    func claimFinderCommand( id: UUID, waitForAgentHandoff: Bool ) async throws -> FinderCommandClaim? { try await finderRouter.claimFinderCommand(id: id, waitForAgentHandoff: waitForAgentHandoff) }

    func markFinderClaimExecuting( _ claim: FinderCommandClaim? ) async throws -> FinderCommandClaim? { try await finderRouter.markFinderClaimExecuting(claim) }

    /// Returns true once the command has a durable terminal receipt. If the
    /// receipt write succeeded but claim cleanup failed, `location` still
    /// reports completed and startup recovery will finish that cleanup.
    func acknowledgeFinderClaim( _ claim: FinderCommandClaim, outcome: FinderCommandReceiptOutcome ) async -> Bool { await finderRouter.acknowledgeFinderClaim(claim, outcome: outcome) }

    func quarantineExecutedFinderClaim(_ claim: FinderCommandClaim) async { await finderRouter.quarantineExecutedFinderClaim(claim) }

    /// UI cancellation entry points are synchronous. Publish the finalization
    /// gate before starting asynchronous receipt I/O so the next Finder item
    /// cannot replace the selection in the intervening MainActor turn.
    func finalizeAwaitingFinderClaim( _ claim: FinderCommandClaim?, outcome: FinderCommandReceiptOutcome ) { finderRouter.finalizeAwaitingFinderClaim(claim, outcome: outcome) }

    func pauseFinderQueueRecovery(for error: Error, title: String) { finderRouter.pauseFinderQueueRecovery(for: error, title: title) }

    func presentFinderRoutingError(_ error: Error) { finderRouter.presentFinderRoutingError(error) }

    static func finderCommandRequiresUserInteraction( _ kind: FinderCommandKind ) -> Bool { FinderCommandRouter.finderCommandRequiresUserInteraction(kind) }

    func waitForFinderRoutingToFinish() async -> Bool { await finderRouter.waitForFinderRoutingToFinish() }

    func routeFinderCommand( _ command: FinderCommand, interactiveClaim: FinderCommandClaim? = nil ) async throws { try await finderRouter.routeFinderCommand(command, interactiveClaim: interactiveClaim) }

    func validateFinderCommand(_ command: FinderCommand) throws { try finderRouter.validateFinderCommand(command) }

    static func path(_ candidate: String, isInside root: String) -> Bool { FinderCommandRouter.path(candidate, isInside: root) }

    static func relativePath(for url: URL, under root: URL) -> String? { FinderCommandRouter.relativePath(for: url, under: root) }

    func exactEntry( for url: URL, in workingCopy: SvnDockWorkingCopy ) -> SvnDockStatusEntry? { finderRouter.exactEntry(for: url, in: workingCopy) }

    func selectWorkingCopy(forRootPath rootPath: String) async throws -> SvnDockWorkingCopy { try await finderRouter.selectWorkingCopy(forRootPath: rootPath) }

    func selectEntries( forAbsolutePaths paths: [String], in workingCopy: SvnDockWorkingCopy ) { finderRouter.selectEntries(forAbsolutePaths: paths, in: workingCopy) }
}

struct PendingCommitExecution: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
    let message: String
    let finderClaim: FinderCommandClaim?
}

struct PendingMissingDeletion: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
}

struct PendingUnscheduleAdd: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
    let finderClaim: FinderCommandClaim?
    let missingOnly: Bool
}

struct PendingRevert: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let relativePaths: [String]
    let finderClaim: FinderCommandClaim?
}

struct PendingResolve: Sendable {
    let review: SvnDockConflictReview
    let finderClaim: FinderCommandClaim?
    var workingCopy: SvnDockWorkingCopy { review.workingCopy }
    var relativePaths: [String] { review.relativePaths }
    var displayName: String { review.displayName }
    var allowsFileReplacement: Bool { review.allowsFileReplacement }
}

struct PendingIgnore: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let rules: [SvnDockIgnoreRule]
    let message: String
    let finderClaim: FinderCommandClaim?
}

struct PendingIgnoreRemoval: Sendable {
    let workingCopy: SvnDockWorkingCopy
    let plan: SvnDockIgnoreRemovalPlan
}

enum FinderCommandRouteError: Error, Sendable {
    case alreadyReported
}

extension SvnDockStore {
    func requestFileRestoreImporter(for copy: SvnDockWorkingCopy) { workspaceStore.requestFileRestoreImporter(for: copy) }

    /// SwiftUI dismisses its binding before delivering the result. Retain the
    /// purpose and interaction gate independently, and reject duplicate/stale
    /// callbacks from a previous presentation by their captured request ID.
    func completeFileImport(_ result: Result<[URL], Error>, requestID: UUID) async { await workspaceStore.completeFileImport(result, requestID: requestID) }

    func selectImportedRestoreFile(_ urls: [URL], in copy: SvnDockWorkingCopy) async throws { try await workspaceStore.selectImportedRestoreFile(urls, in: copy) }

    func requestFileRestore(for entry: SvnDockStatusEntry, allowDuringFinderRouting: Bool = false, finderClaim: FinderCommandClaim? = nil) { workingCopyActions.requestFileRestore(for: entry, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim) }

    func prepareFileRestore(requestID: UUID, beforeRevision: Int) async throws -> SvnDockFileRestorePlan { try await workingCopyActions.prepareFileRestore(requestID: requestID, beforeRevision: beforeRevision) }

    func cancelFileRestore() { workingCopyActions.cancelFileRestore() }

    func confirmFileRestore(_ plan: SvnDockFileRestorePlan, requestID: UUID) { workingCopyActions.confirmFileRestore(plan, requestID: requestID) }

    func executeFileRestore(_ plan: SvnDockFileRestorePlan, finderClaim: FinderCommandClaim?) async { await workingCopyActions.executeFileRestore(plan, finderClaim: finderClaim) }

    func executeFileRestoreBody(_ plan: SvnDockFileRestorePlan, finderClaim: FinderCommandClaim?) async { await workingCopyActions.executeFileRestoreBody(plan, finderClaim: finderClaim) }
}


extension SvnDockStore {
    var isCheckingOut: Bool { workspaceStore.isCheckingOut }

    func requestCheckout() { workspaceStore.requestCheckout() }

    func dismissCheckout() { workspaceStore.dismissCheckout() }

    func cancelCheckout() { workspaceStore.cancelCheckout() }

    func beginCheckout(repositoryAddress: String, localPath: String) { workspaceStore.beginCheckout(repositoryAddress: repositoryAddress, localPath: localPath) }

    func executeCheckout(_ request: SvnDockCheckoutRequest) async { await workspaceStore.executeCheckout(request) }
}
