import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct ChangeGroupTests {
    @Test func createsGroupsMovesFilesTogglesAndCommitsOnlyOneGroup() async throws {
        struct Expected: Decodable { let contentChanged: [String]; let added: [String] }
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let expected: Expected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes

        let allReal = Set((expected.contentChanged + expected.added).map(ChangePath.init))
        #expect(allReal.count >= 3)
        let ordered = allReal.sorted { $0.value < $1.value }
        let groupAPaths: Set<ChangePath> = [ordered[0], ordered[1]]
        let groupBPaths: Set<ChangePath> = [ordered[2]]
        let remainingDefault = allReal.subtracting(groupAPaths).subtracting(groupBPaths)

        let groupA = try #require(changes.createGroup(named: "登录功能", initialPaths: groupAPaths))
        let groupB = try #require(changes.createGroup(named: "暂不提交"))
        await changes.movePaths(groupBPaths, toGroup: groupB.id)?.value

        #expect(changes.groups.count == 2)
        #expect(changes.committablePaths(inGroup: groupA.id) == groupAPaths)
        #expect(changes.committablePaths(inGroup: groupB.id) == groupBPaths)

        // Projection places custom groups after the default changes section and removes grouped files from default.
        let defaultRoot = try #require(changes.outline.node(.section(.changes)))
        let defaultPaths = Set(defaultRoot.children.compactMap { node -> ChangePath? in
            if case let .path(path) = node.id { return path }
            return nil
        })
        #expect(defaultPaths == remainingDefault)

        let groupARoot = try #require(changes.outline.node(.group(groupA.id)))
        let groupBRoot = try #require(changes.outline.node(.group(groupB.id)))
        #expect(groupARoot.childCount == groupAPaths.count)
        #expect(groupBRoot.childCount == groupBPaths.count)

        // Selecting "commit only this group" checks strictly that group's files.
        await changes.commitOnlyGroup(groupA.id)?.value
        #expect(changes.outline.commitScope.paths == groupAPaths)
        #expect(changes.checkedCount == groupAPaths.count)

        // Executing commit commits ONLY group A's files, leaving group B and default files intact.
        changes.setCommitMessage("只提交登录功能分组")
        let commitTask = try #require(copy.commit())
        await commitTask.value
        let logOutput = try await fixture.svn(["log", "-v", "--xml", "-r", "2"]).standardOutput
        let entries = try SVNXMLParser.parseLog(logOutput)
        let committedPaths = Set(entries.first?.changedPaths.map { String($0.path.dropFirst()) } ?? [])
        #expect(committedPaths == Set(groupAPaths.map(\.value)))
        #expect(changes.committablePaths(inGroup: groupB.id) == groupBPaths)

        // Toggling group B unchecks and rechecks it cleanly.
        await changes.toggleGroup(groupB.id)?.value
        #expect(changes.outline.commitScope.paths.intersection(groupBPaths) == groupBPaths)
        await changes.toggleGroup(groupB.id)?.value
        #expect(changes.outline.commitScope.paths.intersection(groupBPaths).isEmpty)

        // Rename and delete group B returns its files back to the default changes section.
        await changes.renameGroup(groupB.id, to: "稍后提交")?.value
        #expect(changes.groups.first { $0.id == groupB.id }?.name == "稍后提交")
        await changes.deleteGroup(groupB.id)?.value
        #expect(changes.groups.count == 1)
        let afterDeleteDefault = try #require(changes.outline.node(.section(.changes)))
        let afterDeletePaths = Set(afterDeleteDefault.children.compactMap { node -> ChangePath? in
            if case let .path(path) = node.id { return path }
            return nil
        })
        #expect(groupBPaths.isSubset(of: afterDeletePaths))
    }

    @Test func ignoresUnversionedAndPersistsGroupsAcrossReload() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let unversioned = fixture.workingCopy.appendingPathComponent("scratch.tmp")
        try Data("temp".utf8).write(to: unversioned)

        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes

        let unversionedPath = ChangePath("scratch.tmp")
        #expect(!changes.canMoveToGroup(unversionedPath))

        let movable = try #require(changes.sections.first { $0.kind == .changes }?.rows.first?.path)
        let group = try #require(changes.createGroup(named: "热修复", initialPaths: [movable, unversionedPath]))
        #expect(group.paths == [movable])
        #expect(changes.committablePaths(inGroup: group.id) == [movable])

        // Tree mode projects custom groups with groupFolder nodes.
        changes.setStyle(.tree)
        try await Task.sleep(for: .milliseconds(50))
        #expect(changes.outline.node(.group(group.id)) != nil)

        // Codable round-trip preserves groups and decodes legacy payloads without groups.
        let options = ChangesOptions(groups: [group])
        let encoded = try JSONEncoder().encode(options)
        let decoded = try JSONDecoder().decode(ChangesOptions.self, from: encoded)
        #expect(decoded.groups == [group])
        let legacyJSON = Data("{\"style\":\"flat\",\"sort\":\"path\",\"showIgnored\":false,\"filter\":\"\",\"selection\":[],\"expansion\":[]}".utf8)
        let legacy = try JSONDecoder().decode(ChangesOptions.self, from: legacyJSON)
        #expect(legacy.groups.isEmpty)
    }

    @Test func commitOnlyDefaultChangesIncludesFilteredDefaultFiles() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes

        let realPaths = (changes.sections.first { $0.kind == .changes }?.rows ?? []).map(\.path)
        #expect(realPaths.count >= 3)
        let groupedPath = realPaths[0]
        let defaultPaths = Set(realPaths.dropFirst())

        _ = try #require(changes.createGroup(named: "分组一", initialPaths: [groupedPath]))
        // Filter down to a single default file so other default files are hidden in the outline.
        changes.setFilter(realPaths[1].name)
        try await Task.sleep(for: .milliseconds(250))

        await changes.commitOnlyDefaultChanges()?.value
        #expect(changes.outline.commitScope.paths == defaultPaths)
    }

    @Test func projectsDefaultChangesHeaderWhenOnlyLineEndingsOrUnversionedExist() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        try Data("temp".utf8).write(to: fixture.workingCopy.appendingPathComponent("scratch.tmp"))
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes

        // Commit all actual changes so only line-ending noise and unversioned files remain.
        changes.setCommitMessage("commit actual changes")
        let commitTask = try #require(copy.commit())
        await commitTask.value
        #expect(changes.sections.first { $0.kind == .changes } == nil)

        let lineEndingPath = try #require(changes.sections.first { $0.kind == .lineEndings }?.rows.first?.path)
        let group = try #require(changes.createGroup(named: "换行符分组"))
        await changes.movePaths([lineEndingPath], toGroup: group.id)?.value
        #expect(changes.outline.node(.section(.changes)) != nil)
        #expect(changes.outline.node(.group(group.id)) != nil)
        #expect(changes.outline.node(.section(.unversioned)) != nil)
    }

    @Test func revealActionsExpandAndTargetCustomGroupsForGroupedFiles() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes

        let lineEndingPaths = Set((changes.sections.first { $0.kind == .lineEndings }?.rows ?? []).map(\.path))
        #expect(!lineEndingPaths.isEmpty)
        let group = try #require(changes.createGroup(named: "全部换行符"))
        await changes.movePaths(lineEndingPaths, toGroup: group.id)?.value

        // Collapse the group and reveal via Finder selection.
        changes.setExpanded(.group(group.id), to: false)
        let sample = try #require(lineEndingPaths.first)
        changes.setSelection([sample])
        changes.revealFinderSelection()
        #expect(changes.expansion[.group(group.id)] == true)
        #expect(changes.pendingSectionReveal?.node == .group(group.id))

        // Collapse again and reveal the lineEndings section from Overview when all line-ending files are grouped.
        changes.setExpanded(.group(group.id), to: false)
        changes.revealSection(.lineEndings)
        #expect(changes.expansion[.group(group.id)] == true)
        #expect(changes.pendingSectionReveal?.node == .group(group.id))
    }
}
