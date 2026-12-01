import Foundation

public enum BadgeStatus: String, Codable, Sendable {
    case modified = "M", added = "A", deleted = "D", replaced = "R", conflict = "C"
    case unversioned = "?", missing = "!", ignored = "I"
    case aggregateModified = "m", aggregateConflict = "c", aggregateUnversioned = "u"

    public var aggregate: Self? {
        switch self {
        case .conflict, .aggregateConflict: .aggregateConflict
        case .modified, .added, .deleted, .replaced, .missing, .aggregateModified: .aggregateModified
        case .unversioned, .aggregateUnversioned: .aggregateUnversioned
        case .ignored: nil
        }
    }

    public var aggregatePriority: Int {
        switch aggregate {
        case .aggregateConflict: 3
        case .aggregateModified: 2
        case .aggregateUnversioned: 1
        default: 0
        }
    }
}

public struct BadgeItem: Codable, Equatable, Sendable {
    public let path: String
    public let status: BadgeStatus

    public init(_ path: String, _ status: BadgeStatus) {
        self.path = path
        self.status = status
    }

    public init(from decoder: any Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        path = try pair.decode(String.self)
        status = try pair.decode(BadgeStatus.self)
        guard pair.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Expected a path and status")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var pair = encoder.unkeyedContainer()
        try pair.encode(path)
        try pair.encode(status)
    }
}

public struct BadgeSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion = 3
    public let workingCopyID: UUID
    public let root: String
    public let generatedAt: Date
    public let items: [BadgeItem]
    public let opaque: [String]
    public let directories: [String]
    public let showsClean: Bool

    public init(workingCopyID: UUID, root: String, generatedAt: Date, items: [BadgeItem], opaque: [String],
                directories: [String] = [], showsClean: Bool = true) {
        self.workingCopyID = workingCopyID
        self.root = root
        self.generatedAt = Date(timeIntervalSince1970: generatedAt.timeIntervalSince1970.rounded(.down))
        self.items = items.sorted { Self.pathPrecedes($0.path, $1.path) }
        self.opaque = opaque.sorted(by: Self.pathPrecedes)
        self.directories = directories.sorted(by: Self.pathPrecedes)
        self.showsClean = showsClean
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, workingCopyID, root, generatedAt, items, opaque, directories, showsClean
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .schemaVersion) == schemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: fields, debugDescription: "Unsupported badge schema")
        }
        workingCopyID = try fields.decode(UUID.self, forKey: .workingCopyID)
        root = try fields.decode(String.self, forKey: .root)
        generatedAt = try fields.decode(Date.self, forKey: .generatedAt)
        items = try fields.decode([BadgeItem].self, forKey: .items)
        opaque = try fields.decode([String].self, forKey: .opaque)
        directories = try fields.decodeIfPresent([String].self, forKey: .directories) ?? []
        showsClean = try fields.decodeIfPresent(Bool.self, forKey: .showsClean) ?? true
        guard SharedPath.isAbsolute(root), Self.validPaths(items.lazy.map(\.path)),
              Self.validPaths(opaque), Self.validPaths(directories) else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: fields, debugDescription: "Invalid badge paths")
        }
    }

    private static func pathPrecedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
    }

    private static func validPaths(_ paths: some Sequence<String>) -> Bool {
        var previous: String?
        for path in paths {
            guard SharedPath.isRelative(path), previous.map({ pathPrecedes($0, path) }) ?? true else { return false }
            previous = path
        }
        return true
    }
}

extension SharedLocation {
    public func readBadgeSnapshot(for id: UUID) -> BadgeSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? SharedFiles.read(badgeFile(for: id)),
              let snapshot = try? decoder.decode(BadgeSnapshot.self, from: data),
              snapshot.workingCopyID == id else { return nil }
        return snapshot
    }

    public func writeBadgeSnapshot(_ snapshot: BadgeSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .withoutEscapingSlashes
        try write(encoder.encode(snapshot), to: badgeFile(for: snapshot.workingCopyID))
    }

    public func removeBadgeSnapshot(for id: UUID) throws {
        try SharedFiles.remove(badgeFile(for: id))
    }
}
