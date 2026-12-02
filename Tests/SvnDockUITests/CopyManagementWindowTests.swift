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
    func capturesCheckoutWithDefaultDirectory(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let model = try await appWithFixtures([fixture])
        let directory = URL(fileURLWithPath: "/Users/fixture/SVN Projects", isDirectory: true)
        var preferences = model.workspacePreferences
        preferences.defaultCheckoutDirectory = directory
        model.setWorkspacePreferences(preferences)
        let window = WindowSnapshot(MainWindow(model: model), appearance: dark ? .dark : .light)
        defer { window.close() }
        await window.layout()
        model.presentManagementSheet(.checkout)
        let (sheet, repository, destination) = try await checkoutFields(in: window)
        #expect(destination.stringValue.isEmpty)

        try replaceText(in: repository, with: "https://svn.example.test/svn/example", in: sheet)
        await window.layout()
        #expect(destination.stringValue == directory.path + "/example")
        try replaceText(in: repository, with: "https://svn.example.test/svn/demo", in: sheet)
        try await window.save("checkout-default-directory", milestone: "M2", includingSheet: true)
        #expect(destination.stringValue == directory.path + "/demo")

        let manual = directory.path + "/manual"
        try replaceText(in: destination, with: manual, in: sheet)
        try replaceText(in: repository, with: "https://svn.example.test/svn/other", in: sheet)
        await window.layout()
        #expect(destination.stringValue == manual)
        try replaceText(in: destination, with: "", in: sheet)
        try #require(sheet.makeFirstResponder(repository))
        await window.layout()
        #expect(destination.stringValue == directory.path + "/other")

        model.dismissManagementSheet()
        await window.layout()
        preferences.defaultCheckoutDirectory = nil
        model.setWorkspacePreferences(preferences)
        model.presentManagementSheet(.checkout)
        let (newSheet, reopenedRepository, reopenedDestination) = try await checkoutFields(in: window)
        try replaceText(in: reopenedRepository, with: "https://svn.example.test/svn/demo", in: newSheet)
        await window.layout()
        #expect(reopenedDestination.stringValue.isEmpty)
        model.dismissManagementSheet()
        await model.flushDrafts()
        await window.layout()
    }

    private func checkoutFields(in window: WindowSnapshot) async throws -> (NSWindow, NSTextField, NSTextField) {
        let sheet = try await window.displayAttachedSheet()
        let content = try #require(sheet.contentView)
        // The visible rows are stable even when SwiftUI does not expose its prompts to AppKit.
        let fields = content.descendants(of: NSTextField.self).filter { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor }
            .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        try #require(fields.count == 3)
        return (sheet, fields[0], fields[1])
    }

    private func replaceText(in field: NSTextField, with text: String, in sheet: NSWindow) throws {
        try #require(sheet.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    }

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
