import Darwin
import Foundation
import os

public struct LegacySharedArchive: Sendable {
    public struct Report: Sendable {
        public let directory: URL
        public fileprivate(set) var moved: [String] = []
        public fileprivate(set) var skipped: [String] = []
        public fileprivate(set) var failed: [String] = []
    }

    enum Failure: Error, Equatable { case invalidProgress, registryChanged }

    private enum Entry { case absent, eligible(stat), skipped, failed }

    private struct Progress: Codable {
        let archiveName: String?
        var completed: Bool
    }

    private static let backup = "Legacy-0.5-backup"
    private static let journal = "legacy-0.5-archive.json"
    private static let registry = "registered-roots.json"
    private static let allowlist: [(name: String, kind: mode_t)] = [
        ("badge-snapshot.json", S_IFREG), ("badge-snapshot.lock", S_IFREG), ("badge-snapshots", S_IFDIR),
        ("command-queue", S_IFDIR), ("command-app-inbox", S_IFDIR), ("command-processing", S_IFDIR),
        ("command-receipts", S_IFDIR), ("command-uncertain", S_IFDIR), ("command-dead-letter", S_IFDIR),
        ("command-failures", S_IFDIR), ("command-state.lock", S_IFREG), ("consumer-locks", S_IFDIR),
        ("operation-locks", S_IFDIR), ("finder-badge-requests", S_IFDIR), ("badge-refresh-dirty", S_IFDIR),
        ("app-working-copy-metadata-v1.json", S_IFREG), ("CommitDrafts", S_IFDIR), (registry, S_IFREG)
    ]

    private let parent: URL
    private let owner: uid_t

    init(location: SharedLocation, owner: uid_t = geteuid()) {
        parent = location.directory.deletingLastPathComponent()
        self.owner = owner
    }

    static func isEnabled(for identity: SvnDockIdentity) -> Bool {
        identity.phase == .production && !identity.appIdentifier.lowercased().hasSuffix(".preview")
            && !identity.urlScheme.lowercased().hasSuffix("-preview")
    }

    func run<Registry>(identity: SvnDockIdentity, mergeRegistry: (Int32, dev_t, Data?) throws -> Registry)
        throws -> (Registry, Report?) {
        let log = Logger(subsystem: identity.appIdentifier, category: "legacy-archive")
        do {
            let root = try openRoot()
            defer { close(root) }
            var info = stat()
            guard fstat(root, &info) == 0 else { throw SharedFiles.posixFailure() }
            guard info.st_uid == owner else { throw POSIXError(.EPERM) }
            // The directory lock covers both publishing the merged registry and moving the old entries.
            guard flock(root, LOCK_EX | LOCK_NB) == 0 else { throw SharedFiles.posixFailure() }
            let device = info.st_dev
            guard let state = try SharedFiles.openOwnedDirectory("State", in: root, owner: owner, device: device, create: true) else {
                throw POSIXError(.ENOENT)
            }
            defer { close(state) }
            let progress = try readProgress(in: state)
            if progress?.completed == true { return (try mergeRegistry(root, device, nil), nil) }

            let legacyRegistry = inspect(Self.registry, in: root, kind: S_IFREG, device: device)
            var data: Data?
            switch legacyRegistry {
            case .eligible:
                guard let bytes = try SharedFiles.read(Self.registry, in: root, ownedBy: owner) else {
                    throw Failure.registryChanged
                }
                data = bytes
            case .failed:
                throw SharedFiles.posixFailure()
            case .absent, .skipped:
                break
            }
            let merged = try mergeRegistry(root, device, data)
            let report = try archive(in: root, state: state, device: device, progress: progress, legacyRegistry: legacyRegistry)
            if let report {
                log.info("Legacy backup \(report.directory.lastPathComponent, privacy: .public): moved \(report.moved.count), skipped \(report.skipped.count), failed \(report.failed.count)")
            } else {
                log.info("No legacy data to archive")
            }
            return (merged, report)
        } catch {
            log.error("Legacy takeover paused: \(String(describing: error), privacy: .private)")
            throw error
        }
    }

    private func openRoot() throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(parent.path, flags)
        if fd < 0, errno == ENOENT {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            fd = open(parent.path, flags)
        }
        guard fd >= 0 else { throw SharedFiles.posixFailure() }
        return fd
    }

    private func readProgress(in state: Int32) throws -> Progress? {
        guard let data = try SharedFiles.read(Self.journal, in: state, ownedBy: owner) else { return nil }
        let progress = try JSONDecoder().decode(Progress.self, from: data)
        if let name = progress.archiveName, name != Self.backup {
            let prefix = Self.backup + "-"
            guard name.hasPrefix(prefix), let suffix = Int(name.dropFirst(prefix.count)), suffix >= 2,
                  name == prefix + String(suffix) else { throw Failure.invalidProgress }
        }
        guard progress.archiveName != nil || progress.completed else { throw Failure.invalidProgress }
        return progress
    }

    private func archive(in root: Int32, state: Int32, device: dev_t, progress: Progress?, legacyRegistry: Entry)
        throws -> Report? {
        let entries = Self.allowlist.map { item in
            let entry = item.name == Self.registry ? legacyRegistry : inspect(item.name, in: root, kind: item.kind, device: device)
            return (name: item.name, kind: item.kind, entry: entry)
        }
        let hasLegacyEntries = entries.contains { item in
            if case .absent = item.entry { return false }
            return true
        }
        if progress == nil, !hasLegacyEntries {
            try writeProgress(.init(archiveName: nil, completed: true), in: state)
            return nil
        }
        let name = try progress?.archiveName ?? createBackup(in: root, state: state)
        guard let backup = try SharedFiles.openOwnedDirectory(name, in: root, owner: owner, device: device) else {
            throw POSIXError(.ENOENT)
        }
        defer { close(backup) }
        var report = Report(directory: parent.appendingPathComponent(name, isDirectory: true))
        for (item, kind, entry) in entries {
            switch entry {
            case .absent:
                if progress != nil, case .eligible = inspect(item, in: backup, kind: kind, device: device) {
                    report.moved.append(item)
                }
            case .skipped:
                report.skipped.append(item)
            case .failed:
                report.failed.append(item)
            case .eligible(let expected):
                guard case .eligible(let current) = inspect(item, in: root, kind: kind, device: device),
                      Self.isSameEntry(current, expected) else {
                    if item == Self.registry { throw Failure.registryChanged }
                    report.skipped.append(item)
                    continue
                }
                if renameatx_np(root, item, backup, item, UInt32(RENAME_EXCL)) == 0 {
                    report.moved.append(item)
                } else {
                    report.failed.append(item)
                }
            }
        }
        try writeProgress(.init(archiveName: name, completed: true), in: state)
        return report
    }

    private func createBackup(in root: Int32, state: Int32) throws -> String {
        var suffix = 1
        while true {
            let name = suffix == 1 ? Self.backup : "\(Self.backup)-\(suffix)"
            if mkdirat(root, name, 0o700) == 0 {
                do { try writeProgress(.init(archiveName: name, completed: false), in: state) }
                catch {
                    unlinkat(root, name, AT_REMOVEDIR)
                    throw error
                }
                return name
            }
            guard errno == EEXIST else { throw SharedFiles.posixFailure() }
            suffix += 1
        }
    }

    private func writeProgress(_ progress: Progress, in state: Int32) throws {
        try SharedFiles.replace(Self.journal, in: state, with: JSONEncoder().encode(progress))
    }

    private func inspect(_ name: String, in parent: Int32, kind: mode_t, device: dev_t) -> Entry {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .absent : .failed
        }
        guard info.st_uid == owner, info.st_dev == device, info.st_mode & S_IFMT == kind else { return .skipped }
        return .eligible(info)
    }

    private static func isSameEntry(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_ino == rhs.st_ino && lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
    }
}
