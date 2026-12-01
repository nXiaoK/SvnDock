import Darwin
import Foundation
import os

public struct LegacySharedCleanup: Sendable {
    public struct Report: Sendable {
        public enum State: Sendable { case previewIdentity, registryNotImported, parentUnavailable, completed }

        public let state: State
        public fileprivate(set) var removed: [String] = []
        public fileprivate(set) var skipped: [String] = []
        public fileprivate(set) var failed: [String] = []
    }

    private enum Removal { case absent, removed, skipped, failed }

    private static let allowlist: [(name: String, kind: mode_t)] = [
        ("badge-snapshot.json", S_IFREG), ("badge-snapshot.lock", S_IFREG), ("badge-snapshots", S_IFDIR),
        ("command-queue", S_IFDIR), ("command-app-inbox", S_IFDIR), ("command-processing", S_IFDIR),
        ("command-receipts", S_IFDIR), ("command-uncertain", S_IFDIR), ("command-dead-letter", S_IFDIR),
        ("command-failures", S_IFDIR), ("command-state.lock", S_IFREG), ("consumer-locks", S_IFDIR),
        ("operation-locks", S_IFDIR), ("finder-badge-requests", S_IFDIR), ("badge-refresh-dirty", S_IFDIR),
        ("app-working-copy-metadata-v1.json", S_IFREG), ("CommitDrafts", S_IFDIR), ("registered-roots.json", S_IFREG)
    ]

    private let parent: URL
    private let owner: uid_t

    public init(location: SharedLocation) { self.init(location: location, owner: geteuid()) }

    init(location: SharedLocation, owner: uid_t) {
        parent = location.directory.deletingLastPathComponent()
        self.owner = owner
    }

    /// The caller establishes that the legacy registry was successfully imported.
    public func removeIfMigrated(identity: SvnDockIdentity, registryImported: Bool) -> Report {
        guard identity.phase == .production, !identity.appIdentifier.lowercased().hasSuffix(".preview"),
              !identity.urlScheme.lowercased().hasSuffix("-preview") else { return Report(state: .previewIdentity) }
        guard registryImported else { return Report(state: .registryNotImported) }
        let log = Logger(subsystem: identity.appIdentifier, category: "legacy-cleanup")
        let root = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else {
            log.error("Could not open the legacy storage directory")
            return Report(state: .parentUnavailable)
        }
        defer { close(root) }
        var metadata = stat()
        guard fstat(root, &metadata) == 0, metadata.st_uid == owner else {
            log.error("Could not verify the legacy storage directory owner")
            return Report(state: .parentUnavailable)
        }

        var report = Report(state: .completed)
        for item in Self.allowlist {
            switch remove(item.name, in: root, expected: item.kind, device: metadata.st_dev) {
            case .absent: break
            case .removed: report.removed.append(item.name)
            case .skipped: report.skipped.append(item.name)
            case .failed: report.failed.append(item.name)
            }
        }
        log.info("Legacy cleanup removed \(report.removed.count), skipped \(report.skipped.count), failed \(report.failed.count)")
        return report
    }

    private func remove(_ name: String, in parent: Int32, expected: mode_t?, device: dev_t) -> Removal {
        var metadata = stat()
        guard fstatat(parent, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .absent : .failed
        }
        let kind = metadata.st_mode & S_IFMT
        guard metadata.st_uid == owner, metadata.st_dev == device,
              expected.map({ kind == $0 }) ?? [S_IFREG, S_IFDIR, S_IFLNK].contains(kind) else { return .skipped }
        if kind == S_IFDIR, !clearDirectory(name, in: parent, expected: metadata) { return .failed }

        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .absent : .failed
        }
        guard Self.sameEntry(current, metadata) else { return .skipped }
        return unlinkat(parent, name, kind == S_IFDIR ? AT_REMOVEDIR : 0) == 0 ? .removed : .failed
    }

    private func clearDirectory(_ name: String, in parent: Int32, expected: stat) -> Bool {
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        var current = stat()
        guard fstat(descriptor, &current) == 0, Self.sameEntry(current, expected), let stream = fdopendir(descriptor) else {
            close(descriptor)
            return false
        }
        defer { closedir(stream) }
        var children: [String] = []
        var complete = true
        while true {
            errno = 0
            guard let child = readdir(stream) else {
                complete = complete && errno == 0
                break
            }
            let length = Int(child.pointee.d_namlen)
            let name = withUnsafeBytes(of: &child.pointee.d_name) { bytes in
                String(bytes: bytes.prefix(length), encoding: .utf8)
            }
            guard let name else {
                complete = false
                continue
            }
            if name != ".", name != ".." { children.append(name) }
        }
        for name in children {
            switch remove(name, in: descriptor, expected: nil, device: current.st_dev) {
            case .absent, .removed: break
            case .skipped, .failed: complete = false
            }
        }
        return complete
    }

    private static func sameEntry(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_ino == rhs.st_ino && lhs.st_dev == rhs.st_dev && lhs.st_uid == rhs.st_uid
            && lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT
    }
}
