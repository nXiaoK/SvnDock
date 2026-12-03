import Darwin
import Foundation

extension WorkingCopyEngine {
    /// Restores the node an update added and lays the unversioned local content over it.
    /// Local files that replace versioned ones become modifications; local-only files stay unversioned.
    /// The local content is moved aside, never copied or rewritten, and is returned to its path on failure.
    func keepLocalOverIncoming(_ path: RelativePath) async throws {
        let changed = SvnError(kind: .changedOnDisk, paths: [path])
        let components = path.value.split(separator: "/").map(String.init)
        guard let name = components.last else { throw changed }
        let parent = try ObstructionDirectory(root: copy.localPath, components: components.dropLast())
        defer { parent.close() }
        try parent.rejectNestedWorkingCopy(name, path: path)
        let incoming = try await incomingKinds(below: path)
        guard try parent.fits(name, path: path.value, incoming: incoming) else {
            throw SvnError(kind: .conflicted, paths: [path], detail: "local and incoming node kinds differ")
        }
        let aside = ".svndock-local-" + UUID().uuidString
        guard renameatx_np(parent.descriptor, name, parent.descriptor, aside, UInt32(RENAME_EXCL)) == 0
        else { throw changed }
        do {
            _ = try await client.run(.revert(paths: [path.value], depth: .infinity), in: copy, paths: [path])
            try await verifyResolved(path)
        } catch {
            var metadata = stat()
            if fstatat(parent.descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) != 0 {
                renameatx_np(parent.descriptor, aside, parent.descriptor, name, UInt32(RENAME_EXCL))
            }
            throw error
        }
        let asidePath = try RelativePath((components.dropLast() + [aside]).joined(separator: "/"))
        guard try parent.merge(aside, into: name) else {
            throw SvnError(kind: .changedOnDisk, paths: [path, asidePath],
                           detail: "local content kept beside the restored node")
        }
    }
}

extension WorkingCopyEngine {
    /// Node kinds the update recorded for the incoming addition, keyed by working copy relative path.
    fileprivate func incomingKinds(below path: RelativePath) async throws -> [String: SVNNodeKind] {
        let root = Self.physicalPath(copy.localPath) + "/"
        var kinds: [String: SVNNodeKind] = [:]
        for info in try await client.info(at: [path], in: copy, depth: .infinity) {
            let key = info.path.hasPrefix(root) ? String(info.path.dropFirst(root.count)) : info.path
            kinds[key] = info.kind
        }
        return kinds
    }
}

private struct ObstructionDirectory {
    let descriptor: Int32

    init(root: URL, components: ArraySlice<String>) throws {
        var directory = open(WorkingCopyEngine.physicalPath(root), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw SvnError(kind: .changedOnDisk) }
        for component in components {
            let child = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            Darwin.close(directory)
            guard child >= 0 else { throw SvnError(kind: .changedOnDisk) }
            directory = child
        }
        descriptor = directory
    }

    func close() { Darwin.close(descriptor) }

    func rejectNestedWorkingCopy(_ name: String, path: RelativePath) throws {
        var metadata = stat()
        guard fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        guard metadata.st_mode & S_IFMT == S_IFDIR else { return }
        let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let directory = ObstructionDirectory(descriptor: child)
        defer { directory.close() }
        if try directory.containsAdministrativeArea() { throw SvnError(kind: .changedOnDisk, paths: [path]) }
    }

    private init(descriptor: Int32) { self.descriptor = descriptor }

    private func containsAdministrativeArea() throws -> Bool {
        for (name, kind) in try entries() where kind == S_IFDIR {
            if name == ".svn" { return true }
            let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw SvnError(kind: .changedOnDisk) }
            let directory = ObstructionDirectory(descriptor: child)
            defer { directory.close() }
            if try directory.containsAdministrativeArea() { return true }
        }
        return false
    }

    /// Whether every local entry below `name` can be laid over the incoming node without leaving anything behind.
    func fits(_ name: String, path: String, incoming: [String: SVNNodeKind]) throws -> Bool {
        let local = kind(name)
        switch incoming[path] {
        case nil: return true
        case .file: return local == S_IFREG
        case .directory:
            guard local == S_IFDIR else { return false }
            let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { return false }
            let directory = ObstructionDirectory(descriptor: child)
            defer { directory.close() }
            for (entry, _) in try directory.entries() where !(try directory.fits(entry, path: path + "/" + entry, incoming: incoming)) {
                return false
            }
            return true
        case .unknown: return false
        }
    }

    /// Moves `source` onto `target`. Returns false when some entry had to stay in `source`.
    func merge(_ source: String, into target: String) throws -> Bool {
        try move(source, to: self, as: target)
    }

    private func move(_ name: String, to destination: ObstructionDirectory, as target: String) throws -> Bool {
        let (sourceKind, targetKind) = (kind(name), destination.kind(target))
        if targetKind == nil || sourceKind == S_IFREG && targetKind == S_IFREG {
            return renameat(descriptor, name, destination.descriptor, target) == 0
        }
        guard sourceKind == S_IFDIR, targetKind == S_IFDIR else { return false }
        let from = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard from >= 0 else { return false }
        let to = openat(destination.descriptor, target, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard to >= 0 else { Darwin.close(from); return false }
        let (origin, merged) = (ObstructionDirectory(descriptor: from), ObstructionDirectory(descriptor: to))
        defer { origin.close(); merged.close() }
        var complete = true
        for (child, _) in try origin.entries() where !(try origin.move(child, to: merged, as: child)) { complete = false }
        return complete && unlinkat(descriptor, name, AT_REMOVEDIR) == 0
    }

    private func kind(_ name: String) -> mode_t? {
        var metadata = stat()
        guard fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return metadata.st_mode & S_IFMT
    }

    private func entries() throws -> [(String, mode_t?)] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0, let stream = fdopendir(duplicate) else {
            if duplicate >= 0 { Darwin.close(duplicate) }
            throw SvnError(kind: .changedOnDisk)
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            if name != "." && name != ".." { names.append(name) }
        }
        return names.sorted().map { ($0, kind($0)) }
    }
}
