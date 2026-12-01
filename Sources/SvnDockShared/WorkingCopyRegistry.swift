import Foundation

public struct RegisteredWorkingCopy: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let path: String
    public let name: String
    public let order: Int

    public init(id: UUID, path: String, name: String, order: Int) {
        self.id = id
        self.path = path
        self.name = name
        self.order = order
    }
}

/// The App is the sole writer. Other processes can read an atomic snapshot.
public actor WorkingCopyRegistry {
    public enum Error: Swift.Error, Equatable {
        case invalidEntries
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let workingCopies: [RegisteredWorkingCopy]
    }

    private struct LegacyDocument: Decodable {
        struct Root: Decodable {
            let id: UUID
            let path: String
            let displayName: String?
            let enabled: Bool?
        }

        let schemaVersion: Int
        let roots: [Root]
    }

    private let location: SharedLocation
    private let notifier: (any SharedChangePosting)?

    public init(location: SharedLocation, notifier: (any SharedChangePosting)? = nil) {
        self.location = location
        self.notifier = notifier
    }

    public func load() throws -> [RegisteredWorkingCopy] { try Self.readPublished(at: location) }

    public static func readPublished(at location: SharedLocation) throws -> [RegisteredWorkingCopy] {
        try SharedFiles.read(location.registryFile).map(decode) ?? []
    }

    public func loadOrImport() throws -> [RegisteredWorkingCopy] {
        if let data = try SharedFiles.read(location.registryFile) { return Self.decode(data) }
        guard let data = try SharedFiles.read(location.legacyRegistryFile),
              let document = try? JSONDecoder().decode(LegacyDocument.self, from: data),
              document.schemaVersion == 1 else { return [] }
        let imported = document.roots.filter { $0.enabled != false }.enumerated().map { order, root in
            let fallback = root.path.split(separator: "/").last.map(String.init) ?? root.path
            let name = root.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return RegisteredWorkingCopy(id: root.id, path: root.path, name: name, order: order)
        }
        guard Self.valid(imported) else { return [] }
        try save(imported)
        return imported
    }

    public func save(_ entries: [RegisteredWorkingCopy]) throws {
        try Task.checkCancellation()
        guard Self.valid(entries) else { throw Error.invalidEntries }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Document(schemaVersion: 2, workingCopies: Self.ordered(entries)))
        try location.write(data, to: location.registryFile)
        notifier?.postChange()
    }

    private static func decode(_ data: Data) -> [RegisteredWorkingCopy] {
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schemaVersion == 2, valid(document.workingCopies) else { return [] }
        return ordered(document.workingCopies)
    }

    private static func ordered(_ entries: [RegisteredWorkingCopy]) -> [RegisteredWorkingCopy] {
        entries.enumerated().sorted { lhs, rhs in
            if lhs.element.order == rhs.element.order { return lhs.offset < rhs.offset }
            return lhs.element.order < rhs.element.order
        }.map(\.element)
    }

    private static func valid(_ entries: [RegisteredWorkingCopy]) -> Bool {
        var ids: Set<UUID> = []
        var paths: Set<String> = []
        for entry in entries {
            let components = entry.path.split(separator: "/")
            guard entry.path.hasPrefix("/"), !entry.path.contains("\0"),
                  !components.contains("."), !components.contains(".."),
                  !entry.name.isEmpty, entry.order >= 0,
                  ids.insert(entry.id).inserted, paths.insert(components.joined(separator: "/")).inserted else {
                return false
            }
        }
        return true
    }
}
