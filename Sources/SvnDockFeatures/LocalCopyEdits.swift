import Foundation
import SvnKit

public enum LocalCopyAction: String, Sendable, CaseIterable {
    case add, revert, markDeleted, restoreMissing, clearMissingAddition
    case ignoreItem, ignoreExtension, ignoreDirectory, restoreLineEndings, cleanup

    var requiresConfirmation: Bool {
        switch self {
        case .revert, .markDeleted, .restoreMissing, .clearMissingAddition, .restoreLineEndings: true
        default: false
        }
    }

    var activity: ActivityAction {
        switch self {
        case .add: .add
        case .revert: .revert
        case .markDeleted: .markDeleted
        case .restoreMissing: .restoreMissing
        case .clearMissingAddition: .clearMissingAddition
        case .ignoreItem, .ignoreExtension, .ignoreDirectory: .ignore
        case .restoreLineEndings: .restoreLineEndings
        case .cleanup: .cleanup
        }
    }
}

public struct LocalCopyConfirmation: Identifiable {
    public let id = UUID()
    public let action: LocalCopyAction
    public let itemCount: Int
    public let includesAdditions: Bool
    fileprivate let request: LocalEditRequest
}

enum LocalEditRequest: Sendable {
    case add([RelativePath]), markDeleted([RelativePath]), revert(RevertPlan)
    case restoreLineEndings([RelativePath]), ignore([IgnoreRule]), cleanup
}

protocol LocalCopyEditing: Sendable {
    func apply(_ request: LocalEditRequest) async throws
    func revertHunk(_ edit: WorkingFileEdit) async throws -> UndoToken
    func undo(_ token: UndoToken) async throws
}

protocol UpgradingWorkingCopy: Sendable {
    func upgrade() async throws
}

extension EngineReader: LocalCopyEditing, UpgradingWorkingCopy {
    func apply(_ request: LocalEditRequest) async throws {
        let engine = try await workingCopyEngine()
        switch request {
        case .add(let paths): try await engine.add(paths)
        case .markDeleted(let paths): try await engine.scheduleDelete(paths)
        case .revert(let plan): try await engine.revert(plan)
        case .restoreLineEndings(let paths): try await engine.revertLineEndings(paths)
        case .ignore(let rules): try await engine.ignore(rules)
        case .cleanup: try await engine.cleanup()
        }
    }

    func revertHunk(_ edit: WorkingFileEdit) async throws -> UndoToken {
        try await workingCopyEngine().revertHunk(edit)
    }

    func undo(_ token: UndoToken) async throws { try await workingCopyEngine().undo(token) }

    func upgrade() async throws { try await workingCopyEngine().upgrade() }
}

extension WorkingCopyModel {
    public var canCleanup: Bool { isManaged && localEditor != nil && operation == nil }

    public func localTargets(_ action: LocalCopyAction, at paths: Set<ChangePath>) -> Set<ChangePath> {
        guard isManaged, localEditor != nil, operation == nil else { return [] }
        return Set(paths.filter { path in
            guard let target = changes.localTarget(at: path) else { return false }
            switch action {
            case .add:
                return target.row.status == .unversioned
            case .ignoreItem:
                return target.canIgnore
            case .ignoreExtension:
                return target.canIgnore && !target.row.isDirectory && path.hasFileExtension
            case .ignoreDirectory:
                return target.canIgnore && target.row.isDirectory
            case .revert:
                return [.modified, .deleted, .added, .replaced].contains(target.row.status)
            case .markDeleted, .restoreMissing:
                return target.row.status == .missing && target.hasBase && !target.isCopied
            case .clearMissingAddition:
                return target.row.status == .missing && !target.hasBase
            case .restoreLineEndings:
                return changes.commitCandidates?.noise.contains(path) == true
            case .cleanup: return false
            }
        })
    }

    @discardableResult
    public func performLocal(_ action: LocalCopyAction, at paths: Set<ChangePath> = [], confirm: Bool = false) -> Task<Void, Never>? {
        guard isManaged, let localEditor, operation == nil, localConfirmation == nil else { return nil }
        if action == .cleanup { return runLocal(.cleanup) { try await localEditor.apply(.cleanup) } }
        let selected = localTargets(action, at: paths)
        let targets = selected.sorted { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }
        guard !targets.isEmpty, let relative = try? targets.map({ try RelativePath($0.value) }) else { return nil }
        let request: LocalEditRequest
        switch action {
        case .add: request = .add(relative)
        case .markDeleted: request = .markDeleted(relative)
        case .revert, .restoreMissing, .clearMissingAddition:
            let expected = zip(targets, relative).compactMap { path, key in
                changes.localTarget(at: path).map { (key, $0.localStatus) }
            }
            request = .revert(.init(paths: relative, expected: Dictionary(uniqueKeysWithValues: expected)))
        case .restoreLineEndings: request = .restoreLineEndings(relative)
        case .ignoreItem, .ignoreDirectory, .ignoreExtension:
            let scope: IgnoreRule.Scope = action == .ignoreExtension ? .fileExtension : .item
            request = .ignore(zip(targets, relative).map { path, key in
                .init(path: key, scope: scope, cancelsAddition: changes.localTarget(at: path)?.localStatus == .added)
            })
        case .cleanup: return nil
        }
        let ignoresPendingAdditions: Bool
        if case .ignore(let rules) = request {
            ignoresPendingAdditions = rules.contains(where: \.cancelsAddition)
        } else {
            ignoresPendingAdditions = false
        }
        if action.requiresConfirmation || confirm || ignoresPendingAdditions {
            let includesAdditions = selected.contains { changes.localTarget(at: $0)?.localStatus == .added }
            localConfirmation = .init(action: action, itemCount: changes.affectedLocalCount(selected),
                                      includesAdditions: includesAdditions, request: request)
            return nil
        }
        return runLocal(action.activity) { try await localEditor.apply(request) }
    }

    public func cancelLocalConfirmation() { localConfirmation = nil }

    @discardableResult
    public func confirmLocal(_ confirmation: LocalCopyConfirmation) -> Task<Void, Never>? {
        guard isManaged, let localEditor, localConfirmation?.id == confirmation.id, operation == nil else { return nil }
        localConfirmation = nil
        return runLocal(confirmation.action.activity) { try await localEditor.apply(confirmation.request) }
    }

    public var canRevertHunk: Bool {
        guard isManaged, localEditor != nil, operation == nil, changes.compare.canPrepareHunk, let path = changes.compare.row?.path else {
            return false
        }
        return changes.commitCandidates?.noise.contains(path) != true
    }

    @discardableResult
    public func revertHunk(_ index: Int, from displayID: UUID) -> Task<Void, Never>? {
        guard canRevertHunk, let localEditor, let prepare = changes.compare.prepareHunk(index, from: displayID) else { return nil }
        return runLocal(.revertHunk, path: changes.compare.row?.path) { [weak self] in
            let edit = try await prepare()
            let token = try await localEditor.revertHunk(edit)
            self?.hunkUndo = token
        }
    }

    public func canUndoHunk(for path: ChangePath) -> Bool {
        operation == nil && hunkUndo?.path.value.utf8.elementsEqual(path.value.utf8) == true
    }

    public var hunkUndoID: UUID? { hunkUndo?.id }

    @discardableResult
    public func undoHunk() -> Task<Void, Never>? {
        guard let localEditor, let token = hunkUndo, operation == nil else { return nil }
        hunkUndo = nil
        return runLocal(.undoHunk, path: ChangePath(token.path.value)) { try await localEditor.undo(token) }
    }

    @discardableResult
    func restoreSnapshot(before id: UUID) -> Task<Void, Never>? {
        guard operation == nil else { return nil }
        hunkUndo = nil
        return runLocal(.restoreSnapshot) {
            try await self.activity.restore(id)
            self.forgetUpdateResult()
        }
    }

    @discardableResult
    func runLocal(_ action: ActivityAction, path: ChangePath? = nil, retryAuthentication: Bool = false,
                  recoveryRepository: URL? = nil,
                  perform: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        startWrite(action) {
            guard let progress = self.operation else { return }
            await self.activity.recordWrite(progress, stop: self.stopWrite) {
                do {
                    try await perform()
                    self.operationFinished(action, path: path, result: .success(()))
                    self.write.setStage(.refreshingAfterWrite, activity: self.activity)
                    await self.changes.refresh().value
                    await self.waitForSavedState()
                    return (.succeeded, nil)
                } catch {
                    await self.changes.refresh().value
                    if let issue = self.operationFinished(action, path: path, recoveryRepository: recoveryRepository,
                                                          result: .failure(error)) {
                        let needsCleanup = issue.reason == .workingCopyLocked && action != .cleanup
                        let needsLogin = retryAuthentication && (issue.reason == .authentication || issue.reason == .forbidden)
                        let canRetryDestination = recoveryRepository != nil
                            && [.retry, .settings, .upgradeWorkingCopy].contains(issue.recovery)
                        if needsCleanup || needsLogin || canRetryDestination { self.failedLocalEdit = (issue.id, perform) }
                    }
                    let cancelled = error is CancellationError || (error as? SvnError)?.kind == .cancelled
                    return (cancelled ? .cancelled : .failed, nil)
                }
            }
        }
    }

    var canUpgrade: Bool { isManaged && upgrader != nil && operation == nil }

    func upgradeAndRetry(_ issue: CopyIssue) -> Task<Void, Never>? {
        guard canUpgrade, let upgrader, let upgrade = runLocal(.upgrade, perform: upgrader.upgrade) else { return nil }
        return Task {
            await upgrade.value
            guard !self.issues.contains(where: { $0.action == .upgrade }) else { return }
            await self.resumeIssue(issue)?.value
        }
    }
}

private extension CompareTarget {
    var canIgnore: Bool { row.status == .unversioned || (row.status == .added && !isCopied) }
}

private extension ChangePath {
    var hasFileExtension: Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return dot != name.startIndex && name.index(after: dot) != name.endIndex
    }
}
