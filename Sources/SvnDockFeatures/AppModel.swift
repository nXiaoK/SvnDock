import Foundation
import Observation
import SvnDockShared
import SvnKit

@MainActor
@Observable
public final class AppModel {
    public enum LoadState { case loading, ready, failed }

    public internal(set) var workingCopies: [WorkingCopyModel] = []
    public private(set) var selectedID: UUID?
    public private(set) var loadState: LoadState = .loading
    public private(set) var comparisonOptions = ComparisonOptions()
    public private(set) var workspacePreferences = WorkspacePreferences()
    public private(set) var columnWidths: WorkspaceColumnWidths?
    public private(set) var isUpdatingAll = false
    public internal(set) var workspaceIssues: [CopyIssue] = []
    public internal(set) var managementSheet: CopyManagementSheet?
    public let activity: ActivityCenter
    public let credentials: CredentialsCoordinator
    public internal(set) var recoverySheet: WorkspaceRecoverySheet?
    public internal(set) var svnToolStatus: SvnToolStatus = .checking
    public internal(set) var certificateLaunchFailed = false
    public var selected: WorkingCopyModel? { workingCopies.first { $0.id == selectedID } }

    let registry: WorkingCopyRegistry
    let store: WorkingCopyStateStore
    let badgePublisher: BadgeSnapshotPublisher?
    let fileEventSource: (any FileEventSource)?
    let finderInbox: FinderInboxReceiver?
    let copyManager: (any WorkingCopyManaging)?
    let checkoutWrite = CopyWriteOperation()
    @ObservationIgnored var registryTask: Task<Void, Never>?
    @ObservationIgnored var workspaceRetries: [UUID: WorkspaceRetry] = [:]
    @ObservationIgnored var retryAfterSettings: (@MainActor () -> Task<Void, Never>?)?
    let recoveryTask = LatestTask()
    private let slots = RefreshSlots()
    private let serverCheckSlots = RefreshSlots()
    private let previewSlots = RefreshSlots()
    private let makeReader: (RegisteredWorkingCopy, ClassificationCache?) -> any CopyReader
    private let localCommitAuthor: String?
    private let preferencesTask = LatestTask()
    private let workspacePreferencesTask = LatestTask()
    private let columnWidthsTask = LatestTask()
    private var starting = false

    public static func standard() -> AppModel {
        let identity = SvnDockIdentity(bundle: .main)
        return AppModel(paths: .standard(), sharedChanges: identity.map(DistributedSharedChanges.init),
                        fileEvents: SystemFileEvents(), finderIdentity: identity)
    }

    public convenience init(paths: AppPaths, svnConfigDirectory: URL? = nil, localCommitAuthor: String? = nil,
                            sharedChanges: (any SharedChangePosting)? = nil, fileEvents: (any FileEventSource)? = nil,
                            finderIdentity: SvnDockIdentity? = nil) {
        let subsystem = Bundle.main.bundleIdentifier ?? "SvnDock"
        let log = ActivityInvocationLog(sink: DefaultSvnLog(directory: paths.logs, subsystem: subsystem))
        self.init(paths: paths, log: log, localCommitAuthor: localCommitAuthor, sharedChanges: sharedChanges,
                  fileEvents: fileEvents, finderIdentity: finderIdentity, session: SvnSession(configuring: { settings, previous in
            try await SvnClient.detect(configDirectory: svnConfigDirectory, log: log,
                                       executableOverride: settings.executablePath,
                                       networkTimeout: .seconds(settings.networkTimeoutSeconds),
                                       retainingCredentialsFrom: previous)
        }))
    }

    convenience init(paths: AppPaths, client: SvnClient, localCommitAuthor: String? = nil) {
        self.init(paths: paths, log: ActivityInvocationLog(), localCommitAuthor: localCommitAuthor,
                  session: SvnSession { client })
    }

    private convenience init(paths: AppPaths, log: ActivityInvocationLog, localCommitAuthor: String?,
                             sharedChanges: (any SharedChangePosting)? = nil, fileEvents: (any FileEventSource)? = nil,
                             finderIdentity: SvnDockIdentity? = nil,
                             session: SvnSession) {
        self.init(paths: paths, log: log, localCommitAuthor: localCommitAuthor, copyManager: EngineWorkspace(session: session),
                  sharedChanges: sharedChanges, fileEvents: fileEvents, finderIdentity: finderIdentity) {
            registration, cache in
            EngineReader(root: URL(fileURLWithPath: registration.path, isDirectory: true), id: registration.id,
                         session: session, cache: cache,
                         journalDirectory: paths.state.appendingPathComponent("eol-journal", isDirectory: true))
        }
    }

    init(paths: AppPaths, log: ActivityInvocationLog = ActivityInvocationLog(), localCommitAuthor: String? = nil,
         copyManager: (any WorkingCopyManaging)? = nil, sharedChanges: (any SharedChangePosting)? = nil,
         fileEvents: (any FileEventSource)? = nil, finderIdentity: SvnDockIdentity? = nil,
         makeReader: @escaping (RegisteredWorkingCopy, ClassificationCache?)
         -> any CopyReader) {
        let location = SharedLocation(paths: paths)
        registry = WorkingCopyRegistry(location: location, notifier: sharedChanges)
        badgePublisher = sharedChanges != nil || fileEvents != nil ? BadgeSnapshotPublisher(location: location, notifier: sharedChanges) : nil
        fileEventSource = fileEvents
        finderInbox = finderIdentity.map { FinderInboxReceiver(location: location, identity: $0) }
        store = WorkingCopyStateStore(paths: paths)
        activity = ActivityCenter(store: store, log: log,
                                  snapshotDirectory: paths.state.appendingPathComponent("Snapshots", isDirectory: true))
        self.localCommitAuthor = localCommitAuthor
        self.copyManager = copyManager
        credentials = CredentialsCoordinator(service: copyManager as? any RepositorySigningIn)
        self.makeReader = makeReader
    }

    public func start() async {
        guard loadState != .ready, !starting else { return }
        starting = true
        defer { starting = false }
        let legacyArchive: LegacySharedArchive.Report?
        do {
            workspacePreferences = await store.loadWorkspacePreferences()
            await (copyManager as? EngineWorkspace)?.session.updatePreferences(workspacePreferences.svn)
            let startup = try await registry.loadForStartup(identity: finderInbox?.identity)
            legacyArchive = startup.archive
            comparisonOptions = await store.loadComparisonOptions()
            columnWidths = await store.loadColumnWidths()
            await activity.restore()
            Task { [activity] in await activity.purgeEarlierSnapshots() }
            let restored = await store.load(startup.copies)
            try Task.checkCancellation()
            workingCopies = restored.map(makeCopy)
            configureFinderRoots()
            selectedID = workingCopies.first?.id
            selected?.setSelected(true, comparisonOptions: comparisonOptions)
            loadState = .ready
        } catch {
            if !Task.isCancelled { loadState = .failed }
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for copy in workingCopies {
                group.addTask { await copy.refresh() }
            }
        }
        if let legacyArchive { await activity.recordLegacyArchive(legacyArchive) }
        await activity.waitForPersistence()
    }

    func makeCopy(_ copy: RestoredCopy) -> WorkingCopyModel {
        let reader = makeReader(copy.registration, copy.state.snapshot?.classification.cache)
        let model = WorkingCopyModel(restored: copy, reader: reader, store: store, slots: slots, previewSlots: previewSlots,
                                activity: activity.scope(copyID: copy.registration.id, name: copy.registration.name,
                                                         snapshotter: reader as? any WorkingCopySnapshotting),
                                localCommitAuthor: localCommitAuthor, includesFinderStatus: badgePublisher != nil)
        model.changes.applyCommitPreferences(workspacePreferences.commit)
        model.onIssue = { [weak self, weak model] issue in
            if let model { self?.offerAuthentication(issue, for: model) }
        }
        if badgePublisher != nil {
            model.onSnapshot = { [weak self, weak model] in
                if let model { await self?.publishBadges(for: model)?.value }
            }
        }
        return model
    }

    public func select(_ id: UUID?) { select(id, refresh: true) }

    func select(_ id: UUID?, refresh: Bool) {
        guard id != selectedID, id == nil || workingCopies.contains(where: { $0.id == id }) else { return }
        selected?.setSelected(false, comparisonOptions: comparisonOptions)
        selectedID = id
        selected?.setSelected(true, comparisonOptions: comparisonOptions)
        if let selected, let issue = selected.issues.first(where: { $0.reason == .authentication }) {
            offerAuthentication(issue, for: selected)
        }
        if refresh, !starting { selected?.refreshIfStale() }
    }

    public func setComparisonOptions(_ options: ComparisonOptions) {
        let options = options.clamped
        guard options != comparisonOptions else { return }
        comparisonOptions = options
        selected?.applyComparisonOptions(options)
        for copy in workingCopies where copy !== selected && copy.merge.isPresented {
            copy.applyComparisonOptions(options)
        }
        preferencesTask.start { [store] in try? await store.saveComparisonOptions(options) }
    }

    public func setWorkspacePreferences(_ preferences: WorkspacePreferences) {
        let previous = workspacePreferences
        guard preferences != previous else { return }
        workspacePreferences = preferences
        let session = (copyManager as? EngineWorkspace)?.session
        workspacePreferencesTask.start { [store] in
            guard !Task.isCancelled else { return }
            await session?.updatePreferences(preferences.svn)
            if !Task.isCancelled { try? await store.saveWorkspacePreferences(preferences) }
        }
        if preferences.commit != previous.commit {
            for copy in workingCopies { copy.changes.applyCommitPreferences(preferences.commit) }
        }
        if preferences.refreshesAfterFileChanges != previous.refreshesAfterFileChanges { configureFinderRoots() }
        if preferences.badges != previous.badges {
            for copy in workingCopies { publishBadges(for: copy) }
        }
    }

    @discardableResult
    public func setSvnPreferences(_ svn: SvnPreferences) -> Task<Void, Never> {
        var preferences = workspacePreferences
        preferences.svn = svn
        setWorkspacePreferences(preferences)
        return Task {
            await workspacePreferencesTask.wait()
            await detectSvn()?.value
        }
    }

    public func prepareLogsDirectory() async throws -> URL { try await store.prepareLogsDirectory() }

    public func claimFirstRunGuide() -> Bool {
        guard loadState == .ready, !workspacePreferences.hasSeenFirstRunGuide else { return false }
        var preferences = workspacePreferences
        preferences.hasSeenFirstRunGuide = true
        setWorkspacePreferences(preferences)
        return true
    }

    public func clearCaches() async throws {
        for copy in workingCopies { try await copy.clearCache() }
    }

    public func applicationDidActivate(at date: Date = .now) {
        guard loadState == .ready, !starting else { return }
        for copy in workingCopies { copy.refreshIfStale(at: date) }
    }

    /// Asks every repository whether its working copy is behind, without updating anything.
    public func checkServersAfterLaunch() async {
        guard loadState == .ready else { return }
        await withTaskGroup(of: Void.self) { group in
            for copy in workingCopies where copy.operation == nil && !copy.isCheckingServer {
                group.addTask { [serverCheckSlots] in
                    await serverCheckSlots.run {
                        guard copy.operation == nil, !copy.isCheckingServer else { return }
                        await copy.checkServer(reportingFailure: false).value
                    }
                }
            }
        }
        await activity.waitForPersistence()
    }

    public func flushDrafts() async {
        await registryTask?.value
        await preferencesTask.wait()
        await workspacePreferencesTask.wait()
        for copy in workingCopies {
            await copy.flushDraft()
            await copy.badgePublication.wait()
        }
        await activity.waitForPersistence()
    }

    @discardableResult
    public func updateAll() -> Task<Void, Never>? {
        guard !isUpdatingAll, !workingCopies.isEmpty else { return nil }
        isUpdatingAll = true
        let copies = workingCopies
        return Task {
            defer { isUpdatingAll = false }
            for copy in copies {
                await copy.waitForWrite()
                await copy.update()?.value
            }
            await activity.waitForPersistence()
        }
    }

    public func canRestoreSnapshot(_ record: ActivityRecord) -> Bool {
        guard activity.restorable.contains(record.id),
              let copy = workingCopies.first(where: { $0.id == record.copyID }) else { return false }
        // Swapping a parent tree would also replace a registered working copy nested inside it.
        let prefix = copy.localPath.hasSuffix("/") ? copy.localPath : copy.localPath + "/"
        guard !workingCopies.contains(where: { $0.id != copy.id && $0.localPath.hasPrefix(prefix) }) else { return false }
        return copy.isManaged && copy.operation == nil
    }

    @discardableResult
    public func restoreSnapshot(_ record: ActivityRecord) -> Task<Void, Never>? {
        guard canRestoreSnapshot(record), let copy = workingCopies.first(where: { $0.id == record.copyID }) else { return nil }
        select(copy.id)
        activity.pinSnapshot(record.id)
        guard let task = copy.restoreSnapshot(before: record.id) else {
            activity.unpinSnapshot(record.id)
            return nil
        }
        return Task { [activity] in
            await task.value
            activity.unpinSnapshot(record.id)
        }
    }

    /// Clones exist only for the running process; quitting removes them.
    public func discardSessionSnapshots() async { await activity.discardSnapshots() }

    public func openUpdateResult(_ record: ActivityRecord) {
        guard let report = record.update, let copy = workingCopies.first(where: { $0.id == record.copyID }) else { return }
        select(copy.id)
        copy.showUpdateResult(report)
        activity.setPanelPresented(false)
    }

    public func rememberColumnWidths(_ widths: WorkspaceColumnWidths) {
        guard widths.isValid, widths != columnWidths else { return }
        columnWidths = widths
        columnWidthsTask.start { [store] in try? await store.saveColumnWidths(widths) }
    }

    func waitForSavedColumnWidths() async { await columnWidthsTask.wait() }

    public func selectNeighbor(_ direction: Int) {
        if let copy = neighbor(direction) { select(copy.id) }
    }

    public func canSelectNeighbor(_ direction: Int) -> Bool { neighbor(direction) != nil }

    public func move(_ source: IndexSet, to destination: Int, among visibleIDs: [UUID]) {
        let visible = Set(visibleIDs)
        let rows = workingCopies.filter { visible.contains($0.id) }
        guard !source.isEmpty, (0...rows.count).contains(destination),
              source.allSatisfy(rows.indices.contains) else { return }

        let moved = source.map { rows[$0] }
        var reordered = rows.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let offset = destination - source.count { $0 < destination }
        reordered.insert(contentsOf: moved, at: offset)
        var iterator = reordered.makeIterator()
        let copies = workingCopies.map { copy in
            visible.contains(copy.id) ? (iterator.next() ?? copy) : copy
        }
        guard copies.map(\.id) != workingCopies.map(\.id) else { return }

        workingCopies = copies
        enqueueRegistryChange {
            do { try await self.registry.save(self.registrationEntries()) }
            catch { self.addWorkspaceFailure(error, action: .registerCopy) }
        }
    }

    func waitForSavedOrder() async { await registryTask?.value }

    private func neighbor(_ direction: Int) -> WorkingCopyModel? {
        guard let selectedID, let index = workingCopies.firstIndex(where: { $0.id == selectedID }),
              let target = workingCopies.index(index, offsetBy: direction, limitedBy: direction < 0 ? 0 : workingCopies.endIndex),
              workingCopies.indices.contains(target) else { return nil }
        return workingCopies[target]
    }
}
