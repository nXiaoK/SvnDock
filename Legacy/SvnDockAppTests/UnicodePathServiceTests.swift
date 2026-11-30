import Darwin
import Foundation
import SvnDockCore
import XCTest
@testable import SvnDockApp

final class UnicodePathServiceTests: XCTestCase {
    func testStatusAndDirectoryRowsPreserveNFCPathsThroughRealSVNWorkflow() async throws {
        let executable = try SVNExecutableLocator().locate()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-UI-Unicode-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = directory.appendingPathComponent("repository")
        let root = directory.appendingPathComponent("working-copy")
        let runner = ProcessRunner()
        func checked(_ invocation: ProcessInvocation) async throws {
            let result = try await runner.run(invocation)
            guard result.succeeded else { throw Failure.command(result.standardErrorString) }
        }
        try await checked(.init(executableURL: executable.deletingLastPathComponent().appendingPathComponent("svnadmin"),
                                arguments: ["create", repository.path]))
        try await checked(.init(executableURL: executable, arguments: ["checkout", repository.absoluteString, root.path]))
        let store = try FinderSharedStore(directoryURL: directory.appendingPathComponent("shared"))
        let service = try CoreSvnDockService(sharedStore: store)
        let copy = try await service.registerWorkingCopy(at: root)
        let names = ["caf\u{e9}.txt", "\u{d55c}\u{ae00}.txt", "\u{30ac}.txt"]
        func write(_ text: String, path: String) throws {
            let descriptor = open(root.path + "/" + path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(.EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(text.utf8))
        }
        for name in names { try write("before\n", path: name) }
        let unversioned = try await service.status(for: copy)
        for name in names {
            let entry = try XCTUnwrap(unversioned.entries.first { $0.relativePath == name })
            XCTAssertEqual(Array(entry.relativePath.utf8), Array(name.utf8))
        }
        try await service.add(relativePaths: unversioned.entries.map(\.relativePath), in: copy)
        try await service.commit(workingCopy: copy, relativePaths: names, message: "Commit NFC filenames")
        for name in names { try write("after\n", path: name) }
        let modified = try await service.status(for: copy)
        let children = try await service.directoryChildren(relativePath: ".", in: copy)
        for name in names {
            let entry = try XCTUnwrap(modified.entries.first { $0.relativePath == name })
            let child = try XCTUnwrap(children.first { $0.relativePath == name })
            XCTAssertEqual(Array(entry.relativePath.utf8), Array(name.utf8))
            XCTAssertEqual(Array(child.relativePath.utf8), Array(name.utf8))
            let diff = try await service.diff(relativePath: entry.relativePath, in: copy)
            XCTAssertTrue(diff.contains("-before") && diff.contains("+after"))
        }
        try await service.revert(relativePaths: modified.entries.map(\.relativePath), in: copy)
        let final = try await service.status(for: copy)
        XCTAssertTrue(final.entries.isEmpty)
    }

    private enum Failure: Error { case command(String) }
}
