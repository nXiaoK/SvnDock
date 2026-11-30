#if SVNDOCK_SMOKE_TESTS
import Foundation
import Darwin
import SvnDockCore

enum SVNReviewRegressionSmoke {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func run() async throws {
        let header = "Index: café.java\r\n--- café.java\r\n+++ café.java\r\n@@ -1 +1 @@\r\n"
        let legacyPatch = Data(header.utf8) + Data([45, 190, 201, 196, 218, 200, 221, 13, 10,
                                                   43, 208, 194, 196, 218, 200, 221, 13, 10])
        let decodedPatch = try SVNTextDecoder.decode(legacyPatch)
        guard decodedPatch.encoding == .gb18030, decodedPatch.text == header + "-旧内容\r\n+新内容\r\n",
              try SVNTextDecoder.decode(Data([10, 149, 52, 178, 53, 10, 10])).text == "\n𠮷\n\n" else {
            throw Failure(description: "Legacy decoding must preserve UTF-8 headers, CRLF, empty lines and GB18030 four-byte characters")
        }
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
        let configuration = directory.appendingPathComponent("configuration")
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: false)
        try Data("[miscellany]\nlog-encoding = GBK\n[helpers]\ndiff-extensions = -u -b\n".utf8)
            .write(to: configuration.appendingPathComponent("config"))
        func run(_ operation: SVNOperationKind) async throws -> ProcessResult {
            let template = try builder.makeInvocation(for: operation, in: copy)
            return try await checked(ProcessInvocation(
                executableURL: template.executableURL,
                arguments: Array(template.arguments.prefix(1)) + ["--config-dir", configuration.path] + template.arguments.dropFirst(),
                currentDirectoryURL: template.currentDirectoryURL, environment: template.environment,
                standardInput: template.standardInput,
                argumentFiles: template.argumentFiles.map { .init(argumentIndex: $0.argumentIndex + 2, contents: $0.contents) },
                outputByteLimit: template.outputByteLimit))
        }
        let names = ["caf\u{e9}.txt", "\u{d55c}\u{ae00}.txt", "\u{30ac}.txt", "semi;colon.txt"]
        func write(_ text: String, named name: String) throws {
            let descriptor = open(copy.localPath.path + "/" + name, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(text.utf8))
        }
        for name in names { try write("before\n", named: name) }
        _ = try await run(.add(paths: names, parents: false, force: false, depth: nil))
        let message = "中文提交：Unicode filenames"
        _ = try await run(.commit(paths: names, message: message, keepLocks: false))
        let log = try await run(.log(paths: [], limit: 1))
        guard try SVNXMLParser.parseLog(log.standardOutput).first?.message == message else {
            throw Failure(description: "UTF-8 commit messages must override a GBK log-encoding preference")
        }
        let patterns = ["中文缓存", "*.临时"]
        _ = try await run(.setIgnore(path: ".", patterns: patterns))
        let properties = try await run(.properties(paths: ["."]))
        guard try SVNXMLParser.parseProperties(properties.standardOutput).first?.value(forProperty: "svn:ignore")
                == patterns.joined(separator: "\n") + "\n" else {
            throw Failure(description: "UTF-8 ignore properties must retain non-ASCII patterns")
        }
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
        try write("before \n", named: names[0])
        let whitespaceDiff = try await run(.diff(paths: [names[0]]))
        guard whitespaceDiff.standardOutputString.contains("+before ") else {
            throw Failure(description: "Local diff must override configured whitespace suppression")
        }
        _ = try await run(.commit(paths: [names[0]], message: "Whitespace-only edit", keepLocks: false))
        let revisionDiff = try await run(.revisionDiff(repositoryRoot: repository, revision: 2,
            change: .init(path: "/" + names[0], action: .modified, kind: .file)))
        guard revisionDiff.standardOutputString.contains("+before ") else {
            throw Failure(description: "Revision diff must override configured whitespace suppression")
        }
        let selected = try SVNSelectedCommit(executableURL: executable, runner: runner)
        for name in [names[0], names[3]] { try write("selected edit\n", named: name) }
        try await selected.run(targets: [names[0], names[3]], message: "Commit literal selected filenames", in: copy)
        for (name, move) in [(names[0], false), (names[1], true)] {
            let url = repository.absoluteString + "/" + name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            let args = move ? ["move", url, url + "-moved", "--message", "Move upstream", "--non-interactive"]
                : ["delete", url, "--message", "Delete upstream", "--non-interactive"]
            _ = try await checked(ProcessInvocation(executableURL: executable, arguments: args))
            let head = try await runner.run(builder.makeInvocation(for: .log(paths: [name], limit: 10), in: copy))
            guard !head.succeeded, head.standardErrorString.contains("E160013") || head.standardErrorString.contains("E195012") else {
                throw Failure(description: "Upstream deletion/move must exercise the missing HEAD history path")
            }
            let history = try await run(.log(paths: [name], limit: 10, startAtBase: true))
            guard try SVNXMLParser.parseLog(history.standardOutput).contains(where: { $0.revision == 1 }) else {
                throw Failure(description: "Local BASE history must retain an upstream-deleted/moved node's ancestry")
            }
        }
        let legacyPath = "legacy.properties"
        let legacyURL = copy.localPath.appendingPathComponent(legacyPath)
        try Data([190, 201, 196, 218, 200, 221, 10]).write(to: legacyURL)
        _ = try await run(.add(paths: [legacyPath], parents: false, force: false, depth: nil))
        _ = try await checked(ProcessInvocation(executableURL: executable,
            arguments: ["propset", "svn:mime-type", "text/plain", "--", legacyPath], currentDirectoryURL: copy.localPath))
        _ = try await run(.commit(paths: [legacyPath], message: "Seed legacy text", keepLocks: false))
        try Data([208, 194, 196, 218, 200, 221, 10]).write(to: legacyURL)
        let legacyDiff = try SVNTextDecoder.decode(try await run(.diff(paths: [legacyPath])).standardOutput)
        guard legacyDiff.encoding == .gb18030, legacyDiff.text.contains("-旧内容"), legacyDiff.text.contains("+新内容") else {
            throw Failure(description: "Real SVN GBK diff must retain Chinese text")
        }
        print("SVN review regressions passed: NFC filenames and explicit UTF-8 messages/properties under GBK configuration, explicit unified whitespace diffs, selected semicolon/Unicode commits, deleted/moved history fallback, GBK diff text")
    }
}
#endif
