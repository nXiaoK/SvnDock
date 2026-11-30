import Foundation
import XCTest
@testable import SvnKit

final class SVNCommandBuilderTests: XCTestCase {
    private let executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/svn")
    private let rootURL = URL(fileURLWithPath: "/tmp/SvnDockTests/WorkingCopy", isDirectory: true)

    func testOutputSettingsSurviveOperationWrapper() throws {
        let copy = WorkingCopy(localPath: rootURL)
        let operation = SVNOperation(workingCopyID: copy.id, kind: .status(.init()))
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: operation, in: copy, outputByteLimit: 4096, outputRetention: .standardError)
        XCTAssertEqual(invocation.outputByteLimit, 4096)
        XCTAssertEqual(invocation.outputRetention, .standardError)
    }

    func testStatusBuildsXMLCommandWithoutShell() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)
        let invocation = try builder.makeInvocation(
            for: .status(SVNStatusOptions(showRemoteUpdates: true, includeIgnored: true)),
            in: workingCopy
        )

        XCTAssertEqual(invocation.executableURL, executableURL)
        XCTAssertEqual(invocation.currentDirectoryURL, rootURL)
        XCTAssertEqual(
            invocation.arguments,
            [
                "status", "--xml", "--show-updates", "--no-ignore",
                "--non-interactive", "--", "."
            ]
        )
    }

    func testStatusCanBeScopedToSafePaths() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)
        let invocation = try builder.makeInvocation(
            for: .status(SVNStatusOptions(
                includeIgnored: true,
                paths: ["Sources/user@example.swift"]
            )),
            in: workingCopy
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "status", "--xml", "--no-ignore", "--non-interactive",
                "--", "Sources/user@example.swift@"
            ]
        )
    }

    func testStatusCanLimitDirectoryTraversalDepth() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let invocation = try builder.makeInvocation(
            for: .status(SVNStatusOptions(depth: .immediates, paths: ["ImportedProject"])),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "status", "--xml", "--depth", "immediates", "--non-interactive",
                "--", "ImportedProject"
            ]
        )
    }

    func testStatusOptionsDecodeLegacyPayloadWithoutDepth() throws {
        let legacyPayload = Data(
            #"{"showRemoteUpdates":false,"includeIgnored":true,"paths":["Sources"]}"#.utf8
        )

        let options = try JSONDecoder().decode(SVNStatusOptions.self, from: legacyPayload)

        XCTAssertNil(options.depth)
        XCTAssertEqual(options.paths, ["Sources"])
        let encoded = try JSONEncoder().encode(options)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["depth"])
    }

    func testFilenameBeginningWithDashComesAfterOptionTerminator() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let invocation = try builder.makeInvocation(
            for: .add(
                paths: ["-not-an-option.txt"],
                parents: false,
                force: false,
                depth: nil
            ),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(Array(invocation.arguments.suffix(2)), ["--", "-not-an-option.txt"])
    }

    func testAtSignFilenameGetsEmptyPegRevision() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let invocation = try builder.makeInvocation(
            for: .add(
                paths: ["notes/user@example.txt"],
                parents: false,
                force: false,
                depth: nil
            ),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(invocation.arguments.last, "notes/user@example.txt@")
    }

    func testLocalPathsPreserveOriginalUnicodeBytes() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let copy = WorkingCopy(localPath: rootURL)
        for path in ["caf\u{e9}.txt", "\u{d55c}\u{ae00}.txt", "\u{30ac}.txt"] {
            for selected in [path, rootURL.path + "/" + path, "folder/../" + path] {
                let invocation = try builder.makeInvocation(for: .diff(paths: [selected]), in: copy)
                XCTAssertEqual(Array(try XCTUnwrap(invocation.arguments.last).utf8), Array(path.utf8))
                let normalized = try builder.normalizedLocalPaths([selected], in: copy)
                XCTAssertEqual(Array(try XCTUnwrap(normalized.first).utf8), Array(path.utf8))
                let commit = try builder.makeInvocation(
                    for: .commit(paths: [selected], message: "Unicode", keepLocks: false), in: copy)
                XCTAssertEqual(commit.argumentFiles.last?.contents, Data(("./" + path + "\n").utf8))
            }
        }
    }

    func testAddSupportsForcedRecursiveDirectoryImport() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let invocation = try builder.makeInvocation(
            for: .add(
                paths: ["ImportedProject"],
                parents: true,
                force: true,
                depth: .infinity
            ),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "add", "--force", "--parents", "--depth", "infinity",
                "--non-interactive", "--", "ImportedProject"
            ]
        )
    }

    func testLargeAddUsesTargetsFileAndPreservesOptionsAndLiteralNewlines() throws {
        let paths = (0..<4_100).map { "file-\($0).txt" } + ["-option", "测试 space@x.txt", "line\nbreak.txt", "carriage\rreturn.txt"]
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .add(paths: paths, parents: true, force: true, depth: .infinity),
            in: WorkingCopy(localPath: rootURL)
        )
        XCTAssertEqual(Array(invocation.arguments.prefix(6)), ["add", "--force", "--parents", "--depth", "infinity", "--non-interactive"])
        XCTAssertEqual(invocation.argumentFiles.count, 1)
        let targets = try XCTUnwrap(invocation.argumentFiles.first)
        XCTAssertEqual(invocation.arguments[targets.argumentIndex - 1], "--targets")
        XCTAssertEqual(targets.contents, Data((paths.dropLast(2).map { "./" + $0 + ($0.contains("@") ? "@" : "") }.joined(separator: "\n") + "\n").utf8))
        XCTAssertEqual(Array(invocation.arguments.suffix(3)), ["--", "line\nbreak.txt", "carriage\rreturn.txt"])
        XCTAssertLessThan(invocation.arguments.count, 15)
    }

    func testAddTargetsFileThresholdsUseCountAndUTF8Bytes() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let copy = WorkingCopy(localPath: rootURL)
        func invocation(_ paths: [String]) throws -> ProcessInvocation {
            try builder.makeInvocation(for: .add(paths: paths, parents: false, force: false, depth: nil), in: copy)
        }
        XCTAssertTrue(try invocation((0..<1_000).map { "file-\($0)" }).argumentFiles.isEmpty)
        XCTAssertEqual(try invocation((0..<1_001).map { "file-\($0)" }).argumentFiles.count, 1)
        let exactLimit = (0..<500).map { String(repeating: "x", count: 123) + String(format: "%04d", $0) }
        XCTAssertEqual(exactLimit.reduce(0) { $0 + $1.utf8.count + 1 }, 64_000)
        XCTAssertTrue(try invocation(exactLimit).argumentFiles.isEmpty)
        XCTAssertEqual(try invocation(exactLimit + ["x"]).argumentFiles.count, 1)
        let unicode = (0..<400).map { String(repeating: "长", count: 60) + String($0) }
        XCTAssertLessThan(unicode.joined().count, 64_000)
        XCTAssertEqual(try invocation(unicode).argumentFiles.count, 1)
    }

    func testResolveUsesNativeTargetsFallbackWithoutChangingTheChoiceOrDepth() throws {
        let paths = (0..<4_100).map { "conflict-\($0).txt" } + ["trailing ", "line\nbreak"]
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .resolve(paths: paths, accept: .working), in: WorkingCopy(localPath: rootURL))
        XCTAssertEqual(Array(invocation.arguments.prefix(5)), ["resolve", "--accept", "working", "--depth", "empty"])
        XCTAssertEqual(invocation.argumentFiles.first?.contents,
                       Data((paths.dropLast(2).map { "./" + $0 }.joined(separator: "\n") + "\n").utf8))
        XCTAssertEqual(Array(invocation.arguments.suffix(3)), ["--", "trailing ", "line\nbreak"])
    }

    func testCommandsWithoutBulkTargetsSupportKeepTheirBoundedArgumentFailure() async throws {
        let paths = (0..<4_100).map { "file-\($0).txt" }
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        for operation in [SVNOperationKind.status(.init(paths: paths)), .diff(paths: paths),
                          .properties(paths: paths), .log(paths: paths, limit: 10)] {
            let invocation = try builder.makeInvocation(for: operation, in: WorkingCopy(localPath: rootURL))
            XCTAssertTrue(invocation.argumentFiles.isEmpty)
            do {
                _ = try await ProcessRunner().run(invocation)
                XCTFail("Unsupported bulk targets must fail explicitly before launching")
            } catch ProcessRunnerError.invalidInvocation { }
        }
    }

    func testLargeAddRejectsEntireSelectionContainingOutsidePath() throws {
        let paths = (0..<4_100).map { "file-\($0).txt" } + ["../outside.txt"]
        XCTAssertThrowsError(try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .add(paths: paths, parents: true, force: true, depth: nil),
            in: WorkingCopy(localPath: rootURL)
        )) { error in
            XCTAssertEqual(error as? SVNCommandBuilderError, .pathOutsideWorkingCopy("../outside.txt"))
        }
    }

    func testRecursiveRevertUnschedulesAddWithoutRemovingFiles() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let invocation = try builder.makeInvocation(
            for: .revert(paths: ["ImportedProject"], depth: .infinity),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "revert", "--depth", "infinity", "--non-interactive",
                "--", "ImportedProject"
            ]
        )
        XCTAssertFalse(invocation.arguments.contains("--remove-added"))
    }

    func testDiffKeepsAtSignFilenameLiteral() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let invocation = try builder.makeInvocation(
            for: .diff(paths: ["notes/user@example.txt"]),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "diff", "--internal-diff", "-x", "-u", "--non-interactive",
                "--", "notes/user@example.txt"
            ]
        )
    }

    func testShellMetacharactersRemainOneArgument() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let message = "fix; touch /tmp/should-never-run"
        let invocation = try builder.makeInvocation(
            for: .commit(paths: ["README.md"], message: message, keepLocks: false),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertFalse(invocation.arguments.contains(message))
        XCTAssertNil(invocation.standardInput)
        let messageFile = try XCTUnwrap(invocation.argumentFiles.first)
        XCTAssertEqual(messageFile.contents, Data(message.utf8))
        XCTAssertEqual(invocation.arguments[messageFile.argumentIndex - 1], "--file")
        XCTAssertTrue(invocation.arguments.contains("--encoding"))
        XCTAssertTrue(invocation.arguments.contains("UTF-8"))
    }

    func testLargeCommitUsesOneTargetsFile() throws {
        let paths = (0..<60_372).map { "assets/file-\($0).txt" }
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .commit(paths: paths, message: "large commit", keepLocks: true),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertLessThan(invocation.arguments.count, 12)
        XCTAssertTrue(invocation.arguments.contains("--no-unlock"))
        let targets = try XCTUnwrap(invocation.argumentFiles.last)
        XCTAssertEqual(invocation.argumentFiles.count, 2)
        XCTAssertEqual(invocation.arguments[targets.argumentIndex - 1], "--targets")
        XCTAssertEqual(
            String(decoding: targets.contents, as: UTF8.self),
            paths.map { "./" + $0 }.joined(separator: "\n") + "\n"
        )
        XCTAssertEqual(invocation.argumentFiles.first?.contents, Data("large commit".utf8))
        XCTAssertNil(invocation.standardInput)
    }

    func testCommitTargetsPreserveSpecialFilenames() throws {
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .commit(
                paths: ["-option", "测试 space@x.txt", "line\nbreak.txt", "carriage\rreturn.txt"],
                message: "special names",
                keepLocks: false
            ),
            in: WorkingCopy(localPath: rootURL)
        )

        XCTAssertEqual(invocation.argumentFiles.last?.contents, Data("./-option\n./测试 space@x.txt@\n".utf8))
        XCTAssertEqual(Array(invocation.arguments.suffix(3)), ["--", "line\nbreak.txt", "carriage\rreturn.txt"])
    }

    func testTargetsFilesPreserveTrailingWhitespaceForEverySupportedOperation() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let copy = WorkingCopy(localPath: rootURL)
        let ordinary = (0..<1_000).map { "file-\($0).txt" }
        let literal = ["report ", "report\t", "report\u{0b}", "report\u{0c}", "line\nbreak", "carriage\rreturn"]
        let fileSafe = [" leading space", "tab\tinside", "peg@ "]
        let paths = ordinary + fileSafe + literal
        let operations: [SVNOperationKind] = [
            .commit(paths: paths, message: "exact targets", keepLocks: false),
            .infoTargets(paths: paths),
            .add(paths: paths, parents: false, force: false, depth: nil),
            .delete(paths: paths),
            .revert(paths: paths, depth: .empty),
            .resolve(paths: paths, accept: .working)
        ]
        let expectedFile = Data(((ordinary + [" leading space", "tab\tinside", "peg@ @"])
            .map { "./" + $0 }.joined(separator: "\n") + "\n").utf8)
        for operation in operations {
            let invocation = try builder.makeInvocation(for: operation, in: copy)
            let targets = invocation.argumentFiles.filter { invocation.arguments[$0.argumentIndex - 1] == "--targets" }
            XCTAssertEqual(targets.map(\.contents), [expectedFile])
            XCTAssertEqual(Array(invocation.arguments.suffix(literal.count + 1)), ["--"] + literal)
        }
    }

    func testWhitespaceOnlyTargetsDoNotCreateAnEmptyTargetsFile() throws {
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .commit(paths: [" ", "\t"], message: "whitespace names", keepLocks: false),
            in: WorkingCopy(localPath: rootURL)
        )
        XCTAssertFalse(invocation.arguments.contains("--targets"))
        XCTAssertEqual(Array(invocation.arguments.suffix(3)), ["--", " ", "\t"])
    }

    func testTraversalOutsideWorkingCopyIsRejected() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)

        XCTAssertThrowsError(try builder.makeInvocation(
            for: .diff(paths: ["../../outside.txt"]),
            in: WorkingCopy(localPath: rootURL)
        )) { error in
            XCTAssertEqual(
                error as? SVNCommandBuilderError,
                .pathOutsideWorkingCopy("../../outside.txt")
            )
        }
    }

    func testPrefixCollisionOutsideWorkingCopyIsRejected() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)

        XCTAssertThrowsError(try builder.makeInvocation(
            for: .diff(paths: ["/tmp/SvnDockTests/WorkingCopy-Evil/file.txt"]),
            in: WorkingCopy(localPath: rootURL)
        ))
    }

    func testPhysicalRootAliasKeepsDeletedAndMissingPathsInsideWorkingCopy() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("SvnDock-path-alias-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("deleted.txt")
        try Data("before deletion".utf8).write(to: file)
        let copy = WorkingCopy(localPath: root)
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let before = try builder.makeInvocation(for: .diff(paths: [file.path]), in: copy)
        try FileManager.default.removeItem(at: file)
        let after = try builder.makeInvocation(for: .diff(paths: [file.path]), in: copy)
        XCTAssertEqual(before.arguments, after.arguments)
        XCTAssertEqual(after.arguments.last, "deleted.txt")

        let missing = root.appendingPathComponent("missing-directory/child.txt")
        let invocation = try builder.makeInvocation(for: .revert(paths: [missing.path], depth: .empty), in: copy)
        XCTAssertEqual(invocation.arguments.last, "missing-directory/child.txt")
        for outside in [root.path + "-sibling/file.txt", root.path + "/../outside.txt"] {
            XCTAssertThrowsError(try builder.makeInvocation(for: .diff(paths: [outside]), in: copy))
        }
    }

    func testOperationMustBelongToWorkingCopy() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)
        let operation = SVNOperation(workingCopyID: UUID(), kind: .cleanup)

        XCTAssertThrowsError(try builder.makeInvocation(for: operation, in: workingCopy)) { error in
            XCTAssertEqual(error as? SVNCommandBuilderError, .operationWorkingCopyMismatch)
        }
    }

    func testEmptyCommitMessageAndNegativeRevisionAreRejected() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)

        XCTAssertThrowsError(try builder.makeInvocation(
            for: .commit(paths: [], message: "  \n", keepLocks: false),
            in: workingCopy
        ))

        XCTAssertThrowsError(try builder.makeInvocation(
            for: .update(revision: .number(-1)),
            in: workingCopy
        ))
    }

    func testDeletedHistoryCanExplicitlyStartAtLocalBase() throws {
        let invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(
            for: .log(paths: ["gone.txt"], limit: 50, startAtBase: true), in: WorkingCopy(localPath: rootURL))
        XCTAssertTrue(invocation.arguments.contains("BASE:1"))
        XCTAssertFalse(invocation.arguments.contains("HEAD:1"))
        XCTAssertEqual(invocation.arguments.last, "gone.txt")
        let previous = try JSONDecoder().decode(SVNOperationKind.self,
            from: Data(#"{"log":{"paths":[],"limit":25}}"#.utf8))
        XCTAssertEqual(previous, .log(paths: [], limit: 25))
    }

    func testLogBuildsBoundedXMLCommand() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)
        let invocation = try builder.makeInvocation(
            for: .log(paths: ["Sources/App.swift"], limit: 50),
            in: workingCopy
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "log", "--xml", "--revision", "HEAD:1", "--limit", "50", "--non-interactive",
                "--", "Sources/App.swift"
            ]
        )
        XCTAssertThrowsError(try builder.makeInvocation(
            for: .log(paths: [], limit: 0),
            in: workingCopy
        )) { error in
            XCTAssertEqual(error as? SVNCommandBuilderError, .invalidLogLimit(0))
        }
    }

    func testResolveRequiresPathsAndEscapesPegRevision() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)
        let invocation = try builder.makeInvocation(
            for: .resolve(paths: ["conflicts/user@example.txt"], accept: .working),
            in: workingCopy
        )

        XCTAssertEqual(
            invocation.arguments,
            [
                "resolve", "--accept", "working", "--depth", "empty", "--non-interactive",
                "--", "conflicts/user@example.txt@"
            ]
        )
        XCTAssertThrowsError(try builder.makeInvocation(
            for: .resolve(paths: [], accept: .working),
            in: workingCopy
        )) { error in
            XCTAssertEqual(error as? SVNCommandBuilderError, .pathsRequired("resolve"))
        }
    }

    func testPropertiesAndIgnoreUseSafeArgumentsAndStdin() throws {
        let builder = try SVNCommandBuilder(executableURL: executableURL)
        let workingCopy = WorkingCopy(localPath: rootURL)

        let list = try builder.makeInvocation(
            for: .properties(paths: ["Assets@2x"]),
            in: workingCopy
        )
        XCTAssertEqual(
            list.arguments,
            [
                "proplist", "--xml", "--verbose", "--non-interactive",
                "--", "Assets@2x@"
            ]
        )

        let set = try builder.makeInvocation(
            for: .setIgnore(path: ".", patterns: [".build", "*.xcuserstate"]),
            in: workingCopy
        )
        XCTAssertEqual(
            set.arguments,
            [
                "propset", "svn:ignore", "--file", "/dev/stdin", "--encoding", "UTF-8",
                "--non-interactive", "--", "."
            ]
        )
        XCTAssertEqual(set.standardInput, Data(".build\n*.xcuserstate\n".utf8))

        XCTAssertThrowsError(try builder.makeInvocation(
            for: .setIgnore(path: ".", patterns: ["safe\nextra-rule"]),
            in: workingCopy
        )) { error in
            XCTAssertEqual(
                error as? SVNCommandBuilderError,
                .invalidIgnorePattern("safe\nextra-rule")
            )
        }
    }
}
