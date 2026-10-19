import Foundation

/// Value-only wire identities. Process-specific validation and presentation
/// stay with their readers and writers.
public enum FinderSharedSchema {
    public static let currentVersion = 1
    public static let maximumBadgeSnapshotBytes = 8 * 1_024 * 1_024
    public static let maximumCommandBytes = 256 * 1_024
    public static let registeredRootsFileName = "registered-roots.json"
    public static let badgeSnapshotFileName = "badge-snapshot.json"
    public static let commandQueueDirectoryName = "command-queue"
}

public struct RegisteredRoot: Codable, Hashable, Sendable {
    public let id: UUID
    public let path: String
    public let displayName: String?
    public let enabled: Bool

    public init(id: UUID, path: String, displayName: String? = nil, enabled: Bool = true) {
        self.id = id
        self.path = path
        self.displayName = displayName
        self.enabled = enabled
    }
}

public struct RegisteredRootsDocument: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = FinderSharedSchema.currentVersion
    public let schemaVersion: Int
    public let roots: [RegisteredRoot]

    public init(schemaVersion: Int = FinderSharedSchema.currentVersion, roots: [RegisteredRoot]) {
        self.schemaVersion = schemaVersion
        self.roots = roots
    }
}

public enum BadgeKind: String, Codable, CaseIterable, Hashable, Sendable {
    case modified
    case added
    case deleted
    case conflicted
    case unversioned
    case missing
    case replaced
    case ignored
    case clean
}

public enum FinderCommandKind: String, Codable, CaseIterable, Hashable, Sendable {
    case openApp
    case refresh
    case update
    case commit
    case diff
    case add
    case revert
    case restoreBeforeRevision
    case cleanup
    case log
    case resolve
    case copyRepositoryURL
    case ignoreName
    case ignoreExtension
}
