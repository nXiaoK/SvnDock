import Foundation
import SvnKit

public enum HistoryWriteKind: Sendable, Equatable {
    case reverse(revision: Int)
    case restore(path: ChangePath, revision: Int)

    var action: ActivityAction {
        switch self {
        case .reverse: .reverseRevision
        case .restore: .restoreHistoryFile
        }
    }

    var path: ChangePath? {
        if case .restore(let path, _) = self { path } else { nil }
    }
}

enum HistoryWriteRequest: Sendable {
    case reverse(revision: Int, paths: Set<ChangePath>)
    case restore(path: ChangePath, version: HistoryFileVersion)
}

enum HistoryWriteFailure: Error {
    case conflicts(Int), obstructed
}

public struct HistoryWriteConfirmation: Identifiable, Sendable {
    public let id = UUID()
    public let kind: HistoryWriteKind
    public let fileCount: Int
    public let directoryCount: Int
    let request: HistoryWriteRequest
}

public struct HistoryWriteNotice: Sendable {
    public let kind: HistoryWriteKind
    public let changedCount: Int
}

protocol HistoryWriting: Sendable {
    func applyHistoryWrite(_ request: HistoryWriteRequest) async throws -> Int
}

extension EngineReader: HistoryWriting {
    func applyHistoryWrite(_ request: HistoryWriteRequest) async throws -> Int {
        let engine = try await workingCopyEngine()
        switch request {
        case .reverse(let revision, let paths):
            let expected = try paths.sorted { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }
                .map { try RelativePath($0.value) }
            let result = try await engine.reverseMerge(revision: revision, expectedPaths: expected)
            let conflicts = Set(result.items.lazy.filter { $0.action == .conflicted }.map(\.path))
            if !conflicts.isEmpty { throw HistoryWriteFailure.conflicts(conflicts.count) }
            if result.items.contains(where: { $0.action == .obstructed }) { throw HistoryWriteFailure.obstructed }
            return Set(result.items.map(\.path)).count
        case .restore(let path, let version):
            let pin = RepositoryPin(path: try RelativePath(version.path.value), revision: version.revision)
            return try await engine.restoreHistoryFile(RelativePath(path.value), to: pin) ? 1 : 0
        }
    }
}

extension WorkingCopyModel {
    public var canReverseRevision: Bool {
        guard canWriteHistory, let entry = history.detail.entry, entry.revision != nil else { return false }
        return !entry.impact.paths.isEmpty
    }

    public func requestReverseRevision() {
        guard canReverseRevision, let entry = history.detail.entry, let revision = entry.revision else { return }
        let impact = entry.impact
        historyConfirmation = .init(kind: .reverse(revision: revision.number), fileCount: impact.files,
                                    directoryCount: impact.directories,
                                    request: .reverse(revision: revision.number, paths: impact.paths))
    }

    public func canRestoreHistoryFile(_ file: RevisionFileChange, before: Bool) -> Bool {
        restoreTarget(file, before: before) != nil
    }

    public func requestHistoryRestore(_ file: RevisionFileChange, before: Bool) {
        guard let (path, version) = restoreTarget(file, before: before) else { return }
        historyConfirmation = .init(kind: .restore(path: path, revision: version.revision), fileCount: 1, directoryCount: 0,
                                    request: .restore(path: path, version: version))
    }

    public func cancelHistoryConfirmation() { historyConfirmation = nil }
    public func dismissHistoryWriteNotice() { historyWriteNotice = nil }

    @discardableResult
    public func confirmHistoryWrite(_ confirmation: HistoryWriteConfirmation) -> Task<Void, Never>? {
        guard isManaged, operation == nil, let writer = historyWriter, historyConfirmation?.id == confirmation.id else { return nil }
        historyConfirmation = nil
        historyWriteNotice = nil
        return runLocal(confirmation.kind.action, path: confirmation.kind.path, retryAuthentication: true) { [weak self] in
            let count = try await writer.applyHistoryWrite(confirmation.request)
            self?.historyWriteNotice = .init(kind: confirmation.kind, changedCount: count)
        }
    }

    private var canWriteHistory: Bool {
        isManaged && mode == .history && historyWriter != nil && operation == nil
            && historyConfirmation == nil && localConfirmation == nil
    }

    private func restoreTarget(_ file: RevisionFileChange, before: Bool) -> (ChangePath, HistoryFileVersion)? {
        guard canWriteHistory, let entry = history.detail.entry, entry.revision != nil,
              entry.changes.contains(file), !file.isDirectory,
              let version = before ? file.before : file.after else { return nil }
        let scopedPath: ChangePath? = if let scope = history.scope, scope.pin == nil, entry.primaryPath == file.id {
            scope.path
        } else { nil }
        guard let path = scopedPath ?? file.localPath, path.value != "." else { return nil }
        return (path, version)
    }
}
