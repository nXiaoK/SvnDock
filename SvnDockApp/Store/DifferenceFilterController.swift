import AppKit
import Foundation
import Observation
import SvnDockCore

/// Own optional local-difference classification, cancellation and visibility state.
@MainActor
@Observable
final class DifferenceFilterController {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) { self.workspace = workspace }

    var differenceFilter: SvnDockDifferenceFilter = .all {
        didSet {
            guard oldValue != differenceFilter else { return }
            if differenceFilter == .all { cancelDifferenceClassification(clearResults: false) }
            updateDifferenceVisibility()
            startDifferenceClassificationIfNeeded()
        }
    }

    var isCheckingDifferences = false

    var hiddenDifferenceCount = 0

    var uncheckedDifferenceCount = 0

    var differenceSnapshotWorkingCopyID: UUID?

    var differenceKindsByID: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind] = [:]

    var hiddenDifferenceEntryIDs: Set<SvnDockStatusEntry.ID> = []

    @ObservationIgnored var differenceClassificationTask: Task<Void, Never>?

    var differenceClassificationGeneration = UUID()

    @ObservationIgnored private let comparisonCache = LocalDifferenceCache()

    func cancelDifferenceClassification(clearResults: Bool) {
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

    func updateDifferenceVisibility() {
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
        workspace.selectedEntryIDs.subtract(hiddenDifferenceEntryIDs)
        workspace.rebuildStatusPresentation(resetLimit: false, debounce: false)
    }

    func canContinueDifferenceClassification(generation: UUID, copy: SvnDockWorkingCopy) -> Bool {
        differenceClassificationGeneration == generation
            && differenceFilter != .all && workspace.hasLoadedStatus
            && differenceSnapshotWorkingCopyID == copy.id && workspace.selectedWorkingCopyID == copy.id
            && workspace.selectedWorkingCopy?.rootURL == copy.rootURL
            && !workspace.isSelectedWorkingCopyMutating && !workspace.isPresentingCommit
    }

    func startDifferenceClassificationIfNeeded() {
        guard differenceFilter != .all, workspace.hasLoadedStatus, !workspace.isSelectedWorkingCopyMutating, !workspace.isPresentingCommit,
              differenceClassificationTask == nil, let copy = workspace.selectedWorkingCopy,
              differenceSnapshotWorkingCopyID == copy.id else { return }
        let candidates = workspace.entries.filter {
            $0.workingCopyID == copy.id && $0.status == .modified && $0.nodeKind == .file
                && !$0.isSymbolicLink && $0.conflictKinds.isEmpty && $0.repositoryStatus != .conflicted
                && differenceKindsByID[$0.id] == nil
        }
        guard !candidates.isEmpty else { return }
        let generation = UUID()
        differenceClassificationGeneration = generation
        isCheckingDifferences = true
        let service = workspace.service
        let comparisonCache = comparisonCache
        let registeredCopyIDs = Set(workspace.workingCopies.map(\.id))
        let snapshotEntryIDs = Set(workspace.entries.map(\.id))
        differenceClassificationTask = Task.detached(priority: .utility) { [weak workspace = workspace] in
            await comparisonCache.retainEntries(snapshotEntryIDs, for: copy.id,
                                                registeredCopyIDs: registeredCopyIDs)
            // Read root info once per snapshot only when caching can apply.
            // File BASE revisions come from the authoritative status snapshot.
            let metadata = candidates.contains(where: {
                $0.workingCopyRevision != nil && !$0.hasPropertyChanges && $0.switchedAncestorPath == nil
            }) ? try? await service.refreshWorkingCopyMetadata(for: copy) : nil
            let identity = metadata.flatMap { LocalDifferenceCache.Identity($0, matching: copy) }
            var batch: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind] = [:]
            let clock = ContinuousClock()
            var lastPublication = clock.now
            for entry in candidates {
                guard !Task.isCancelled,
                      await workspace?.canContinueDifferenceClassification(generation: generation, copy: copy) == true else {
                    await workspace?.finishDifferenceClassification(generation: generation)
                    return
                }
                let key = LocalDifferenceCache.key(for: entry, identity: identity)
                var kind: SVNLocalDifferenceKind
                if let key, let cached = await comparisonCache.kind(for: key) {
                    kind = LocalDifferenceCache.key(for: entry, identity: identity) == key ? cached : .unknown
                } else {
                    do {
                        kind = try await service.classifyLocalDifference(relativePath: entry.relativePath, in: copy)
                    } catch {
                        guard !Task.isCancelled else { return }
                        kind = .unknown
                    }
                    guard !Task.isCancelled,
                          await workspace?.canContinueDifferenceClassification(generation: generation, copy: copy) == true else { return }
                    if let key {
                        if LocalDifferenceCache.key(for: entry, identity: identity) == key {
                            await comparisonCache.store(kind, for: key)
                        } else {
                            kind = .unknown
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                batch[entry.id] = kind
                // Bound SVN concurrency and UI updates independently. Large
                // working copies stay navigable and display partial results.
                if batch.count >= 16 || lastPublication.duration(to: clock.now) >= .milliseconds(150) {
                    await workspace?.publishDifferenceKinds(batch, generation: generation, copy: copy)
                    batch = [:]
                    lastPublication = clock.now
                }
            }
            await workspace?.publishDifferenceKinds(batch, generation: generation, copy: copy)
            await workspace?.finishDifferenceClassification(generation: generation)
        }
    }

    func publishDifferenceKinds(_ kinds: [SvnDockStatusEntry.ID: SVNLocalDifferenceKind],
                                        generation: UUID, copy: SvnDockWorkingCopy) {
        guard canContinueDifferenceClassification(generation: generation, copy: copy), !kinds.isEmpty else { return }
        var newlyHidden: Set<SvnDockStatusEntry.ID> = []
        var visibilityChanged = false
        for (id, kind) in kinds where differenceKindsByID[id] != kind {
            if differenceKindsByID[id] == .unknown { uncheckedDifferenceCount -= 1 }
            if kind == .unknown { uncheckedDifferenceCount += 1 }
            differenceKindsByID[id] = kind
            let shouldHide: Bool
            switch (differenceFilter, kind) {
            case (.hideLineEndings, .lineEndingsOnly),
                 (.hideWhitespace, .lineEndingsOnly), (.hideWhitespace, .whitespaceOnly): shouldHide = true
            default: shouldHide = false
            }
            if shouldHide {
                if hiddenDifferenceEntryIDs.insert(id).inserted {
                    newlyHidden.insert(id)
                    visibilityChanged = true
                }
            } else if hiddenDifferenceEntryIDs.remove(id) != nil {
                visibilityChanged = true
            }
        }
        hiddenDifferenceCount = hiddenDifferenceEntryIDs.count
        if !newlyHidden.isEmpty { workspace.selectedEntryIDs.subtract(newlyHidden) }
        if visibilityChanged { workspace.rebuildStatusPresentation(resetLimit: false, debounce: false) }
    }

    func finishDifferenceClassification(generation: UUID) {
        guard differenceClassificationGeneration == generation else { return }
        differenceClassificationTask = nil
        isCheckingDifferences = false
        // A short read operation can finish between the task observing its
        // busy gate and this cleanup. Resume any still-unchecked candidates.
        startDifferenceClassificationIfNeeded()
    }

    deinit {
        differenceClassificationTask?.cancel()
    }
}
