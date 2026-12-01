import CompareKit
import Foundation
import SvnKit

protocol ConflictWriting: Sendable {
    func resolveConflict(_ resolution: ConflictResolution) async throws
}

extension EngineReader: ConflictWriting {
    func resolveConflict(_ resolution: ConflictResolution) async throws {
        try await workingCopyEngine().resolve(resolution)
    }
}

public struct MergeOutputFormat: Sendable {
    public let encoding: TextDocument.Encoding
    public let lineEnding: TextDocument.LineEnding?
    public let usesRepositoryLineEnding: Bool
}

public enum MergeSaveProblem: Sendable {
    case conflictMarkers, cannotEncode, changedOnDisk
    case command(CopyIssue?)
    case writtenNeedsMark(CopyIssue?)
}

enum MergeSaveError: Error {
    case conflictMarkers, cannotEncode
}

extension WorkingCopyModel {
    public var canSaveConflict: Bool {
        isManaged && conflictWriter != nil && operation == nil && merge.canSave
    }

    @discardableResult
    public func saveConflict() -> Task<Void, Never>? {
        guard canSaveConflict else { return nil }
        if merge.treeChoice == .takeIncomingDeletion {
            merge.requestTreeDeletion()
            return nil
        }
        return beginConflictSave()
    }

    @discardableResult
    public func confirmTreeConflictDeletion() -> Task<Void, Never>? {
        guard merge.confirmation == .removeTreeFile else { return nil }
        merge.cancelConfirmation()
        return beginConflictSave()
    }

    private func beginConflictSave() -> Task<Void, Never>? {
        guard canSaveConflict, let conflictWriter, let path = merge.path else { return nil }
        merge.startSaving()
        return startWrite(.resolveConflict) { await self.performConflictWrite(path, writer: conflictWriter) }
    }

    private func performConflictWrite(_ path: ChangePath, writer: any ConflictWriting) async {
        guard let progress = operation else { return }
        var resolved = false
        await activity.recordWrite(progress, stop: stopWrite) {
            do {
                let request = try await merge.makeResolution()
                if merge.stageConflictChoice(request.choice) { return (.succeeded, nil) }
                try await writer.resolveConflict(request)
                write.setStage(.refreshingAfterWrite, activity: activity)
                await changes.refresh().value
                await waitForSavedState()
                clearResolvedConflictIssues(path)
                resolved = true
                return (.succeeded, nil)
            } catch {
                merge.didFailToSave(error, path: path)
                return (.failed, nil)
            }
        }
        merge.stopSaving()
        if resolved {
            let next = merge.nextConflict(stillConflicted: Set(changes.conflictPaths).subtracting([path]))
            if let next {
                showConflict(next)
                merge.open(next)
            } else {
                merge.close()
            }
        }
    }

    public func resolveConflictsInOrder() {
        guard isManaged, !merge.isPresented, merge.reader != nil, let first = changes.conflictPaths.first else { return }
        showConflict(first)
        merge.beginBatch(changes.conflictPaths)
    }

    private func clearResolvedConflictIssues(_ path: ChangePath) {
        for issue in issues where issue.recovery == .resolveConflicts
            && (issue.path == path || changes.conflictPaths.isEmpty) {
            dismissIssue(issue)
        }
    }
}
