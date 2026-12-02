import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct CopyManagementWindowTests {
    @Test func capturesWelcomeAndCheckoutLight() async throws { try await capture(.light) }
    @Test func capturesWelcomeAndCheckoutDark() async throws { try await capture(.dark) }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesRelocateRepositorySheet(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let model = try await appWithFixtures([fixture])
        let copy = try #require(model.selected)
        let address = try #require(copy.info?.repositoryURL?.absoluteString)
        let window = WindowSnapshot(MainWindow(model: model), appearance: dark ? .dark : .light)
        defer { window.close() }
        await window.layout()
        model.presentManagementSheet(.relocate(copy.id))
        #expect(model.managementSheet == .relocate(copy.id))
        try await window.save("relocate-sheet", milestone: "M2", includingSheet: true)
        let sheet = try #require(window.window.attachedSheet)
        let field = try #require(sheet.contentView?.descendants(of: NSTextField.self).first { $0.isEditable })
        #expect(field.stringValue == address)
        #expect(field.frame.width >= DesignMetrics.contentIdeal)
        let sameAddress = try #require(CopyRelocationRequest(repositoryAddress: field.stringValue))
        #expect(!copy.canRelocateRepository(to: sameAddress))
        model.dismissManagementSheet()
        await window.layout()
    }

    private func capture(_ appearance: WindowSnapshot.Appearance) async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let sandbox = fixture.sandbox
        let model = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await model.start()
        let window = WindowSnapshot(MainWindow(model: model), appearance: appearance)
        defer { window.close() }
        try await window.save("welcome", milestone: "M2")
        let content = try #require(window.window.contentView)
        let split = try #require(content.descendants(of: NSSplitView.self).first { $0.arrangedSubviews.count == 2 })
        #expect(split.arrangedSubviews[1].frame.width > DesignMetrics.detailMinimum)
        #expect(model.workingCopies.isEmpty)
        #expect(model.selectedID == nil)
        #expect(model.canManageCopies && model.canCheckout)

        await model.addExistingCopies([fixture.workingCopy.appendingPathComponent("legacy", isDirectory: true)])?.value
        #expect(model.selected?.info?.revision == 1)
        await window.layout()
        #expect(content.descendants(of: NSSplitView.self).contains { $0.arrangedSubviews.count == 3 })
        model.presentManagementSheet(.checkout)
        #expect(model.managementSheet == .checkout)
        try await window.save("checkout-sheet", milestone: "M2", includingSheet: true)
        #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
        let sheet = try #require(window.window.attachedSheet)
        #expect(sheet.frame.size.width >= DesignMetrics.contentIdeal)
        #expect(sheet.frame.height > DesignMetrics.composerMinimumHeight)
        model.dismissManagementSheet()
        await window.layout()
        #expect(model.managementSheet == nil)
    }
}
