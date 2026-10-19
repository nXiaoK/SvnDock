import Foundation
import SvnDockCore
#if !SVNDOCK_APP_SMOKE
@testable import SvnDockApp
#endif

enum StoreRegressionChecks {
    @MainActor
    static func externalRefreshDoesNotWaitForPresentation() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        await store.load()
        let copy = try unwrap(store.selectedWorkingCopy)
        let entry = try unwrap(store.entries.first { $0.nodeKind == .file })
        await service.useLegacyDiff(Data("--- file\n+++ file\n@@ -1 +1 @@\n+merged\n".utf8))
        store.selectedEntryIDs = [entry.id]
        store.requestCommit()
        defer { store.cancelCommit() }
        var completed = false
        let refresh = Task { await store.refreshAfterExternalMutation(in: copy); completed = true }
        try await RegressionWait.until(timeout: .seconds(5), interval: .milliseconds(1),
                                       timeoutError: RegressionFailure(message: "external refresh waited on its own presentation")) {
            completed
        }
        await refresh.value
        try check(store.isPresentingCommit && store.hasLoadedStatus && store.selectedEntryIDs == [entry.id]
                    && store.diffText.contains("merged"),
                  "external verification refreshes status and diff behind a retained presentation")
        await service.failNextStatus()
        await store.refreshAfterExternalMutation(in: copy)
        try check(!store.hasLoadedStatus && store.backgroundRefreshWarning != nil && store.presentedError == nil,
                  "post-apply read failure remains an unknown-status warning rather than an apply failure")
    }

    @MainActor
    static func backgroundRefreshPreservesReadingState() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        await store.load()
        let entry = try unwrap(store.entries.first { $0.nodeKind == .file })
        await service.useLegacyDiff(Data("--- file\n+++ file\n@@ -1 +1 @@\n+text\n".utf8))
        store.selectedEntryIDs = [entry.id]
        _ = await store.loadDiffForSelection()
        let text = store.diffText
        await store.refreshSelectedWorkingCopyInBackground()
        let diffRequests = await service.diffRequestCount
        try check(store.selectedEntryIDs == [entry.id] && store.diffText == text
                    && diffRequests == 1,
                  "unchanged background scans retain selection and the loaded diff")
        await service.changeFileStatus(.replaced)
        await store.refreshSelectedWorkingCopyInBackground()
        try check(store.selectedEntries.first?.status == .replaced,
                  "unchanged selected IDs resolve the latest authoritative entry values")
        await service.failNextStatus()
        await store.refreshSelectedWorkingCopyInBackground()
        try check(store.hasLoadedStatus && store.selectedEntryIDs == [entry.id] && store.diffText == text
                    && store.backgroundRefreshWarning != nil && store.presentedError == nil,
                  "background scan errors warn without replacing the trusted reading state")
    }

    @MainActor
    static func diffEncodingChangesReuseOriginalBytes() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        await store.load()
        let entry = try unwrap(store.entries.first { $0.nodeKind == .file })
        let bytes = Data("--- file\n+++ file\n@@ -1 +1 @@\n+".utf8) + Data([0xc4, 0xe3, 0xba, 0xc3])
        await service.useLegacyDiff(bytes)
        store.selectedEntryIDs = [entry.id]
        try check(await store.loadDiffForSelection(), "legacy diff loads through the decoded service boundary")
        try check(store.diffEncoding == .gb18030 && store.diffText.hasSuffix("你好"),
                  "the inspector exposes the detected encoding without replacement characters")
        do {
            try store.setDiffEncoding(.utf8)
            throw RegressionFailure(message: "invalid UTF-8 must fail explicitly")
        } catch is SVNTextDecodingError {}
        try store.setDiffEncoding(.gb18030)
        try store.setDiffEncoding(nil)
        try check(await service.diffRequestCount == 1 && store.diffText.hasSuffix("你好"),
                  "encoding choices decode the cached bytes without another SVN process")
        store.selectedEntryIDs = []
        try check(store.diffEncoding == nil && store.diffText.isEmpty,
                  "selection changes release the original bytes and their encoding")
    }

    @MainActor
    static func pendingPresentationReleasesWorkspaceSafely() async throws {
        let copy = SvnDockWorkingCopy(name: "released-fixture", rootURL: URL(fileURLWithPath: "/tmp/released-store-fixture"))
        let entries = (0..<2_000).map {
            SvnDockStatusEntry(workingCopyID: copy.id, relativePath: "file-\($0).txt", nodeKind: .file,
                               status: .modified)
        }
        var store: SvnDockStore? = SvnDockStore(service: MockSvnDockService(
            workingCopies: [copy], entriesByWorkingCopyID: [copy.id: entries]))
        _ = await store?.load()
        store?.searchQuery = "file-1"
        let pending = store?.statusPresentationTask
        weak var releasedStore = store
        defer { releasedStore = nil }
        store = nil
        await pending?.value
        try check(releasedStore == nil, "cancelled list work cannot retain or callback a released workspace")
    }

    @MainActor
    static func syntheticGroupCannotExpandCommitScope() async throws {
        let store = SvnDockStore(service: ControlledStoreService())
        await store.load()
        let entry = try unwrap(store.entries.first { $0.nodeKind == .file })
        try check(store.hasPendingChanges, "initial empty selection preserves the existing full-copy commit entry point")
        store.selectedPresentationGroupPath = "synthetic/folder"
        try check(!store.hasPendingChanges, "a presentation group cannot become an implicit whole-copy commit scope")
        store.requestCommit()
        try check(!store.isPresentingCommit && store.presentedError != nil,
                  "direct commit requests reject synthetic groups without constructing SVN targets")
        store.presentedError = nil
        store.selectedEntryIDs = [entry.id]
        try check(store.selectedPresentationGroupPath == nil && store.hasPendingChanges,
                  "a real entry clears presentation-only focus")
        store.selectedPresentationGroupPath = "synthetic/folder"
        store.selectedWorkingCopyID = nil
        try check(store.selectedPresentationGroupPath == nil, "switching copies clears presentation-only focus")
    }

    @MainActor
    static func selectionAndTreeSnapshotsRemainStable() async throws {
        let copy = SvnDockWorkingCopy(name: "large-fixture", rootURL: URL(fileURLWithPath: "/tmp/large-store-fixture"))
        let entries = (0..<10_000).map {
            SvnDockStatusEntry(workingCopyID: copy.id, relativePath: "src/file-\($0).swift", nodeKind: .file,
                               status: .modified)
        }
        let store = SvnDockStore(service: MockSvnDockService(workingCopies: [copy], entriesByWorkingCopyID: [copy.id: entries]))
        await store.load()
        await store.statusListPresentation.waitUntilReady()
        let revision = store.statusListPresentation.revision
        try check(store.displayedEntries.count == entries.count && !store.hasMoreFilteredEntries,
                  "native list presentation receives the entire filtered snapshot")
        try check(store.statusListPresentation.tree(compact: true).roots.first?.itemCount == entries.count,
                  "cached directory totals describe all matching entries")
        let start = ContinuousClock.now
        store.selectAllFilteredStatusEntries()
        for _ in 0..<100 { _ = store.selectedEntries.count }
        print("Selection snapshot: 10,000 entries and 100 cached reads in \(start.duration(to: .now))")
        try check(store.selectedEntries.count == entries.count
                    && store.selectedEntries.map(\.relativePath) == entries.map(\.relativePath).sorted(),
                  "selection values remain ordered without repeat sorting on reads")
        store.selectedEntryIDs = [entries[0].id]
        store.inspectorTab = .information
        try check(store.statusListPresentation.revision == revision,
                  "selection and inspector changes never rebuild the tree")
        store.selectedEntryIDs = Set(entries.map(\.id))
        var refreshed = Array(entries.dropLast())
        refreshed[0].status = .replaced
        store.apply(SvnDockStatusSnapshot(entries: refreshed), to: copy.id)
        try check(store.selectedEntries.count == refreshed.count
                    && store.selectedEntries.first { $0.id == refreshed[0].id }?.status == .replaced,
                  "a source refresh resolves surviving values even when stale IDs are removed incrementally")
        var target = SvnDockStatusEntry(workingCopyID: copy.id, relativePath: "outside.txt", nodeKind: .file,
                                       status: .clean, fileSize: 1)
        store.finderSelectedTarget = .init(entry: target, repositoryRelativePath: "/trunk/outside.txt")
        store.selectedEntryIDs = [target.id]
        target.fileSize = 2
        store.finderSelectedTarget = .init(entry: target, repositoryRelativePath: "/trunk/outside.txt")
        store.selectedEntryIDs = [target.id]
        try check(store.selectedEntries.first?.fileSize == 2,
                  "same-ID Finder targets refresh their selected metadata independently of selection changes")
        store.finderSelectedTarget = nil
        try check(store.selectedEntries.isEmpty, "removing a sparse Finder target releases its cached selection values")
    }

    @MainActor
    static func finderIntegrationFailureRemainsVisibleAndCanRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("finder-integration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a directory".utf8).write(to: directory)
        let shared = try FinderSharedStore(directoryURL: directory)
        let store = SvnDockStore(service: ControlledStoreService(), finderSharedStore: shared)
        let loaded = await store.load()
        try check(loaded && store.hasLoadedStatus, "unavailable Finder storage cannot prevent workspace loading")
        try check(store.finderIntegrationError != nil && store.finderBadgeStatusMessage.contains("不可用"),
                  "Finder setup failures stay visible after the alert is dismissed")
        try FileManager.default.removeItem(at: directory)
        await store.retryFinderIntegration()
        try check(store.finderIntegrationError == nil, "explicit retry recovers Finder integration after storage is repaired")
    }

    @MainActor
    static func failedMetadataPreservesRepositoryIdentity() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        await store.load()
        let original = try unwrap(store.selectedWorkingCopy)
        await service.failNextMetadata()
        await store.reloadSelectedWorkingCopy()
        let retained = try unwrap(store.selectedWorkingCopy)
        try check(retained.repositoryURL == original.repositoryURL
                    && retained.repositoryUUID == original.repositoryUUID
                    && retained.revision == original.revision,
                  "failed metadata reads must preserve repository identity and revision")
        try check(store.metadataWarningsByWorkingCopyID[original.id] != nil && store.hasPendingChanges,
                  "metadata failures produce a nonblocking warning without invalidating status")
        store.requestCommit()
        try check(store.isPresentingCommit, "a metadata read failure cannot disable a valid commit")
        store.cancelCommit()
        await store.reloadSelectedWorkingCopy()
        try check(store.metadataWarningsByWorkingCopyID[original.id] == nil,
                  "a successful retry clears the metadata warning")
    }

    @MainActor
    static func failedStatusCannotAppearCleanOrRetainActions() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        try check(!store.hasLoadedStatus, "an unscanned store cannot claim a clean state")
        await service.failNextStatus()
        let loaded = await store.load()
        store.presentedError = nil
        try check(!loaded && !store.hasLoadedStatus && store.statusRecoveryMessage != nil,
                  "initial status failure remains unknown after dismissing the error")
        try check(store.entries.isEmpty && !store.hasPendingChanges && !store.isBusy,
                  "a failed scan leaves no actionable snapshot and permits retry")

        await store.reloadSelectedWorkingCopy()
        try check(store.hasLoadedStatus && store.statusRecoveryMessage == nil,
                  "a successful retry restores a trusted snapshot")
        let oldEntry = try unwrap(store.entries.first { $0.nodeKind == .file })
        await store.updateSelectedWorkingCopy()
        store.presentedError = nil
        try check(!store.hasLoadedStatus && store.statusRecoveryMessage != nil && store.entries.isEmpty,
                  "an update followed by scan failure invalidates the pre-update modifications")
        try check(store.selectedWorkingCopy?.lastRefreshedAt == nil
                    && store.selectedWorkingCopy?.counts == .zero,
                  "menus cannot present old counts as a current status")
        store.selectedEntryIDs = [oldEntry.id]
        store.requestCommit()
        try check(!store.hasPendingChanges && !store.isPresentingCommit && store.selectedEntries.isEmpty,
                  "stale file identifiers cannot reopen commit or selected-file actions")
        await store.reloadSelectedWorkingCopy()
        try check(store.hasLoadedStatus && store.statusRecoveryMessage == nil
                    && store.entries.first { $0.id == oldEntry.id }?.status == .conflicted,
                  "retry publishes the actual conflict created by the update")
        try check(await service.updateCount == 1, "state recovery never repeats the mutation")

        await service.failNextStatus(cancelled: true)
        await store.reloadSelectedWorkingCopy()
        try check(!store.hasLoadedStatus && store.statusRecoveryMessage != nil && store.entries.isEmpty,
                  "a cancelled current scan also leaves an explicit unknown state")
        await store.reloadSelectedWorkingCopy()
        try check(store.hasLoadedStatus && store.statusRecoveryMessage == nil,
                  "a cancelled scan can be retried normally")
    }

    @MainActor
    static func selectionCancelsDiff() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        await store.load()
        let entry = try unwrap(store.entries.first)
        store.selectedEntryIDs = [entry.id]
        let first = Task { await store.loadDiffForSelection() }
        try await waitUntil { await service.diffRequestCount == 1 }
        store.selectedEntryIDs = []
        try check(!store.isLoadingDiff && store.diffText.isEmpty, "selection clears diff immediately")
        await service.finishDiff()
        let succeeded = await first.value
        try check(!succeeded, "obsolete diff cannot publish")
        let cancelled = await service.diffWasCancelled
        try check(cancelled, "selection cancellation reaches the diff service")

        store.selectedEntryIDs = [entry.id]
        let hidden = Task { await store.loadDiffForSelection() }
        try await waitUntil { await service.diffRequestCount == 2 }
        store.inspectorTab = .information
        await service.finishDiff()
        _ = await hidden.value
        let hiddenCancelled = await service.diffWasCancelled
        try check(hiddenCancelled && !store.isLoadingDiff && store.diffText.isEmpty,
                  "hidden diff releases content and cancels work")
    }

    @MainActor
    static func directoryRetryRejectsOldError() async throws {
        let service = ControlledStoreService()
        let store = SvnDockStore(service: service)
        await store.load()
        let directory = try unwrap(store.entries.first { $0.nodeKind == .directory })
        store.toggleDirectoryExpansion(for: directory)
        try await waitUntil { await service.directoryRequestCount == 1 }
        store.retryDirectoryLoad(for: directory)
        try await waitUntil { await service.directoryRequestCount == 2 }
        await service.failDirectory(at: 0)
        try await waitUntil { await service.finishedDirectoryCount == 1 }
        // Allow the cancelled caller to return to the store before checking.
        for _ in 0..<20 { await Task.yield() }
        try check(store.isLoadingDirectory(directory), "old error cannot clear the retry's loading state")
        try check(store.directoryError(for: directory) == nil, "old error cannot replace the retry")
        await service.finishDirectory(at: 1)
        try await waitUntil { @MainActor in !store.isLoadingDirectory(directory) }
        try check(store.visibleDirectoryChildren(for: directory).count == 1, "retry publishes its own children")
        try check(store.directoryError(for: directory) == nil, "successful retry clears errors")
    }

    private static func check(_ value: Bool, _ message: String) throws {
        if !value { throw RegressionFailure(message: message) }
    }

    private static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw RegressionFailure(message: "missing fixture") }
        return value
    }

    @MainActor
    private static func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        try await RegressionWait.until(timeout: .seconds(5), interval: .milliseconds(1),
                                       timeoutError: RegressionFailure(message: "timed out waiting for test operation"), condition)
    }
}

private struct RegressionFailure: Error { let message: String }

private actor ControlledStoreService: SvnDockServicing {
    let copy = SvnDockWorkingCopy(name: "fixture", rootURL: URL(fileURLWithPath: "/tmp/svndock-store-fixture"),
                                  repositoryURL: URL(string: "https://svn.example.test/repository/trunk"),
                                  repositoryUUID: "fixture", revision: 12)
    var diffRequestCount = 0
    var diffWasCancelled = false
    var diffContinuation: CheckedContinuation<String, Never>?
    var directoryRequestCount = 0
    var finishedDirectoryCount = 0
    var directoryContinuations: [Int: CheckedContinuation<[SvnDockStatusEntry], Error>] = [:]
    private var nextStatusFailure: Bool?
    private var nextMetadataFailure = false
    private var legacyDiffData: Data?
    private var fileStatus: SvnDockStatusKind = .modified
    private(set) var updateCount = 0
    func failNextStatus(cancelled: Bool = false) { nextStatusFailure = cancelled }
    func failNextMetadata() { nextMetadataFailure = true }
    func useLegacyDiff(_ data: Data) { legacyDiffData = data }
    func changeFileStatus(_ status: SvnDockStatusKind) { fileStatus = status }
    func decodedDiff(relativePath: String, in workingCopy: SvnDockWorkingCopy,
                     encoding: SVNTextEncoding?) async throws -> SVNDecodedText {
        if let legacyDiffData {
            diffRequestCount += 1
            return try SVNTextDecoder.decode(legacyDiffData, encoding: encoding)
        }
        return SVNDecodedText(text: try await diff(relativePath: relativePath, in: workingCopy))
    }
    func refreshWorkingCopyMetadata(for workingCopy: SvnDockWorkingCopy) async throws -> SvnDockWorkingCopy {
        if nextMetadataFailure {
            nextMetadataFailure = false
            throw RegressionFailure(message: "metadata fixture is unavailable")
        }
        return copy
    }
    func loadRegisteredWorkingCopies() async throws -> [SvnDockWorkingCopy] { [copy] }
    func status(for workingCopy: SvnDockWorkingCopy) async throws -> SvnDockStatusSnapshot {
        if let cancelled = nextStatusFailure {
            nextStatusFailure = nil
            if cancelled { throw CancellationError() }
            throw RegressionFailure(message: "status fixture is unavailable")
        }
        return SvnDockStatusSnapshot(entries: [
            .init(workingCopyID: copy.id, relativePath: "file.txt", nodeKind: .file, status: fileStatus),
            .init(workingCopyID: copy.id, relativePath: "folder", nodeKind: .directory, status: .unversioned)
        ])
    }
    func diff(relativePath: String, in workingCopy: SvnDockWorkingCopy) async throws -> String {
        diffRequestCount += 1
        let text = await withCheckedContinuation { diffContinuation = $0 }
        diffWasCancelled = Task.isCancelled
        return text
    }
    func finishDiff() { diffContinuation?.resume(returning: "obsolete diff"); diffContinuation = nil }
    func directoryChildren(relativePath: String, in workingCopy: SvnDockWorkingCopy) async throws -> [SvnDockStatusEntry] {
        let index = directoryRequestCount
        directoryRequestCount += 1
        defer { finishedDirectoryCount += 1 }
        return try await withCheckedThrowingContinuation { directoryContinuations[index] = $0 }
    }
    func failDirectory(at index: Int) {
        directoryContinuations.removeValue(forKey: index)?.resume(throwing: RegressionFailure(message: "old read failed"))
    }
    func finishDirectory(at index: Int) {
        directoryContinuations.removeValue(forKey: index)?.resume(returning: [
            .init(workingCopyID: copy.id, relativePath: "folder/child", nodeKind: .file, status: .unversioned)
        ])
    }
    func registerWorkingCopy(at url: URL) async throws -> SvnDockWorkingCopy { throw unsupported }
    func unregisterWorkingCopy(id: UUID) async throws { throw unsupported }
    func history(for workingCopy: SvnDockWorkingCopy, relativePaths: [String], limit: Int) async throws -> [SvnDockLogEntry] { throw unsupported }
    func revisionDetails(revision: Int, in workingCopy: SvnDockWorkingCopy) async throws -> SVNRevisionDetails { throw unsupported }
    func revisionDiff(revision: Int, change: SVNChangedPath, repositoryRoot: URL, in workingCopy: SvnDockWorkingCopy) async throws -> String { throw unsupported }
    func update(workingCopies: [SvnDockWorkingCopy]) async throws {
        updateCount += 1
        fileStatus = .conflicted
        nextStatusFailure = false
    }
    func commit(workingCopy: SvnDockWorkingCopy, relativePaths: [String], message: String) async throws { throw unsupported }
    func add(relativePaths: [String], in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func unscheduleAdd(relativePaths: [String], in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func cleanupMissingAdditions(relativePaths: [String], in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func scheduleMissingDeletion(relativePaths: [String], in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func revert(relativePaths: [String], in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func resolve(relativePaths: [String], using resolution: SvnDockConflictResolution, in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func addIgnoreRules(_ rules: [SvnDockIgnoreRule], in workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    func cleanup(workingCopy: SvnDockWorkingCopy) async throws { throw unsupported }
    private var unsupported: RegressionFailure { RegressionFailure(message: "unexpected service call") }
}
