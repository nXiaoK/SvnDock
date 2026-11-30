import AppKit
@testable import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct OverviewWindowTests {
    @Test func overviewCardsJumpToASectionAndMultiselectionKeepsItsStatusTotals() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes
        #expect(copy.counts == CopyCounts(changes: 5, conflicts: 0, lineEndings: 1_970, unversioned: 1))
        #expect(OverviewPane(copy: copy).showsLineEndingTip)

        let real = try #require(changes.sections.first { $0.kind == .changes })
        let modified = try #require(real.rows.first { $0.status == .modified })
        let added = try #require(real.rows.first { $0.status == .added })
        let unversioned = try #require(changes.sections.first { $0.kind == .unversioned }?.rows.first)
        for appearance in WindowSnapshot.Appearance.allCases {
            changes.setSelection([])
            changes.setExpanded(.section(.lineEndings), to: false)
            changes.rememberScroll(nil)
            let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { window.close() }
            try await window.save("overview")
            #expect(window.window.frame.size == NSSize(width: 1_440, height: 900))

            let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
            let endings = try #require(outline.item(atRow: 6))
            #expect(!outline.isItemExpanded(endings))
            changes.revealSection(.lineEndings)
            await window.layout()
            #expect(outline.isItemExpanded(endings))
            #expect(outline.enclosingScrollView?.documentVisibleRect.minY == outline.rect(ofRow: 6).minY)
            #expect(changes.selection.isEmpty)
            #expect(changes.expansion[.section(.lineEndings)] == true)

            changes.setExpanded(.section(.lineEndings), to: false)
            changes.setSelection([modified.path, added.path, unversioned.path])
            try await window.save("multi-selection")
            #expect(changes.selectionSummary == [.init(status: .modified, count: 1),
                                                  .init(status: .added, count: 1),
                                                  .init(status: .unversioned, count: 1)])
            #expect(outline.selectedRowIndexes.count == 3)
            #expect(window.window.contentView?.descendants(of: AlignedTextGridView.self).isEmpty == true)
        }
    }
}
