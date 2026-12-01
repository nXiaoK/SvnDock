import Darwin
import Foundation

public struct SharedLocation: Sendable {
    public let directory: URL
    public let legacyRegistryFile: URL

    public init(paths: AppPaths) {
        directory = paths.applicationSupport.appendingPathComponent("Shared", isDirectory: true)
        legacyRegistryFile = paths.applicationSupport.appendingPathComponent("registered-roots.json", isDirectory: false)
    }

    public static func standard() -> Self { Self(paths: .standard()) }

    /// The extension's sandbox can change Foundation's notion of the home directory.
    public static func forFinderExtension() -> Self? {
        AppPaths.assertMayUseStandardPaths()
        let uid = getuid()
        guard uid != 0, uid == geteuid() else { return nil }
        var account = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 64 * 1024)
        let path = buffer.withUnsafeMutableBufferPointer { storage -> String? in
            guard getpwuid_r(uid, &account, storage.baseAddress, storage.count, &result) == 0,
                  let home = result?.pointee.pw_dir else { return nil }
            return String(cString: home)
        }
        guard let path, SharedPath.isAbsolute(path), !["/", "/var/empty", "/dev/null"].contains(path) else { return nil }
        return Self(paths: AppPaths(home: URL(fileURLWithPath: path, isDirectory: true)))
    }

    public var registryFile: URL { directory.appendingPathComponent("registry.json", isDirectory: false) }
    public var badgesDirectory: URL { directory.appendingPathComponent("badges", isDirectory: true) }
    public var inboxDirectory: URL { directory.appendingPathComponent("inbox", isDirectory: true) }

    public func badgeFile(for id: UUID) -> URL { badgesDirectory.appendingPathComponent(id.uuidString + ".json") }
    public func commandFile(for id: UUID) -> URL { inboxDirectory.appendingPathComponent(id.uuidString + ".json") }

    func write(_ data: Data, to file: URL) throws {
        try SharedFiles.makePrivateDirectory(directory)
        let parent = file.deletingLastPathComponent()
        if parent.path != directory.path { try SharedFiles.makePrivateDirectory(parent) }
        try SharedFiles.replace(file, with: data)
    }
}
