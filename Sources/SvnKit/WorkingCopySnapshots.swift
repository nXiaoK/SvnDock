import Darwin
import Foundation

extension WorkingCopyEngine {
    /// Clones the whole working copy, including its `.svn` administrative area, into `destination`.
    /// The destination must not exist and must be on the same APFS volume as the working copy.
    public func captureSnapshot(to destination: URL) async throws {
        try await lane.withWrite {
            _ = try await self.validateRoot()
            try Self.clone(Self.physicalPath(self.copy.localPath), to: destination.path)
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
            try Self.clone(snapshot.path, to: displaced.path)
            guard renamex_np(displaced.path, root, UInt32(RENAME_SWAP)) == 0 else {
                let code = errno
                try? FileManager.default.removeItem(at: displaced)
                throw SvnError(kind: .changedOnDisk, detail: String(cString: strerror(code)))
            }
            await self.forgetRootIdentity()
            _ = try await self.validateRoot()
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
