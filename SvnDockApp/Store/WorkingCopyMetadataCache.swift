import Foundation
import SvnDockCore

/// Optional App metadata, kept separate from Finder's registration contract.
/// A cache record is usable only for the same registration and exact root.
struct WorkingCopyMetadataCache: Sendable {
    struct Record: Codable, Sendable {
        let id: UUID
        let rootPath: String
        let repositoryURL: URL?
        let repositoryRootURL: URL?
        let repositoryUUID: String?
        let revision: Int?

        init(_ copy: WorkingCopy) {
            id = copy.id
            rootPath = copy.localPath.standardizedFileURL.path
            repositoryURL = copy.repositoryURL
            repositoryRootURL = copy.repositoryRootURL
            repositoryUUID = copy.repositoryUUID
            revision = copy.revision
        }

        func applying(to copy: WorkingCopy) -> WorkingCopy {
            guard copy.id == id, copy.localPath.standardizedFileURL.path == rootPath else { return copy }
            var result = copy
            result.repositoryURL = repositoryURL
            result.repositoryRootURL = repositoryRootURL
            result.repositoryUUID = repositoryUUID
            result.revision = revision
            return result
        }
    }

    private struct Document: Codable {
        var schemaVersion = 1
        let records: [Record]
    }

    let url: URL

    func load() throws -> [UUID: Record] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        guard document.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return Dictionary(document.records.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func save(_ copies: [WorkingCopy]) throws {
        let data = try JSONEncoder().encode(Document(records: copies.map(Record.init)))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
