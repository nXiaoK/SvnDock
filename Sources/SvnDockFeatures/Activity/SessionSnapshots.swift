import Darwin
import Foundation
import SvnKit

struct SessionSnapshotUnavailable: Error {}

protocol WorkingCopySnapshotting: Sendable {
    var snapshotRoot: URL { get }
    func captureSnapshot(to destination: URL) async throws
    func restoreSnapshot(from snapshot: URL, displaced: URL) async throws
}

extension EngineReader: WorkingCopySnapshotting {
    nonisolated var snapshotRoot: URL { root }

    func captureSnapshot(to destination: URL) async throws {
        try await workingCopyEngine().captureSnapshot(to: destination)
    }

    func restoreSnapshot(from snapshot: URL, displaced: URL) async throws {
        try await workingCopyEngine().restoreSnapshot(from: snapshot, displaced: displaced)
    }
}

extension ActivityAction {
    /// Local working copy edits that can be undone by restoring the clone taken before them.
    /// Commits and repository-level changes are excluded because restoring them locally would
    /// desynchronize the working copy from the repository.
    var takesSessionSnapshot: Bool {
        switch self {
        case .update, .resolveConflict, .reverseRevision, .restoreHistoryFile, .add, .revert, .markDeleted,
             .restoreMissing, .clearMissingAddition, .ignore, .restoreLineEndings, .cleanup, .revertHunk,
             .undoHunk, .restoreSnapshot: true
        default: false
        }
    }
}

/// Working copy clones that live only for the current app process. A new process discards
/// every clone left by an earlier one.
actor SessionSnapshotStore {
    static let perCopyLimit = 10
    private static let externalContainersFile = "external-containers.json"
    private static let cleanupQueue = DispatchQueue(label: "com.svndock.snapshot-cleanup", qos: .utility)

    private struct Entry {
        let copyID: UUID
        let url: URL
        let container: URL?
    }

    private let base: URL
    private let session = UUID()
    private var entries: [UUID: Entry] = [:]
    private var order: [UUID: [UUID]] = [:]

    init(base: URL) { self.base = base }

    private var sessionDirectory: URL { base.appendingPathComponent(session.uuidString, isDirectory: true) }

    func purgeEarlierSessions() async {
        let currentSession = session.uuidString
        let baseURL = base
        await Self.runOffPool {
            let manager = FileManager.default
            let names = (try? manager.contentsOfDirectory(atPath: baseURL.path)) ?? []
            for name in names where name != currentSession {
                let dir = baseURL.appendingPathComponent(name, isDirectory: true)
                Self.cleanupSessionDirectory(dir, externalPaths: nil, manager: manager)
            }
        }
    }

    /// Returns a nonexistent path on the working copy's volume for a new clone.
    func reserve(_ id: UUID, near root: URL) throws -> (url: URL, container: URL?) {
        let manager = FileManager.default
        try manager.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        if Self.device(sessionDirectory) == Self.device(root) {
            return (sessionDirectory.appendingPathComponent(id.uuidString, isDirectory: true), nil)
        }
        let container = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: root, create: true)
        recordExternalContainer(container.path)
        return (container.appendingPathComponent(id.uuidString, isDirectory: true), container)
    }

    /// Records a completed clone and returns the identifiers that were dropped to stay within the limit.
    /// Clones in `keeping` are never dropped, so a restore can still reach the clone it was started for.
    func register(_ id: UUID, copyID: UUID, url: URL, container: URL?, keeping: Set<UUID> = []) -> [UUID] {
        entries[id] = Entry(copyID: copyID, url: url, container: container)
        order[copyID, default: []].append(id)
        var dropped: [UUID] = []
        while let ids = order[copyID], ids.count > Self.perCopyLimit,
              let oldest = ids.first(where: { $0 != id && !keeping.contains($0) }) {
            discard(oldest)
            dropped.append(oldest)
        }
        return dropped
    }

    func location(_ id: UUID) -> URL? { entries[id]?.url }

    func displacedLocation(for id: UUID) -> URL? {
        entries[id].map { $0.url.deletingLastPathComponent().appendingPathComponent(".displaced-" + UUID().uuidString) }
    }

    func discard(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        order[entry.copyID]?.removeAll { $0 == id }
        let target = entry.container ?? entry.url
        Self.removeInBackground(target)
    }

    func discardCopy(_ copyID: UUID) -> [UUID] {
        let ids = order.removeValue(forKey: copyID) ?? []
        for id in ids { discard(id) }
        return ids
    }

    func discardAll() async {
        let externalPaths = entries.values.compactMap { $0.container?.path }
        let dir = sessionDirectory
        entries.removeAll()
        order.removeAll()
        await Self.runOffPool {
            Self.cleanupSessionDirectory(dir, externalPaths: externalPaths, manager: FileManager.default)
        }
    }

    nonisolated static func remove(_ url: URL) { removeInBackground(url) }

    private nonisolated static func removeInBackground(_ url: URL) {
        cleanupQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private nonisolated static func runOffPool(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            cleanupQueue.async {
                work()
                continuation.resume()
            }
        }
    }

    private nonisolated static func cleanupSessionDirectory(_ dir: URL, externalPaths: [String]?, manager: FileManager) {
        let manifest = dir.appendingPathComponent(externalContainersFile)
        let manifestPaths = (try? Data(contentsOf: manifest)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        let candidates = Array(Set((externalPaths ?? []) + manifestPaths))
        var remaining: [String] = []
        for path in candidates {
            guard isVolumeMounted(for: path, manager: manager) else {
                remaining.append(path)
                continue
            }
            try? manager.removeItem(atPath: path)
            if manager.fileExists(atPath: path) {
                remaining.append(path)
            }
        }
        if remaining.isEmpty {
            try? manager.removeItem(at: dir)
            return
        }
        if let children = try? manager.contentsOfDirectory(atPath: dir.path) {
            for name in children where name != externalContainersFile {
                try? manager.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        if let data = try? JSONEncoder().encode(remaining) {
            try? data.write(to: manifest, options: .atomic)
        }
    }

    private nonisolated static func isVolumeMounted(for path: String, manager: FileManager) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return true }
        let rest = path.dropFirst("/Volumes/".count)
        guard let volumeName = rest.split(separator: "/", maxSplits: 1).first, !volumeName.isEmpty else {
            return true
        }
        return manager.fileExists(atPath: "/Volumes/\(volumeName)")
    }

    private func recordExternalContainer(_ path: String) {
        let manifest = sessionDirectory.appendingPathComponent(Self.externalContainersFile)
        var paths = (try? Data(contentsOf: manifest)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        if !paths.contains(path) {
            paths.append(path)
            if let data = try? JSONEncoder().encode(paths) {
                try? data.write(to: manifest, options: .atomic)
            }
        }
    }

    private static func device(_ url: URL) -> dev_t? {
        var metadata = stat()
        return stat(url.resolvingSymlinksInPath().path, &metadata) == 0 ? metadata.st_dev : nil
    }
}
