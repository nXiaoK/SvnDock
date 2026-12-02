import AppKit
import Observation
import SwiftUI
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct SettingsWindowTests {
    @Test func opensTheDefaultCheckoutDirectoryPicker() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await appWithFixtures([fixture])
        var preferences = app.workspacePreferences
        preferences.defaultCheckoutDirectory = fixture.root
        app.setWorkspacePreferences(preferences)
        let snapshot = WindowSnapshot(WorkspaceSettingsView(model: app, systemSettings: .init(), initialPage: .svn),
                                      appearance: .light, size: DesignMetrics.settingsSize)
        defer { snapshot.close() }
        await snapshot.layout()
        try clickChooseFolder(in: snapshot.window)
        let panel = try #require(snapshot.window.attachedSheet as? NSOpenPanel)
        defer { snapshot.window.endSheet(panel, returnCode: .cancel) }
        #expect(panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection)
        #expect(panel.directoryURL?.resolvingSymlinksInPath() == fixture.root.resolvingSymlinksInPath())
    }

    @Test func savesOnlyTheConfirmedDefaultCheckoutDirectory() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let sandbox = fixture.sandbox
        let previous = fixture.root
        let chosen = sandbox.root.appendingPathComponent("Checkout Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: false)
        let app = try await appWithFixtures([fixture])
        var preferences = app.workspacePreferences
        preferences.defaultCheckoutDirectory = previous
        app.setWorkspacePreferences(preferences)
        let view = WorkspaceSettingsView(model: app, systemSettings: .init(), initialPage: .svn,
                                         presentCheckoutDirectory: { window, initialDirectory, select in
            #expect(initialDirectory == previous)
            let sheet = NSPanel(contentRect: .init(x: 0, y: 0, width: 350, height: 180),
                                styleMask: [.titled], backing: .buffered, defer: false)
            window.beginSheet(sheet) { response in
                if response == .OK { select(chosen) }
            }
        })
        let snapshot = WindowSnapshot(view, appearance: .light, size: DesignMetrics.settingsSize)
        defer { snapshot.close() }
        await snapshot.layout()
        try clickChooseFolder(in: snapshot.window)
        let cancelled = try #require(snapshot.window.attachedSheet)
        snapshot.window.endSheet(cancelled, returnCode: .cancel)
        await snapshot.layout()
        #expect(app.workspacePreferences.defaultCheckoutDirectory == previous)
        try clickChooseFolder(in: snapshot.window)
        let confirmed = try #require(snapshot.window.attachedSheet)
        snapshot.window.endSheet(confirmed, returnCode: .OK)
        await snapshot.layout()
        #expect(app.workspacePreferences.defaultCheckoutDirectory == chosen.standardizedFileURL)
        await app.flushDrafts()
        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await reopened.start()
        let saved = try #require(reopened.workspacePreferences.defaultCheckoutDirectory)
        #expect(saved == chosen.standardizedFileURL)
        #expect(CopyCheckoutRequest.suggestedDestination(for: "https://svn.example.test/svn/demo", in: saved)?.path
                == chosen.appendingPathComponent("demo", isDirectory: true).path)
    }

    private func clickChooseFolder(in window: NSWindow) throws {
        let content = try #require(window.contentView)
        let button = try #require(content.descendants(of: NSButton.self).first {
            $0.accessibilityIdentifier() == "choose-default-checkout-directory"
        })
        let action = try #require(button.action)
        try #require(button.isEnabled && NSApp.sendAction(action, to: button.target, from: button))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAdditionalSettingsPages(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await appWithFixtures([fixture])
        var preferences = app.workspacePreferences
        preferences.defaultCheckoutDirectory = URL(fileURLWithPath: "/Users/fixture/SVN Projects", isDirectory: true)
        app.setWorkspacePreferences(preferences)
        await app.flushDrafts()
        let page = SettingsPageSelection()
        let view = SettingsSnapshotHost(model: app, systems: .init(), selection: page)
        let snapshot = WindowSnapshot(view, appearance: dark ? .dark : .light, size: DesignMetrics.settingsSize)
        defer { snapshot.close() }
        var captures: Set<Data> = []
        for current in [WorkspaceSettingsView.Page.compare, .commit, .svn, .advanced] {
            page.current = current
            await snapshot.layoutContent()
            if current == .svn {
                await app.detectSvn()?.value
                guard case .available = app.svnToolStatus else {
                    Issue.record("Expected the configured SVN version on the settings page.")
                    return
                }
            }
            let path = try await assertSettingsSnapshot(snapshot, name: "settings-" + current.rawValue, milestone: "M6b")
            captures.insert(try Data(contentsOf: path))
        }
        #expect(captures.count == 4)
    }

    @Test func diagnosticsExportContainsOnlyStructuredCommandMetadata() throws {
        let privateValue = "https://fixture:plain-secret@example.test/repository"
        let data = try JSONSerialization.data(withJSONObject: [
            "id": UUID().uuidString, "copyID": UUID().uuidString, "copyName": privateValue, "detail": privateValue,
            "action": "update", "duration": 0.8, "result": "failed", "finishedAt": 0,
            "commands": [
                ["id": UUID().uuidString, "command": "update", "arguments": [privateValue, "plain-secret"],
                 "duration": 0.7, "exitCode": 1, "errorCodes": [170001], "outputTail": privateValue],
                ["id": UUID().uuidString, "command": privateValue, "arguments": [], "duration": 0.1,
                 "exitCode": 1, "errorCodes": [], "outputTail": "plain-secret"]
            ]
        ])
        let record = try JSONDecoder().decode(ActivityRecord.self, from: data)
        let text = try String(decoding: DiagnosticFile(records: [record]).data(), as: UTF8.self)
        #expect(text.contains("update"))
        #expect(text.contains("170001"))
        #expect(!text.contains("plain-secret"))
        #expect(!text.contains("example.test"))
        #expect(!text.contains("outputTail"))
        #expect(!text.contains("arguments"))
    }

}

@MainActor @Observable private final class SettingsPageSelection {
    var current = WorkspaceSettingsView.Page.compare
}

private struct SettingsSnapshotHost: View {
    let model: AppModel
    let systems: WorkspaceSystemSettings
    let selection: SettingsPageSelection

    var body: some View {
        WorkspaceSettingsView(model: model, systemSettings: systems, initialPage: selection.current)
            .id(selection.current)
    }
}

@MainActor
@discardableResult
func assertSettingsSnapshot(_ window: WindowSnapshot, name: String, milestone: String = "M6") async throws -> URL {
    let path = try await window.save(name, milestone: milestone)
    let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: path)))
    #expect(bitmap.pixelsWide == Int(window.window.frame.width * window.window.backingScaleFactor))
    #expect(bitmap.pixelsHigh == Int(window.window.frame.height * window.window.backingScaleFactor))
    let host = try #require(window.window.contentView)
    let forms = host.descendants(of: NSScrollView.self).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.frame.isEmpty }
    #expect(!forms.isEmpty)
    #expect(forms.allSatisfy { scroll in
        scroll.contentView.bounds.width > DesignMetrics.settingsSize.width / 2
            && scroll.bounds.contains(scroll.contentView.frame)
    })
    return path
}
