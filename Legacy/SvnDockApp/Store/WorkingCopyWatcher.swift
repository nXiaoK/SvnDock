import CoreServices
import Foundation
import Observation

@MainActor
@Observable
final class WorkingCopyWatcher {
    private(set) var warning: String?
    private(set) var hasPendingChange = false
    @ObservationIgnored private var lease: EventStreamLease?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var rootPath = ""
    @ObservationIgnored private var ignoredDirectories = Set<String>()
    @ObservationIgnored private var refresh: (@MainActor () async -> Bool)?
    @ObservationIgnored private var generation = UUID()

    func start(at root: URL, refresh: @escaping @MainActor () async -> Bool) {
        stop()
        rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        self.refresh = refresh
        let expectedGeneration = generation
        let sink = EventSink { [weak self] paths in
            Task { @MainActor [weak self] in
                guard self?.generation == expectedGeneration else { return }
                self?.received(paths)
            }
        }
        let retained = Unmanaged.passRetained(sink)
        var context = FSEventStreamContext(version: 0, info: retained.toOpaque(), retain: nil,
            release: EventStreamCallbacks.releaseContext, copyDescription: nil)
        let stream = FSEventStreamCreate(nil, EventStreamCallbacks.receive, &context, [rootPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else {
            retained.release()
            warning = "无法监听工作副本文件变化，请使用手动刷新。"
            return
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "com.svndock.local-events", qos: .utility))
        let lease = EventStreamLease(stream)
        guard FSEventStreamStart(stream) else {
            warning = "无法启动文件变化监听，请使用手动刷新。"
            return
        }
        self.lease = lease
        warning = nil
    }

    func stop() {
        generation = UUID()
        debounceTask?.cancel()
        debounceTask = nil
        lease = nil
        refresh = nil
        hasPendingChange = false
        warning = nil
    }

    func exclude(_ relativeDirectories: Set<String>) { ignoredDirectories = relativeDirectories }

    func retryIfNeeded() {
        guard hasPendingChange, let refresh else { return }
        debounceTask?.cancel()
        let generation = generation
        debounceTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.generation == generation else { return }
            if await refresh(), self.generation == generation { self.hasPendingChange = false }
        }
    }

    private func received(_ paths: [String]) {
        guard lease != nil, Self.containsVisibleChange(paths, root: rootPath, ignored: ignoredDirectories) else { return }
        hasPendingChange = true
        retryIfNeeded()
    }

    nonisolated static func containsVisibleChange(_ paths: [String], root: String, ignored: Set<String>) -> Bool {
        let rootParts = root.split(separator: "/")
        return paths.contains { path in
            let parts = path.split(separator: "/")
            guard parts.starts(with: rootParts) else { return false }
            let relative = parts.dropFirst(rootParts.count)
            guard !relative.contains(".svn") else { return false }
            for count in 0...relative.count {
                let ancestor = relative.prefix(count).joined(separator: "/")
                if ignored.contains(ancestor) { return false }
            }
            return true
        }
    }
}

private enum EventStreamCallbacks {
    static let releaseContext: CFAllocatorReleaseCallBack = { pointer in
        guard let pointer else { return }
        Unmanaged<EventSink>.fromOpaque(pointer).release()
    }

    static let receive: FSEventStreamCallback = { _, info, count, paths, _, _ in
        guard let info else { return }
        let values = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        Unmanaged<EventSink>.fromOpaque(info).takeUnretainedValue().receive(
            (0..<count).map { String(cString: values[$0]) })
    }
}

private final class EventSink: Sendable {
    let receive: @Sendable ([String]) -> Void
    init(_ receive: @escaping @Sendable ([String]) -> Void) { self.receive = receive }
}

/// FSEvents retains the immutable callback context until stream invalidation.
/// The lease is only installed/stopped by MainActor; deinit releases its C handle.
private final class EventStreamLease: @unchecked Sendable {
    let stream: FSEventStreamRef
    init(_ stream: FSEventStreamRef) { self.stream = stream }
    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
