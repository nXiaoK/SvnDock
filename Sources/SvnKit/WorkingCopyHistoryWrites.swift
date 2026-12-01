import Darwin
import Foundation

extension WorkingCopyEngine {
    public func restoreHistoryFile(_ path: RelativePath, to version: RepositoryPin) async throws -> Bool {
        try await withWrite { root in
            try await self.restoreHistoryFile(path, to: version, root: root)
        }
    }

    private struct RestoreBaseline: Equatable {
        let url: URL
        let revision: Int
        let fingerprint: WorkingFileFingerprint
    }

    private func restoreHistoryFile(_ path: RelativePath, to version: RepositoryPin, root: SVNInfo) async throws -> Bool {
        let original = try await restoreBaseline(for: path, root: root)
        guard version.revision <= original.revision else { throw SvnError(kind: .outOfDate, paths: [path]) }
        guard let repository = root.repositoryRootURL, let target = try Self.pinnedTarget(version, root: repository) else {
            throw SvnError(kind: .pathNotFound, paths: [path])
        }
        let credentials = await client.session.credential(for: repository)
        let historical = try await client.repositoryInfo(at: target.url, revision: target.revision,
                                                         directory: copy.localPath, credentials: credentials)
        guard historical.kind == .file, historical.repositoryUUID == root.repositoryUUID,
              let historicalURL = historical.url else { throw SvnError(kind: .pathNotFound, paths: [path]) }

        // Recheck after the remote read and keep the versioned node and its
        // working bytes unchanged until SVN receives the single-file merge.
        let fresh = try await restoreBaseline(for: path, root: root)
        guard fresh == original else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        try checkBoundary([path])
        try Task.checkCancellation()
        _ = try await client.run(.restoreFile(path: path.value, sourceURL: original.url, sourceRevision: original.revision,
                                              targetURL: historicalURL, targetRevision: version.revision),
                                 in: copy, paths: [path], network: true, credentials: credentials)

        guard let result = try await targetStatus([path], includeUnchanged: true)[path] else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        if result.isTreeConflicted || result.status == .conflicted || result.propertyStatus == .conflicted {
            throw SvnError(kind: .conflicted, paths: [path])
        }
        guard [.normal, .modified].contains(result.status), [.normal, .none, .modified].contains(result.propertyStatus),
              result.revision == original.revision else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        return result.status == .modified || result.propertyStatus == .modified
    }

    private func restoreBaseline(for path: RelativePath, root: SVNInfo) async throws -> RestoreBaseline {
        guard path != .root,
              let info = try await validatedInfos([path], root: root)[path],
              info.kind == .file, info.schedule == "normal",
              let url = info.url, let revision = info.revision,
              let status = try await targetStatus([path], includeUnchanged: true)[path],
              !status.isSwitched, status.isFileExternal != true, !status.isCopied, !status.isTreeConflicted,
              status.status == .normal, [.none, .normal].contains(status.propertyStatus) else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        try checkBoundary([path])
        var metadata = stat()
        let file = copy.localPath.appendingPathComponent(path.value)
        guard lstat(file.path, &metadata) == 0,
              metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1 else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        return .init(url: url, revision: revision, fingerprint: WorkingFileFingerprint(metadata))
    }
}
