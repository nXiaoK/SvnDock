import Foundation
import Testing
import TestSupport
@testable import SvnKit

struct SparseCheckoutTests {
    @Test func parsesListXMLAndSortsDirectoriesBeforeFiles() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <lists>
          <list path="https://svn.example.test/trunk/sourcecode">
            <entry kind="file">
              <name>README.md</name>
              <size>128</size>
              <commit revision="12">
                <author>alice</author>
                <date>2026-12-01T10:00:00.000000Z</date>
              </commit>
            </entry>
            <entry kind="dir">
              <name>zzxs验收测试版本</name>
              <commit revision="45">
                <author>bob</author>
                <date>2026-12-02T11:30:00.000000Z</date>
              </commit>
            </entry>
            <entry kind="dir">
              <name>JGBAPPKpbxt XC</name>
              <commit revision="44">
                <author>carol</author>
                <date>2026-12-02T09:15:00.000000Z</date>
              </commit>
            </entry>
          </list>
        </lists>
        """
        let entries = try SVNXMLParser.parseList(Data(xml.utf8))
        #expect(entries.map(\.name) == ["JGBAPPKpbxt XC", "zzxs验收测试版本", "README.md"])
        #expect(entries[0].kind == .directory)
        #expect(entries[0].revision == 44)
        #expect(entries[0].author == "carol")
        #expect(entries[2].kind == .file)
        #expect(entries[2].size == 128)
    }

    @Test func rejectsInvalidSparseChildNames() throws {
        #expect(try SVNCheckout.validatedChildNames(["A", "B", "A", "JGBAPPKpbxt XC", "zzxs验收测试版本"])
                == ["A", "B", "JGBAPPKpbxt XC", "zzxs验收测试版本"])
        for invalid in ["", ".", "..", "a/b", "/abs", "bad\0name", "bad\nname"] {
            #expect(throws: SVNCommandBuilderError.self) {
                _ = try SVNCheckout.validatedChildNames([invalid])
            }
        }
    }

    @Test func sparseCheckoutListsCheckoutsUpdatesCommitsAndProtectsDirtyExclusion() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let client = try makeClient(fixture.sandbox, log: DefaultSvnLog(directory: fixture.sandbox.paths.logs))

        // Populate a parent directory with 4 child projects (including spaces and Chinese characters).
        let seedDir = fixture.sandbox.root.appendingPathComponent("seed")
        _ = try await WorkingCopyEngine.checkout(.init(repository: fixture.repository, destination: seedDir), client: client)
        let seedEngine = WorkingCopyEngine(root: seedDir, id: UUID(), client: client)
        let projects = ["ProjectA", "JGBAPPKpbxt XC", "zzxs验收测试版本", "ProjectExcluded"]
        var seedPaths: [RelativePath] = []
        for project in projects {
            let dir = seedDir.appendingPathComponent(project, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("initial-\(project)\n".utf8).write(to: dir.appendingPathComponent("main.txt"))
            let dirPath = try RelativePath(project)
            let filePath = try RelativePath("\(project)/main.txt")
            try await seedEngine.add([dirPath, filePath])
            seedPaths.append(dirPath)
            seedPaths.append(filePath)
        }
        let seedOutcome = await seedEngine.commit(CommitRequest(
            paths: seedPaths,
            message: "Add multi-project layout",
            author: "tester"
        ))
        if case .committed = seedOutcome { } else {
            Issue.record("Expected seed commit to succeed, got \(seedOutcome)")
        }

        // 1. Remote listing returns all 4 projects.
        let remoteEntries = try await client.listChildren(at: fixture.repository)
        let remoteNames = Set(remoteEntries.map(\.name))
        for project in projects {
            #expect(remoteNames.contains(project))
        }

        // 2. Sparse checkout only 2 selected projects.
        let sparseRoot = fixture.sandbox.root.appendingPathComponent("sparse-copy")
        let selected = ["ProjectA", "JGBAPPKpbxt XC"]
        let checkedOutRoot = try await WorkingCopyEngine.checkout(
            .init(repository: fixture.repository, destination: sparseRoot, selectedChildren: selected),
            client: client
        )
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("ProjectA/main.txt").path))
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("JGBAPPKpbxt XC/main.txt").path))
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("zzxs验收测试版本").path))
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("ProjectExcluded").path))

        // 3. Another commit inside an excluded project does NOT pull it on subsequent update.
        try Data("remote-change\n".utf8).write(to: seedDir.appendingPathComponent("ProjectExcluded/main.txt"))
        let excludedPath = try RelativePath("ProjectExcluded/main.txt")
        _ = await seedEngine.commit(CommitRequest(
            paths: [excludedPath],
            message: "Update excluded project",
            author: "tester"
        ))
        let sparseEngine = WorkingCopyEngine(root: checkedOutRoot, id: UUID(), client: client)
        _ = try await sparseEngine.update(to: .head)
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("ProjectExcluded").path))

        // 4. Editing both selected projects and committing commits both atomically.
        try Data("edited-A\n".utf8).write(to: checkedOutRoot.appendingPathComponent("ProjectA/main.txt"))
        try Data("edited-XC\n".utf8).write(to: checkedOutRoot.appendingPathComponent("JGBAPPKpbxt XC/main.txt"))
        let editedPaths = [try RelativePath("ProjectA/main.txt"), try RelativePath("JGBAPPKpbxt XC/main.txt")]
        let outcome = await sparseEngine.commit(CommitRequest(
            paths: editedPaths,
            message: "Atomic commit across two sparse projects",
            author: "tester"
        ))
        if case .committed(let rev) = outcome {
            #expect(rev > 0)
        } else {
            Issue.record("Expected atomic commit to succeed, got \(outcome)")
        }

        // 5. listRemoteChildren accurately reports checkedOut set.
        let listing = try await sparseEngine.listRemoteChildren()
        #expect(listing.checkedOut == Set(selected))

        // 6. Include another project later.
        _ = try await sparseEngine.updateSparseChildren(include: ["zzxs验收测试版本"], exclude: [])
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("zzxs验收测试版本/main.txt").path))

        // 7. Dirty-tree safety: refuse to exclude a project with local modification or unversioned file.
        let dirtyFile = checkedOutRoot.appendingPathComponent("ProjectA/local-untracked.txt")
        try Data("unsaved\n".utf8).write(to: dirtyFile)
        do {
            _ = try await sparseEngine.updateSparseChildren(include: [], exclude: ["ProjectA"])
            Issue.record("Expected exclusion of dirty directory to throw")
        } catch let error as SvnError {
            #expect(error.kind == .changedOnDisk)
        }
        #expect(FileManager.default.fileExists(atPath: dirtyFile.path))

        // 8. Once clean, excluding ProjectA succeeds and removes it locally.
        try FileManager.default.removeItem(at: dirtyFile)
        _ = try await sparseEngine.updateSparseChildren(include: [], exclude: ["ProjectA"])
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("ProjectA").path))
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("JGBAPPKpbxt XC/main.txt").path))
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("zzxs验收测试版本/main.txt").path))

        // 9. Excluded projects are not reported as checked out and can be re-included.
        let afterExclude = try await sparseEngine.listRemoteChildren()
        #expect(!afterExclude.checkedOut.contains("ProjectA"))
        _ = try await sparseEngine.updateSparseChildren(include: ["ProjectA"], exclude: [])
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("ProjectA/main.txt").path))
        let afterReinclude = try await sparseEngine.listRemoteChildren()
        #expect(afterReinclude.checkedOut.contains("ProjectA"))

        // 10. Ignored local files also block exclusion.
        let ignoredFile = checkedOutRoot.appendingPathComponent("ProjectA/local.o")
        try Data("ignored\n".utf8).write(to: ignoredFile)
        do {
            _ = try await sparseEngine.updateSparseChildren(include: [], exclude: ["ProjectA"])
            Issue.record("Expected exclusion of directory containing ignored file to throw")
        } catch let error as SvnError {
            #expect(error.kind == .changedOnDisk)
        }
        #expect(FileManager.default.fileExists(atPath: ignoredFile.path))
        try FileManager.default.removeItem(at: ignoredFile)
    }
}
