import Foundation
import SvnKit

struct RevisionComparisonRequest: Sendable {
    let repository: URL
    let change: RevisionFileChange
    let descendantCount: Int
    let useWorkingCopy: Bool
}

protocol RevisionHistoryReading: Sendable {
    func readRevision(_ number: Int, scope: HistoryScope?) async throws -> RevisionEntry
    func compareRevisionFile(_ request: RevisionComparisonRequest, limit: Int?) async throws -> CapturedComparison
    func readRevisionPatch(_ number: Int) async throws -> String
}

extension EngineReader: RevisionHistoryReading {
    func readRevision(_ number: Int, scope: HistoryScope?) async throws -> RevisionEntry {
        let engine = try await workingCopyEngine()
        async let reading = engine.revision(number)
        let primary: ChangePath?
        if let scope {
            let path = scope.pin == nil ? try RelativePath(scope.path.value) : .root
            let historical = try await engine.historicalPath(of: path, pinnedTo: scope.repositoryPin(), at: number)
            primary = historical.map { ChangePath($0.value) }
        } else {
            primary = nil
        }
        let detail = try await reading
        let changes = try detail.changes.map { try RevisionFileChange($0, at: number, checkoutPath: detail.checkoutPath) }
        return .init(revision: RevisionRow(detail.entry), message: detail.entry.message, changes: changes,
                     primaryPath: primary, repository: detail.repositoryRootURL)
    }

    func readRevisionPatch(_ number: Int) async throws -> String {
        let bytes = try await workingCopyEngine().revisionPatch(number)
        return String(decoding: bytes, as: UTF8.self)
    }

    func compareRevisionFile(_ request: RevisionComparisonRequest, limit: Int?) async throws -> CapturedComparison {
        let engine = try await workingCopyEngine()
        let change = request.change
        let before = try target(request.useWorkingCopy ? change.after : change.before, repository: request.repository)
        let after = try target(request.useWorkingCopy ? nil : change.after, repository: request.repository)
        if change.isDirectory || (change.propertiesOnly && !request.useWorkingCopy) {
            async let old = readProperties(before, engine: engine)
            async let new = readProperties(after, engine: engine)
            let properties = try await ComparedProperty.pairing(old, new).filter { $0.base != $0.working }
            if change.isDirectory {
                return .directory(.init(changedItems: request.descendantCount, properties: properties))
            }
            return .properties(properties)
        }

        async let left = readVersion(before, engine: engine, limit: limit)
        async let right = readVersion(after, engine: engine, limit: limit)
        let (old, new) = try await (left, right)
        if request.useWorkingCopy, let path = change.localPath {
            let working: ComparedFile?
            do {
                working = try CompareFileOnDisk(root: root, path: path).read(limit: limit)
            } catch CompareReadError.fileUnavailable {
                working = nil
            }
            if old == nil && working == nil { return .unavailable }
            return .files(before: old.map(file), after: working, binary: old?.isBinary == true)
        }
        return .files(before: old.map(file), after: new.map(file), binary: old?.isBinary == true || new?.isBinary == true)
    }

    private func readVersion(_ target: RepositoryTarget?, engine: WorkingCopyEngine, limit: Int?) async throws -> RepositoryFile? {
        guard let target else { return nil }
        return try await engine.historyFile(target, limit: limit)
    }

    private func readProperties(_ target: RepositoryTarget?, engine: WorkingCopyEngine) async throws -> [SVNProperty] {
        guard let target else { return [] }
        return try await engine.historyProperties(target)
    }

    private func target(_ version: HistoryFileVersion?, repository: URL) throws -> RepositoryTarget? {
        try version.map {
            try RepositoryTarget(repositoryRoot: repository, path: RelativePath($0.path.value), revision: .number($0.revision))
        }
    }

    private func file(_ version: RepositoryFile) -> ComparedFile {
        .init(bytes: version.data, byteCount: version.byteCount, modifiedAt: version.modifiedAt)
    }
}
