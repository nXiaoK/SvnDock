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
        #expect(try SVNCheckout.validatedChildNames(["A", "B", "A", "JGBAPPKpbxt XC", "trunk/sourcecode/zzxs验收测试版本"])
                == ["A", "B", "JGBAPPKpbxt XC", "trunk/sourcecode/zzxs验收测试版本"])
        #expect(SVNCheckout.collapsedPaths(["trunk", "trunk/sourcecode/AppA", "branches/v1"])
                == ["trunk", "branches/v1"])
        #expect(SVNCheckout.ancestorLevels(for: ["trunk/sourcecode/AppA", "trunk/sourcecode/AppB", "branches/v1/Other"])
                == [["branches", "trunk"], ["branches/v1", "trunk/sourcecode"]])
        for invalid in ["", ".", "..", "a/../b", "a/./b", "a//b", "/abs", "a/", "bad\0name", "bad\nname"] {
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

    @Test func nestedSparseCheckoutPullsOnlySelectedSubtreesAndListsRecursively() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let client = try makeClient(fixture.sandbox, log: DefaultSvnLog(directory: fixture.sandbox.paths.logs))

        let seedDir = fixture.sandbox.root.appendingPathComponent("nested-seed")
        _ = try await WorkingCopyEngine.checkout(.init(repository: fixture.repository, destination: seedDir), client: client)
        let seedEngine = WorkingCopyEngine(root: seedDir, id: UUID(), client: client)
        let subtrees = [
            "trunk/sourcecode/AppA",
            "trunk/sourcecode/AppB",
            "trunk/sourcecode/AppExcluded",
            "branches/v1/Other"
        ]
        var addedDirs = Set<String>()
        var seedPaths: [RelativePath] = []
        for subtree in subtrees {
            let dir = seedDir.appendingPathComponent(subtree, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("nested-\(subtree)\n".utf8).write(to: dir.appendingPathComponent("code.txt"))
            var walk = ""
            for segment in subtree.split(separator: "/") {
                walk = walk.isEmpty ? String(segment) : "\(walk)/\(segment)"
                if addedDirs.insert(walk).inserted {
                    seedPaths.append(try RelativePath(walk))
                }
            }
            seedPaths.append(try RelativePath("\(subtree)/code.txt"))
        }
        try await seedEngine.add(seedPaths)
        let seedOutcome = await seedEngine.commit(CommitRequest(
            paths: seedPaths,
            message: "Add nested directory layout",
            author: "tester"
        ))
        if case .committed = seedOutcome { } else {
            Issue.record("Expected nested seed commit to succeed, got \(seedOutcome)")
        }

        // Sparse checkout only deep subtree trunk/sourcecode/AppA.
        let sparseRoot = fixture.sandbox.root.appendingPathComponent("nested-sparse")
        let checkedOutRoot = try await WorkingCopyEngine.checkout(
            .init(repository: fixture.repository, destination: sparseRoot, selectedChildren: ["trunk/sourcecode/AppA"]),
            client: client
        )
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("trunk/sourcecode/AppA/code.txt").path))
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("trunk/sourcecode/AppB").path))
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("trunk/sourcecode/AppExcluded").path))
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("branches").path))

        // Recursive remote listing accurately reports partial ancestors and checked-out leaf.
        let sparseEngine = WorkingCopyEngine(root: checkedOutRoot, id: UUID(), client: client)
        let rootListing = try await sparseEngine.listRemoteChildren()
        #expect(rootListing.partial.contains("trunk"))
        #expect(!rootListing.checkedOut.contains("branches"))

        let trunkListing = try await sparseEngine.listRemoteChildren(at: "trunk")
        #expect(trunkListing.entries.map(\.name).contains("sourcecode"))
        #expect(trunkListing.partial.contains("trunk/sourcecode"))

        let sourceListing = try await sparseEngine.listRemoteChildren(at: "trunk/sourcecode")
        #expect(sourceListing.checkedOut == ["trunk/sourcecode/AppA"])

        // Dynamically include AppB and exclude AppA at nested depth.
        _ = try await sparseEngine.updateSparseChildren(include: ["trunk/sourcecode/AppB"], exclude: ["trunk/sourcecode/AppA"])
        #expect(FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("trunk/sourcecode/AppB/code.txt").path))
        #expect(!FileManager.default.fileExists(atPath: checkedOutRoot.appendingPathComponent("trunk/sourcecode/AppA").path))
    }

    @Test func fullCheckoutHistoryOmitsDeeplyExcludedDirectoriesAndFiles() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let sandbox = fixture.sandbox
        let other = fixture.root.appendingPathComponent("other")
        let module = "trunk/示例 & module"
        let folder = module + "/optional"
        let excluded = folder + "/item.txt"
        let excludedFile = module + "/standalone.txt"
        let included = module + "/included.txt"
        try FileManager.default.createDirectory(at: other.appendingPathComponent(folder), withIntermediateDirectories: true)
        for file in [excluded, excludedFile, included] {
            try Data("first\n".utf8).write(to: other.appendingPathComponent(file))
        }
        // Push the excluded entries beyond the first XML buffer without adding log targets per file.
        let fullTree = other.appendingPathComponent("trunk/full")
        try FileManager.default.createDirectory(at: fullTree, withIntermediateDirectories: false)
        for index in 0..<120 {
            try Data("unchanged\n".utf8).write(to: fullTree.appendingPathComponent("item-\(index).txt"))
        }
        _ = try await sandbox.svn(["add", "--", "trunk"], in: other)
        _ = try await sandbox.svn(["commit", "-m", "Create nested directories", "--", "trunk"], in: other)
        let log = DefaultSvnLog(directory: sandbox.paths.logs)
        let client = try makeClient(sandbox, log: log)
        let root = try await WorkingCopyEngine.checkout(
            .init(repository: fixture.repository, destination: sandbox.root.appendingPathComponent("full")), client: client
        )
        let engine = WorkingCopyEngine(root: root, id: UUID(), client: client)
        _ = try await engine.updateSparseChildren(include: [], exclude: [folder, excludedFile])
        for file in [excluded, excludedFile, included] {
            try Data("second\n".utf8).write(to: other.appendingPathComponent(file))
            _ = try await sandbox.svn(["commit", "-m", "Nested edit \(file)", "--", file], in: other)
        }

        let start = await log.entries().count
        let page = try await engine.log(.init(path: .root, limit: 10))
        #expect(page.entries.map(\.revision) == [6, 3, 2, 1])
        let commands = await log.entries().dropFirst(start)
        #expect(commands.count { $0.command == "info" } <= 3)
        let filtered = try await engine.log(.init(path: .root, limit: 10, search: "*Nested edit*"))
        #expect(filtered.entries.map(\.revision) == [6])
        #expect(try await engine.countIncomingRevisions(after: 3, through: 6) == 1)
    }

    @Test func sparseWorkingCopyHistoryShowsOnlyCheckedOutSubtrees() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let client = try makeClient(fixture.sandbox, log: DefaultSvnLog(directory: fixture.sandbox.paths.logs))

        let seedDir = fixture.sandbox.root.appendingPathComponent("history-seed")
        _ = try await WorkingCopyEngine.checkout(.init(repository: fixture.repository, destination: seedDir), client: client)
        let seedEngine = WorkingCopyEngine(root: seedDir, id: UUID(), client: client)

        let files = [
            "trunk/docment/readme.txt",
            "trunk/sourcecode/gczj-ui/app.txt",
            "trunk/sourcecode/gczj/other.txt",
            "branches/v1/FileTypeEnums.java"
        ]
        var added = Set<String>()
        var seedPaths: [RelativePath] = []
        for file in files {
            let url = seedDir.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("init-\(file)\n".utf8).write(to: url)
            var walk = ""
            for segment in file.split(separator: "/") {
                walk = walk.isEmpty ? String(segment) : "\(walk)/\(segment)"
                if added.insert(walk).inserted {
                    seedPaths.append(try RelativePath(walk))
                }
            }
        }
        try await seedEngine.add(seedPaths)
        _ = await seedEngine.commit(CommitRequest(paths: seedPaths, message: "Initial layout", author: "tester"))

        // Commit separately to checked-out and unchecked subtrees.
        func commitEdit(_ path: String, content: String, message: String) async throws -> Int {
            try Data(content.utf8).write(to: seedDir.appendingPathComponent(path))
            let outcome = await seedEngine.commit(CommitRequest(
                paths: [try RelativePath(path)],
                message: message,
                author: "tester"
            ))
            guard case .committed(let rev) = outcome else {
                Issue.record("Expected commit \(message) to succeed, got \(outcome)")
                return 0
            }
            return rev
        }

        let docRev = try await commitEdit("trunk/docment/readme.txt", content: "v2\n", message: "Docment commit")
        let branchRev = try await commitEdit("branches/v1/FileTypeEnums.java", content: "v2\n", message: "Branch-only commit")
        let uncheckedSiblingRev = try await commitEdit("trunk/sourcecode/gczj/other.txt", content: "v2\n", message: "Unchecked sibling commit")
        let uiRev = try await commitEdit("trunk/sourcecode/gczj-ui/app.txt", content: "v2\n", message: "UI commit")

        // Sparse checkout only trunk/docment and trunk/sourcecode/gczj-ui.
        let sparseRoot = fixture.sandbox.root.appendingPathComponent("sparse-history-wc")
        let checkedOutRoot = try await WorkingCopyEngine.checkout(
            .init(repository: fixture.repository, destination: sparseRoot,
                  selectedChildren: ["trunk/docment", "trunk/sourcecode/gczj-ui"]),
            client: client
        )
        let sparseEngine = WorkingCopyEngine(root: checkedOutRoot, id: UUID(), client: client)

        // 1. Unfiltered history only includes commits touching checked-out subtrees.
        let page = try await sparseEngine.log(LogQuery(path: .root, limit: 50))
        let revisions = Set(page.entries.map(\.revision))
        #expect(revisions.contains(docRev))
        #expect(revisions.contains(uiRev))
        #expect(!revisions.contains(branchRev))
        #expect(!revisions.contains(uncheckedSiblingRev))

        // 2. Filtered/searched history also excludes unchecked subtrees.
        let filtered = try await sparseEngine.log(LogQuery(path: .root, limit: 50, search: "*commit*"))
        let filteredRevisions = Set(filtered.entries.map(\.revision))
        #expect(filteredRevisions.contains(docRev))
        #expect(filteredRevisions.contains(uiRev))
        #expect(!filteredRevisions.contains(branchRev))
        #expect(!filteredRevisions.contains(uncheckedSiblingRev))

        // 3. Incoming revision count only counts revisions touching checked-out subtrees.
        let baseRev = uiRev
        _ = try await commitEdit("branches/v1/FileTypeEnums.java", content: "v3\n", message: "Another branch-only commit")
        let newUIRev = try await commitEdit("trunk/sourcecode/gczj-ui/app.txt", content: "v3\n", message: "Second UI commit")
        let incomingCount = try await sparseEngine.countIncomingRevisions(after: baseRev, through: newUIRev)
        #expect(incomingCount == 1)

        // 4. Excluding trunk/docment removes Docment commit from history.
        _ = try await sparseEngine.updateSparseChildren(include: [], exclude: ["trunk/docment"])
        let afterExclude = try await sparseEngine.log(LogQuery(path: .root, limit: 50))
        let afterExcludeRevs = Set(afterExclude.entries.map(\.revision))
        #expect(!afterExcludeRevs.contains(docRev))
        #expect(afterExcludeRevs.contains(uiRev))
        #expect(afterExcludeRevs.contains(newUIRev))
        #expect(!afterExcludeRevs.contains(branchRev))

        // 5. Full (infinity) checkout with an excluded top-level directory also hides excluded history.
        let fullRoot = fixture.sandbox.root.appendingPathComponent("full-then-exclude-wc")
        let fullCheckedOut = try await WorkingCopyEngine.checkout(
            .init(repository: fixture.repository, destination: fullRoot),
            client: client
        )
        let fullEngine = WorkingCopyEngine(root: fullCheckedOut, id: UUID(), client: client)
        _ = try await fullEngine.updateSparseChildren(include: [], exclude: ["branches"])
        let fullAfterExclude = try await fullEngine.log(LogQuery(path: .root, limit: 50))
        let fullAfterExcludeRevs = Set(fullAfterExclude.entries.map(\.revision))
        #expect(!fullAfterExcludeRevs.contains(branchRev))
        #expect(fullAfterExcludeRevs.contains(docRev))
        #expect(fullAfterExcludeRevs.contains(uiRev))

        // 6. Paging / jumping to a revision before a newer checked-out subproject existed still returns older subproject history.
        let newerDir = seedDir.appendingPathComponent("trunk/newer-app", isDirectory: true)
        try FileManager.default.createDirectory(at: newerDir, withIntermediateDirectories: true)
        try Data("new\n".utf8).write(to: newerDir.appendingPathComponent("main.txt"))
        let newerPaths = [try RelativePath("trunk/newer-app"), try RelativePath("trunk/newer-app/main.txt")]
        try await seedEngine.add(newerPaths)
        _ = await seedEngine.commit(CommitRequest(paths: newerPaths, message: "Create newer-app", author: "tester"))
        _ = try await sparseEngine.updateSparseChildren(include: ["trunk/newer-app"], exclude: [])

        let pagedBeforeNewer = try await sparseEngine.log(LogQuery(path: .root, limit: 50, startingRevision: uiRev))
        let pagedRevs = Set(pagedBeforeNewer.entries.map(\.revision))
        #expect(pagedRevs.contains(uiRev))
        #expect(!pagedRevs.contains(branchRev))
    }
}
