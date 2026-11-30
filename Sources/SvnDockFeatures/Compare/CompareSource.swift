import Darwin
import Foundation
import SvnKit

struct CompareTarget: Sendable, Equatable {
    enum Kind: Sendable { case file, directory, unknown }

    let row: ChangeRow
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
        kind = row.isDirectory ? .directory : entry.kind == .file ? .file : .unknown
        hasBase = entry.revision != nil && ![.added, .unversioned, .ignored].contains(entry.status)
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
    case fileUnavailable, changedOnDisk
}

struct CompareFileOnDisk {
    struct Fingerprint: Equatable, Sendable {
        let size: Int
        let seconds: Int
        let nanoseconds: Int
        let device: Int32
        let inode: UInt64
        let kind: mode_t

        init(_ metadata: stat) {
            size = Int(metadata.st_size)
            seconds = metadata.st_mtimespec.tv_sec
            nanoseconds = metadata.st_mtimespec.tv_nsec
            device = metadata.st_dev
            inode = metadata.st_ino
            kind = metadata.st_mode & S_IFMT
        }

        var modifiedAt: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9) }
    }

    let url: URL
    let fingerprint: Fingerprint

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
        fingerprint = Fingerprint(metadata)
    }

    func read(limit: Int?) throws -> ComparedFile {
        let bytes: Data?
        if let limit, fingerprint.size > limit {
            bytes = nil
        } else if fingerprint.kind == S_IFLNK {
            let destination = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            var current = stat()
            guard lstat(url.path, &current) == 0, Fingerprint(current) == fingerprint else {
                throw CompareReadError.changedOnDisk
            }
            bytes = Data(("link " + destination).utf8)
        } else {
            guard fingerprint.kind == S_IFREG else { throw CompareReadError.fileUnavailable }
            let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw CompareReadError.fileUnavailable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var current = stat()
            guard fstat(descriptor, &current) == 0, Fingerprint(current) == fingerprint else {
                throw CompareReadError.changedOnDisk
            }
            let read = if let limit { try handle.read(upToCount: limit + 1) } else { try handle.readToEnd() }
            guard fstat(descriptor, &current) == 0, Fingerprint(current) == fingerprint else {
                throw CompareReadError.changedOnDisk
            }
            bytes = read ?? Data()
        }
        return ComparedFile(bytes: bytes, byteCount: bytes?.count ?? fingerprint.size,
                            modifiedAt: fingerprint.modifiedAt)
    }
}
