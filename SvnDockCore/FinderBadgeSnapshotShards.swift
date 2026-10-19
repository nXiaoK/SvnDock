import Foundation

/// Badge storage is independently versioned from registry and command documents.
/// Version 2 replaces one global dictionary with a small manifest and one
/// relative-path shard per working-copy owner. Version 1 remains readable.
struct FinderBadgeSnapshotIndex: Codable, Sendable {
    static let version = 2
    let schemaVersion: Int
    let generatedAt: Date
    var roots: [RegisteredRoot]

    init(roots: [RegisteredRoot], generatedAt: Date = Date()) {
        schemaVersion = Self.version
        self.generatedAt = generatedAt
        self.roots = roots
    }
}

struct FinderBadgeSnapshotShard: Codable, Sendable {
    static let maximumBytes = 32 * 1_024 * 1_024
    let schemaVersion: Int
    let workingCopyID: UUID
    let rootPath: String
    let updatedAt: Date?
    let entries: [FinderBadgeSnapshotRecord]

    init(root: RegisteredRoot, updatedAt: Date?, entries: [FinderBadgeSnapshotRecord]) {
        schemaVersion = FinderBadgeSnapshotIndex.version
        workingCopyID = root.id
        rootPath = root.path
        self.updatedAt = updatedAt
        self.entries = entries
    }
}

/// Each path appears once on disk; the enclosing shard carries its owner.
struct FinderBadgeSnapshotRecord: Codable, Sendable {
    let path: String
    let badge: BadgeKind
    let directBadge: BadgeKind?

    init(path: String, badge: BadgeKind, directBadge: BadgeKind?) {
        self.path = path
        self.badge = badge
        self.directBadge = directBadge
    }

    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        path = try values.decode(String.self)
        badge = try values.decode(BadgeKind.self)
        directBadge = values.isAtEnd ? nil : try values.decodeIfPresent(BadgeKind.self)
        guard values.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: values, debugDescription: "Unexpected badge record field")
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(path)
        try values.encode(badge)
        if let directBadge { try values.encode(directBadge) }
    }
}
