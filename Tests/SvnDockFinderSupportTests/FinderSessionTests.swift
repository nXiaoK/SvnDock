import AppKit
import Foundation
@testable import SvnDockFinderSupport
import SvnDockShared
import Testing
import TestSupport

@MainActor
struct FinderSessionTests {
    @Test func reloadsOnNotificationAndDeliversTheOriginalMenuSelection() async throws {
        let fixture = try await FinderTestSession.make()
        let root = fixture.root
        let file = root.appendingPathComponent("a.swift")
        fixture.session.requestBadge(for: file)
        #expect(fixture.controller.badges.last?.badge == .modified)

        fixture.controller.selectedItems = [file]
        let menu = fixture.session.menu(for: .items, target: fixture, action: #selector(FinderTestSession.command(_:)))
        let submenu = try #require(menu.items.first?.submenu)
        #expect(submenu.items.first?.isEnabled == false)
        #expect(submenu.items.map(\.title).filter { !$0.isEmpty } == [
            "Finder · 1 个变更", "提交…", "更新", "比较差异", "查看历史", "还原…", "在 SvnDock 中显示"
        ])
        let compare = try #require(submenu.items.first { $0.title == "比较差异" })
        let rebuilt = NSMenuItem(title: compare.title, action: compare.action, keyEquivalent: "")
        rebuilt.tag = compare.tag
        fixture.controller.selectedItems = [root.appendingPathComponent("b.swift")]
        let inbox = FinderInbox(location: fixture.location)
        #expect(try inbox.pendingIDs().isEmpty)
        await fixture.session.perform(tag: rebuilt.tag, identifier: nil)?.value
        let url = try #require(fixture.opener.urls.last)
        guard case let .command(id) = FinderRoute(url: url, identity: fixture.identity) else {
            Issue.record("Expected an injected command URL")
            return
        }
        #expect(try inbox.consume(id)?.paths == [file.path])

        let updated = fixture.controller.badgeUpdates
        try fixture.location.writeBadgeSnapshot(fixture.snapshot(items: [.init("a.swift", .conflict)]))
        fixture.changeContinuation.yield(())
        let badge = try await firstEvent(in: updated.stream)
        #expect(badge == .conflict)
        #expect(fixture.controller.badges.last?.url == file)
    }

    @Test func extensionUsesNoTimersOrPeriodicWork() throws {
        let root = Sandbox.repositoryRoot
        let manager = FileManager.default
        let forbidden = try NSRegularExpression(pattern: #"\b(?:Timer|DispatchSourceTimer|scheduleRepeating|Task\s*\.\s*sleep)\b"#)
        for directory in ["Sources/SvnDockFinderSupport", "App/FinderExtension"] {
            let sources = try manager.contentsOfDirectory(at: root.appendingPathComponent(directory),
                                                          includingPropertiesForKeys: nil)
            for file in sources where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(forbidden.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) == nil)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SVNDOCK_TEST_IDLE"] == "1"))
    func keepsSharedDirectoryUntouchedForSixtyIdleSeconds() async throws {
        let fixture = try await FinderTestSession.make()
        fixture.session.requestBadge(for: fixture.root.appendingPathComponent("a.swift"))
        let initial = try modificationDates(in: fixture.location.directory)
        let start = ContinuousClock.now
        try await Task.sleep(for: .seconds(60))
        let elapsed = start.duration(to: .now)
        #expect(try modificationDates(in: fixture.location.directory) == initial)
        #expect(fixture.opener.urls.isEmpty)
        #expect(try FinderInbox(location: fixture.location).pendingIDs().isEmpty)
        print("M5 Finder extension idle: 0 shared writes in \(elapsed)")
    }

    private func modificationDates(in directory: URL) throws -> [String: Date] {
        let files = FileManager.default
        let enumerator = try #require(files.enumerator(at: directory, includingPropertiesForKeys: nil))
        let urls = [directory] + enumerator.compactMap { $0 as? URL }
        return try Dictionary(uniqueKeysWithValues: urls.map { url in
            let attributes = try files.attributesOfItem(atPath: url.path)
            return (url.path, try #require(attributes[.modificationDate] as? Date))
        })
    }
}

@MainActor
private final class FinderTestSession: NSObject {
    let sandbox: Sandbox
    let root: URL
    let location: SharedLocation
    let identity = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture-preview", phase: .preview)
    let controller = RecordingFinderController()
    let opener = RecordingFinderOpener()
    let registration: RegisteredWorkingCopy
    let session: FinderSession
    let changeContinuation: AsyncStream<Void>.Continuation

    private init(sandbox: Sandbox, root: URL) {
        self.sandbox = sandbox
        self.root = root
        location = SharedLocation(paths: sandbox.paths)
        registration = .init(id: UUID(), path: root.path, name: "Finder", order: 0)
        let changes = AsyncStream<Void>.makeStream()
        changeContinuation = changes.continuation
        session = FinderSession(location: location, identity: identity, notifications: FinderTestNotices(stream: changes.stream),
                                controller: controller, opener: opener)
    }

    static func make() async throws -> FinderTestSession {
        let sandbox = try Sandbox()
        let root = try await sandbox.fixture(.eolNoise, small: true).workingCopy
        let test = FinderTestSession(sandbox: sandbox, root: root)
        try await WorkingCopyRegistry(location: test.location).save([test.registration])
        try test.location.writeBadgeSnapshot(test.snapshot(items: [.init("a.swift", .modified)]))
        test.session.start(appearance: try #require(NSAppearance(named: .aqua)))
        #expect(try await firstEvent(in: test.controller.directoryUpdates.stream) == [root.standardizedFileURL])
        #expect(test.controller.registered == FinderBadge.allCases)
        return test
    }

    func snapshot(items: [BadgeItem]) -> BadgeSnapshot {
        BadgeSnapshot(workingCopyID: registration.id, root: root.standardizedFileURL.path, generatedAt: .now,
                      items: items, opaque: [])
    }

    @objc func command(_ item: NSMenuItem) {}
}

private struct FinderTestNotices: SharedChangeObserving {
    let stream: AsyncStream<Void>
    func changes() -> AsyncStream<Void> { stream }
}

@MainActor
private final class RecordingFinderController: FinderControlling {
    var selectedItems: [URL] = []
    let targetedItem: URL? = nil
    var registered: [FinderBadge] = []
    var badges: [(url: URL, badge: FinderBadge?)] = []
    let directoryUpdates = AsyncStream<Set<URL>>.makeStream()
    let badgeUpdates = AsyncStream<FinderBadge?>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func setDirectories(_ urls: Set<URL>) {
        if !urls.isEmpty { directoryUpdates.continuation.yield(urls) }
    }
    func registerBadge(_ badge: FinderBadge, image: NSImage) { registered.append(badge) }
    func setBadge(_ badge: FinderBadge?, for url: URL) {
        badges.append((url, badge))
        if badges.count > 1 { badgeUpdates.continuation.yield(badge) }
    }
}

@MainActor
private final class RecordingFinderOpener: FinderURLOpening {
    var urls: [URL] = []
    func open(_ url: URL) -> Bool { urls.append(url); return true }
}
