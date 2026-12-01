import Foundation
import SvnDockShared

public struct CopyFileEvent: Sendable {
    public let path: String
    public let changesDirectoryEntry: Bool

    public init(path: String, changesDirectoryEntry: Bool = true) {
        self.path = path
        self.changesDirectoryEntry = changesDirectoryEntry
    }
}

@MainActor
public protocol FileEventSource {
    func events(for root: URL) -> AsyncStream<[CopyFileEvent]>
}

@MainActor
protocol FileRefreshClock {
    var now: Duration { get }
    func schedule(at deadline: Duration, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void
}

struct MonotonicFileClock: FileRefreshClock {
    private let origin = ContinuousClock.now
    var now: Duration { origin.duration(to: .now) }

    func schedule(at deadline: Duration, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let target = origin.advanced(by: deadline)
        let task = Task {
            do { try await ContinuousClock().sleep(until: target) }
            catch { return }
            if !Task.isCancelled { fire() }
        }
        return { task.cancel() }
    }
}

@MainActor
final class CopyFileRefresh {
    private let root: String
    private let clock: any FileRefreshClock
    private let isAvailable: @MainActor () -> Bool
    private let refresh: @MainActor () -> Void
    private var nested: Set<SharedPathKey> = []
    private var opaque: Set<SharedPathKey> = []
    private var lastRefresh: Duration?
    private var pendingUntil: Duration?
    private var cancelTimer: (@MainActor () -> Void)?
    private var receiver: Task<Void, Never>?

    init(root: String, clock: any FileRefreshClock, isAvailable: @escaping @MainActor () -> Bool,
         refresh: @escaping @MainActor () -> Void) {
        self.root = root
        self.clock = clock
        self.isAvailable = isAvailable
        self.refresh = refresh
    }

    deinit { receiver?.cancel() }

    func start(source: any FileEventSource) {
        guard receiver == nil else { return }
        let events = source.events(for: URL(fileURLWithPath: root, isDirectory: true))
        receiver = Task { [weak self] in
            for await batch in events {
                if Task.isCancelled { return }
                self?.receive(batch)
            }
        }
    }

    func stop() {
        cancelTimer?()
        cancelTimer = nil
        pendingUntil = nil
        receiver?.cancel()
        receiver = nil
    }

    func excluding(nested: [String], opaque: [String]? = nil) {
        self.nested = Set(nested.map(SharedPathKey.init))
        if let opaque { setOpaque(opaque) }
    }

    func setOpaque(_ paths: [String]) { opaque = Set(paths.map(SharedPathKey.init)) }

    func receive(_ batch: [CopyFileEvent]) {
        guard batch.contains(where: isRelevant) else { return }
        pendingUntil = clock.now + .milliseconds(1500)
        resume()
    }

    func resume() {
        cancelTimer?()
        cancelTimer = nil
        guard let pendingUntil, isAvailable() else { return }
        let deadline = max(pendingUntil, lastRefresh.map { $0 + .seconds(5) } ?? pendingUntil)
        if deadline > clock.now {
            cancelTimer = clock.schedule(at: deadline) { [weak self] in self?.resume() }
        } else {
            self.pendingUntil = nil
            lastRefresh = clock.now
            refresh()
        }
    }

    private func isRelevant(_ event: CopyFileEvent) -> Bool {
        guard let relative = SharedPath.relative(event.path, under: root) else { return false }
        if relative != ".svn/wc.db", relative.split(separator: "/").contains(where: { $0.lowercased() == ".svn" }) {
            return false
        }
        let key = SharedPathKey(relative)
        if nested.contains(key) || (!event.changesDirectoryEntry && opaque.contains(key)) { return false }
        var parent = SharedPath.parent(of: relative)
        while let path = parent {
            let key = SharedPathKey(path)
            if nested.contains(key) || opaque.contains(key) { return false }
            parent = SharedPath.parent(of: path)
        }
        return true
    }
}
