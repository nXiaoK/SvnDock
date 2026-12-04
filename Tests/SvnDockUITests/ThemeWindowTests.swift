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

    @Test func revisionFileCellUsesLabelColorInSoftSelectionThemes() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox)
        let copy = try #require(app.selected)
        copy.setMode(.history)
        await copy.history.waitForPage()
        let firstRevision = try #require(copy.history.items.compactMap { item -> Int? in
            if case let .revision(row) = item { return row.number }
            return nil
        }.first)
        copy.history.setSelection([firstRevision])
        await copy.history.detail.waitForDetail()
        let firstRevisionFile = try #require(copy.history.detail.files.selectable.first)
        copy.history.detail.selectFile(firstRevisionFile)
        await copy.history.detail.compare.waitForContent()

        var preferences = app.workspacePreferences
        preferences.theme = .vercel
        app.setWorkspacePreferences(preferences)
        let snapshot = WindowSnapshot(MainWindow(model: app), appearance: .light)
        defer { snapshot.close() }
        await snapshot.layout()
        let root = try #require(snapshot.window.contentView)
        let outline = try #require(root.descendants(of: RevisionPathsTable.self).first)
        let selectedRow = outline.selectedRow
        #expect(selectedRow >= 0)
        let cell = try #require(outline.view(atColumn: 0, row: selectedRow, makeIfNecessary: false) as? RevisionFileCell)
        #expect(cell.nameField.textColor == .labelColor)
        cell.applyTheme(.native)
        #expect(cell.nameField.textColor == .alternateSelectedControlTextColor)
        cell.applyTheme(.vercel)
        #expect(cell.nameField.textColor == .labelColor)
        try await snapshot.save("theme-vercel-history-selected", milestone: "Themes")
    }

    @Test func sideBySideDiffSupportsAdjustableSplitRatio() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox)
        let copy = try #require(app.selected)
        let path = try #require(
            copy.changes.sections
                .flatMap(\.rows)
                .first { $0.status == .modified && !$0.isDirectory }?
                .path
        )
        copy.changes.setSelection([path])
        await copy.changes.compare.waitForContent()
        let display = try #require(copy.changes.compare.display)
        let grid = AlignedTextGridView()
        let window = WindowSnapshot(nativeContent: grid, appearance: .light, size: NSSize(width: 1000, height: 600))
        defer { window.close() }
        grid.present(display, from: copy.changes.compare, options: app.comparisonOptions,
                     theme: GridTheme(dark: false, increased: false, design: .vercel))
        await grid.waitForLayoutPreparation()
        await window.layoutContent()
        #expect(grid.panes.count == 2)
        let initialLeft = grid.panes[0].frame.width
        let initialRight = grid.panes[1].frame.width
        #expect(abs(initialLeft - initialRight) <= 2)

        grid.setSplitRatio(0.32)
        await window.layoutContent()
        #expect(grid.panes[0].frame.width < grid.panes[1].frame.width - 100)

        grid.setSplitRatio(0.01)
        await window.layoutContent()
        #expect(grid.panes[0].frame.width >= 140)
    }
}
