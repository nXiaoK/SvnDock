import AppKit
import SvnDockFeatures
import SvnKit
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct MixedConflictWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAndResolvesMixedConflict(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.conflictsMixed)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let path = ChangePath("notes.txt")
        copy.showConflict(path)
        await copy.conflict.waitForDescription()
        #expect(copy.conflict.description?.sources.map(\.kind) == [.text, .property])
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        #expect(copy.merge.conflictProgress?.current == 1)
        #expect(copy.merge.conflictProgress?.total == 2)
        #expect(copy.merge.display != nil)

        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light)
        defer { window.close() }
        let grid = try await mergeGrid(in: window)
        #expect(grid.panes.count == 3)
        try await window.save("conflict-mixed", milestone: "M6")

        let statusArguments = ["status", "--xml", "--depth", "empty", "--", path.value]
        func conflictStatus() async throws -> StatusEntry {
            let xml = try await fixture.svn(statusArguments).standardOutput
            return try #require(SVNXMLParser.parseStatus(xml, workingCopyURL: fixture.workingCopy).first)
        }
        let status = try await conflictStatus()
        #expect(status.status == .conflicted && status.propertyStatus == .conflicted)
        let file = fixture.workingCopy.appendingPathComponent(path.value)
        let before = try Data(contentsOf: file)
        copy.merge.resolve(with: .theirs)
        let next = try #require(copy.saveConflict())
        await next.value
        #expect(copy.merge.conflictProgress?.current == 2)
        #expect(copy.counts?.conflicts == 1)
        #expect(try await conflictStatus() == status)
        #expect(try Data(contentsOf: file) == before)
        #expect(try await fixture.svn(["propget", "--strict", "owner", path.value]).standardOutputString == "team-local")
        guard case .properties(let properties) = copy.merge.otherConflict else {
            Issue.record("Expected the property conflict after the text decision.")
            return
        }
        #expect(properties.map(\.name) == ["owner"])
        copy.merge.chooseProperty("owner", as: .custom)
        copy.merge.editProperty("owner", value: "team-reviewed")
        let finish = try #require(copy.saveConflict())
        await finish.value
        #expect(!copy.merge.isPresented)
        #expect(copy.counts?.conflicts == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Heading\nremote content\nFooter\n")
        #expect(try await fixture.svn(["propget", "--strict", "owner", path.value]).standardOutputString == "team-reviewed")
    }
}
