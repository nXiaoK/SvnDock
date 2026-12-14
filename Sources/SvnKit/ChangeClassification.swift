import Darwin
import Foundation

public enum ChangeNature: String, Sendable, Codable {
    case content, whitespaceOnly, lineEndingsOnly, propertiesOnly, unknown
}

/// The opaque fingerprint cache can be embedded in an application's per-copy state.
public struct ClassificationCache: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let fingerprint: Fingerprint
        let nature: ChangeNature
    }

    struct Fingerprint: Equatable, Codable, Sendable {
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let inode: UInt64
        let baseRevision: Int

        init?(root: String, path: RelativePath, baseRevision: Int) {
            var file = stat()
            guard lstat(root + "/" + path.value, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return nil }
            size = file.st_size
            modifiedSeconds = file.st_mtimespec.tv_sec
            modifiedNanoseconds = file.st_mtimespec.tv_nsec
            inode = file.st_ino
            self.baseRevision = baseRevision
        }
    }

    var entries: [RelativePath: Entry] = [:]

    public init() {}

    init(entries: [RelativePath: Entry]) { self.entries = entries }
}

struct ClassificationState: Codable, Sendable {
    var schemaVersion = 1
    var status: StatusSnapshot?
    var entries: [RelativePath: ClassificationCache.Entry] = [:]

    static func load(from url: URL?) -> Self {
        guard let url, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(Self.self, from: data), state.schemaVersion == 1 else {
            return .init()
        }
        return state
    }

    func save(to url: URL?) throws {
        guard let url else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

extension WorkingCopyEngine {
    private static let classificationBatchSize = 400

    public func cachedStatus() -> StatusSnapshot? { classificationState.status }

    public func clearClassificationCache() async throws {
        try await lane.withWrite { try await self.resetClassification() }
    }

    private func resetClassification() throws {
        let state = ClassificationState()
        try state.save(to: stateFile)
        classificationState = state
        lineEndingPreviews.removeAll()
        observedStatus = nil
    }

    public func revertLineEndings(_ paths: [RelativePath]) async throws {
        let paths = Array(Set(paths))
        guard !paths.isEmpty else { return }
        try await withWrite { root in
            _ = try await self.validatedInfos(paths, root: root)
            let statuses = try await self.targetStatus(paths)
            let directory = self.copy.canonicalPath
            var fingerprints: [RelativePath: ClassificationCache.Fingerprint] = [:]
            for path in paths {
                guard let entry = statuses[path], entry.status == .modified, entry.kind == .file,
                      !entry.isTreeConflicted, entry.propertyStatus == .normal || entry.propertyStatus == .none,
                      entry.isFileExternal != true, let revision = entry.revision,
                      let fingerprint = ClassificationCache.Fingerprint(root: directory, path: path, baseRevision: revision)
                else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
                fingerprints[path] = fingerprint
            }
            for batch in Self.targetBatches(paths) {
                let changed = try await self.classificationDiff(batch, ignoringWhitespace: false)
                guard changed.isEmpty else { throw SvnError(kind: .changedOnDisk, paths: Array(changed.keys)) }
            }
            try self.checkBoundary(paths)
            for (path, fingerprint) in fingerprints {
                guard fingerprint == ClassificationCache.Fingerprint(root: directory, path: path,
                                                                      baseRevision: fingerprint.baseRevision) else {
                    throw SvnError(kind: .changedOnDisk, paths: [path])
                }
            }
            _ = try await self.client.run(.revert(paths: paths.map(\.value), depth: .empty), in: self.copy, paths: paths)
        }
    }

    public func classify(_ paths: [RelativePath]) async throws -> [RelativePath: ChangeNature] {
        guard !paths.isEmpty else { return [:] }
        return try await classify(paths, scannedAt: nil).natures
    }

    /// Reuse exactly the scan the caller is presenting. Another scan may have
    /// superseded it while the caller was preparing its classification request.
    public func classify(_ paths: [RelativePath], observing scannedAt: Date) async throws
        -> (natures: [RelativePath: ChangeNature], cache: ClassificationCache) {
        try await classify(paths, scannedAt: scannedAt)
    }

    private func classify(_ paths: [RelativePath], scannedAt: Date?) async throws
        -> (natures: [RelativePath: ChangeNature], cache: ClassificationCache) {
        // Leave one read permit available for browsing while the batches run.
        let permits = min(3, max(1, (paths.count + Self.classificationBatchSize - 1) / Self.classificationBatchSize))
        return try await lane.withRead(permits: permits) {
            try await self.classifyWithinLease(paths, scannedAt: scannedAt, permits: permits)
        }
    }

    func scanStatus(includeIgnored: Bool = false) async throws -> (info: WorkingCopyInfo, snapshot: StatusSnapshot) {
        let info = try await validateRoot()
        let raw = try await client.status(in: copy, options: .init(includeIgnored: includeIgnored, ignoreExternals: true))
        let artifacts = try await conflictArtifactPaths(in: raw.entries)
        let entries = artifacts.isEmpty ? raw.entries : raw.entries.filter {
            guard $0.status == .unversioned || $0.status == .ignored, let path = $0.relativePath else { return true }
            return !artifacts.contains(path)
        }
        let snapshot = StatusSnapshot(entries: entries, scannedAt: raw.scannedAt, conflictArtifactsExcluded: true)
        try Task.checkCancellation()
        observedStatus = snapshot
        return (info, snapshot)
    }

    private func classifyWithinLease(_ paths: [RelativePath], scannedAt: Date?, permits: Int) async throws
        -> (natures: [RelativePath: ChangeNature], cache: ClassificationCache) {
        let snapshot: StatusSnapshot
        if let scannedAt {
            guard let observedStatus, observedStatus.scannedAt == scannedAt else { throw SvnError(kind: .changedOnDisk) }
            snapshot = observedStatus
        } else if let observedStatus {
            snapshot = observedStatus
        } else {
            snapshot = try await scanStatus().snapshot
        }

        let statuses = Dictionary(snapshot.entries.compactMap { entry in
            entry.relativePath.map { ($0, entry) }
        }, uniquingKeysWith: { first, _ in first })
        let root = copy.canonicalPath
        let physicalRoot = Self.physicalPath(copy.localPath)
        var safeDirectories: [RelativePath: Bool] = [:]
        var fingerprints: [RelativePath: ClassificationCache.Fingerprint] = [:]
        var result: [RelativePath: ChangeNature] = [:]
        var uncached: [RelativePath] = []

        for path in Set(paths) {
            try Task.checkCancellation()
            guard let entry = statuses[path], !entry.isTreeConflicted,
                  entry.propertyStatus != .conflicted, entry.isFileExternal != true else { continue }
            if (entry.status == .normal || entry.status == .none) && entry.propertyStatus == .modified {
                result[path] = .propertiesOnly
                continue
            }
            guard entry.status == .modified, entry.kind == .file, let parent = path.parent,
                  let revision = entry.revision else { continue }
            let safe = safeDirectories[parent] ?? SVNPath.contains(
                Self.physicalPath(copy.localPath.appendingPathComponent(parent.value)), under: physicalRoot
            )
            safeDirectories[parent] = safe
            guard safe, let fingerprint = ClassificationCache.Fingerprint(root: root, path: path, baseRevision: revision) else {
                result[path] = .unknown
                continue
            }
            if let stored = classificationState.entries[path], stored.fingerprint == fingerprint {
                result[path] = Self.includingProperties(stored.nature, entry: entry)
            } else {
                fingerprints[path] = fingerprint
                uncached.append(path)
            }
        }

        var cacheChanged = classificationState.status?.scannedAt != snapshot.scannedAt
        let ordered = uncached.sorted { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }
        let evaluated = try await classifyUncached(ordered, permits: permits)
        try Task.checkCancellation()
        if let scannedAt, observedStatus?.scannedAt != scannedAt { throw SvnError(kind: .changedOnDisk) }
        for path in uncached {
            guard let fingerprint = fingerprints[path], let entry = statuses[path],
                  fingerprint == ClassificationCache.Fingerprint(root: root, path: path, baseRevision: fingerprint.baseRevision)
            else {
                result[path] = .unknown
                continue
            }
            let nature = evaluated[path, default: .unknown]
            result[path] = Self.includingProperties(nature, entry: entry)
            if nature != .unknown {
                classificationState.entries[path] = .init(fingerprint: fingerprint, nature: nature)
                cacheChanged = true
            }
        }
        if cacheChanged {
            classificationState.entries = classificationState.entries.filter { statuses[$0.key]?.status == .modified }
            lineEndingPreviews = lineEndingPreviews.filter { statuses[$0.key]?.hasLocalChanges == true }
            classificationState.status = snapshot
            try classificationState.save(to: stateFile)
        }
        return (result, ClassificationCache(entries: classificationState.entries))
    }

    private func classifyUncached(_ paths: [RelativePath], permits: Int) async throws -> [RelativePath: ChangeNature] {
        let first = try await diffKinds(paths, ignoringWhitespace: false, permits: permits)
        let candidates = paths.filter { first[$0] == .text }
        let second = try await diffKinds(candidates, ignoringWhitespace: true, permits: permits)
        return Dictionary(uniqueKeysWithValues: paths.map { path in
            let nature: ChangeNature
            switch first[path] {
            case .text:
                switch second[path] {
                case .text: nature = .content
                case .binary, .unavailable: nature = .unknown
                case nil: nature = .whitespaceOnly
                }
            case .binary, .unavailable: nature = .unknown
            case nil: nature = .lineEndingsOnly
            }
            return (path, nature)
        })
    }

    private enum PatchKind: Sendable { case text, binary, unavailable }

    private func diffKinds(_ paths: [RelativePath], ignoringWhitespace: Bool,
                           permits: Int) async throws -> [RelativePath: PatchKind] {
        guard !paths.isEmpty else { return [:] }
        var batches = Self.targetBatches(paths).makeIterator()
        let read: @Sendable ([RelativePath]) async throws -> [RelativePath: PatchKind] = { batch in
            do {
                return try await self.classificationDiff(batch, ignoringWhitespace: ignoringWhitespace)
            } catch let error as SvnError where error.kind != .cancelled {
                // An incomplete diff is never evidence that the working bytes match.
                return Dictionary(uniqueKeysWithValues: batch.map { ($0, .unavailable) })
            }
        }
        return try await withThrowingTaskGroup(of: [RelativePath: PatchKind].self) { group in
            for _ in 0..<permits {
                guard let batch = batches.next() else { break }
                group.addTask { try await read(batch) }
            }
            var result: [RelativePath: PatchKind] = [:]
            while let found = try await group.next() {
                result.merge(found, uniquingKeysWith: { _, new in new })
                if let batch = batches.next() { group.addTask { try await read(batch) } }
            }
            return result
        }
    }

    private func classificationDiff(_ paths: [RelativePath],
                                    ignoringWhitespace: Bool) async throws -> [RelativePath: PatchKind] {
        let response = try await client.run(
            .classifiedDiff(paths: paths.map(\.value), ignoringWhitespace: ignoringWhitespace), in: copy, paths: paths
        )
        let expected = Set(paths)
        var current: RelativePath?
        var kinds: [RelativePath: PatchKind] = [:]
        for line in response.process.standardOutput.split(separator: 0x0a) {
            if line.starts(with: "Index: ".utf8) {
                let token = String(decoding: line.dropFirst(7), as: UTF8.self)
                let relative = try? RelativePath(token.hasPrefix("./") ? String(token.dropFirst(2)) : token)
                guard let relative, expected.contains(relative) else {
                    throw SvnError(kind: .other, paths: paths, invocationID: response.id)
                }
                current = relative
            } else if let current, line.starts(with: "@@ -".utf8) {
                kinds[current] = .text
            } else if let current, line.starts(with: "Cannot display:".utf8) {
                kinds[current] = .binary
            }
        }
        if current == nil && !response.process.standardOutput.isEmpty {
            throw SvnError(kind: .other, paths: paths, invocationID: response.id)
        }
        return kinds
    }

    private static func includingProperties(_ nature: ChangeNature, entry: StatusEntry) -> ChangeNature {
        nature == .lineEndingsOnly && entry.propertyStatus == .modified ? .propertiesOnly : nature
    }

    static func targetBatches(_ paths: [RelativePath]) -> [[RelativePath]] {
        var batches: [[RelativePath]] = []
        var current: [RelativePath] = []
        var bytes = 0
        for path in paths {
            let size = path.value.utf8.count + 1
            if current.count == classificationBatchSize || (!current.isEmpty && bytes + size > 64_000) {
                batches.append(current)
                current = []
                bytes = 0
            }
            current.append(path)
            bytes += size
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }
}
