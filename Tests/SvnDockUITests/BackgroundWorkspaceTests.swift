import AppKit
import Foundation
import SvnDockFeatures
import SvnDockShared
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct BackgroundWorkspaceTests {
    @Test func closingTheLastWindowKeepsTheModelAndReopensFromMenuOrFinderURL() async throws {
        let fixture = try await BackgroundFixture.make()
        let activation = RecordingWorkspaceActivation()
        let lifecycle = SvnDockLifecycle(model: fixture.app, showMainWindow: { activation.opened += 1 }, activation: activation)
        await lifecycle.start().value
        let copy = try #require(fixture.app.selected)
        let initialRefresh = copy.lastRefreshed

        #expect(!lifecycle.lastWindowDidClose())
        #expect(activation.dockVisibility == [false])
        await copy.changes.refresh().value
        #expect(copy.lastRefreshed != initialRefresh)
        #expect(fixture.app.selected === copy)

        lifecycle.openMainWindow(copy.id)
        #expect(activation.dockVisibility == [false, true])
        #expect(activation.opened == 1)
        #expect(!lifecycle.lastWindowDidClose())
        let url = try #require(FinderRoute.open(copy.id).url(using: fixture.identity))
        await lifecycle.receiveFinderURLs([url])?.value
        #expect(activation.dockVisibility == [false, true, false, true])
        #expect(activation.opened == 2)
        #expect(activation.activations == 2)
        #expect(fixture.app.selected === copy)

        var options = fixture.app.workspacePreferences
        options.runsInBackground = false
        fixture.app.setWorkspacePreferences(options)
        #expect(lifecycle.lastWindowDidClose())
        lifecycle.quit()
        #expect(activation.terminations == 1)
        await fixture.app.flushDrafts()
    }

    @Test func persistsPrivateOptionsAndOnlyInvokesSystemChangesFromUserActions() async throws {
        let source = RecordingFixtureEvents()
        let fixture = try await BackgroundFixture.make(fileEvents: source)
        let login = FakeLoginItems()
        let finder = FakeFinderExtension()
        let settings = WorkspaceSystemSettings(loginItems: login, finder: finder)
        let lifecycle = SvnDockLifecycle(model: fixture.app, showMainWindow: {}, systemSettings: settings)
        await lifecycle.start().value

        let copy = try #require(fixture.app.selected)
        let location = SharedLocation(paths: fixture.sandbox.paths)
        let initial = try #require(location.readBadgeSnapshot(for: copy.id))
        #expect(fixture.app.workspacePreferences == WorkspacePreferences())
        #expect(initial.showsClean)
        #expect(source.roots == [copy.localURL.standardizedFileURL])
        settings.refresh()
        #expect(settings.login == .off)
        #expect(settings.finder == .disabled)
        #expect(login.requests.isEmpty)
        #expect(finder.opens == 0)

        var options = fixture.app.workspacePreferences
        options.runsInBackground = false
        options.showsMenuBarIcon = false
        options.refreshesAfterFileChanges = false
        options.badges = .init(showsClean: false, ignoresLineEndings: false)
        fixture.app.setWorkspacePreferences(options)
        await fixture.app.flushDrafts()
        let latest = try #require(location.readBadgeSnapshot(for: copy.id))
        #expect(!latest.showsClean)
        #expect(latest.items.count > initial.items.count)
        #expect(source.roots.count == 1)

        let reopenedEvents = RecordingFixtureEvents()
        let reopened = AppModel(paths: fixture.sandbox.paths, svnConfigDirectory: fixture.sandbox.configDirectory,
                                fileEvents: reopenedEvents, finderIdentity: fixture.identity)
        await reopened.start()
        #expect(reopened.workspacePreferences == options)
        #expect(reopenedEvents.roots.isEmpty)
        options.refreshesAfterFileChanges = true
        reopened.setWorkspacePreferences(options)
        #expect(reopenedEvents.roots == [copy.localURL.standardizedFileURL])
        await reopened.flushDrafts()

        settings.setLoginEnabled(true)
        #expect(login.requests == [true])
        #expect(settings.login == .on)
        login.status = .requiresApproval
        settings.refresh()
        #expect(settings.login == .requiresApproval)
        settings.setLoginEnabled(false)
        #expect(settings.login == .off)
        #expect(login.requests == [true, false])
        #expect(finder.opens == 0)
        settings.openFinderSettings()
        #expect(finder.opens == 1)
        finder.status = .enabled
        settings.refresh()
        #expect(settings.finder == .enabled)
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesMenuBarPanel(_ dark: Bool) async throws {
        #expect(WorkspaceCopy.productName == "SvnDock")
        let fixture = try await BackgroundFixture.make(multipleCopies: true)
        await fixture.app.start()
        #expect(fixture.app.workingCopies.count == 3)
        #expect(fixture.app.workingCopies.contains { ($0.counts?.conflicts ?? 0) > 0 })
        #expect(fixture.app.workingCopies.allSatisfy { $0.counts != nil })
        let panel = MenuBarPanel(model: fixture.app, openMainWindow: { _ in }, quit: {})
        let snapshot = WindowSnapshot(panel, appearance: dark ? .dark : .light,
                                      size: .init(width: DesignMetrics.menuBarPanelWidth, height: 194))
        defer { snapshot.close() }
        let raster = try await verifySnapshot(snapshot, name: "menubar-panel")
        let buttonRow = raster.bitmap.pixelsHigh - raster.pixels(24)
        let background = raster.brightness(x: raster.pixels(5), y: buttonRow)
        let buttons = raster.runs(in: 0..<raster.bitmap.pixelsWide, minimumWidth: 26) { x in
            abs(raster.brightness(x: x, y: buttonRow) - background) > 0.037 ? 1 : 0
        }
        #expect(buttons == [1, 1, 1])
        let conflictRow = raster.pixels(121)
        let red = (raster.pixels(4)..<(raster.bitmap.pixelsWide - raster.pixels(4))).filter { x in
            guard let color = raster.color(x: x, y: conflictRow) else { return false }
            return color.redComponent > color.greenComponent + 0.3 && color.redComponent > color.blueComponent + 0.3
        }
        #expect(red.count >= raster.pixels(12))
        #expect(red.allSatisfy { (raster.bitmap.pixelsWide - raster.pixels(56)..<raster.bitmap.pixelsWide - raster.pixels(12)).contains($0) })
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesGeneralSettings(_ dark: Bool) async throws {
        let fixture = try await BackgroundFixture.make()
        await fixture.app.start()
        let login = FakeLoginItems()
        let systems = WorkspaceSystemSettings(loginItems: login, finder: FakeFinderExtension())
        systems.refresh()
        #expect(systems.login == .off)
        #expect(fixture.app.workspacePreferences == WorkspacePreferences())
        login.status = .requiresApproval
        systems.refresh()
        let raster = try await captureSettings(.general, fixture: fixture, systems: systems, dark: dark, name: "settings-general")
        #expect(raster.switchDirections(startingAt: 101) == [1, 1, 1, 1, 1])
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesFirstRunGuide(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await appWithFixtures([fixture])
        let login = FakeLoginItems()
        let finder = FakeFinderExtension()
        let systems = WorkspaceSystemSettings(loginItems: login, finder: finder)
        systems.refresh()
        #expect(app.claimFirstRunGuide())
        #expect(!app.claimFirstRunGuide())
        var dismissed = false
        let guide = FirstRunGuide(systemSettings: systems) { dismissed = true }
        let snapshot = WindowSnapshot(guide, appearance: dark ? .dark : .light,
                                      size: .init(width: DesignMetrics.settingsSize.width, height: 305))
        defer { snapshot.close() }
        let path = try await snapshot.save("first-run", milestone: "M6b")
        let png = try #require(NSBitmapImageRep(data: Data(contentsOf: path)))
        #expect(png.pixelsWide == Int(snapshot.window.frame.width * snapshot.window.backingScaleFactor))
        #expect(snapshot.window.contentView?.subviews.isEmpty == false)
        #expect(login.requests.isEmpty)
        #expect(finder.opens == 0)
        guide.close()
        #expect(dismissed)
        #expect(login.requests.isEmpty && finder.opens == 0)
        guide.enableLogin()
        #expect(login.requests == [true] && finder.opens == 0)
        guide.openExtensions()
        #expect(finder.opens == 1)

        await app.flushDrafts()
        let reopened = AppModel(paths: fixture.sandbox.paths, svnConfigDirectory: fixture.sandbox.configDirectory)
        await reopened.start()
        #expect(!reopened.claimFirstRunGuide())
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesFinderSettings(_ dark: Bool) async throws {
        let fixture = try await BackgroundFixture.make()
        await fixture.app.start()
        let systems = WorkspaceSystemSettings(loginItems: FakeLoginItems(), finder: FakeFinderExtension())
        systems.refresh()
        #expect(systems.finder == .disabled)
        #expect(fixture.app.workspacePreferences.badges == FinderBadgeSettings())
        let raster = try await captureSettings(.finder, fixture: fixture, systems: systems, dark: dark, name: "settings-finder")
        #expect(raster.switchDirections(startingAt: 264) == [1, 1])
    }

    private func captureSettings(_ page: WorkspaceSettingsView.Page, fixture: BackgroundFixture, systems: WorkspaceSystemSettings,
                                 dark: Bool, name: String) async throws -> SnapshotRaster {
        let snapshot = WindowSnapshot(WorkspaceSettingsView(model: fixture.app, systemSettings: systems, initialPage: page,
                                                            checkForSoftwareUpdates: {}),
                                      appearance: dark ? .dark : .light, size: DesignMetrics.settingsSize)
        defer { snapshot.close() }
        return try await verifySnapshot(snapshot, name: name)
    }

    private func verifySnapshot(_ snapshot: WindowSnapshot, name: String) async throws -> SnapshotRaster {
        let path = try await snapshot.save(name, milestone: "M6b")
        let bitmap = try #require(NSBitmapImageRep(data: try Data(contentsOf: path)))
        let scale = snapshot.window.backingScaleFactor
        #expect(bitmap.pixelsWide == Int(snapshot.window.frame.width * scale))
        #expect(bitmap.pixelsHigh == Int(snapshot.window.frame.height * scale))
        let step = max(1, Int(scale.rounded()))
        let margin = 5 * step
        let outerRows = (44 * step)..<(bitmap.pixelsHigh - 26 * step)
        #expect(outerRows.allSatisfy { y in
            let left = bitmap.colorAt(x: margin, y: y)?.usingColorSpace(.sRGB)
            let right = bitmap.colorAt(x: bitmap.pixelsWide - margin - 1, y: y)?.usingColorSpace(.sRGB)
            guard let left, let right else { return false }
            return left.alphaComponent >= 0.98 && right.alphaComponent >= 0.98
                && abs(left.redComponent - right.redComponent) < 0.04
                && abs(left.greenComponent - right.greenComponent) < 0.04
                && abs(left.blueComponent - right.blueComponent) < 0.04
        })
        return SnapshotRaster(bitmap: bitmap, scale: scale)
    }
}

@MainActor
private struct SnapshotRaster {
    let bitmap: NSBitmapImageRep
    let scale: CGFloat

    func pixels(_ points: CGFloat) -> Int { Int((points * scale).rounded()) }

    func color(x: Int, y: Int) -> NSColor? { bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }

    func brightness(x: Int, y: Int) -> CGFloat {
        guard let color = color(x: x, y: y) else { return 0 }
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    func switchDirections(startingAt top: CGFloat) -> [Int] {
        // Sample the two ends of the native track. The white knob covers one end only,
        // including when the offscreen window's controls use an inactive accent color.
        let left = bitmap.pixelsWide - pixels(62)
        let right = bitmap.pixelsWide - pixels(35)
        return runs(in: pixels(top)..<(bitmap.pixelsHigh - pixels(22)), minimumWidth: 8) { y in
            let difference = brightness(x: right, y: y) - brightness(x: left, y: y)
            if difference > 0.10 { return 1 }
            if difference < -0.10 { return -1 }
            return 0
        }
    }

    func runs(in range: Range<Int>, minimumWidth: CGFloat, classify: (Int) -> Int) -> [Int] {
        var bands: [Int] = []
        var start = range.lowerBound
        var current = 0
        for offset in range.lowerBound...range.upperBound {
            let value = offset == range.upperBound ? 0 : classify(offset)
            if value != current {
                if current != 0, offset - start >= pixels(minimumWidth) { bands.append(current) }
                start = offset
                current = value
            }
        }
        return bands
    }
}

@MainActor
private struct BackgroundFixture {
    let sandbox: Sandbox
    let app: AppModel
    let identity: SvnDockIdentity

    static func make(multipleCopies: Bool = false, fileEvents: (any FileEventSource)? = nil) async throws -> Self {
        let sandbox = try Sandbox()
        let identity = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture-preview", phase: .preview)
        let scenarios: [FixtureScenario] = multipleCopies ? [.eolNoise, .conflicts, .incoming] : [.eolNoise]
        let names = ["核心模块", "示例资产", "文档"]
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        let registered = try await withThrowingTaskGroup(of: RegisteredWorkingCopy.self) { group in
            for (order, scenario) in scenarios.enumerated() {
                group.addTask {
                    let fixture = try await sandbox.fixture(scenario, small: true)
                    return RegisteredWorkingCopy(id: UUID(), path: fixture.workingCopy.path, name: names[order], order: order)
                }
            }
            var registrations: [RegisteredWorkingCopy] = []
            for try await registration in group { registrations.append(registration) }
            return registrations.sorted { $0.order < $1.order }
        }
        try await registry.save(registered)
        return Self(sandbox: sandbox, app: AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory,
                                                    fileEvents: fileEvents, finderIdentity: identity), identity: identity)
    }
}

@MainActor
private final class RecordingWorkspaceActivation: WorkspaceActivation {
    var dockVisibility: [Bool] = []
    var opened = 0
    var activations = 0
    var terminations = 0
    func setDockVisible(_ visible: Bool) { dockVisibility.append(visible) }
    func activate() { activations += 1 }
    func terminate() { terminations += 1 }
}

@MainActor
private final class RecordingFixtureEvents: FileEventSource {
    var roots: [URL] = []
    func events(for root: URL) -> AsyncStream<[CopyFileEvent]> {
        roots.append(root)
        return AsyncStream { _ in }
    }
}

@MainActor
private final class FakeLoginItems: LoginItemManaging {
    var status = LoginItemState.off
    var requests: [Bool] = []
    func setEnabled(_ enabled: Bool) throws {
        requests.append(enabled)
        status = enabled ? .on : .off
    }
}

@MainActor
private final class FakeFinderExtension: FinderExtensionManaging {
    var status = FinderExtensionState.disabled
    var opens = 0
    func openManagement() { opens += 1 }
}
