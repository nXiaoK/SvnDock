import Foundation

public struct SharedLocation: Sendable {
    public let directory: URL
    public let legacyRegistryFile: URL

    public init(paths: AppPaths) {
        directory = paths.applicationSupport.appendingPathComponent("Shared", isDirectory: true)
        legacyRegistryFile = paths.applicationSupport.appendingPathComponent("registered-roots.json", isDirectory: false)
    }

    public static func standard() -> Self { Self(paths: .standard()) }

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
