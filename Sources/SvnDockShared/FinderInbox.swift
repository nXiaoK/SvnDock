import Foundation

public struct FinderCommand: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case open, refresh, update, commit, compare, history, add, revert, ignore, resolve
    }

    public enum IgnoreBy: String, Codable, Sendable { case name, fileExtension }

    public let schemaVersion: Int
    public let id: UUID
    public let kind: Kind
    public let root: String
    public let paths: [String]
    public let createdAt: Date
    public let ignoreBy: IgnoreBy?

    public init(id: UUID = UUID(), kind: Kind, root: String, paths: [String], createdAt: Date = .now, ignoreBy: IgnoreBy? = nil) {
        schemaVersion = 2
        self.id = id
        self.kind = kind
        self.root = root
        self.paths = paths
        self.createdAt = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
        self.ignoreBy = ignoreBy
    }
}

public struct FinderInbox: Sendable {
    public enum Failure: Error, Equatable { case tooLarge, invalidDocument }

    public static let maximumBytes = 256 * 1024
    private let location: SharedLocation

    public init(location: SharedLocation) { self.location = location }

    public func write(_ command: FinderCommand) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(command)
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        try location.write(data, to: location.commandFile(for: command.id))
    }

    public func pendingIDs() throws -> [UUID] {
        let files: [String]
        do { files = try FileManager.default.contentsOfDirectory(atPath: location.inboxDirectory.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
        return files.sorted().compactMap { name in
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))),
                  name == id.uuidString + ".json" else { return nil }
            return id
        }
    }

    /// The main app is the only consumer. Remove the file even when decoding will fail.
    public func consume(_ id: UUID) throws -> FinderCommand? {
        let file = location.commandFile(for: id)
        let read = Result { try SharedFiles.read(file, limit: Self.maximumBytes) }
        try SharedFiles.remove(file)
        let data: Data?
        do { data = try read.get() }
        catch SharedFiles.Failure.tooLarge { throw Failure.tooLarge }
        catch { throw Failure.invalidDocument }
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let command = try? decoder.decode(FinderCommand.self, from: data), command.schemaVersion == 2,
              command.id == id, command.kind == .ignore || command.ignoreBy == nil else { throw Failure.invalidDocument }
        return command
    }
}
