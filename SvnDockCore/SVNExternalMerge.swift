import CoreFoundation
import CryptoKit
import Darwin
import Foundation

public enum SVNExternalMergeError: Error, LocalizedError, Equatable, Sendable {
    case notTextConflict
    case unsafeFile
    case changed
    case previewTooLarge
    case previewRequired
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .notTextConflict: "只能在外部工具中合并普通文件的单独内容冲突，请刷新冲突列表。"
        case .unsafeFile: "合并文件已变化、包含链接或不在工作副本内，未读取或覆盖目标。"
        case .changed: "工作副本、冲突文件或合并结果已变化。未保存结果，请重新准备并检查合并。"
        case .previewTooLarge: "合并文件或差异超过 8 MiB 预览上限，无法在应用中确认保存。请使用外部工具手动检查。"
        case .previewRequired: "请先预览本次合并结果，再明确保存到工作副本。"
        case .unavailable: "无法安全准备或保存外部合并文件，请检查文件权限并重试。"
        }
    }
}

/// Only these private temporary URLs are passed to the external tool. The
/// service retains this complete value and accepts only its opaque ID back.
public struct SVNExternalMergeSession: Identifiable, Sendable {
    public let id: UUID
    public let workingCopyID: UUID
    public let relativePath: String
    public let baseURL: URL
    public let mineURL: URL
    public let theirsURL: URL
    public let workingURL: URL
    public let resultURL: URL
    fileprivate let copy: WorkingCopy
    fileprivate let root: MergeRootIdentity
    fileprivate let directory: URL
    fileprivate let directoryIdentity: MergeFileIdentity
    fileprivate let sourcePaths: [String]
    fileprivate let sourceFingerprints: [MergeFingerprint]
    fileprivate let rootRepositoryURL: URL
    fileprivate let targetURL: URL
    fileprivate let repositoryUUID: String
    fileprivate let conflictFiles: SVNTextConflictFiles
    fileprivate let mimeType: String?
}

public struct SVNExternalMergePreview: Sendable {
    public let sessionID: UUID
    public let text: String
    public let diffText: String
    public let encoding: SVNTextEncoding
    public var hasChanges: Bool { !diffText.isEmpty }
    fileprivate let resultFingerprint: MergeFingerprint
}

/// File I/O is isolated on a utility queue. Callers hold the working-copy
/// scheduler and cross-process lease around prepare/apply, and hold the registry
/// ownership lock around apply so a retired UUID cannot pass the write fence.
public enum SVNExternalMerge {
    public static func prepare(relativePath: String, in copy: WorkingCopy,
                               status: StatusEntry, info: SVNInfo, rootInfo: SVNInfo,
                               mimeType: String? = nil) async throws -> SVNExternalMergeSession {
        try await MergeIO.run { cancellation in
            try validate(status: status, info: info, rootInfo: rootInfo, copy: copy, relativePath: relativePath)
            try validateTextMIMEType(mimeType)
            guard let conflict = info.textConflictFiles, let repositoryUUID = info.repositoryUUID,
                  let rootURL = rootInfo.url, let targetURL = info.url else { throw SVNExternalMergeError.notTextConflict }
            let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
            let target = try resolver.relativePath(relativePath)
            let paths = try [target, conflict.basePath, conflict.minePath, conflict.theirsPath].map { try resolver.relativePath($0) }
            guard target != ".", Set(paths).count == 4 else { throw SVNExternalMergeError.unsafeFile }
            let root = try MergeRootIdentity.open(copy.localPath)
            defer { close(root.descriptor) }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-merge-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            var succeeded = false
            defer { if !succeeded { try? FileManager.default.removeItem(at: directory) } }
            let workspace = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard workspace >= 0 else { throw SVNExternalMergeError.unsafeFile }
            defer { close(workspace) }
            let workspaceIdentity = try MergeFileIdentity.read(workspace)
            guard workspaceIdentity.uid == geteuid(), workspaceIdentity.mode & 0o077 == 0 else { throw SVNExternalMergeError.unsafeFile }
            let names = ["working.txt", "base.txt", "mine.txt", "theirs.txt"]
            var fingerprints: [MergeFingerprint] = []
            for (path, name) in zip(paths, names) {
                let source = try openFile(path, under: root.descriptor)
                defer { close(source) }
                let destination = openat(workspace, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard destination >= 0 else { throw SVNExternalMergeError.unavailable }
                defer { close(destination) }
                let captured = try fingerprint(source, copyingTo: destination, cancellation: cancellation)
                fingerprints.append(captured)
                guard fchmod(destination, 0o400) == 0 else { throw SVNExternalMergeError.unavailable }
                let clone = try openFile(name, under: workspace)
                defer { close(clone) }
                let bytes = try readPreview(clone)
                guard Data(SHA256.hash(data: bytes)) == captured.digest else { throw SVNExternalMergeError.changed }
                _ = try decodeText(bytes)
            }
            let working = try openFile("working.txt", under: workspace)
            defer { close(working) }
            let result = openat(workspace, "result.txt", O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard result >= 0 else { throw SVNExternalMergeError.unavailable }
            defer { close(result) }
            _ = try fingerprint(working, copyingTo: result, cancellation: cancellation)
            succeeded = true
            return SVNExternalMergeSession(id: UUID(), workingCopyID: copy.id, relativePath: target,
                baseURL: directory.appendingPathComponent("base.txt"), mineURL: directory.appendingPathComponent("mine.txt"),
                theirsURL: directory.appendingPathComponent("theirs.txt"), workingURL: directory.appendingPathComponent("working.txt"),
                resultURL: directory.appendingPathComponent("result.txt"), copy: copy, root: root.identity,
                directory: directory, directoryIdentity: workspaceIdentity, sourcePaths: paths,
                sourceFingerprints: fingerprints, rootRepositoryURL: rootURL, targetURL: targetURL,
                repositoryUUID: repositoryUUID, conflictFiles: conflict, mimeType: mimeType)
        }
    }

    public static func preview(_ session: SVNExternalMergeSession) async throws -> SVNExternalMergePreview {
        let snapshot = try await MergeIO.run { cancellation -> (SVNDecodedText, MergeFingerprint, Data) in
            let workspace = try openWorkspace(session)
            defer { close(workspace) }
            let result = try openFile("result.txt", under: workspace)
            defer { close(result) }
            guard try MergeFileIdentity.read(result).size <= 8 * 1_024 * 1_024 else { throw SVNExternalMergeError.previewTooLarge }
            let resultFingerprint = try fingerprint(result, cancellation: cancellation)
            let data = try readPreview(result)
            guard try MergeFileIdentity.read(result) == resultFingerprint.identity,
                  Data(SHA256.hash(data: data)) == resultFingerprint.digest else { throw SVNExternalMergeError.changed }
            let working = try openFile("working.txt", under: workspace)
            defer { close(working) }
            let baseline = try readPreview(working)
            guard Data(SHA256.hash(data: baseline)) == session.sourceFingerprints[0].digest else { throw SVNExternalMergeError.changed }
            return (try decodeText(data), resultFingerprint, baseline)
        }
        // Materialize the validated bytes in runner-owned private input files,
        // so the external tool's workspace paths are never followed by diff.
        let result: ProcessResult
        do {
            result = try await ProcessRunner().run(ProcessInvocation(executableURL: URL(fileURLWithPath: "/usr/bin/diff"),
                arguments: ["-u", "-L", "合并前", "-L", "合并结果", "--", "", ""],
                argumentFiles: [.init(argumentIndex: 6, contents: snapshot.2),
                                .init(argumentIndex: 7, contents: snapshot.0.originalData)],
                outputByteLimit: 8 * 1_024 * 1_024))
        } catch ProcessRunnerError.outputLimitExceeded {
            throw SVNExternalMergeError.previewTooLarge
        }
        guard result.terminationReason == .exit, result.terminationStatus == 0 || result.terminationStatus == 1 else {
            throw SVNExternalMergeError.unavailable
        }
        return .init(sessionID: session.id, text: snapshot.0.text,
                     diffText: try SVNTextDecoder.decodeDiff(result.standardOutput).text, encoding: snapshot.0.encoding,
                     resultFingerprint: snapshot.1)
    }

    public static func apply(_ session: SVNExternalMergeSession, reviewed preview: SVNExternalMergePreview,
                             status: StatusEntry, info: SVNInfo, rootInfo: SVNInfo,
                             mimeType: String? = nil) async throws {
        try await MergeIO.run { cancellation in
            guard preview.sessionID == session.id else { throw SVNExternalMergeError.previewRequired }
            guard mimeType == session.mimeType else { throw SVNExternalMergeError.changed }
            try validate(status: status, info: info, rootInfo: rootInfo, copy: session.copy, relativePath: session.relativePath)
            guard let conflict = info.textConflictFiles,
                  zip([conflict.basePath, conflict.minePath, conflict.theirsPath],
                      [session.conflictFiles.basePath, session.conflictFiles.minePath, session.conflictFiles.theirsPath])
                    .allSatisfy({ $0.utf8.elementsEqual($1.utf8) }),
                  info.repositoryUUID == session.repositoryUUID, rootInfo.repositoryUUID == session.repositoryUUID,
                  info.url == session.targetURL, rootInfo.url == session.rootRepositoryURL else { throw SVNExternalMergeError.changed }
            let root = try MergeRootIdentity.open(session.copy.localPath)
            defer { close(root.descriptor) }
            guard root.identity == session.root else { throw SVNExternalMergeError.changed }
            let workspace = try openWorkspace(session)
            defer { close(workspace) }
            let result = try openFile("result.txt", under: workspace)
            defer { close(result) }
            guard try fingerprint(result, cancellation: cancellation) == preview.resultFingerprint else { throw SVNExternalMergeError.changed }
            for (path, expected) in zip(session.sourcePaths, session.sourceFingerprints) {
                let file = try openFile(path, under: root.descriptor)
                defer { close(file) }
                guard try fingerprint(file, cancellation: cancellation) == expected else { throw SVNExternalMergeError.changed }
            }
            // The immutable tool inputs must also retain their captured bytes.
            for (name, expected) in zip(["working.txt", "base.txt", "mine.txt", "theirs.txt"], session.sourceFingerprints) {
                let file = try openFile(name, under: workspace)
                defer { close(file) }
                guard try fingerprint(file, cancellation: cancellation).digest == expected.digest else { throw SVNExternalMergeError.changed }
            }
            let target = try openFile(session.relativePath, under: root.descriptor)
            defer { close(target) }
            let parent = try openParent(session.relativePath, under: root.descriptor)
            defer { close(parent.descriptor) }
            let temporaryName = ".svndock-merge-\(UUID().uuidString).tmp"
            let temporary = openat(parent.descriptor, temporaryName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard temporary >= 0 else { throw SVNExternalMergeError.unavailable }
            defer { close(temporary); unlinkat(parent.descriptor, temporaryName, 0) }
            let copied = try fingerprint(result, copyingTo: temporary, cancellation: cancellation)
            guard copied == preview.resultFingerprint else { throw SVNExternalMergeError.changed }
            guard fcopyfile(target, temporary, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw SVNExternalMergeError.unavailable
            }
            try removeObsoleteEncodingHint(from: temporary, for: preview.encoding)
            var now = timeval()
            guard gettimeofday(&now, nil) == 0 else { throw SVNExternalMergeError.unavailable }
            var times = [now, now]
            guard futimes(temporary, &times) == 0, fsync(temporary) == 0 else { throw SVNExternalMergeError.unavailable }
            let current = try openFile(session.relativePath, under: root.descriptor)
            defer { close(current) }
            guard try fingerprint(current, cancellation: cancellation) == session.sourceFingerprints[0] else {
                throw SVNExternalMergeError.changed
            }
            let liveRoot = try MergeRootIdentity.open(session.copy.localPath)
            defer { close(liveRoot.descriptor) }
            guard liveRoot.identity == session.root else { throw SVNExternalMergeError.changed }
            try cancellation.check()
            guard renameat(parent.descriptor, temporaryName, parent.descriptor, parent.name) == 0 else {
                throw SVNExternalMergeError.unavailable
            }
            // No cancellation error after the write fence: the result is known
            // to be saved. SVN conflict state remains unchanged for review.
        }
    }

    public static func discard(_ session: SVNExternalMergeSession) {
        guard let workspace = try? openWorkspace(session) else { return }
        close(workspace)
        try? FileManager.default.removeItem(at: session.directory)
    }

    private static func validateTextMIMEType(_ value: String?) throws {
        guard let value else { return }
        let mediaType = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Match SVN's binary classification, including its two text image formats.
        guard (mediaType.hasPrefix("text/") && mediaType.count > 5)
                || mediaType == "image/x-xbitmap" || mediaType == "image/x-xpixmap" else {
            throw SVNExternalMergeError.notTextConflict
        }
    }

    private static func decodeText(_ data: Data) throws -> SVNDecodedText {
        if let decoded = try? SVNTextDecoder.decode(data, encoding: .utf8) { return decoded }
        return try SVNTextDecoder.decode(data, encoding: .gb18030)
    }

    private static func removeObsoleteEncodingHint(from descriptor: Int32, for encoding: SVNTextEncoding) throws {
        let name = "com.apple.TextEncoding"
        let size = fgetxattr(descriptor, name, nil, 0, 0, 0)
        if size < 0 {
            guard errno == ENOATTR else { throw SVNExternalMergeError.unavailable }
            return
        }
        var matches = false
        if size > 0 && size <= 1_024 {
            var bytes = [UInt8](repeating: 0, count: size)
            guard fgetxattr(descriptor, name, &bytes, bytes.count, 0, 0) == size else {
                throw SVNExternalMergeError.unavailable
            }
            if let value = String(data: Data(bytes), encoding: .utf8) {
                let hint = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                let expected = encoding == .utf8 ? CFStringBuiltInEncodings.UTF8.rawValue
                    : CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                matches = CFStringConvertIANACharSetNameToEncoding(String(hint[0]) as CFString) == expected
                    && (hint.count == 1 || UInt32(hint[1]) == expected)
            }
        }
        // Even an ASCII original can carry a legacy encoding hint. Validate
        // the actual copied hint against the reviewed output, not just the
        // encoding guessed from the original bytes. Preserve other metadata.
        if !matches, fremovexattr(descriptor, name, 0) != 0, errno != ENOATTR {
            throw SVNExternalMergeError.unavailable
        }
    }

    private static func validate(status: StatusEntry, info: SVNInfo, rootInfo: SVNInfo, copy: WorkingCopy, relativePath: String) throws {
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        let target = try resolver.relativePath(relativePath)
        guard try resolver.relativePath(status.path).utf8.elementsEqual(target.utf8),
              try resolver.relativePath(info.path).utf8.elementsEqual(target.utf8) else { throw SVNExternalMergeError.changed }
        guard status.status == .conflicted, !status.isTreeConflicted, status.propertyStatus != .conflicted,
              status.isFileExternal != true, info.kind == .file, rootInfo.kind == .directory, info.textConflictFiles != nil,
              let uuid = info.repositoryUUID, uuid == rootInfo.repositoryUUID,
              info.repositoryRootURL == rootInfo.repositoryRootURL,
              info.workingCopyRootURL?.resolvingSymlinksInPath().standardizedFileURL == copy.localPath.resolvingSymlinksInPath().standardizedFileURL,
              rootInfo.workingCopyRootURL?.resolvingSymlinksInPath().standardizedFileURL == copy.localPath.resolvingSymlinksInPath().standardizedFileURL else {
            throw SVNExternalMergeError.notTextConflict
        }
        if let expected = copy.repositoryUUID, expected != rootInfo.repositoryUUID { throw SVNExternalMergeError.changed }
        if let expected = copy.repositoryURL, expected != rootInfo.url { throw SVNExternalMergeError.changed }
    }

    private static func openWorkspace(_ session: SVNExternalMergeSession) throws -> Int32 {
        let descriptor = open(session.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw SVNExternalMergeError.unsafeFile }
        do {
            let identity = try MergeFileIdentity.read(descriptor)
            guard identity.device == session.directoryIdentity.device, identity.inode == session.directoryIdentity.inode,
                  identity.uid == geteuid(), identity.mode & 0o077 == 0 else { throw SVNExternalMergeError.unsafeFile }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private static func openParent(_ path: String, under root: Int32) throws -> (descriptor: Int32, name: String) {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.hasPrefix("/"), !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0 != ".svn" && !$0.contains("\0") }) else {
            throw SVNExternalMergeError.unsafeFile
        }
        var descriptor = dup(root)
        guard descriptor >= 0 else { throw SVNExternalMergeError.unavailable }
        for component in components.dropLast() {
            let child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(descriptor)
            guard child >= 0 else { throw SVNExternalMergeError.unsafeFile }
            descriptor = child
        }
        return (descriptor, components.last!)
    }

    private static func openFile(_ path: String, under root: Int32) throws -> Int32 {
        let parent = try openParent(path, under: root)
        defer { close(parent.descriptor) }
        let descriptor = openat(parent.descriptor, parent.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw SVNExternalMergeError.unsafeFile }
        do {
            let identity = try MergeFileIdentity.read(descriptor)
            guard identity.mode & mode_t(S_IFMT) == mode_t(S_IFREG), identity.links == 1 else { throw SVNExternalMergeError.unsafeFile }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private static func fingerprint(_ source: Int32, copyingTo destination: Int32? = nil,
                                    cancellation: MergeIOCancellation) throws -> MergeFingerprint {
        let before = try MergeFileIdentity.read(source)
        guard before.size <= 8 * 1_024 * 1_024 else { throw SVNExternalMergeError.previewTooLarge }
        guard lseek(source, 0, SEEK_SET) >= 0 else { throw SVNExternalMergeError.unavailable }
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var totalBytes = 0
        while true {
            try cancellation.check()
            let count = Darwin.read(source, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw SVNExternalMergeError.unavailable }
            totalBytes += count
            guard totalBytes <= 8 * 1_024 * 1_024 else { throw SVNExternalMergeError.previewTooLarge }
            let bytes = Data(buffer.prefix(count))
            guard !bytes.contains(where: { $0 == 0 || ($0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 && $0 != 12) }) else {
                throw SVNExternalMergeError.notTextConflict
            }
            digest.update(data: bytes)
            if let destination {
                try bytes.withUnsafeBytes { raw in
                    var written = 0
                    while written < raw.count {
                        let count = Darwin.write(destination, raw.baseAddress!.advanced(by: written), raw.count - written)
                        if count > 0 { written += count }
                        else if count < 0 && errno == EINTR { continue }
                        else { throw SVNExternalMergeError.unavailable }
                    }
                }
            }
        }
        guard try MergeFileIdentity.read(source) == before else { throw SVNExternalMergeError.changed }
        return .init(identity: before, digest: Data(digest.finalize()))
    }

    private static func readPreview(_ descriptor: Int32) throws -> Data {
        guard lseek(descriptor, 0, SEEK_SET) >= 0 else { throw SVNExternalMergeError.unavailable }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let limit = 8 * 1_024 * 1_024
        while data.count <= limit {
            let count = Darwin.read(descriptor, &buffer, min(buffer.count, limit + 1 - data.count))
            if count == 0 { return data }
            if count < 0 { if errno == EINTR { continue }; throw SVNExternalMergeError.unavailable }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw SVNExternalMergeError.previewTooLarge
    }
}

fileprivate struct MergeFileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let mode: mode_t
    let uid: uid_t
    let gid: gid_t
    let links: nlink_t
    let size: off_t
    let modified: timespec
    let changed: timespec

    static func read(_ descriptor: Int32) throws -> Self {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { throw SVNExternalMergeError.unavailable }
        return .init(device: metadata.st_dev, inode: metadata.st_ino, mode: metadata.st_mode,
                     uid: metadata.st_uid, gid: metadata.st_gid, links: metadata.st_nlink, size: metadata.st_size,
                     modified: metadata.st_mtimespec, changed: metadata.st_ctimespec)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.mode == rhs.mode && lhs.uid == rhs.uid
            && lhs.gid == rhs.gid && lhs.links == rhs.links && lhs.size == rhs.size
            && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
            && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
    }
}

fileprivate struct MergeFingerprint: Equatable, Sendable {
    let identity: MergeFileIdentity
    let digest: Data
}

fileprivate struct MergeRootIdentity: Equatable, Sendable {
    let path: String
    let device: dev_t
    let inode: ino_t

    static func open(_ url: URL) throws -> (descriptor: Int32, identity: Self) {
        let physical = url.resolvingSymlinksInPath().standardizedFileURL.path
        let descriptor = Darwin.open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw SVNExternalMergeError.unsafeFile }
        do {
            let metadata = try MergeFileIdentity.read(descriptor)
            return (descriptor, .init(path: physical, device: metadata.device, inode: metadata.inode))
        } catch { close(descriptor); throw error }
    }
}

private final class MergeIOCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
    }
}

private enum MergeIO {
    static func run<Value: Sendable>(_ operation: @escaping @Sendable (MergeIOCancellation) throws -> Value) async throws -> Value {
        let cancellation = MergeIOCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try operation(cancellation) })
                }
            }
        } onCancel: { cancellation.cancel() }
    }
}
