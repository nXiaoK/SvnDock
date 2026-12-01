import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct CommitDraftTests {
    @Test func recentMessagesKeepTwentyUniqueEntriesInUseOrder() {
        var draft = CommitDraft()
        for number in 0..<21 { draft.recordSuccess("Message \(number)", submittedFrom: "") }
        draft.message = "new unsent draft"
        draft.recordSuccess("Message 2", submittedFrom: "previously submitted draft")
        #expect(draft.message == "new unsent draft")
        #expect(draft.recentMessages.count == 20)
        #expect(draft.recentMessages.first == "Message 2")
        #expect(draft.recentMessages.last == "Message 1")
        #expect(!draft.recentMessages.contains("Message 0"))
    }

    @Test func keepsExclusionsAndDraftAcrossRefreshAndRestartAndPrunesCleanPaths() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let id = UUID()
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([
            .init(id: id, path: fixture.workingCopy.path, name: "eol-noise", order: 0)
        ])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let copy = try #require(app.selected)
        let changes = copy.changes
        let file = try #require(changes.sections.first?.rows.first { $0.status == .modified }?.path)
        let noise = try #require(changes.sections.first { $0.kind == .lineEndings }?.rows.first?.path)
        let unversioned = try #require(changes.sections.first { $0.kind == .unversioned }?.rows.first?.path)
        #expect(changes.selection.isEmpty)
        #expect(changes.checkedCount == 4)
        #expect(changes.commitBlock == .missingMessage)
        await changes.toggleCommitPaths([file])?.value
        await changes.toggleCommitPaths([noise])?.value
        #expect(changes.toggleCommitPaths([unversioned]) == nil)
        await copy.refresh()
        #expect(changes.checkedCount == 4)
        try assertExcluded(file, in: changes)
        changes.setCommitMessage("临时夹具说明\n第二行")
        #expect(changes.commitBlock == nil)
        let savedBeforeFlush = await WorkingCopyStateStore(paths: sandbox.paths).load(id: id, path: copy.localPath)
        #expect(savedBeforeFlush?.draft?.message != changes.commitMessage)
        await app.flushDrafts()

        let restarted = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await restarted.start()
        let restored = try #require(restarted.selected?.changes)
        #expect(restored.commitMessage == "临时夹具说明\n第二行")
        #expect(restored.checkedCount == 4)
        #expect(restored.outline.commitScope.paths.contains(noise))
        try assertExcluded(file, in: restored)

        _ = try await fixture.svn(["revert", "--", file.value])
        await restarted.selected?.refresh()
        #expect(!restored.draft.excluded.contains(file))
        #expect(restored.outline.commitScope.paths.contains(noise))
    }

    @Test func onlySelectedIncludesRequiredParentsAndTreeShowsMixedState() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let sandbox = fixture.sandbox
        let folder = fixture.workingCopy.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["one.txt", "two.txt"] {
            try Data("new file\n".utf8).write(to: folder.appendingPathComponent(name))
        }
        _ = try await fixture.svn(["add", "--", "new"])
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([
            .init(id: UUID(), path: fixture.workingCopy.path, name: "incoming", order: 0)
        ])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let changes = try #require(app.selected?.changes)
        let first = ChangePath("new/one.txt")
        let changed = ChangePath("docs/page1.md")
        let folderPath = ChangePath("new")
        await changes.setStyle(.tree)?.value
        let initialFocus = changes.commitFocusRequest
        changes.setSelection([first, changed])
        await changes.onlyCommitPaths(changes.selection)?.value
        #expect(changes.commitFocusRequest != initialFocus)
        #expect(changes.selection == [first, changed])
        #expect(changes.checkedCount == 2)
        #expect(changes.requiredParentCount == 1)
        #expect(changes.outline.commitScope.paths == [first, changed, folderPath])
        let section = try #require(changes.outline.roots.first { $0.id == .section(.changes) })
        guard case .section(.changes, _, .mixed) = section.content,
              let folder = section.children.first(where: { $0.id == .path(folderPath) }),
              case let .row(row) = folder.content else {
            Issue.record("Expected a mixed section and tree directory")
            return
        }
        #expect(row.mark == .mixed)
        #expect(!row.excluded)
        #expect(folder.children.count == 2)
    }

    private func assertExcluded(_ path: ChangePath, in changes: ChangesModel) throws {
        let node = try #require(changes.outline.roots.flatMap(\.children).first { $0.id == .path(path) })
        guard case let .row(row) = node.content else { Issue.record("Expected a file row"); return }
        #expect(row.mark == .unchecked)
        #expect(row.excluded)
    }
}
