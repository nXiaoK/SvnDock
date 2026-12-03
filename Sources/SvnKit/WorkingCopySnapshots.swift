import Darwin
import Foundation

extension WorkingCopyEngine {
    private static let snapshotQueue = DispatchQueue(label: "com.svndock.snapshots", qos: .utility)

    /// Clones the whole working copy, including its `.svn` administrative area, into `destination`.
    /// The destination must not exist and must be on the same APFS volume as the working copy.
    public func captureSnapshot(to destination: URL) async throws {
        try await lane.withWrite {
            _ = try await self.validateRoot()
            let source = Self.physicalPath(self.copy.localPath)
            try await Self.cloneOffPool(source, to: destination.path)
        }
    }

    /// Replaces the working copy with a fresh clone of `snapshot`. The replaced tree is left at
    /// `displaced` so the caller can discard it after the swap succeeds.
    public func restoreSnapshot(from snapshot: URL, displaced: URL) async throws {
        try await lane.withWrite {
            _ = try await self.validateRoot()
            var metadata = stat()
            guard lstat(snapshot.appendingPathComponent(".svn").path, &metadata) == 0,
                  metadata.st_mode & S_IFMT == S_IFDIR else { throw SvnError(kind: .notAWorkingCopy) }
            let root = Self.physicalPath(self.copy.localPath)
            try await Self.cloneOffPool(snapshot.path, to: displaced.path)
            guard renamex_np(displaced.path, root, UInt32(RENAME_SWAP)) == 0 else {
                let code = errno
                await Self.removeOffPool(displaced)
                throw SvnError(kind: .changedOnDisk, detail: String(cString: strerror(code)))
            }
            await self.forgetRootIdentity()
            _ = try await self.validateRoot()
        }
    }

    private static func cloneOffPool(_ source: String, to destination: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            snapshotQueue.async {
                do {
                    try Self.clone(source, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func removeOffPool(_ url: URL) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            snapshotQueue.async {
                try? FileManager.default.removeItem(at: url)
                continuation.resume()
            }
        }
    }

    private static func clone(_ source: String, to destination: String) throws {
        guard clonefile(source, destination, UInt32(CLONE_NOFOLLOW)) == 0 else {
            let code = errno
            throw SvnError(kind: code == ENOTSUP || code == EXDEV ? .other : .changedOnDisk,
                           detail: String(cString: strerror(code)))
        }
    }
}
