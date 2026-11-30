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
}
