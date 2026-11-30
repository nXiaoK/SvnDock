import Foundation

public struct AppPaths: Sendable {
    public let applicationSupport: URL
    public let logs: URL

    public init(applicationSupport: URL, logs: URL) {
        self.applicationSupport = applicationSupport
        self.logs = logs
    }

    public var state: URL { applicationSupport.appendingPathComponent("State", isDirectory: true) }

    public func stateFile(for id: UUID) -> URL {
        state.appendingPathComponent(id.uuidString + ".json")
    }

    public static func standard() -> Self {
        let environment = ProcessInfo.processInfo.environment
        precondition(
            environment["SVNDOCK_TESTING"] != "1" && NSClassFromString("XCTestCase") == nil
                && !CommandLine.arguments.contains { $0.hasSuffix(".xctest") },
            "Tests must inject AppPaths from a disposable sandbox"
        )

        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return Self(
            applicationSupport: library.appendingPathComponent("Application Support/SvnDock", isDirectory: true),
            logs: library.appendingPathComponent("Logs/SvnDock", isDirectory: true)
        )
    }
}
