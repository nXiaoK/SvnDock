import XCTest
@testable import SvnDockApp

final class WorkingCopyWatcherTests: XCTestCase {
    func testFiltersMetadataIgnoredDirectoriesAndSiblingRoots() {
        let root = "/tmp/sample"
        XCTAssertFalse(WorkingCopyWatcher.containsVisibleChange([root + "/.svn/wc.db"], root: root, ignored: []))
        XCTAssertFalse(WorkingCopyWatcher.containsVisibleChange([root + "/build/output/file"], root: root, ignored: ["build"]))
        XCTAssertFalse(WorkingCopyWatcher.containsVisibleChange([root + "-other/file"], root: root, ignored: []))
        XCTAssertTrue(WorkingCopyWatcher.containsVisibleChange([root + "/src/file"], root: root, ignored: ["build"]))
    }

    @MainActor
    func testFileEventsDebounceAndRetryAfterBusyPeriod() async throws {
        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let directory = sourceRoot.appendingPathComponent(".build/watch-fixtures/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watcher = WorkingCopyWatcher()
        let state = WatchState()
        watcher.start(at: directory) {
            guard !state.busy else { return false }
            state.count += 1
            return true
        }
        defer { watcher.stop() }
        XCTAssertNil(watcher.warning)
        try await Task.sleep(for: .milliseconds(500))
        for index in 0..<3 { try Data("sample".utf8).write(to: directory.appendingPathComponent("file-\(index)")) }
        let deadline = Date().addingTimeInterval(6)
        while !watcher.hasPendingChange && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(watcher.hasPendingChange)
        XCTAssertEqual(state.count, 0)
        state.busy = false
        watcher.retryIfNeeded()
        while state.count == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(state.count, 1)
        XCTAssertFalse(watcher.hasPendingChange)
    }
}

@MainActor
private final class WatchState {
    var busy = true
    var count = 0
}
