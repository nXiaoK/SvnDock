import Foundation

public struct AppPaths: Sendable {
    public let applicationSupport: URL
    public let logs: URL

    public init(applicationSupport: URL, logs: URL? = nil) {
        self.applicationSupport = applicationSupport
        self.logs = logs ?? applicationSupport.appendingPathComponent("State/Logs", isDirectory: true)
    }

    public var state: URL { applicationSupport.appendingPathComponent("State", isDirectory: true) }

    public func stateFile(for id: UUID) -> URL {
        state.appendingPathComponent(id.uuidString + ".json")
    }

    public static func standard() -> Self {
        assertMayUseStandardPaths()
        return Self(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    init(home: URL) {
        let library = home.appendingPathComponent("Library", isDirectory: true)
        self.init(applicationSupport: library.appendingPathComponent("Application Support/SvnDock", isDirectory: true))
    }

    static func assertMayUseStandardPaths() {
        let environment = ProcessInfo.processInfo.environment
        precondition(
            environment["SVNDOCK_TESTING"] != "1" && NSClassFromString("XCTestCase") == nil
                && !CommandLine.arguments.contains { $0.hasSuffix(".xctest") },
            "Tests must inject AppPaths from a disposable sandbox"
        )

    }
}
