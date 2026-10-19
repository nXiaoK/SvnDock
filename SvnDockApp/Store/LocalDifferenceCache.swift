import Darwin
import Foundation
import SvnDockCore

/// Cache only comparisons whose disk identity and authoritative SVN identity
/// are both known. Unknown results and property or switched states stay visible.
actor LocalDifferenceCache {
    struct Identity: Hashable, Sendable {
        let workingCopyID: UUID
        let rootPath: String
        let repositoryURL: URL
        let repositoryUUID: String
        let rootRevision: Int

        init?(_ metadata: SvnDockWorkingCopy, matching copy: SvnDockWorkingCopy) {
            guard metadata.id == copy.id, metadata.rootURL == copy.rootURL,
                  let repositoryURL = metadata.repositoryURL,
                  let repositoryUUID = metadata.repositoryUUID, !repositoryUUID.isEmpty,
                  let rootRevision = metadata.revision, rootRevision >= 0 else { return nil }
            self.workingCopyID = copy.id
            self.rootPath = copy.rootURL.standardizedFileURL.path
            self.repositoryURL = repositoryURL
            self.repositoryUUID = repositoryUUID
            self.rootRevision = rootRevision
        }
    }

    struct Fingerprint: Hashable, Sendable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modificationSeconds: Int
        let modificationNanoseconds: Int
        let changeSeconds: Int
        let changeNanoseconds: Int
    }

    struct Key: Hashable, Sendable {
        let identity: Identity
        let entryID: SvnDockStatusEntry.ID
        let baseRevision: Int
        let fingerprint: Fingerprint
    }

    private struct Cached: Sendable {
        let key: Key
        let kind: SVNLocalDifferenceKind
    }

    private var results: [SvnDockStatusEntry.ID: Cached] = [:]

    func kind(for key: Key) -> SVNLocalDifferenceKind? {
        guard let cached = results[key.entryID], cached.key == key else {
            results[key.entryID] = nil
            return nil
        }
        return cached.kind
    }

    func store(_ kind: SVNLocalDifferenceKind, for key: Key) {
        guard kind != .unknown else { return }
        results[key.entryID] = Cached(key: key, kind: kind)
    }

    func retainEntries(_ entryIDs: Set<SvnDockStatusEntry.ID>, for copyID: UUID,
                       registeredCopyIDs: Set<UUID>) {
        results = results.filter { id, cached in
            registeredCopyIDs.contains(cached.key.identity.workingCopyID)
                && (cached.key.identity.workingCopyID != copyID || entryIDs.contains(id))
        }
    }

    nonisolated static func key(for entry: SvnDockStatusEntry, identity: Identity?) -> Key? {
        guard let identity, entry.workingCopyID == identity.workingCopyID,
              entry.status == .modified, entry.nodeKind == .file,
              !entry.isSymbolicLink, !entry.hasPropertyChanges,
              entry.switchedAncestorPath == nil, entry.conflictKinds.isEmpty,
              entry.repositoryStatus != .conflicted,
              let baseRevision = entry.workingCopyRevision, baseRevision >= 0,
              !entry.relativePath.hasPrefix("/"), !entry.relativePath.isEmpty else { return nil }
        let components = entry.relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0 != ".svn" }) else { return nil }
        let root = URL(fileURLWithPath: identity.rootPath).standardizedFileURL
        let file = root.appendingPathComponent(entry.relativePath).standardizedFileURL
        guard file.pathComponents.starts(with: root.pathComponents), file != root,
              file.resolvingSymlinksInPath().path == file.path else { return nil }
        var attributes = stat()
        guard lstat(file.path, &attributes) == 0,
              attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_size >= 0, attributes.st_size <= 2 * 1_024 * 1_024 else { return nil }
        let fingerprint = Fingerprint(device: attributes.st_dev, inode: attributes.st_ino,
            size: attributes.st_size, modificationSeconds: attributes.st_mtimespec.tv_sec,
            modificationNanoseconds: attributes.st_mtimespec.tv_nsec,
            changeSeconds: attributes.st_ctimespec.tv_sec, changeNanoseconds: attributes.st_ctimespec.tv_nsec)
        return Key(identity: identity, entryID: entry.id, baseRevision: baseRevision, fingerprint: fingerprint)
    }
}
