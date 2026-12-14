import Darwin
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
        case invalidLegacyRegistry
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
        return try importLegacy()
    }

    private func importLegacy() throws -> [RegisteredWorkingCopy] {
        guard let data = try SharedFiles.read(location.legacyRegistryFile),
              let imported = Self.decodeLegacy(data), Self.valid(imported) else { return [] }
        try save(imported)
        return imported
    }

    public func loadForStartup(identity: SvnDockIdentity?) throws -> (copies: [RegisteredWorkingCopy], archive: LegacySharedArchive.Report?) {
        guard let identity, LegacySharedArchive.isEnabled(for: identity) else {
            let existing = try Self.existingRegistry(SharedFiles.read(location.registryFile))
            return (try existing ?? importLegacy(), nil)
        }
        return try LegacySharedArchive(location: location).run(identity: identity) { root, device, data in
            try self.mergeLegacy(data, in: root, device: device)
        }
    }

    public func save(_ entries: [RegisteredWorkingCopy]) throws {
        // A newer version may have replaced the registry since this app started.
        _ = try Self.existingRegistry(SharedFiles.read(location.registryFile))
        try location.write(Self.encode(entries), to: location.registryFile)
        notifier?.postChange()
    }

    private static func encode(_ entries: [RegisteredWorkingCopy]) throws -> Data {
        try Task.checkCancellation()
        guard Self.valid(entries) else { throw Error.invalidEntries }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Document(schemaVersion: 2, workingCopies: ordered(entries)))
    }

    private func mergeLegacy(_ data: Data?, in root: Int32, device: dev_t) throws -> [RegisteredWorkingCopy] {
        let owner = geteuid()
        let shared = try SharedFiles.openOwnedDirectory("Shared", in: root, owner: owner, device: device)
        defer { if let shared { close(shared) } }
        let published = try shared.flatMap { try SharedFiles.read("registry.json", in: $0, ownedBy: owner) }
        let existing = try Self.existingRegistry(published)
        guard let data else { return existing ?? [] }
        guard let legacy = Self.decodeLegacy(data), legacy.allSatisfy({ Self.valid([$0]) }) else {
            throw Error.invalidLegacyRegistry
        }
        var merged = existing ?? []
        var paths = Set(merged.map { Self.pathKey($0.path) })
        var ids = Set(merged.map(\.id))
        for entry in legacy where paths.insert(Self.pathKey(entry.path)).inserted {
            var id = entry.id
            while !ids.insert(id).inserted { id = UUID() }
            merged.append(.init(id: id, path: entry.path, name: entry.name, order: 0))
        }
        guard existing?.count != merged.count else { return merged }
        merged = merged.enumerated().map { order, entry in
            .init(id: entry.id, path: entry.path, name: entry.name, order: order)
        }
        let file = try Self.encode(merged)
        guard let destination = try shared ?? SharedFiles.openOwnedDirectory("Shared", in: root, owner: owner, device: device, create: true)
        else { throw POSIXError(.ENOENT) }
        defer { if shared == nil { close(destination) } }
        try SharedFiles.replace("registry.json", in: destination, with: file)
        notifier?.postChange()
        return merged
    }

    private static func decode(_ data: Data) -> [RegisteredWorkingCopy] {
        decodeDocument(data) ?? []
    }

    private static func existingRegistry(_ data: Data?) throws -> [RegisteredWorkingCopy]? {
        guard let data else { return nil }
        guard let entries = decodeDocument(data) else { throw Error.invalidEntries }
        return entries
    }

    private static func decodeDocument(_ data: Data) -> [RegisteredWorkingCopy]? {
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schemaVersion == 2, valid(document.workingCopies) else { return nil }
        return ordered(document.workingCopies)
    }

    private static func decodeLegacy(_ data: Data) -> [RegisteredWorkingCopy]? {
        guard let document = try? JSONDecoder().decode(LegacyDocument.self, from: data),
              document.schemaVersion == 1 else { return nil }
        return document.roots.filter { $0.enabled != false }.enumerated().map { order, root in
            let fallback = root.path.split(separator: "/").last.map(String.init) ?? root.path
            let name = root.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return RegisteredWorkingCopy(id: root.id, path: root.path, name: name, order: order)
        }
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
                  ids.insert(entry.id).inserted, paths.insert(pathKey(entry.path)).inserted else {
                return false
            }
        }
        return true
    }

    private static func pathKey(_ path: String) -> String { path.split(separator: "/").joined(separator: "/") }
}
