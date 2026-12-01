import Foundation
import SvnDockShared
import SvnKit

public enum FixtureScenario: String, Sendable {
    case eolNoise = "eol-noise"
    case conflicts, missing, unicode, incoming, history
    case conflictsMixed = "conflicts-mixed"
    case blameLong = "blame-long"
    case mergeLayout = "merge-layout"
    case mergeEncoding = "merge-encoding"
}

public struct TestCommandFailure: Error, Sendable {
    public let command: String
    public let result: ProcessResult
}

public final class Sandbox: Sendable {
    public let root: URL
    public let configDirectory: URL
    public let paths: AppPaths

    public init() throws {
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let directory = temporary.appendingPathComponent("svndock-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let root = directory.resolvingSymlinksInPath()
        self.root = root
        configDirectory = root.appendingPathComponent("svn-config", isDirectory: true)
        paths = AppPaths(
            applicationSupport: root.appendingPathComponent("Application Support/SvnDock", isDirectory: true),
            logs: root.appendingPathComponent("Logs/SvnDock", isDirectory: true)
        )
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    public func fixture(_ scenario: FixtureScenario, small: Bool = false, interrupted: Bool = false) async throws -> Fixture {
        let script = Self.repositoryRoot.appendingPathComponent("Scripts/fixtures/make-fixtures.py")
        var arguments = ["python3", script.path, "--out", root.path, "--scenario", scenario.rawValue]
        if small { arguments.append("--small") }
        if interrupted { arguments.append("--interrupted") }
        let svn = try SVNExecutableLocator().locate()
        _ = try await run(URL(fileURLWithPath: "/usr/bin/env"), arguments,
                          environment: ["SVNDOCK_SVN_PATH": svn.path])
        let fixtureRoot = root.appendingPathComponent(scenario.rawValue, isDirectory: true)
        let data = try Data(contentsOf: fixtureRoot.appendingPathComponent("expected.json"))
        struct Expected: Decodable { let workingCopy: String }
        let expected = try JSONDecoder().decode(Expected.self, from: data)
        return Fixture(sandbox: self, root: fixtureRoot,
                       workingCopy: fixtureRoot.appendingPathComponent(expected.workingCopy, isDirectory: true))
    }

    public func svn(_ arguments: [String], in directory: URL? = nil,
                    check: Bool = true) async throws -> ProcessResult {
        let executable = try SVNExecutableLocator().locate()
        return try await run(executable, [
            "--non-interactive", "--config-dir", configDirectory.path,
            "--config-option", "config:auth:password-stores=", "--no-auth-cache",
            "--username", "fixture"
        ] + arguments, in: directory, check: check)
    }

    public func run(_ executable: URL, _ arguments: [String], in directory: URL? = nil,
                    environment: [String: String] = [:], check: Bool = true) async throws -> ProcessResult {
        let currentDirectory = (directory ?? root).resolvingSymlinksInPath()
        precondition(currentDirectory.pathComponents.starts(with: root.pathComponents),
                     "Fixture commands must run inside their sandbox")
        let result = try await ProcessRunner().run(.init(
            executableURL: executable, arguments: arguments, currentDirectoryURL: currentDirectory,
            environment: ["LC_ALL": "en_US.UTF-8"].merging(environment, uniquingKeysWith: { _, new in new })
        ))
        if check && !result.succeeded { throw TestCommandFailure(command: executable.lastPathComponent, result: result) }
        return result
    }

    public static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

public struct Fixture: Sendable {
    public let sandbox: Sandbox
    public let root: URL
    public let workingCopy: URL

    public var repository: URL { root.appendingPathComponent("repo", isDirectory: true) }

    public func expected<T: Decodable>() throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: root.appendingPathComponent("expected.json")))
    }

    public func svn(_ arguments: [String], check: Bool = true) async throws -> ProcessResult {
        try await sandbox.svn(arguments, in: workingCopy, check: check)
    }
}

public struct HistoryFixtureExpected: Decodable, Sendable {
    public let head: Int
    public let base: Int
    public let detailPaths: [String]
    public let source: String
    public let copy: String
    public let moved: String
    public let sourceRevision: Int
    public let copyRevision: Int
    public let moveRevision: Int
    public let propertyPath: String
    public let propertyRevision: Int
    public let binaryPath: String
    public let deletedPath: String
    public let fileRevisions: [Int]
    public let lookupRevision: Int
    public let lookupAuthor: String
    public let lookupPath: String
    public let lookupMessage: String
    public let detailMessage: String
}
