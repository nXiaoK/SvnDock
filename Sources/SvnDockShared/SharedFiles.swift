import Darwin
import Foundation

enum SharedFiles {
    enum Failure: Error { case tooLarge, notRegular }

    static func read(_ file: URL, limit: Int? = nil) throws -> Data? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw posixFailure() }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixFailure() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.notRegular }
        if let limit {
            guard info.st_size <= limit else { throw Failure.tooLarge }
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw Failure.tooLarge }
            return data
        }
        return try handle.readToEnd() ?? Data()
    }

    static func makePrivateDirectory(_ directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posixFailure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixFailure() }
        if info.st_mode & 0o777 != 0o700 {
            guard fchmod(fd, 0o700) == 0 else { throw posixFailure() }
        }
    }

    static func replace(_ file: URL, with data: Data) throws {
        var template = Array(file.deletingLastPathComponent().appendingPathComponent(".svndock-XXXXXXXX").path.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw posixFailure() }
        let temporary = String(decoding: template.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        defer { unlink(temporary) }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        guard rename(temporary, file.path) == 0 else { throw posixFailure() }
    }

    static func remove(_ file: URL) throws {
        if unlink(file.path) != 0 && errno != ENOENT { throw posixFailure() }
    }

    private static func posixFailure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
