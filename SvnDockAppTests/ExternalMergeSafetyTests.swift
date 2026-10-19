import Darwin
import Foundation
import SvnDockCore
import XCTest
@testable import SvnDockApp

final class ExternalMergeSafetyTests: XCTestCase {
    func testRealConflictArtifactsPreviewAndExplicitApplyKeepConflictState() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fixture.target.path)
        let binaryProperty = fixture.directory.appendingPathComponent("binary-property")
        try Data([0, 0xff, 1]).write(to: binaryProperty)
        let propertyResult = try await ProcessRunner().run(.init(executableURL: fixture.executable,
            arguments: ["propset", "custom:binary", "--file", binaryProperty.path, fixture.target.path]))
        XCTAssertTrue(propertyResult.succeeded, propertyResult.standardErrorString)
        let session = try await fixture.prepare()
        defer { SVNExternalMerge.discard(session) }
        XCTAssertEqual(try String(contentsOf: session.baseURL, encoding: .utf8), "base\n")
        XCTAssertEqual(try String(contentsOf: session.mineURL, encoding: .utf8), "mine\n")
        XCTAssertEqual(try String(contentsOf: session.theirsURL, encoding: .utf8), "theirs\n")
        XCTAssertEqual(try Data(contentsOf: session.resultURL), try Data(contentsOf: fixture.target))
        XCTAssertFalse(session.resultURL.path.hasPrefix(fixture.root.path + "/"))
        let permissions = try FileManager.default.attributesOfItem(atPath: session.resultURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o700)
        let invocation = BeyondCompareTool.invocation(for: session,
            executable: URL(fileURLWithPath: BeyondCompareTool.defaultPath))
        XCTAssertFalse(invocation.inheritsEnvironment)
        XCTAssertEqual(Set(invocation.environment.keys), ["HOME", "PATH", "TMPDIR", "LANG"])
        XCTAssertEqual(Array(invocation.arguments.suffix(4)), [session.mineURL.path, session.theirsURL.path,
            session.baseURL.path, session.resultURL.path])
        XCTAssertFalse(invocation.arguments.contains(fixture.target.path))
        XCTAssertFalse(invocation.arguments.contains(session.workingURL.path))
        XCTAssertTrue(invocation.arguments.suffix(4).allSatisfy {
            $0.hasPrefix(session.resultURL.deletingLastPathComponent().path + "/")
        })
        do {
            try await fixture.service.applyExternalMerge(id: session.id)
            XCTFail("Applying an unreviewed external result must fail")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .previewRequired) }
        try Data("merged\n".utf8).write(to: session.resultURL, options: .atomic)
        let preview = try await fixture.service.previewExternalMerge(id: session.id)
        XCTAssertEqual(preview.text, "merged\n")
        XCTAssertTrue(preview.hasChanges)
        XCTAssertTrue(preview.diffText.contains("+merged"))
        try await fixture.service.applyExternalMerge(id: session.id)
        XCTAssertEqual(try String(contentsOf: fixture.target, encoding: .utf8), "merged\n")
        let finalMode = try FileManager.default.attributesOfItem(atPath: fixture.target.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(finalMode?.intValue, 0o640)
        let status = try await fixture.service.status(for: fixture.copy)
        XCTAssertTrue(status.entries.contains { $0.relativePath == "conflict.txt" && $0.conflictKinds == [.text] })
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.resultURL.path))
    }

    func testApplyPreservesExecutableBitExtendedAttributesAndACL() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let oldDate = Date(timeIntervalSince1970: 1_234_567)
        try FileManager.default.setAttributes([.posixPermissions: 0o750, .modificationDate: oldDate], ofItemAtPath: fixture.target.path)
        let originalSize = try Data(contentsOf: fixture.target).count
        let attribute = Data("preserved metadata".utf8)
        let set = attribute.withUnsafeBytes {
            setxattr(fixture.target.path, "com.svndock.merge-fixture", $0.baseAddress, $0.count, 0, 0)
        }
        XCTAssertEqual(set, 0)
        let encodingHint = Data("utf-8;134217984".utf8)
        XCTAssertEqual(encodingHint.withUnsafeBytes {
            setxattr(fixture.target.path, "com.apple.TextEncoding", $0.baseAddress, $0.count, 0, 0)
        }, 0)
        let chmod = try await ProcessRunner().run(ProcessInvocation(executableURL: URL(fileURLWithPath: "/bin/chmod"),
            arguments: ["+a", "everyone allow read,write,execute", fixture.target.path]))
        XCTAssertTrue(chmod.succeeded, chmod.standardErrorString)
        let originalACL = try readACL(fixture.target)
        let session = try await fixture.prepare()
        defer { SVNExternalMerge.discard(session) }
        let merged = Data(repeating: 0x6d, count: originalSize)
        try merged.write(to: session.resultURL, options: .atomic)
        _ = try await fixture.service.previewExternalMerge(id: session.id)
        try await fixture.service.applyExternalMerge(id: session.id)
        let finalMode = try FileManager.default.attributesOfItem(atPath: fixture.target.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(finalMode?.intValue, 0o750)
        XCTAssertEqual(try Data(contentsOf: fixture.target), merged)
        let finalDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: fixture.target.path)[.modificationDate] as? Date)
        XCTAssertGreaterThan(finalDate.timeIntervalSince1970, oldDate.timeIntervalSince1970 + 1,
                             "Same-size output must receive a new mtime instead of copied source metadata")
        var buffer = [UInt8](repeating: 0, count: 128)
        let length = getxattr(fixture.target.path, "com.svndock.merge-fixture", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(length, attribute.count)
        XCTAssertEqual(Data(buffer.prefix(max(0, length))), attribute)
        let hintLength = getxattr(fixture.target.path, "com.apple.TextEncoding", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(Data(buffer.prefix(max(0, hintLength))), encodingHint)
        XCTAssertEqual(try readACL(fixture.target), originalACL)
    }

    func testChangedTextEncodingDropsOnlyTheObsoleteEncodingHint() async throws {
        let utf8 = Data("中文\n".utf8)
        let legacy = Data([0xd6, 0xd0, 0xce, 0xc4, 0x0a])
        for (original, merged, hint) in [(utf8, legacy, "utf-8;134217984"), (legacy, utf8, "gb18030;1586"),
                                         (Data("ASCII\n".utf8), utf8, "gb18030;1586"),
                                         (Data("ASCII\n".utf8), utf8, "utf-8;1586")] {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            try original.write(to: fixture.target, options: .atomic)
            let hintData = Data(hint.utf8)
            XCTAssertEqual(hintData.withUnsafeBytes {
                setxattr(fixture.target.path, "com.apple.TextEncoding", $0.baseAddress, $0.count, 0, 0)
            }, 0)
            let otherAttribute = Data("preserve".utf8)
            XCTAssertEqual(otherAttribute.withUnsafeBytes {
                setxattr(fixture.target.path, "com.svndock.merge-fixture", $0.baseAddress, $0.count, 0, 0)
            }, 0)
            let session = try await fixture.prepare()
            defer { SVNExternalMerge.discard(session) }
            try merged.write(to: session.resultURL, options: .atomic)
            _ = try await fixture.service.previewExternalMerge(id: session.id)
            try await fixture.service.applyExternalMerge(id: session.id)
            XCTAssertEqual(try Data(contentsOf: fixture.target), merged)
            XCTAssertEqual(getxattr(fixture.target.path, "com.apple.TextEncoding", nil, 0, 0, 0), -1)
            XCTAssertEqual(errno, ENOATTR)
            var buffer = [UInt8](repeating: 0, count: 128)
            let length = getxattr(fixture.target.path, "com.svndock.merge-fixture", &buffer, buffer.count, 0, 0)
            XCTAssertEqual(Data(buffer.prefix(max(0, length))), otherAttribute)
        }
    }

    private func readACL(_ url: URL) throws -> String {
        guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { throw SVNExternalMergeError.unavailable }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var length: ssize_t = 0
        guard let text = acl_to_text(acl, &length) else { throw SVNExternalMergeError.unavailable }
        defer { acl_free(text) }
        return String(cString: text)
    }

    func testPrepareRejectsBinaryBytesUnsupportedEncodingAndExplicitBinaryMIME() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let artifact = URL(fileURLWithPath: try await fixture.conflictFiles().minePath)
        let original = try Data(contentsOf: artifact)
        for bytes in [Data([0x61, 0, 0x62]), Data([0x61, 0x01, 0x62]), Data([0x81])] {
            try bytes.write(to: artifact, options: .atomic)
            do {
                let session = try await fixture.prepare()
                SVNExternalMerge.discard(session)
                XCTFail("Binary or unsupported text must fail before the external tool can launch")
            } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .notTextConflict) }
            catch is SVNTextDecodingError { }
        }
        try Data(repeating: 0x61, count: 8 * 1_024 * 1_024 + 1).write(to: artifact, options: .atomic)
        do {
            let session = try await fixture.prepare()
            SVNExternalMerge.discard(session)
            XCTFail("Inputs exceeding the review limit must fail before launching")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .previewTooLarge) }
        try original.write(to: artifact, options: .atomic)
        try await fixture.setMIMEType("application/octet-stream")
        do {
            let session = try await fixture.prepare()
            SVNExternalMerge.discard(session)
            XCTFail("SVN's explicit binary MIME type must reject even printable bytes")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .notTextConflict) }
    }

    func testLegacyTextBytesStayUnchangedAndBinaryOrUndecodableResultsCannotBeReviewed() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let artifact = URL(fileURLWithPath: try await fixture.conflictFiles().minePath)
        let legacyBytes = Data([0xd6, 0xd0, 0xce, 0xc4, 0x0a])
        try legacyBytes.write(to: artifact, options: .atomic)
        try await fixture.setMIMEType("text/plain; charset=gb18030")
        let session = try await fixture.prepare()
        defer { SVNExternalMerge.discard(session) }
        XCTAssertEqual(try Data(contentsOf: session.mineURL), legacyBytes)
        for bytes in [Data([0x61, 0, 0x62]), Data([0x81])] {
            try bytes.write(to: session.resultURL, options: .atomic)
            do {
                _ = try await fixture.service.previewExternalMerge(id: session.id)
                XCTFail("Binary or unsupported output must not receive a review receipt")
            } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .notTextConflict) }
            catch is SVNTextDecodingError { }
            do {
                try await fixture.service.applyExternalMerge(id: session.id)
                XCTFail("A rejected preview cannot authorize saving")
            } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .previewRequired) }
        }
        try Data(repeating: 0x61, count: 8 * 1_024 * 1_024 + 1).write(to: session.resultURL, options: .atomic)
        do {
            _ = try await fixture.service.previewExternalMerge(id: session.id)
            XCTFail("Oversized output must not receive a review receipt")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .previewTooLarge) }
        try legacyBytes.write(to: session.resultURL, options: .atomic)
        let preview = try await fixture.service.previewExternalMerge(id: session.id)
        XCTAssertEqual(preview.encoding, .gb18030)
        XCTAssertEqual(preview.text, "中文\n")
        try await fixture.setMIMEType("application/octet-stream")
        do {
            try await fixture.service.applyExternalMerge(id: session.id)
            XCTFail("Changed MIME properties invalidate the prepared plan")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .changed) }
        XCTAssertNotEqual(try Data(contentsOf: fixture.target), legacyBytes)
    }

    func testWorkingFileAndArtifactChangesRejectThePreparedResult() async throws {
        for tamperArtifact in [false, true] {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            let session = try await fixture.prepare()
            defer { SVNExternalMerge.discard(session) }
            let original = try Data(contentsOf: fixture.target)
            try Data("merged\n".utf8).write(to: session.resultURL, options: .atomic)
            _ = try await fixture.service.previewExternalMerge(id: session.id)
            let changed = tamperArtifact ? try await fixture.conflictFiles().basePath : fixture.target.path
            try Data("concurrent edit\n".utf8).write(to: URL(fileURLWithPath: changed), options: .atomic)
            do {
                try await fixture.service.applyExternalMerge(id: session.id)
                XCTFail("A changed source must not be overwritten by an old plan")
            } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .changed) }
            XCTAssertEqual(try Data(contentsOf: fixture.target), tamperArtifact ? original : Data("concurrent edit\n".utf8))
            try await fixture.service.cancelExternalMerge(id: session.id)
        }
    }

    func testResultChangedAfterPreviewAndResultSymlinkAreRejected() async throws {
        for useSymlink in [false, true] {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            let session = try await fixture.prepare()
            defer { SVNExternalMerge.discard(session) }
            let original = try Data(contentsOf: fixture.target)
            try Data("merged\n".utf8).write(to: session.resultURL, options: .atomic)
            _ = try await fixture.service.previewExternalMerge(id: session.id)
            let outside = fixture.directory.appendingPathComponent("outside.txt")
            try Data("outside\n".utf8).write(to: outside)
            if useSymlink {
                try FileManager.default.removeItem(at: session.resultURL)
                try FileManager.default.createSymbolicLink(at: session.resultURL, withDestinationURL: outside)
            } else { try Data("unreviewed\n".utf8).write(to: session.resultURL, options: .atomic) }
            do {
                try await fixture.service.applyExternalMerge(id: session.id)
                XCTFail("Only the exact reviewed regular result may be applied")
            } catch let error as SVNExternalMergeError {
                XCTAssertEqual(error, useSymlink ? .unsafeFile : .changed)
            }
            XCTAssertEqual(try Data(contentsOf: fixture.target), original)
            XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "outside\n")
            try await fixture.service.cancelExternalMerge(id: session.id)
        }
    }

    func testClosingWhileResultPreviewIsPendingEventuallyRemovesThePrivateWorkspace() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let session = try await fixture.prepare()
        defer { SVNExternalMerge.discard(session) }
        var result = Data(repeating: 0x61, count: 4 * 1_024 * 1_024)
        result.append(0x0a)
        try result.write(to: session.resultURL, options: .atomic)
        let service = fixture.service, id = session.id
        let pending = Task { try await service.previewExternalMerge(id: id) }
        await Task.yield()
        try await fixture.service.cancelExternalMerge(id: session.id)
        _ = try? await pending.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.resultURL.deletingLastPathComponent().path))
        do {
            _ = try await fixture.service.previewExternalMerge(id: session.id)
            XCTFail("A closed preview must not leave an active review session")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .changed) }
    }

    func testArtifactAndTargetSymlinksAreRejectedDuringPreparation() async throws {
        for linkTarget in [false, true] {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            let info = try await fixture.conflictFiles()
            let path = linkTarget ? fixture.target : URL(fileURLWithPath: info.minePath)
            let outside = fixture.directory.appendingPathComponent("outside.txt")
            try Data("outside\n".utf8).write(to: outside)
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
            do {
                let session = try await fixture.prepare()
                SVNExternalMerge.discard(session)
                XCTFail("Symlink input must never be copied to an external tool")
            } catch { }
            XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "outside\n")
        }
    }

    func testRetiredWorkingCopyAndSecondPreparedPlanCannotOverwriteNewerWork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let first = try await fixture.prepare()
        let second = try await fixture.prepare()
        defer { SVNExternalMerge.discard(first); SVNExternalMerge.discard(second) }
        for session in [first, second] {
            try Data("merged\n".utf8).write(to: session.resultURL, options: .atomic)
            _ = try await fixture.service.previewExternalMerge(id: session.id)
        }
        try await fixture.service.applyExternalMerge(id: first.id)
        do {
            try await fixture.service.applyExternalMerge(id: second.id)
            XCTFail("A second plan must not overwrite a result saved by the first")
        } catch let error as SVNExternalMergeError { XCTAssertEqual(error, .changed) }
        XCTAssertEqual(try String(contentsOf: fixture.target, encoding: .utf8), "merged\n")
        let third = try await fixture.prepare()
        defer { SVNExternalMerge.discard(third) }
        try Data("retired result\n".utf8).write(to: third.resultURL, options: .atomic)
        _ = try await fixture.service.previewExternalMerge(id: third.id)
        try await fixture.service.unregisterWorkingCopy(id: fixture.copy.id)
        do {
            try await fixture.service.applyExternalMerge(id: third.id)
            XCTFail("A retired UUID must not save an outstanding external result")
        } catch { }
        XCTAssertEqual(try String(contentsOf: fixture.target, encoding: .utf8), "merged\n")
        try await fixture.service.cancelExternalMerge(id: second.id)
        try await fixture.service.cancelExternalMerge(id: third.id)
    }

    private final class Fixture {
        let directory: URL
        let root: URL
        let target: URL
        let executable: URL
        let service: CoreSvnDockService
        let copy: SvnDockWorkingCopy

        init() async throws {
            let svnExecutable = try SVNExecutableLocator().locate()
            executable = svnExecutable
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-merge-safety-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let repository = directory.appendingPathComponent("repository")
            root = directory.appendingPathComponent("wc")
            target = root.appendingPathComponent("conflict.txt")
            let peer = directory.appendingPathComponent("peer")
            let runner = ProcessRunner()
            let admin = try await runner.run(.init(executableURL: executable.deletingLastPathComponent().appendingPathComponent("svnadmin"), arguments: ["create", repository.path]))
            guard admin.succeeded else { throw SVNExternalMergeError.unavailable }
            func svn(_ arguments: [String]) async throws {
                let result = try await runner.run(ProcessInvocation(executableURL: svnExecutable, arguments: arguments))
                guard result.succeeded else { throw FixtureFailure.command(result.standardErrorString) }
            }
            try await svn(["checkout", repository.absoluteString, root.path])
            try Data("base\n".utf8).write(to: target)
            try await svn(["add", target.path])
            try await svn(["commit", root.path, "--message", "Create merge fixture"])
            try await svn(["checkout", repository.absoluteString, peer.path])
            try Data("theirs\n".utf8).write(to: peer.appendingPathComponent("conflict.txt"))
            try await svn(["commit", peer.path, "--message", "Change incoming side"])
            try Data("mine\n".utf8).write(to: target)
            try await svn(["update", "--accept", "postpone", root.path])
            let shared = try FinderSharedStore(directoryURL: directory.appendingPathComponent("shared"))
            service = try CoreSvnDockService(sharedStore: shared)
            copy = try await service.registerWorkingCopy(at: root)
        }

        func prepare() async throws -> SVNExternalMergeSession {
            try await service.prepareExternalMerge(relativePath: "conflict.txt", in: copy)
        }

        func conflictFiles() async throws -> SVNTextConflictFiles {
            let result = try await ProcessRunner().run(.init(executableURL: executable, arguments: ["info", "--xml", target.path]))
            return try XCTUnwrap(SVNXMLParser.parseInfo(result.standardOutput).textConflictFiles)
        }

        func setMIMEType(_ value: String) async throws {
            let result = try await ProcessRunner().run(.init(executableURL: executable,
                arguments: ["propset", "svn:mime-type", value, "--force", target.path]))
            guard result.succeeded else { throw FixtureFailure.command(result.standardErrorString) }
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private enum FixtureFailure: Error { case command(String) }
}
