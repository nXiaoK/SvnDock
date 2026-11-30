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
    func readRevisionRange(_ range: RevisionRange, scope: HistoryScope?) async throws -> RevisionEntry
    func compareRevisionFile(_ request: RevisionComparisonRequest, limit: Int?) async throws -> CapturedComparison
    func readRevisionPatch(_ number: Int) async throws -> String
}

extension EngineReader: RevisionHistoryReading {
    func readRevision(_ number: Int, scope: HistoryScope?) async throws -> RevisionEntry {
        let engine = try await workingCopyEngine()
        async let reading = engine.revision(number)
        let primary = try await path(in: scope, at: number, using: engine)
        let detail = try await reading
        let changes = try detail.changes.map {
            try RevisionFileChange($0, older: number - 1, newer: number, checkoutPath: detail.checkoutPath)
        }
        return .init(subject: .revision(RevisionRow(detail.entry)), message: detail.entry.message, changes: changes,
                     primaryPath: primary, repository: detail.repositoryRootURL)
    }

    func readRevisionRange(_ range: RevisionRange, scope: HistoryScope?) async throws -> RevisionEntry {
        let engine = try await workingCopyEngine()
        async let reading = engine.revisionRange(older: range.older, newer: range.newer)
        let primary = try await path(in: scope, at: range.newer, using: engine)
        let detail = try await reading
        let changes = try detail.changes.map {
            try RevisionFileChange($0, older: range.older, newer: range.newer, checkoutPath: detail.checkoutPath)
        }
        return .init(subject: .range(range), message: "", changes: changes, primaryPath: primary,
                     repository: detail.repositoryRootURL)
    }

    private func path(in scope: HistoryScope?, at revision: Int, using engine: WorkingCopyEngine) async throws -> ChangePath? {
        guard let scope else { return nil }
        let path = scope.pin == nil ? try RelativePath(scope.path.value) : .root
        return try await engine.historicalPath(of: path, pinnedTo: scope.repositoryPin(), at: revision).map { ChangePath($0.value) }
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
