import Foundation

public struct CommitRequest: Sendable {
    public let id: UUID
    public let paths: [RelativePath]
    public let message: String
    public let author: String?
    public let keepRepositoryLineEndings: Bool

    public init(id: UUID = UUID(), paths: [RelativePath], message: String, author: String? = nil,
                keepRepositoryLineEndings: Bool = false) {
        self.id = id
        self.paths = paths
        self.message = message.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = author
        self.keepRepositoryLineEndings = keepRepositoryLineEndings
    }
}

public enum CommitOutcome: Sendable {
    case committed(revision: Int)
    case failed(SvnError)
    case uncertain(SvnError)
}

public enum CommitVerification: Sendable, Equatable {
    case committed(revision: Int)
    case notCommitted
    case unknown
}

public struct LineEndingPreservationPreview: Sendable {
    public var eligible: Set<RelativePath> = []
    public var skipped: Set<RelativePath> = []
}

public enum TransferEvent: Sendable {
    case progress(SVNProgressSnapshot)
    case lineEndings(LineEndingRecovery)
}

public struct LineEndingRecovery: Sendable {
    public enum Outcome: Sendable { case restored, alreadyRestored, backupRetained, deferred }
    public let path: RelativePath
    public let outcome: Outcome
    public let backup: URL?
}

public struct UpdateResult: Sendable {
    public enum Action: Sendable { case updated, added, deleted, replaced, merged, conflicted, obstructed }

    public struct Item: Sendable {
        public let path: RelativePath
        public let action: Action
    }

    public let revision: Int?
    public let items: [Item]
    public let comparisons: [RelativePath: UpdatedFileComparison]

    init(revision: Int?, items: [Item], comparisons: [RelativePath: UpdatedFileComparison] = [:]) {
        self.revision = revision
        self.items = items
        self.comparisons = comparisons
    }
}

public enum UpdatedFileVersion: Codable, Sendable {
    case absent, directory, unavailable
    case file(id: UUID, byteCount: Int, modifiedAt: Date)
}

public struct UpdatedFileComparison: Codable, Sendable {
    public let before: UpdatedFileVersion
    public let after: UpdatedFileVersion
}

public struct RevertPlan: Sendable {
    public let paths: [RelativePath]
    public let expected: [RelativePath: SVNStatus]

    public init(paths: [RelativePath], expected: [RelativePath: SVNStatus] = [:]) {
        self.paths = paths
        self.expected = expected
    }
}

public struct WorkingFileEdit: Sendable {
    public let path: RelativePath
    public let expected: Data
    public let range: Range<Int>
    public let replacement: Data

    public init(path: RelativePath, expected: Data, range: Range<Int>, replacement: Data) {
        self.path = path
        self.expected = expected
        self.range = range
        self.replacement = replacement
    }
}

public struct UndoToken: Sendable {
    let workingCopyID: WorkingCopyID
    let path: RelativePath
    let expected: Data
    let original: Data
}

public struct IgnoreRule: Sendable {
    public enum Scope: Sendable { case item, fileExtension, containingDirectory }
    public let path: RelativePath
    public let scope: Scope

    public init(path: RelativePath, scope: Scope) {
        self.path = path
        self.scope = scope
    }
}

public struct ConflictResolution: Sendable {
    public enum Choice: Sendable {
        case accept(SVNConflictChoice)
        case merged(expected: Data, result: Data)
        case properties([Property])
    }

    public struct Property: Sendable {
        public let name: String
        public let value: String?

        public init(name: String, value: String?) {
            self.name = name
            self.value = value
        }
    }

    public let path: RelativePath
    public let choice: Choice

    public init(path: RelativePath, choice: Choice) {
        self.path = path
        self.choice = choice
    }
}

public struct CheckoutRequest: Sendable {
    public let repository: URL
    public let destination: URL
    public let revision: RevisionSpec
    public let depth: SVNDepth

    public init(repository: URL, destination: URL, revision: RevisionSpec = .head, depth: SVNDepth = .infinity) {
        self.repository = repository
        self.destination = destination
        self.revision = revision
        self.depth = depth
    }
}
