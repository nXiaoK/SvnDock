import Darwin
import Foundation

/// Captures paths predicted by the same revision update will use. Keep file bytes
/// on disk so selecting a row can read its two versions on demand.
struct WorkingCopyUpdateCapture: Sendable {
    let directory: URL
    let root: URL

    func prepare(paths: [RelativePath]) throws -> [RelativePath: UpdatedFileVersion] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var versions: [RelativePath: UpdatedFileVersion] = [:]
        for path in paths {
            try Task.checkCancellation()
            if versions[path] == nil { versions[path] = capture(path) }
        }
        return versions
    }

    func finish(_ result: UpdateResult, before: [RelativePath: UpdatedFileVersion]) -> UpdateResult {
        var comparisons: [RelativePath: UpdatedFileComparison] = [:]
        for item in result.items where comparisons[item.path] == nil {
            // A restoration can be absent from the repository diff. SVN restores missing nodes only.
            let prior = before[item.path] ?? (item.action == .restored ? .absent : .unavailable)
            comparisons[item.path] = .init(before: prior, after: capture(item.path))
        }
        for (path, version) in before where comparisons[path] == nil {
            if case .file(let id, _, _) = version { try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString)) }
        }
        return .init(revision: result.revision, items: result.items, comparisons: comparisons)
    }

    private func capture(_ path: RelativePath) -> UpdatedFileVersion {
        guard path != .root else { return .directory }
        let file = root.appendingPathComponent(path.value)
        let parent = WorkingCopyEngine.physicalPath(file.deletingLastPathComponent())
        guard SVNPath.contains(parent, under: WorkingCopyEngine.physicalPath(root)) else { return .unavailable }
        var metadata = stat()
        guard lstat(file.path, &metadata) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .absent : .unavailable
        }

        let id = UUID()
        let target = directory.appendingPathComponent(id.uuidString)
        let modifiedAt = Date(timeIntervalSince1970: Double(metadata.st_mtimespec.tv_sec)
                             + Double(metadata.st_mtimespec.tv_nsec) / 1e9)
        do {
            switch metadata.st_mode & S_IFMT {
            case S_IFDIR:
                return .directory
            case S_IFLNK:
                let link = try FileManager.default.destinationOfSymbolicLink(atPath: file.path)
                let data = Data(("link " + link).utf8)
                try data.write(to: target, options: .atomic)
                return .file(id: id, byteCount: data.count, modifiedAt: modifiedAt)
            case S_IFREG:
                let size = try SafeFileWriter.snapshot(path, in: root, to: target)
                return .file(id: id, byteCount: size, modifiedAt: modifiedAt)
            default:
                return .unavailable
            }
        } catch {
            try? FileManager.default.removeItem(at: target)
            return .unavailable
        }
    }
}
