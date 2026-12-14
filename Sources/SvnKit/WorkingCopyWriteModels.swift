import Darwin
import Foundation

/// The operation shown for a path when the user reviewed the commit.
public struct CommitChange: Equatable, Sendable {
    let status: SVNStatus
    let kind: SVNNodeKind
    let isCopied: Bool
    let propertiesModified: Bool

    public init(_ entry: StatusEntry) {
        status = entry.status
        kind = entry.kind
        isCopied = entry.isCopied
        propertiesModified = entry.propertyStatus == .modified
    }

    public var requiresParentSelection: Bool { status == .added || status == .replaced }
    public var canIncludeImplicitly: Bool { status == .added && !isCopied }
}

public struct CommitRequest: Sendable {
    public let id: UUID
    public let paths: [RelativePath]
    public let message: String
    public let author: String?
    public let keepRepositoryLineEndings: Bool
    public let expected: [RelativePath: CommitChange]?

    public init(id: UUID = UUID(), paths: [RelativePath], message: String, author: String? = nil,
                keepRepositoryLineEndings: Bool = false, expected: [RelativePath: CommitChange]? = nil) {
        self.id = id
        self.paths = paths
        self.message = message.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = author
        self.keepRepositoryLineEndings = keepRepositoryLineEndings
        self.expected = expected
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
    case commitCommandFinished(ContinuousClock.Instant)
    case lineEndingsRestored(ContinuousClock.Instant)
}

public struct LineEndingRecovery: Sendable {
    public enum Outcome: Sendable { case restored, alreadyRestored, backupRetained, deferred }
    public let path: RelativePath
    public let outcome: Outcome
    public let backup: URL?
}

public struct UpdateResult: Sendable {
    public enum Action: Sendable { case updated, restored, added, deleted, replaced, merged, conflicted, obstructed, skipped }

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

public struct WorkingFileFingerprint: Equatable, Sendable {
    public let size: Int
    private let seconds: Int
    private let nanoseconds: Int
    private let device: Int32
    private let inode: UInt64
    private let kind: mode_t

    public init(_ metadata: stat) {
        size = Int(metadata.st_size)
        seconds = metadata.st_mtimespec.tv_sec
        nanoseconds = metadata.st_mtimespec.tv_nsec
        device = metadata.st_dev
        inode = metadata.st_ino
        kind = metadata.st_mode & S_IFMT
    }

    public var modifiedAt: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9) }
    public var isRegularFile: Bool { kind == S_IFREG }
    public var isSymbolicLink: Bool { kind == S_IFLNK }
}

public struct WorkingFileEdit: Sendable {
    public let path: RelativePath
    public let expected: Data
    public let range: Range<Int>
    public let replacement: Data
    public let fingerprint: WorkingFileFingerprint?

    public init(path: RelativePath, expected: Data, range: Range<Int>, replacement: Data,
                fingerprint: WorkingFileFingerprint? = nil) {
        self.path = path
        self.expected = expected
        self.range = range
        self.replacement = replacement
        self.fingerprint = fingerprint
    }
}

public struct UndoToken: Sendable {
    public let id = UUID()
    let workingCopyID: WorkingCopyID
    public let path: RelativePath
    let expected: Data
    let original: Data
    let fingerprint: WorkingFileFingerprint
}

public struct IgnoreRule: Sendable {
    public enum Scope: Sendable { case item, fileExtension, containingDirectory }
    public let path: RelativePath
    public let scope: Scope
    public let cancelsAddition: Bool

    public init(path: RelativePath, scope: Scope, cancelsAddition: Bool = false) {
        self.path = path
        self.scope = scope
        self.cancelsAddition = cancelsAddition
    }
}

public enum IgnoreProperty: String, Codable, Hashable, Sendable {
    case directory = "svn:ignore"
    case inherited = "svn:global-ignores"
}

public struct ConflictResolution: Sendable {
    public enum Choice: Sendable {
        case accept(SVNConflictChoice)
        case merged(FileConflictSnapshot, result: Data)
        case finishMerge(MergeWriteReceipt)
        case properties([Property])
        case binary(FileConflictSnapshot, BinarySide)
        case propertyConflict(PropertyConflictSnapshot, edits: [Property])
        case tree(TreeConflictSnapshot, TreeStrategy)
        indirect case combined([Choice])
    }

    public enum BinarySide: Sendable { case mine, theirs }
    public enum TreeStrategy: Sendable { case keepWorking, acceptIncomingDeletion, keepLocalOverIncoming }

    public struct Property: Sendable {
        public let name: String
        public let bytes: Data?

        public init(name: String, value: String?) {
            self.name = name
            bytes = value.map { Data($0.utf8) }
        }

        public init(name: String, bytes: Data?) {
            self.name = name
            self.bytes = bytes
        }
    }

    public let path: RelativePath
    public let choice: Choice

    public init(path: RelativePath, choice: Choice) {
        self.path = path
        self.choice = choice
    }
}

public struct MergeWriteReceipt: Sendable {
    let original: FileConflictSnapshot
    let written: ConflictFileObservation
}

public struct MergeMarkFailure: Error, Sendable {
    public let receipt: MergeWriteReceipt
    public let cause: any Error
}

public struct CheckoutRequest: Sendable {
    public let repository: URL
    public let destination: URL
    public let revision: RevisionSpec
    public let depth: SVNDepth
    public let selectedChildren: [String]

    public init(repository: URL, destination: URL, revision: RevisionSpec = .head, depth: SVNDepth = .infinity,
                selectedChildren: [String] = []) {
        self.repository = repository
        self.destination = destination
        self.revision = revision
        self.depth = depth
        self.selectedChildren = selectedChildren
    }
}
