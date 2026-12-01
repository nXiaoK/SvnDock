import AppKit
import SwiftUI
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct AccessibilityWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesKeyboardAndContrastInMainModes(_ dark: Bool) async throws {
        let sandbox = try Sandbox()
        async let changed = sandbox.fixture(.incoming)
        async let conflicted = sandbox.fixture(.conflictsMixed)
        let fixtures = try await [changed, conflicted]
        let app = try await appWithFixtures(fixtures)
        let copy = try #require(app.selected)
        let window = WindowSnapshot(MainWindow(model: app).environment(\.svndockIncreasedContrast, true),
                                    appearance: dark ? .dark : .light,
                                    increasedContrast: true)
        defer { window.close() }
        await window.layout()
        let root = try #require(window.window.contentView)
        let outline = try #require(root.descendants(of: ChangesOutlineTable.self).first)
        #expect(outline.accessibilityLabel() == "变更列表")
        #expect(outline.acceptsFirstResponder)
        #expect(window.window.makeFirstResponder(outline))
        try press(125, characters: "\u{F701}", on: outline)
        #expect(copy.changes.selection == [ChangePath("docs/page0.md")])
        await copy.changes.compare.waitForContent()
        await window.layout()
        let grid = try #require(root.descendants(of: AlignedTextGridView.self).first)
        await grid.waitForLayoutPreparation()
        #expect(grid.panes.count == 2)
        #expect(grid.panes.allSatisfy { $0.textView.isSelectable && $0.textView.theme.increased })
        #expect(grid.panes.map { $0.textView.accessibilityLabel() } == ["仓库版本", "工作副本"])
        #expect(grid.panes.allSatisfy {
            $0.textView.accessibilityCustomActions()?.map(\.name) == ["展开或折叠光标所在行"]
        })
        let ruler = try #require(root.descendants(of: CompareRulerView.self).first)
        #expect(ruler.accessibilityLabel() == "更改概览" && ruler.acceptsFirstResponder)
        #expect(copy.canUpdate)
        copy.changes.requestCommitFocus()
        await window.layoutContent()
        let text = try #require(root.descendants(of: NSTextView.self).first { $0.accessibilityLabel() == "提交说明" })
        #expect(text.acceptsFirstResponder)
        copy.changes.setCommitMessage("Review keyboard commands")
        #expect(copy.canCommit)
        try await window.save("changes-contrast", milestone: "M6")

        await copy.showHistory()?.value
        let latest = try #require(copy.history.revisions.first)
        copy.history.setSelection([latest.number])
        await copy.history.detail.waitForDetail()
        await copy.history.detail.compare.waitForContent()
        await window.layout()
        let history = try #require(root.descendants(of: HistoryListTable.self).first)
        #expect(history.acceptsFirstResponder && history.accessibilityLabel() == "修订列表")
        #expect(history.selectedRow >= 0 && copy.history.selection == [latest.number])
        let historyPaths = try #require(root.descendants(of: RevisionPathsTable.self).first)
        #expect(historyPaths.acceptsFirstResponder && historyPaths.accessibilityLabel() == "更改的文件")
        try await window.save("history-contrast", milestone: "M6")

        await copy.showFileHistory(ChangePath("docs/page0.md"), annotate: true)?.value
        await window.layout()
        let blame = try #require(root.descendants(of: BlameCodeView.self).first)
        #expect(blame.accessibilityLabel()?.contains("文件内容") == true)
        try await window.save("blame-contrast", milestone: "M6")

        #expect(app.canSelectNeighbor(1))
        app.selectNeighbor(1)
        let conflictCopy = try #require(app.selected)
        #expect(conflictCopy !== copy)
        await window.layout()
        let conflictList = try #require(root.descendants(of: ChangesOutlineTable.self).first)
        #expect(window.window.makeFirstResponder(conflictList))
        try press(125, characters: "\u{F701}", on: conflictList)
        await conflictCopy.conflict.waitForDescription()
        try await window.save("conflict-contrast", milestone: "M6")
        try press(36, characters: "\r", on: conflictList)
        await conflictCopy.merge.waitForContent()
        #expect(conflictCopy.merge.display != nil)
        conflictCopy.merge.requestClose()
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesMergeWithIncreasedContrast(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let merge = try await openMerge(copy, at: "src/Rules.txt")
        let window = WindowSnapshot(MergeWindowContent(copy: copy).environment(\.svndockIncreasedContrast, true),
                                    appearance: dark ? .dark : .light,
                                    increasedContrast: true)
        defer { window.close() }
        let grid = try await mergeGrid(in: window)
        let display = try #require(merge.display)
        try assertAlignment(grid, display: display)
        #expect(grid.panes.allSatisfy { $0.textView.theme.increased && $0.textView.isSelectable })
        #expect(grid.panes.map { $0.textView.accessibilityLabel() } == ["我的", "结果", "他们的"])
        for row in grid.mergeControls?.rows.values ?? [:].values {
            #expect(row.mine.accessibilityLabel() == "采用我的")
            #expect(row.theirs.accessibilityLabel() == "采用他们的")
            #expect(row.bar.controls.compactMap { $0 as? NSPopUpButton }.first?.accessibilityLabel() == "采用两者并选择顺序")
        }
        try await window.save("merge-contrast", milestone: "M6")
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesSettingsWithIncreasedContrast(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await appWithFixtures([fixture])
        let settings = WorkspaceSettingsView(model: app, systemSettings: .init(), initialPage: .compare)
        let window = WindowSnapshot(settings.environment(\.svndockIncreasedContrast, true),
                                    appearance: dark ? .dark : .light, size: DesignMetrics.settingsSize,
                                    increasedContrast: true)
        defer { window.close() }
        try await assertSettingsSnapshot(window, name: "settings-contrast")
        #expect(window.window.contentView?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (dark ? .darkAqua : .aqua))
    }

    @Test func customTextPairsMeetContrastAndCoreCommandsHaveShortcuts() {
        #expect(WorkspaceShortcut.changes.key.character == "1" && WorkspaceShortcut.history.key.character == "2")
        #expect(WorkspaceShortcut.nextCopy.modifiers == [.option, .command] && WorkspaceShortcut.nextCopy.key.character == "]")
        #expect(WorkspaceShortcut.commit.key == .return && WorkspaceShortcut.focusCommit.modifiers == [.command, .shift])
        #expect(WorkspaceShortcut.update.key.character == "u" && WorkspaceShortcut.resolve.modifiers == [.command, .shift])
        for dark in [false, true] {
            for high in [false, true] {
                let name: NSAppearance.Name = dark
                    ? (high ? .accessibilityHighContrastDarkAqua : .darkAqua)
                    : (high ? .accessibilityHighContrastAqua : .aqua)
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    let canvas = NSColor.textBackgroundColor
                    for kind in StatusBadge.Kind.allCases {
                        let pair = DesignColor.badge(kind, dark: dark, increased: high)
                        let ratio = contrast(NSColor(pair.foreground), on: NSColor(pair.background), over: canvas)
                        #expect(ratio >= 4.5, "\(kind), dark \(dark), increased \(high)")
                    }
                    for surface in [DesignColor.ComparisonSurface.added, .addedInline, .deleted, .deletedInline,
                                    .automatic, .conflict, .resolved, .folded] {
                        let bg = NSColor(DesignColor.comparison(surface, dark: dark, increased: high))
                        let ink = surface == .folded ? GridTheme(dark: dark, increased: high).foldLabel : .labelColor
                        let ratio = contrast(ink, on: bg, over: canvas)
                        #expect(ratio >= 4.5, "\(surface), dark \(dark), increased \(high)")
                    }
                }
            }
        }
    }

    private func press(_ keyCode: UInt16, characters: String, on view: NSView) throws {
        let number = try #require(view.window?.windowNumber)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: number, context: nil, characters: characters,
                                                 charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        view.keyDown(with: event)
    }

    private func contrast(_ ink: NSColor, on fill: NSColor, over canvas: NSColor) -> Double {
        guard let ink = ink.usingColorSpace(.sRGB), let fill = fill.usingColorSpace(.sRGB),
              let canvas = canvas.usingColorSpace(.sRGB) else { return 0 }
        func blend(_ color: NSColor, over background: [Double]) -> [Double] {
            let components = [color.redComponent, color.greenComponent, color.blueComponent]
            return zip(components, background).map { $0 * color.alphaComponent + $1 * (1 - color.alphaComponent) }
        }
        func luminance(_ components: [Double]) -> Double {
            zip(components, [0.2126, 0.7152, 0.0722]).reduce(0) { result, pair in
                let linear = pair.0 <= 0.04045 ? pair.0 / 12.92 : pow((pair.0 + 0.055) / 1.055, 2.4)
                return result + pair.1 * linear
            }
        }
        let background = blend(fill, over: [canvas.redComponent, canvas.greenComponent, canvas.blueComponent])
        let first = luminance(background)
        let second = luminance(blend(ink, over: background))
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}
