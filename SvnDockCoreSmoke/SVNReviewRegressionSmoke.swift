#if SVNDOCK_SMOKE_TESTS
import Foundation
import Darwin
import SvnDockCore

enum SVNReviewRegressionSmoke {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SvnDock-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = try SVNExecutableLocator().locate()
        let runner = ProcessRunner()
        let repository = directory.appendingPathComponent("repository")
        let copy = WorkingCopy(localPath: directory.appendingPathComponent("working-copy"))
        let builder = try SVNCommandBuilder(executableURL: executable)
        func checked(_ invocation: ProcessInvocation) async throws -> ProcessResult {
            let result = try await runner.run(invocation)
            guard result.succeeded else { throw Failure(description: result.standardErrorString) }
            return result
        }
        _ = try await checked(ProcessInvocation(
            executableURL: executable.deletingLastPathComponent().appendingPathComponent("svnadmin"),
            arguments: ["create", repository.path]))
        _ = try await checked(ProcessInvocation(executableURL: executable,
            arguments: ["checkout", repository.absoluteString, copy.localPath.path],
            environment: ["LC_ALL": "en_US.UTF-8"]))
        func run(_ operation: SVNOperationKind) async throws -> ProcessResult {
            try await checked(builder.makeInvocation(for: operation, in: copy))
        }
        let names = ["caf\u{e9}.txt", "\u{d55c}\u{ae00}.txt", "\u{30ac}.txt"]
        func write(_ text: String, named name: String) throws {
            let descriptor = open(copy.localPath.path + "/" + name, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(text.utf8))
        }
        for name in names { try write("before\n", named: name) }
        _ = try await run(.add(paths: names, parents: false, force: false, depth: nil))
        _ = try await run(.commit(paths: names, message: "Unicode filenames", keepLocks: false))
        for name in names {
            try write("after\n", named: name)
            let diff = try await run(.diff(paths: [name]))
            guard diff.standardOutputString.contains("-before"), diff.standardOutputString.contains("+after") else {
                throw Failure(description: "Unicode path must retain its diff: \(name)")
            }
            _ = try await run(.revert(paths: [name], depth: .empty))
            let text = try String(contentsOf: copy.localPath.appendingPathComponent(name), encoding: .utf8)
            guard text == "before\n" else { throw Failure(description: "Unicode path must revert: \(name)") }
        }
        print("SVN review regressions passed: NFC filenames add, commit, diff and revert")
    }
}
#endif
