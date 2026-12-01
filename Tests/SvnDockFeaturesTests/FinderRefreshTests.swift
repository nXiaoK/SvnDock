import Foundation
@testable import SvnDockFeatures
import SvnDockShared
import SvnKit
import Testing
import TestSupport

@MainActor
struct FinderRefreshTests {
    @Test func debounceFiltersPrivateAndOpaqueEventsAndDefersDuringWrites() {
        let clock = ManualFileClock()
        let root = "/fixture/wc"
        var refreshes: [Duration] = []
        let watcher = CopyFileRefresh(root: root, clock: clock, isAvailable: { clock.isAvailable }) {
            refreshes.append(clock.now)
        }
        watcher.excluding(nested: ["nested"], opaque: ["unversioned", "ignored"])
        watcher.receive([
            .init(path: root + "/.svn/pristine/object"),
            .init(path: root + "/.svn/wc.db-journal"),
            .init(path: root + "/unversioned/generated.txt"),
            .init(path: root + "/ignored/subdirectory/output"),
            .init(path: root + "/ignored", changesDirectoryEntry: false),
            .init(path: root + "/nested/.svn/wc.db"),
            .init(path: root + "-other/file")
        ])
        clock.advance(to: .seconds(1))
        #expect(refreshes.isEmpty)

        watcher.receive([.init(path: root + "/.svn/wc.db")])
        clock.advance(to: .seconds(2))
        watcher.receive([.init(path: root + "/a.swift")])
        clock.advance(to: .milliseconds(3499))
        #expect(refreshes.isEmpty)
        clock.advance(to: .milliseconds(3500))
        #expect(refreshes == [.milliseconds(3500)])

        watcher.receive([.init(path: root + "/unversioned")])
        clock.advance(to: .seconds(7))
        watcher.receive([.init(path: root + "/b.swift")])
        clock.advance(to: .milliseconds(8499))
        #expect(refreshes.count == 1)
        clock.advance(to: .milliseconds(8500))
        #expect(refreshes == [.milliseconds(3500), .milliseconds(8500)])

        clock.isAvailable = false
        watcher.receive([.init(path: root + "/.svn/wc.db")])
        clock.advance(to: .seconds(16))
        #expect(refreshes.count == 2)
        clock.isAvailable = true
        watcher.resume()
        #expect(refreshes.last == .seconds(16))
        watcher.receive([.init(path: root + "/file")])
        watcher.stop()
        clock.advance(to: .seconds(25))
        #expect(refreshes.count == 3)
    }

    @Test func actualFSEventsRepublishBadgesWithoutAWindowWithinThreeSeconds() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let location = SharedLocation(paths: sandbox.paths)
        let copy = RegisteredWorkingCopy(id: UUID(), path: fixture.workingCopy.path, name: "File events", order: 0)
        try await WorkingCopyRegistry(location: location).save([copy])
        let notifications = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory,
                           sharedChanges: FinderRefreshNotices(notifications.continuation), fileEvents: SystemFileEvents())
        await app.start()
        let previous = try #require(location.readBadgeSnapshot(for: copy.id))
        let expected: EOLFixture = try fixture.expected()
        let path = try #require(expected.contentChanged.first)
        let file = fixture.workingCopy.appendingPathComponent(path)
        let base = try await fixture.svn(["cat", "-r", "BASE", "--", path]).standardOutput
        var events = notifications.stream.makeAsyncIterator()
        _ = await events.next()

        let clock = ContinuousClock()
        let start = clock.now
        try base.write(to: file)
        // The event delay and the debounce use 2.5 of the 3 seconds on any machine. A loaded parallel
        // round only has to see the update arrive. The isolated round asserts the budget.
        try await firstEvent(in: notifications.stream, timeout: .seconds(30))
        let elapsed = start.duration(to: clock.now)
        if PerformanceBudget.isIsolated { #expect(elapsed <= .seconds(3)) }
        let updated = try #require(location.readBadgeSnapshot(for: copy.id))
        #expect(updated.generatedAt > previous.generatedAt)
        #expect(!updated.items.contains { $0.path == path })
        #expect(app.selected?.changes.lastRefreshReason == .fileEvents)
        print("M5 FSEvents: updated the badge snapshot in \(elapsed)")
    }

    @Test func publishesOnlyActualTrackedChangesWithTheirAncestorsInEOLFixture() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise)
        let expected: EOLFixture = try fixture.expected()
        let location = SharedLocation(paths: sandbox.paths)
        let registration = RegisteredWorkingCopy(id: UUID(), path: fixture.workingCopy.path, name: "EOL", order: 0)
        try await WorkingCopyRegistry(location: location).save([registration])
        let notifications = AsyncStream<Void>.makeStream()
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory,
                           sharedChanges: FinderRefreshNotices(notifications.continuation))
        await app.start()
        try await firstEvent(in: notifications.stream)
        let snapshot = try #require(location.readBadgeSnapshot(for: registration.id))
        #expect(expected.eolOnly == 1970)
        #expect(app.selected?.counts?.lineEndings == 1970)
        var paths = Set(expected.contentChanged + expected.added + expected.unversioned)
        for path in Array(paths) {
            var parent = ChangePath(path).parent
            while let current = parent {
                paths.insert(current.value)
                parent = current.parent
            }
        }
        #expect(Set(snapshot.items.map(\.path)) == paths)
        #expect(snapshot.opaque == expected.unversioned)
        #expect(snapshot.items.filter { $0.status == .unversioned }.map(\.path) == expected.unversioned)
    }

    @Test func snapshotExcludesNestedAndOpaqueDescendantsAndAggregatesByPriority() {
        let entries: [StatusEntry] = [
            .init(path: "tree/changed.txt", kind: .file, status: .modified),
            .init(path: "tree/conflict.txt", kind: .file, status: .normal, propertyStatus: .conflicted),
            .init(path: "tree/unknown", kind: .directory, status: .unversioned),
            .init(path: "tree/unknown/nested.txt", kind: .file, status: .conflicted),
            .init(path: "ignored", kind: .directory, status: .ignored),
            .init(path: "ignored/generated.txt", kind: .file, status: .modified),
            .init(path: "nested", kind: .directory, status: .unversioned),
            .init(path: "nested/file.txt", kind: .file, status: .modified),
            .init(path: "other/readme.txt", kind: .file, status: .unversioned),
            .init(path: "other", kind: .directory, status: .normal)
        ]
        let snapshot = BadgeSnapshotBuilder.make(scan: scan(entries), id: UUID(), root: "/fixture/wc",
                                                 nested: ["nested"], settings: .init())
        #expect(snapshot.items == [
            .init(".", .aggregateConflict), .init("ignored", .ignored),
            .init("other", .aggregateUnversioned), .init("other/readme.txt", .unversioned),
            .init("tree", .aggregateConflict), .init("tree/changed.txt", .modified),
            .init("tree/conflict.txt", .conflict), .init("tree/unknown", .unversioned)
        ])
        #expect(snapshot.opaque == ["ignored", "tree/unknown"])
        #expect(snapshot.directories == [".", "ignored", "other", "tree", "tree/unknown"])
    }

    @Test nonisolated func generatesHundredThousandBadgeItemsWithinBudget() throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let id = UUID()
        let changes = scan((0..<100_000).map {
            .init(path: "src/group-\($0 / 1_000)/file-\($0).swift", kind: .file, status: .modified)
        })
        let clock = ContinuousClock()
        let start = clock.now
        let snapshot = BadgeSnapshotBuilder.make(scan: changes, id: id, root: sandbox.root.path, nested: [], settings: .init())
        let generation = start.duration(to: clock.now)
        try location.writeBadgeSnapshot(snapshot)
        let publication = start.duration(to: clock.now)
        #expect(snapshot.items.count == 100_102)
        #expect(snapshot.items.first == .init(".", .aggregateModified))
        print("M5 badge generation: \(generation); including encoding and atomic write \(publication)")
        if PerformanceBudget.usesOptimizedBuild { #expect(publication <= .milliseconds(300)) }
    }

    private nonisolated func scan(_ entries: [StatusEntry]) -> ClassifiedScan {
        .init(scan: .init(info: .init(branch: nil, revision: nil, repositoryURL: nil),
                          status: .init(entries: entries, scannedAt: .now)),
              classification: .init(natures: [:], cache: .init()))
    }
}

private struct EOLFixture: Decodable {
    let eolOnly: Int
    let contentChanged: [String]
    let added: [String]
    let unversioned: [String]
}

private struct FinderRefreshNotices: SharedChangePosting {
    let continuation: AsyncStream<Void>.Continuation
    init(_ continuation: AsyncStream<Void>.Continuation) { self.continuation = continuation }
    func postChange() { continuation.yield(()) }
}

@MainActor
private final class ManualFileClock: FileRefreshClock {
    private(set) var now: Duration = .zero
    var isAvailable = true
    private var scheduled: [UUID: (deadline: Duration, fire: @MainActor () -> Void)] = [:]

    func schedule(at deadline: Duration, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let id = UUID()
        scheduled[id] = (deadline, fire)
        return { [weak self] in self?.scheduled.removeValue(forKey: id) }
    }

    func advance(to time: Duration) {
        now = time
        for (id, action) in scheduled where action.deadline <= now {
            scheduled.removeValue(forKey: id)
            action.fire()
        }
    }
}
