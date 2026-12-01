import Darwin
import Foundation

enum SharedFiles {
    enum Failure: Error { case tooLarge, notRegular }

    static func read(_ file: URL, limit: Int? = nil) throws -> Data? {
        try read(file.path, in: AT_FDCWD, limit: limit)
    }

    static func read(_ name: String, in directory: Int32, ownedBy owner: uid_t? = nil,
                     limit: Int? = nil) throws -> Data? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw posixFailure() }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixFailure() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.notRegular }
        if let owner, info.st_uid != owner { throw POSIXError(.EPERM) }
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
        let parent = open(file.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw posixFailure() }
        defer { close(parent) }
        try replace(file.lastPathComponent, in: parent, with: data)
    }

    static func replace(_ name: String, in directory: Int32, with data: Data) throws {
        let temporary = ".svndock-" + UUID().uuidString
        let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixFailure() }
        defer { unlinkat(directory, temporary, 0) }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        guard renameat(directory, temporary, directory, name) == 0 else { throw posixFailure() }
    }

    static func openOwnedDirectory(_ name: String, in parent: Int32, owner: uid_t, device: dev_t,
                                   create: Bool = false) throws -> Int32? {
        if create, mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw posixFailure() }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT, !create { return nil }
        guard fd >= 0 else { throw posixFailure() }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw posixFailure() }
            guard info.st_uid == owner, info.st_dev == device else { throw POSIXError(.EPERM) }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func remove(_ file: URL) throws {
        if unlink(file.path) != 0 && errno != ENOENT { throw posixFailure() }
    }

    static func posixFailure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
