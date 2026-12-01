import Darwin
import Foundation

/// Access working files through their parent descriptors. A substituted symlink,
/// directory, or hard link cannot turn a content edit into a write elsewhere.
enum SafeFileWriter {
    static func read(_ path: RelativePath, in root: URL) throws -> Data {
        try withFile(path, in: root) { _, _, source, _ in
            try contents(of: source)
        }
    }

    static func observe(_ path: RelativePath, in root: URL, limit: Int = .max) throws -> ConflictFileObservation {
        try withFile(path, in: root) { directory, name, source, original in
            let fingerprint = WorkingFileFingerprint(original)
            let bytes = fingerprint.size <= limit ? try contents(of: source) : nil
            var current = stat()
            guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_nlink == 1, WorkingFileFingerprint(current) == fingerprint else { throw changed(path) }
            return .init(path: path, bytes: bytes, fingerprint: fingerprint)
        }
    }

    static func snapshot(_ path: RelativePath, in root: URL, to target: URL) throws -> Int {
        try withFile(path, in: root) { _, _, source, original in
            if fclonefileat(source, AT_FDCWD, target.path, UInt32(CLONE_NOOWNERCOPY)) != 0 {
                let destination = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard destination >= 0 else { throw ioError(path) }
                defer { close(destination) }
                guard fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                    throw ioError(path)
                }
            }
            var current = stat()
            guard fstat(source, &current) == 0, current.st_size == original.st_size,
                  current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec else { throw changed(path) }
            return Int(original.st_size)
        }
    }

    @discardableResult
    static func replace(_ path: RelativePath, in root: URL, expected: Data, with replacement: Data,
                        fingerprint: WorkingFileFingerprint? = nil) throws -> WorkingFileFingerprint {
        try withFile(path, in: root) { directory, name, source, original in
            let seen = WorkingFileFingerprint(original)
            guard fingerprint.map({ $0 == seen }) != false, try contents(of: source) == expected else {
                throw changed(path)
            }
            let temporary = ".svndock-write-" + UUID().uuidString
            let destination = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard destination >= 0 else { throw ioError(path) }
            defer {
                close(destination)
                unlinkat(directory, temporary, 0)
            }

            let handle = FileHandle(fileDescriptor: destination, closeOnDealloc: false)
            try handle.write(contentsOf: replacement)
            guard fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0,
                  futimes(destination, nil) == 0, fsync(destination) == 0 else { throw ioError(path) }

            var current = stat()
            var written = stat()
            guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  WorkingFileFingerprint(current) == seen,
                  current.st_nlink == 1, try contents(of: source) == expected else { throw changed(path) }
            guard fstat(destination, &written) == 0 else { throw ioError(path) }
            guard renameat(directory, temporary, directory, name) == 0 else { throw ioError(path) }
            return WorkingFileFingerprint(written)
        }
    }

    private static func withFile<Value>(_ path: RelativePath, in root: URL,
                                        _ body: (Int32, String, Int32, stat) throws -> Value) throws -> Value {
        let components = path.value.split(separator: "/").map(String.init)
        guard path != .root, let name = components.last else { throw changed(path) }
        let physicalRoot = WorkingCopyEngine.physicalPath(root)
        var directory = open(physicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw changed(path) }
        defer { close(directory) }
        for component in components.dropLast() {
            let child = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw changed(path) }
            close(directory)
            directory = child
        }

        let source = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard source >= 0 else { throw changed(path) }
        defer { close(source) }
        var metadata = stat()
        guard fstat(source, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_nlink == 1 else { throw changed(path) }
        return try body(directory, name, source, metadata)
    }

    private static func contents(of descriptor: Int32) throws -> Data {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try handle.seek(toOffset: 0)
        return try handle.readToEnd() ?? Data()
    }

    private static func changed(_ path: RelativePath) -> SvnError {
        .init(kind: .changedOnDisk, paths: [path])
    }

    private static func ioError(_ path: RelativePath) -> SvnError {
        .init(kind: .other, paths: [path], detail: "file system error \(errno)")
    }
}
