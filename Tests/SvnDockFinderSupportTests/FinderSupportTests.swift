import AppKit
import Foundation
@testable import SvnDockFinderSupport
import SvnDockShared
import Testing
import TestSupport

struct FinderSupportTests {
    @Test func matchesTheDeepestRegisteredRootAndHidesOnlyOpaqueDescendants() throws {
        let sandbox = try Sandbox()
        let path = sandbox.root.path
        let parent = copy(path)
        let child = copy(path + "/nested")
        let index = FinderIndex(copies: [
            (parent, snapshot(parent, [BadgeItem("cache", .unversioned), BadgeItem("ignored", .ignored),
                                        BadgeItem("src/file.swift", .modified), BadgeItem("nested", .aggregateModified)],
                              opaque: ["cache", "ignored"])),
            (child, snapshot(child, [BadgeItem("file.swift", .conflict)], showsClean: false))
        ])
        #expect(index.lookup(path + "/src/file.swift")?.badge == .modified)
        #expect(index.lookup(path + "/cache")?.badge == .unversioned)
        #expect(index.lookup(path + "/cache/a/z")?.badge == nil)
        #expect(index.lookup(path + "/ignored")?.badge == nil)
        #expect(index.lookup(path + "/ignored/x")?.badge == nil)
        #expect(index.lookup(path + "/cache-beside")?.badge == .clean)
        #expect(index.lookup(path + "/nested/file.swift")?.badge == .conflict)
        #expect(index.lookup(path + "/nested/other.swift")?.badge == nil)
        #expect(index.lookup(path + "/neighbor")?.registration == parent)
        #expect(index.lookup(path + "-unrelated/file") == nil)
    }

    @Test func decodesAndIndexesHundredThousandItemsAndLooksUpBadgesWithinBudget() throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registration = copy(sandbox.root.path)
        let status = snapshot(registration, (0..<100_000).map {
            .init("src/group-\($0 / 1_000)/file-\($0).swift", .modified)
        }, opaque: (0..<200).map { "opaque-\($0)" })
        try location.writeBadgeSnapshot(status)

        let clock = ContinuousClock()
        let start = clock.now
        let loaded = try #require(location.readBadgeSnapshot(for: registration.id))
        let index = FinderIndex(copies: [(registration, loaded)])
        let load = start.duration(to: clock.now)
        let queries = (0..<100).flatMap { number in
            [registration.path + "/src/group-\(number)/file-\(number * 1_000).swift",
             registration.path + "/opaque-\(number)/generated.swift", registration.path + "/unmodified-\(number).swift"]
        }
        var results: [FinderBadge?] = []
        var times: [Duration] = []
        for path in queries {
            let started = clock.now
            let badge = index.lookup(path)?.badge
            times.append(started.duration(to: clock.now))
            results.append(badge)
        }
        let query = times.sorted()[times.count * 95 / 100]
        #expect(results == Array(repeating: [FinderBadge.modified, nil, .clean], count: 100).flatMap { $0 })
        print("M5 Finder badge index: decode and build \(load); single lookup p95 \(query)")
        if PerformanceBudget.usesOptimizedBuild {
            #expect(load <= .milliseconds(300))
            #expect(query <= .microseconds(50))
        }
    }

    @Test @MainActor func finderMenusUseOnlyTheContextSnapshotAndKeepActionOrder() throws {
        let sandbox = try Sandbox()
        let root = sandbox.root
        let registration = copy(root.path)
        let nested = copy(root.appendingPathComponent("nested").path)
        let files: [BadgeItem] = [
            .init(".", .aggregateConflict), .init("a.swift", .modified), .init("b.swift", .conflict),
            .init("changed-directory", .modified), .init("new.tmp", .unversioned),
            .init("cache", .unversioned), .init("ignored", .ignored)
        ]
        let index = FinderIndex(copies: [
            (registration, snapshot(registration, files, opaque: ["cache"], directories: ["changed-directory", "cache"])),
            (nested, snapshot(nested, []))
        ])
        let modified = root.appendingPathComponent("a.swift")
        let unversioned = root.appendingPathComponent("new.tmp")
        let conflict = root.appendingPathComponent("b.swift")
        func rows(_ urls: [URL]) -> [FinderMenuRow] { FinderMenuModel(index: index, urls: urls).rows }
        let summary = FinderMenuRow.summary("Fixture · 1 个冲突")
        let always: [FinderMenuRow] = [.action(.commit), .action(.update)]
        #expect(rows([modified]) == [summary] + always + [
            .action(.compare), .action(.history), .action(.revert), .action(.open)
        ])
        #expect(rows([unversioned]) == [summary, .action(.commit, enabled: false), .action(.update), .action(.add),
                                       .ignore([.name, .fileExtension]), .action(.open)])
        #expect(rows([conflict]) == [summary] + always + [.action(.history), .action(.resolve), .action(.open)])
        #expect(rows([modified, unversioned, conflict]) == [summary] + always + [
            .action(.revert), .action(.add), .action(.resolve), .action(.open)
        ])
        #expect(rows([root.appendingPathComponent("changed-directory")]) == [summary] + always + [
            .action(.history), .action(.revert), .action(.open)
        ])
        #expect(rows([root.appendingPathComponent("clean.swift")]) == [
            summary, .action(.commit, enabled: false), .action(.update), .action(.history), .action(.open)
        ])
        #expect(rows([root.appendingPathComponent("cache/x")]) == [
            summary, .action(.commit, enabled: false), .action(.update), .action(.open)
        ])
        #expect(rows([modified, root.appendingPathComponent("nested/child.swift")]) == [.action(.open)])

        #expect(FinderMenuContext.items.urls(selected: [modified, modified], target: unversioned) == [modified])
        #expect(FinderMenuContext.container.urls(selected: [modified], target: unversioned) == [unversioned])
        #expect(FinderMenuContext.sidebar.urls(selected: [modified], target: unversioned) == [unversioned])
        #expect(FinderMenuContext.toolbar.urls(selected: [], target: unversioned) == [unversioned])
        #expect(FinderMenuContext.toolbar.urls(selected: [modified], target: unversioned) == [modified])
    }

    @Test @MainActor func rebuildsMenuItemsUsingStandardTokenFieldsAndExpiresBoundedSelections() throws {
        let tokenMap = FinderMenuTokens(capacity: 2, lifetime: .seconds(10))
        let instant = ContinuousClock.now
        let copy = copy("/fixture/wc")
        let first = FinderSelection(root: copy, paths: [copy.path + "/first"])
        let second = FinderSelection(root: copy, paths: [copy.path + "/second"])
        let menu = UUID()
        let token = tokenMap.retain(.init(kind: .compare), selection: first, menu: menu, at: instant)
        let alternate = tokenMap.retain(.init(kind: .commit), selection: first, menu: menu, at: instant)
        let secondToken = tokenMap.retain(.init(kind: .open), selection: second, menu: UUID(), at: instant)
        #expect(tokenMap.take(tag: token, identifier: nil, at: instant) == nil)
        #expect(tokenMap.take(tag: alternate, identifier: FinderMenuTokens.identifier(for: secondToken), at: instant) == nil)

        let rebuilt = NSMenuItem(title: "Open", action: nil, keyEquivalent: "")
        rebuilt.identifier = NSUserInterfaceItemIdentifier(FinderMenuTokens.identifier(for: secondToken))
        let result = tokenMap.take(tag: rebuilt.tag, identifier: rebuilt.identifier?.rawValue, at: instant)
        #expect(result?.selection == second)
        #expect(result?.action.kind == .open)
        #expect(tokenMap.take(tag: secondToken, identifier: nil, at: instant) == nil)

        let expires = tokenMap.retain(.init(kind: .update), selection: first, menu: UUID(), at: instant)
        #expect(tokenMap.take(tag: expires, identifier: nil, at: instant + .seconds(11)) == nil)
        let menuID = UUID()
        let one = tokenMap.retain(.init(kind: .update), selection: first, menu: menuID, at: instant)
        let two = tokenMap.retain(.init(kind: .commit), selection: first, menu: menuID, at: instant)
        #expect(tokenMap.take(tag: one, identifier: nil, at: instant)?.selection == first)
        #expect(tokenMap.take(tag: two, identifier: nil, at: instant) == nil)
    }

    @Test @MainActor func writesCommandsOnlyAfterActivationAndFallsBackForOversizedSelections() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let dispatcher = FinderDelivery(location: location)
        let registration = copy(sandbox.root.path)
        let menu = FinderSelection(root: registration, paths: [registration.path + "/example.swift"])
        let action = FinderMenuAction(kind: .compare)
        let inbox = FinderInbox(location: location)

        #expect(try inbox.pendingIDs().isEmpty)
        let route = try await dispatcher.deliver(action, selection: menu)
        guard case let .command(id) = route else {
            Issue.record("Expected one command file")
            return
        }
        let command = try #require(try inbox.consume(id))
        #expect(command.kind == .compare)
        #expect(command.paths == menu.paths)

        let oversized = FinderSelection(root: registration,
                                        paths: [registration.path + "/" + String(repeating: "x", count: FinderInbox.maximumBytes)])
        #expect(try await dispatcher.deliver(action, selection: oversized) == .open(registration.id))
        #expect(try inbox.pendingIDs().isEmpty)
    }

    private func copy(_ path: String) -> RegisteredWorkingCopy {
        .init(id: UUID(), path: path, name: "Fixture", order: 0)
    }

    private func snapshot(_ copy: RegisteredWorkingCopy, _ items: [BadgeItem], opaque: [String] = [],
                          directories: [String] = [], showsClean: Bool = true) -> BadgeSnapshot {
        .init(workingCopyID: copy.id, root: copy.path, generatedAt: .now, items: items, opaque: opaque,
              directories: directories, showsClean: showsClean)
    }
}
