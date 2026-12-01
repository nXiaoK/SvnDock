import Darwin
import Foundation
import SvnKit

struct CompareTarget: Sendable, Equatable {
    enum Kind: Sendable { case file, directory, unknown }

    let row: ChangeRow
    let localStatus: SVNStatus
    let isCopied: Bool
    let kind: Kind
    let hasBase: Bool
    let hasWorking: Bool
    let propertiesOnly: Bool
    let changedProperties: Bool
    let checkMIME: Bool
    let baseRevision: Int?
    let baseModified: Date?

    init(row: ChangeRow, entry: StatusEntry, nature: ChangeNature?) {
        self.row = row
        localStatus = entry.status
        isCopied = entry.isCopied
        kind = row.isDirectory ? .directory : entry.kind == .file ? .file : .unknown
        hasBase = (entry.revision ?? -1) >= 0 && ![.added, .unversioned, .ignored].contains(entry.status)
        hasWorking = ![.deleted, .missing].contains(entry.status)
        changedProperties = [.modified, .conflicted].contains(entry.propertyStatus)
        propertiesOnly = changedProperties && ([.normal, .none].contains(entry.status) || nature == .propertiesOnly)
        checkMIME = ![.unversioned, .ignored].contains(entry.status)
            && ![ChangeNature.content, .whitespaceOnly, .lineEndingsOnly].contains(nature)
        baseRevision = hasBase ? entry.revision : nil
        baseModified = hasBase ? entry.lastCommit?.date : nil
    }
}

public struct ComparedFile: Sendable {
    public let bytes: Data?
    public let byteCount: Int
    public let modifiedAt: Date?
}

public struct ComparedProperty: Sendable, Equatable, Identifiable {
    public enum Value: Sendable, Equatable { case text(String), binary(Data) }

    public var id: String { name }
    public let name: String
    public let base: Value?
    public let working: Value?

    static func pairing(_ before: [SVNProperty], _ after: [SVNProperty]) -> [Self] {
        func values(_ properties: [SVNProperty]) -> [String: Value] {
            Dictionary(properties.map { property in
                (property.name, property.binaryValue.map(Value.binary) ?? .text(property.value))
            }, uniquingKeysWith: { first, _ in first })
        }
        let base = values(before)
        let working = values(after)
        return Set(base.keys).union(working.keys).sorted().map { .init(name: $0, base: base[$0], working: working[$0]) }
    }
}

public struct ComparedDirectory: Sendable, Equatable {
    public let changedItems: Int
    public let properties: [ComparedProperty]
}

protocol ContentReading: Sendable {
    func readBase(_ target: CompareTarget, limit: Int?) async throws -> ComparedFile
    func readKind(_ path: ChangePath) async throws -> CompareTarget.Kind
    func readDescendantCount(_ path: ChangePath) async throws -> Int
    func readProperties(_ target: CompareTarget, mimeOnly: Bool) async throws -> [ComparedProperty]
    func readPatch(_ path: ChangePath) async throws -> Data
}

enum CompareReadError: Error {
    case fileUnavailable, changedOnDisk, cannotEncodeHunk
}

struct CompareFileOnDisk {
    let url: URL
    let fingerprint: WorkingFileFingerprint

    init(root: URL, path: ChangePath) throws {
        _ = try RelativePath(path.value)
        let file = root.appendingPathComponent(path.value)
        let directory = file.deletingLastPathComponent().resolvingSymlinksInPath()
        guard SVNPath.contains(directory.path, under: root.resolvingSymlinksInPath().path) else {
            throw CompareReadError.fileUnavailable
        }
        url = directory.appendingPathComponent(file.lastPathComponent)
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { throw CompareReadError.fileUnavailable }
        fingerprint = WorkingFileFingerprint(metadata)
    }

    func read(limit: Int?) throws -> ComparedFile {
        let bytes: Data?
        if let limit, fingerprint.size > limit {
            bytes = nil
        } else if fingerprint.isSymbolicLink {
            let destination = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            var current = stat()
            guard lstat(url.path, &current) == 0, WorkingFileFingerprint(current) == fingerprint else {
                throw CompareReadError.changedOnDisk
            }
            bytes = Data(("link " + destination).utf8)
        } else {
            guard fingerprint.isRegularFile else { throw CompareReadError.fileUnavailable }
            let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw CompareReadError.fileUnavailable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var current = stat()
            guard fstat(descriptor, &current) == 0, WorkingFileFingerprint(current) == fingerprint else {
                throw CompareReadError.changedOnDisk
            }
            let read = if let limit { try handle.read(upToCount: limit + 1) } else { try handle.readToEnd() }
            guard fstat(descriptor, &current) == 0, WorkingFileFingerprint(current) == fingerprint else {
                throw CompareReadError.changedOnDisk
            }
            bytes = read ?? Data()
        }
        return ComparedFile(bytes: bytes, byteCount: bytes?.count ?? fingerprint.size,
                            modifiedAt: fingerprint.modifiedAt)
    }
}
