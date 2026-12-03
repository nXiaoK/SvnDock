import Darwin
import Foundation

public enum ConflictSnapshot: Sendable {
    case text(FileConflictSnapshot)
    case binary(FileConflictSnapshot)
    case properties(PropertyConflictSnapshot)
    case tree(TreeConflictSnapshot)
    case combined(ConflictDescription, [ConflictSnapshot])
}

public struct PropertyConflictSnapshot: Sendable {
    public struct Item: Sendable {
        public let name: String
        public let mine: SVNProperty?
        public let theirs: SVNProperty?
    }

    public let description: ConflictDescription
    public let items: [Item]
    let working: [String: Data]
    let artifact: ConflictFileObservation?
}

public struct TreeConflictSnapshot: Sendable {
    public let description: ConflictDescription
    public let isPresent: Bool
    public let isScheduledAddition: Bool
    /// Unversioned local content occupies the path an update added. Marking the working state
    /// resolved would schedule the incoming node for deletion in the next commit.
    public let isLocalObstruction: Bool
    public var allowsIncomingDeletion: Bool { removableFile != nil }
    let entry: StatusEntry
    let removableFile: ConflictFileObservation?
}

extension SVNProperty {
    var bytes: Data { binaryValue ?? Data(value.utf8) }
}

extension WorkingCopyEngine {
    static let conflictPreviewByteLimit = 8 * 1_024 * 1_024

    public func conflictForResolution(at path: RelativePath) async throws -> ConflictSnapshot {
        try await lane.withRead { try await self.readConflictForResolution(at: path) }
    }

    private func readConflictForResolution(at path: RelativePath) async throws -> ConflictSnapshot {
        let root = try await validateRoot()
        let description = try await readConflictDescription(path)
        var snapshots: [ConflictSnapshot] = []
        if description.kinds.contains(.text) {
            snapshots.append(.text(try observeFileConflict(description, byteLimit: .max)))
        } else if description.kinds.contains(.binary) {
            snapshots.append(.binary(try observeFileConflict(description, byteLimit: Self.conflictPreviewByteLimit)))
        }
        if description.kinds.contains(.property) {
            snapshots.append(.properties(try await observePropertyConflict(description, in: root)))
        }
        if description.kinds.contains(.tree) {
            let entry = try await targetStatus([path])[path]
            snapshots.append(.tree(try observeTreeConflict(description, entry: entry)))
        }
        guard let first = snapshots.first else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        return snapshots.count == 1 ? first : .combined(description, snapshots)
    }

    func observePropertyConflict(_ description: ConflictDescription, in root: SVNInfo) async throws -> PropertyConflictSnapshot {
        let path = description.path
        guard let source = description.sources.first(where: { $0.kind == .property }),
              description.propertyArtifact != nil || description.kinds.count > 1,
              let repository = root.repositoryRootURL else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let report = try description.propertyArtifact.map { try observeConflictArtifact($0, limit: Self.conflictPreviewByteLimit) }
        let mine = try await propertyIndex(at: path, base: false)
        let credentials = await client.session.credential(for: repository)
        let before = try await propertyIndex(source.base, repository: repository, credentials: credentials)
        let after = if source.operation == "update" || source.operation == "switch" {
            try await propertyIndex(at: path, base: true)
        } else {
            try await propertyIndex(source.incoming, repository: repository, credentials: credentials)
        }
        let names = Set(before.keys).union(after.keys).sorted()
        let items: [PropertyConflictSnapshot.Item] = names.compactMap { name in
            let (old, local, incoming) = (before[name]?.bytes, mine[name]?.bytes, after[name]?.bytes)
            guard incoming != old, local != old, local != incoming else { return nil }
            return .init(name: name, mine: mine[name], theirs: after[name])
        }
        return .init(description: description, items: items, working: mine.mapValues(\.bytes), artifact: report)
    }

    func propertyIndex(at path: RelativePath, base: Bool) async throws -> [String: SVNProperty] {
        try await index(client.comparisonProperties(of: path, in: copy, atBase: base, names: nil))
    }

    private func propertyIndex(_ version: SVNConflictVersion?, repository: URL,
                               credentials: SvnCredentials?) async throws -> [String: SVNProperty] {
        guard let version, let revision = version.revision,
              let path = version.repositoryPath else { throw SvnError(kind: .changedOnDisk) }
        if version.kind == .unknown { return [:] }
        let target = try RepositoryTarget(repositoryRoot: repository, path: RelativePath(path), revision: .number(revision))
        return try await index(client.repositoryProperties(of: target, in: copy, credentials: credentials))
    }

    private func index(_ properties: [SVNProperty]) -> [String: SVNProperty] {
        Dictionary(properties.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func observeTreeConflict(_ description: ConflictDescription, entry: StatusEntry?) throws -> TreeConflictSnapshot {
        let path = description.path
        guard let entry, entry.isTreeConflicted else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        try checkBoundary([path])
        let file = copy.localPath.appendingPathComponent(path.value)
        var metadata = stat()
        let present = lstat(file.path, &metadata) == 0
        let removable: ConflictFileObservation?
        let source = description.sources.first { $0.kind == .tree }
        if description.kinds == [.tree], present, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1,
           entry.status == .added, entry.isCopied, source?.reason == "edit",
           source?.action == "delete", source?.incoming?.kind == .unknown {
            removable = try SafeFileWriter.observe(path, in: copy.localPath, limit: Self.conflictPreviewByteLimit)
        } else {
            removable = nil
        }
        let kind = metadata.st_mode & S_IFMT
        let obstruction = description.kinds == [.tree] && present && (kind == S_IFREG || kind == S_IFDIR)
            && entry.status == .deleted && source?.reason == "unversioned" && source?.action == "add"
            && (source?.operation == "update" || source?.operation == "switch")
        return .init(description: description, isPresent: present, isScheduledAddition: entry.status == .added,
                     isLocalObstruction: obstruction, entry: entry, removableFile: removable)
    }
}
