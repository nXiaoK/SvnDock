import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import SwiftUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct ThemeWindowTests {
    @Test func capturesInterfaceThemes() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox)
        let copy = try #require(app.selected)
        copy.changes.setSelection([])
        for theme in InterfaceTheme.allCases where theme != .native {
            var preferences = app.workspacePreferences
            preferences.theme = theme
            app.setWorkspacePreferences(preferences)
            for appearance in WindowSnapshot.Appearance.allCases {
                let snapshot = WindowSnapshot(MainWindow(model: app), appearance: appearance)
                defer { snapshot.close() }
                await snapshot.layout()
                let expected = DesignTheme.of(theme).windowSwatch.ns
                let painted = try #require(snapshot.window.backgroundColor)
                snapshot.window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    #expect(painted.usingColorSpace(.sRGB) == expected.usingColorSpace(.sRGB))
                }
                try await snapshot.save("theme-\(theme.rawValue)", milestone: "Themes")
            }
        }

        var preferences = app.workspacePreferences
        preferences.theme = .native
        preferences.appearance = .dark
        app.setWorkspacePreferences(preferences)
        let snapshot = WindowSnapshot(MainWindow(model: app), appearance: .light)
        defer { snapshot.close() }
        await snapshot.layout()
        #expect(snapshot.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        #expect(snapshot.window.backgroundColor == .windowBackgroundColor)
    }

    @Test func settingsListTheThemesAndAppearances() async throws {
        let sandbox = try Sandbox()
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        var preferences = app.workspacePreferences
        preferences.theme = .linear
        app.setWorkspacePreferences(preferences)
        let snapshot = WindowSnapshot(WorkspaceSettingsView(model: app, systemSettings: .init(), initialPage: .appearance),
                                      appearance: .dark)
        defer { snapshot.close() }
        try await snapshot.save("settings-appearance", milestone: "Themes")
        #expect(snapshot.window.backgroundColor?.usingColorSpace(.sRGB) != nil)
    }
}
