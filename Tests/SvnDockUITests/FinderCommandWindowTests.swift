import AppKit
import Foundation
import SvnDockFeatures
import SvnDockFinderSupport
import SvnDockShared
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct FinderCommandWindowTests {
    private let identity = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture-preview", phase: .preview)

    @Test func finderMenuURLSelectsTheCopyAndPathAndRemovesTheInboxEntry() async throws {
        let sandbox = try Sandbox()
        let target = try await sandbox.fixture(.eolNoise, small: true)
        let other = try await sandbox.fixture(.missing)
        let registrations = [registration(for: other, order: 0), registration(for: target, order: 1)]
        let location = SharedLocation(paths: sandbox.paths)
        try await WorkingCopyRegistry(location: location).save(registrations)
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, finderIdentity: identity)
        let opener = LoopbackFinderOpener(model: app)
        await opener.lifecycle.start().value
        #expect(app.selectedID == registrations[0].id)

        let expected: FinderFixture = try target.expected()
        let relative = try #require(expected.contentChanged?.first)
        let root = target.workingCopy.standardizedFileURL
        try location.writeBadgeSnapshot(.init(workingCopyID: registrations[1].id, root: root.path, generatedAt: .now,
                                              items: [.init(relative, .modified)], opaque: []))
        let controller = LoopbackFinderController(selection: root.appendingPathComponent(relative))
        let session = FinderSession(location: location, identity: identity, notifications: NoFinderChanges(),
                                    controller: controller, opener: opener)
        session.start(appearance: try #require(NSAppearance(named: .aqua)))
        try await firstEvent(in: controller.registered.stream)
        let menu = session.menu(for: .items, target: controller, action: #selector(LoopbackFinderController.invoke(_:)))
        let compare = try #require(menu.items.first?.submenu?.items.first { $0.title == "比较差异" })
        await session.perform(tag: compare.tag, identifier: compare.identifier?.rawValue)?.value
        await opener.action?.value
        let copy = try #require(app.selected)
        #expect(opener.opens == 1)
        #expect(copy.id == registrations[1].id)
        #expect(copy.changes.selection == [.init(relative)])
        #expect(copy.changes.compare.row?.path == .init(relative))
        #expect(try FinderInbox(location: location).pendingIDs().isEmpty)
    }

    @Test(arguments: FinderCommand.Kind.allCases)
    func opensTheWorkspaceActionForEveryFinderCommand(_ kind: FinderCommand.Kind) async throws {
        let sandbox = try Sandbox()
        let scenario: FixtureScenario = switch kind {
        case .resolve: .conflicts
        case .update: .incoming
        default: .eolNoise
        }
        let fixture = try await sandbox.fixture(scenario, small: true)
        let registration = registration(for: fixture, order: 0)
        let location = SharedLocation(paths: sandbox.paths)
        try await WorkingCopyRegistry(location: location).save([registration])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, finderIdentity: identity)
        let opener = LoopbackFinderOpener(model: app)
        await opener.lifecycle.start().value
        let copy = try #require(app.selected)
        let expected: FinderFixture = try fixture.expected()
        let relative: String
        switch kind {
        case .add, .ignore: relative = try #require(expected.unversioned?.first)
        case .resolve: relative = try #require(expected.textConflicts?.first)
        case .update: relative = "."
        default: relative = try #require(expected.contentChanged?.first)
        }
        let target = relative == "." ? copy.localURL : copy.localURL.appendingPathComponent(relative)
        let before = copy.lastRefreshed
        let contents = try kind == .revert ? Data(contentsOf: target) : nil
        let command = FinderCommand(kind: kind, root: copy.localURL.standardizedFileURL.path, paths: [target.path])
        try FinderInbox(location: location).write(command)
        #expect(opener.open(try #require(FinderRoute.command(command.id).url(using: identity))))
        await opener.action?.value
        #expect(opener.opens == 1)
        #expect(app.selectedID == registration.id)
        #expect(try FinderInbox(location: location).pendingIDs().isEmpty)
        #expect(!app.activity.records.contains { $0.finderRejection != nil })

        switch kind {
        case .open:
            #expect(copy.mode == .changes)
            #expect(copy.changes.selection == [.init(relative)])
            let clean = "module-00/src/main/java/com/example/app/pkg02/Service00119.java"
            let cleanURL = copy.localURL.appendingPathComponent(clean)
            #expect(FileManager.default.fileExists(atPath: cleanURL.path))
            let showClean = FinderCommand(kind: .open, root: command.root, paths: [cleanURL.path])
            try FinderInbox(location: location).write(showClean)
            #expect(opener.open(try #require(FinderRoute.command(showClean.id).url(using: identity))))
            await opener.action?.value
            #expect(copy.changes.selection.isEmpty)
            #expect(copy.finderPreviewPaths == [.init(clean)])
        case .refresh:
            #expect(copy.lastRefreshed != before)
            #expect(copy.changes.selection == [.init(relative)])
        case .update:
            #expect(copy.latestUpdate != nil)
            #expect(copy.operation == nil)
        case .commit:
            #expect(copy.changes.commitFocusRequest != nil)
            #expect(copy.changes.selection == [.init(relative)])
            #expect(app.activity.records.allSatisfy { $0.action != .commit })
        case .compare:
            #expect(copy.changes.compare.row?.path == .init(relative))
        case .history:
            #expect(copy.mode == .history)
            #expect(copy.history.scope?.path == .init(relative))
            #expect(!copy.history.revisions.isEmpty)
        case .add:
            let added = copy.changes.sections.first { $0.kind == .changes }?.rows
            #expect(added?.contains { $0.path == .init(relative) && $0.status == .added } == true)
        case .revert:
            #expect(copy.localConfirmation?.action == .revert)
            #expect(try Data(contentsOf: target) == contents)
        case .ignore:
            #expect(copy.localConfirmation?.action == .ignoreItem)
            #expect(copy.operation == nil)
            #expect(app.activity.records.allSatisfy { $0.action != .ignore })
        case .resolve:
            #expect(copy.merge.isPresented)
            #expect(copy.merge.path == .init(relative))
            #expect(copy.changes.selection == [.init(relative)])
            #expect((copy.counts?.conflicts ?? 0) > 0)
        }
    }

    @Test func startupRemovesAndRecordsExpiredOutsideOversizedUnregisteredAndInvalidCommands() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let registration = registration(for: fixture, order: 0)
        let location = SharedLocation(paths: sandbox.paths)
        let inbox = FinderInbox(location: location)
        try await WorkingCopyRegistry(location: location).save([registration])
        let root = registration.path
        let validPath = root + "/file"
        let escaped = sandbox.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: escaped, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: fixture.workingCopy.appendingPathComponent("outside-link"),
                                                   withDestinationURL: escaped)
        let expired = FinderCommand(kind: .open, root: root, paths: [validPath], createdAt: .now.addingTimeInterval(-301))
        for command in [
            expired, .init(kind: .open, root: root, paths: [root + "-sibling/file"]),
            .init(kind: .open, root: root, paths: [root + "/../out"]),
            .init(kind: .open, root: root, paths: [root + "/outside-link/file"]),
            .init(kind: .open, root: escaped.path, paths: [escaped.appendingPathComponent("file").path])
        ] {
            try inbox.write(command)
        }
        try Data(count: FinderInbox.maximumBytes + 1).write(to: location.commandFile(for: UUID()))
        try Data("unreadable JSON".utf8).write(to: location.commandFile(for: UUID()))
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, finderIdentity: identity)
        let opener = LoopbackFinderOpener(model: app)
        await opener.lifecycle.start().value

        #expect(try inbox.pendingIDs().isEmpty)
        let rejections = app.activity.records.compactMap(\.finderRejection)
        #expect(rejections.count == 7)
        #expect(Set(rejections) == [.expired, .outsideRoot, .tooLarge, .unregisteredRoot, .invalidDocument])
        #expect(app.activity.hasUnreadFailures)
        let notes = app.activity.records.filter { $0.action == .finderCommand }.compactMap(ActivityCopy.note)
        #expect(notes.count == 7)
        #expect(notes.allSatisfy { !$0.contains(root) })
        #expect(opener.open(try #require(FinderRoute.command(expired.id).url(using: identity))))
        await opener.action?.value
        #expect(app.activity.records.compactMap(\.finderRejection).count == 7)
    }

    private func registration(for fixture: Fixture, order: Int) -> RegisteredWorkingCopy {
        .init(id: UUID(), path: fixture.workingCopy.standardizedFileURL.path, name: "Fixture \(order)", order: order)
    }
}

private struct FinderFixture: Decodable {
    let contentChanged: [String]?
    let unversioned: [String]?
    let textConflicts: [String]?
}

@MainActor
private final class LoopbackFinderOpener: FinderURLOpening {
    private final class Reveals { var count = 0 }
    private let reveals: Reveals
    var opens: Int { reveals.count }
    let lifecycle: SvnDockLifecycle
    var action: Task<Void, Never>?

    init(model: AppModel) {
        let reveals = Reveals()
        self.reveals = reveals
        lifecycle = SvnDockLifecycle(model: model, showMainWindow: { reveals.count += 1 })
    }

    func open(_ url: URL) -> Bool {
        action = lifecycle.receiveFinderURLs([url])
        return action != nil
    }
}

@MainActor
private final class LoopbackFinderController: NSObject, FinderControlling {
    let selectedItems: [URL]
    let targetedItem: URL? = nil
    let registered = AsyncStream<Void>.makeStream()

    init(selection: URL) { selectedItems = [selection] }
    func setDirectories(_ urls: Set<URL>) { if !urls.isEmpty { registered.continuation.yield(()) } }
    func registerBadge(_ badge: FinderBadge, image: NSImage) {}
    func setBadge(_ badge: FinderBadge?, for url: URL) {}
    @objc func invoke(_ item: NSMenuItem) {}
}

private struct NoFinderChanges: SharedChangeObserving {
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}
