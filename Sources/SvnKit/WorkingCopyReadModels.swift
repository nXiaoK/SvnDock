import Foundation

public typealias WorkingCopyID = UUID
public typealias WorkingCopyInfo = SVNInfo
public typealias RevisionSpec = SVNRevision
public typealias RevisionDetail = SVNRevisionDetails

public extension StatusEntry {
    var relativePath: RelativePath? { try? RelativePath(path) }

    internal var hasIncomingChange: Bool {
        if repositoryPropertyStatus?.isLocalChange == true { return true }
        guard let remote = repositoryStatus, remote.isLocalChange else { return false }
        return remote != .modified || !isDirectory
    }
}

public struct StatusSnapshot: Sendable, Codable {
    public let entries: [StatusEntry]
    public let scannedAt: Date
    /// Absent on snapshots saved before conflict artifacts were excluded.
    public let conflictArtifactsExcluded: Bool?

    public init(entries: [StatusEntry], scannedAt: Date, conflictArtifactsExcluded: Bool? = nil) {
        self.entries = entries
        self.scannedAt = scannedAt
        self.conflictArtifactsExcluded = conflictArtifactsExcluded
    }
}

public struct RepositoryTarget: Codable, Sendable, Hashable {
    public let url: URL
    public let revision: RevisionSpec

    public init(url: URL, revision: RevisionSpec) {
        self.url = url
        self.revision = revision
    }

    public init(repositoryRoot: URL, path: RelativePath, revision: RevisionSpec) throws {
        guard var components = URLComponents(url: repositoryRoot, resolvingAgainstBaseURL: false) else {
            throw SvnError(kind: .other, paths: [path], detail: "invalid repository URL")
        }
        if path != .root {
            // A file URL appends decomposed filesystem spelling. Repository
            // paths need the exact bytes reported by SVN instead.
            let escaped = path.value.utf8.map { byte -> String in
                switch byte {
                case 0x41...0x5a, 0x61...0x7a, 0x30...0x39, 0x2d, 0x2e, 0x2f, 0x5f, 0x7e:
                    String(UnicodeScalar(byte))
                default:
                    String(format: "%%%02X", byte)
                }
            }.joined()
            if !components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath += "/" }
            components.percentEncodedPath += escaped
        }
        guard let url = components.url else { throw SvnError(kind: .other, paths: [path], detail: "invalid repository path") }
        self.init(url: url, revision: revision)
    }
}

public struct RepositoryPin: Sendable, Equatable {
    public let path: RelativePath
    public let revision: Int

    public init(path: RelativePath, revision: Int) {
        self.path = path
        self.revision = revision
    }
}

/// The revision an update will move to and the paths it will change, read before the update starts.
public struct UpdatePlan: Sendable {
    public let revision: RevisionSpec
    /// `nil` when the repository could not report the difference.
    public let paths: [RelativePath]?
    /// The pinned diff and current working copy status show no items to change or restore.
    public let changesNothing: Bool
}

public struct IncomingSummary: Sendable {
    public let workingRevision: Int?
    public let repositoryRevision: Int?
    public let entries: [StatusEntry]
}

public struct RepositoryFile: Sendable {
    public let data: Data?
    public let byteCount: Int
    public let modifiedAt: Date?
    public let isBinary: Bool
}

public struct RepositoryRevisionRange: Sendable {
    public let repositoryRootURL: URL
    public let changes: [SVNChangedPath]
    public let checkoutPath: String?
}

public struct LogQuery: Sendable {
    public let path: RelativePath
    public let limit: Int
    public let beforeRevision: Int?
    public let startingRevision: Int?
    public let search: String?
    public let author: String?
    public let from: Date?
    public let before: Date?

    public init(path: RelativePath = .root, limit: Int = 100, beforeRevision: Int? = nil,
                startingRevision: Int? = nil, search: String? = nil, author: String? = nil,
                from: Date? = nil, before: Date? = nil) {
        self.path = path
        self.limit = limit
        self.beforeRevision = beforeRevision
        self.startingRevision = startingRevision
        self.search = search
        self.author = author
        self.from = from
        self.before = before
    }

    var isFiltered: Bool { search?.isEmpty == false || author != nil || from != nil || before != nil }
}

public struct LogPage: Sendable {
    public let entries: [SVNLogEntry]
    public let nextBeforeRevision: Int?
    public let startsAtBase: Bool
}

public struct BlameLine: Sendable, Equatable {
    public let number: Int
    public let revision: Int?
    public let author: String?
    public let date: Date?
}

public struct SVNConflictVersion: Codable, Hashable, Sendable {
    public let revision: Int?
    public let repositoryPath: String?
    public let kind: SVNNodeKind
}

public struct SVNConflictSource: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, property, tree }
    public let kind: Kind
    public let operation: String?
    public let action: String?
    public let reason: String?
    public let base: SVNConflictVersion?
    public let incoming: SVNConflictVersion?
}

public struct ConflictDescription: Equatable, Sendable {
    public enum Kind: String, Hashable, Sendable { case text, binary, property, tree }

    public struct Artifacts: Equatable, Sendable {
        public let base: URL
        public let mine: URL
        public let theirs: URL
    }

    public let path: RelativePath
    public let kinds: Set<Kind>
    public let sources: [SVNConflictSource]
    public let fileArtifacts: Artifacts?
    public let propertyArtifact: URL?
}

public struct ConflictFileObservation: Equatable, Sendable {
    let path: RelativePath
    public let bytes: Data?
    public let fingerprint: WorkingFileFingerprint
}

public struct FileConflictSnapshot: Sendable {
    public let description: ConflictDescription
    public let base: ConflictFileObservation
    public let mine: ConflictFileObservation
    public let theirs: ConflictFileObservation
    public let working: ConflictFileObservation
}
