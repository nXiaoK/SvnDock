import AppKit
@testable import SvnDockFeatures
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

    @Test func capturesCommandPalette() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox)
        var preferences = app.workspacePreferences
        preferences.theme = .raycast
        app.setWorkspacePreferences(preferences)
        let snapshot = WindowSnapshot(MainWindow(model: app, showsCommandPaletteInitially: true), appearance: .dark)
        defer { snapshot.close() }
        await snapshot.layout()
        let root = try #require(snapshot.window.contentView)
        #expect(root.descendants(of: NSTextField.self).contains { $0.placeholderString == "输入命令、工作副本或主题…" })
        try await snapshot.save("theme-raycast-command-palette", milestone: "Themes")
    }

    @Test func selectedRowsKeepNormalInteriorContrastInSoftSelectionThemes() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox)
        let copy = try #require(app.selected)
        let firstPath = try #require(copy.changes.sections.first?.rows.first?.path)
        copy.changes.setSelection([firstPath])
        for theme in [InterfaceTheme.vercel, .linear] {
            var preferences = app.workspacePreferences
            preferences.theme = theme
            app.setWorkspacePreferences(preferences)
            let snapshot = WindowSnapshot(MainWindow(model: app), appearance: .light)
            defer { snapshot.close() }
            await snapshot.layout()
            let root = try #require(snapshot.window.contentView)
            let outline = try #require(root.descendants(of: ChangesOutlineTable.self).first)
            let selectedRow = outline.selectedRow
            #expect(selectedRow >= 0)
            let rowView = try #require(outline.rowView(atRow: selectedRow, makeIfNecessary: false) as? ThemedRowView)
            #expect(rowView.interiorBackgroundStyle == .normal)
            try await snapshot.save("theme-\(theme.rawValue)-selected", milestone: "Themes")
        }
    }

    @Test func capturesActivityDrawerInAllThemes() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox)
        let copy = try #require(app.selected)
        let scope = app.activity.scope(copyID: copy.id, name: copy.name)
        let runningID = await scope.begin(.update, .updatingFiles, nil, {})
        app.activity.setPanelPresented(true)
        let cases: [(InterfaceTheme, WindowSnapshot.Appearance)] = [
            (.linear, .dark),
            (.raycast, .dark),
            (.vercel, .light),
        ]
        for (theme, appearance) in cases {
            var preferences = app.workspacePreferences
            preferences.theme = theme
            app.setWorkspacePreferences(preferences)
            let snapshot = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { snapshot.close() }
            await snapshot.layout()
            try await snapshot.save("theme-\(theme.rawValue)-activity-drawer", milestone: "Themes")
        }
        await scope.finish(runningID, .succeeded, nil)
    }
}
