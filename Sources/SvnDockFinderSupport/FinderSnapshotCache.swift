import Darwin
import Foundation
import os
import SvnDockShared

actor FinderSnapshotCache {
    private struct State {
        let revision: FileRevision
        let root: SharedPathKey
        let index: IndexedBadgeSnapshot?
    }

    private let location: SharedLocation
    private let log: Logger
    private var registryRevision: FileRevision?
    private var registrations: [RegisteredWorkingCopy] = []
    private var snapshots: [UUID: State] = [:]

    init(location: SharedLocation, identity: SvnDockIdentity) {
        self.location = location
        log = Logger(subsystem: identity.finderIdentifier, category: "snapshots")
    }

    func reload() -> FinderIndex {
        let registryRevision = FileRevision(location.registryFile)
        if registryRevision != self.registryRevision {
            self.registryRevision = registryRevision
            do { registrations = try WorkingCopyRegistry.readPublished(at: location) }
            catch {
                registrations = []
                log.error("Could not read the Finder registry")
            }
        }

        var updated: [UUID: State] = [:]
        let indexed = registrations.map { registration -> (RegisteredWorkingCopy, IndexedBadgeSnapshot?) in
            let id = registration.id
            guard let revision = FileRevision(location.badgeFile(for: id)) else { return (registration, nil) }
            let root = SharedPathKey(URL(fileURLWithPath: registration.path, isDirectory: true).standardizedFileURL.path)
            if let previous = snapshots[id], previous.revision == revision, previous.root == root {
                updated[id] = previous
                return (registration, previous.index)
            }
            let index: IndexedBadgeSnapshot?
            if let snapshot = location.readBadgeSnapshot(for: id), SharedPathKey(snapshot.root) == root {
                index = IndexedBadgeSnapshot(snapshot)
            } else {
                index = nil
                log.error("Ignored an invalid Finder badge snapshot")
            }
            updated[id] = .init(revision: revision, root: root, index: index)
            return (registration, index)
        }
        snapshots = updated
        return FinderIndex(indexed: indexed)
    }
}

private struct FileRevision: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}
