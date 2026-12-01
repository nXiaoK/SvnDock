import CoreServices
import Darwin
import Foundation
import os
import SvnDockShared

public struct SystemFileEvents: FileEventSource {
    public init() {}

    public func events(for root: URL) -> AsyncStream<[CopyFileEvent]> {
        let (events, continuation) = AsyncStream<[CopyFileEvent]>.makeStream(bufferingPolicy: .bufferingNewest(32))
        let rootPath = root.path
        // FSEvents reports kernel paths, including the /private side of /var or /tmp aliases.
        let watchedPath = Self.resolvedPath(rootPath) ?? rootPath
        let sink = Unmanaged.passRetained(FileEventSink(root: rootPath, kernelRoot: watchedPath, continuation: continuation))
        var context = FSEventStreamContext(version: 0, info: sink.toOpaque(), retain: nil,
                                          release: Self.releaseContext, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(nil, Self.receive, &context, [watchedPath] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
                                               FSEventStreamCreateFlags(flags)) else {
            sink.release()
            Self.log.error("Could not create a working copy file stream")
            continuation.finish()
            return events
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "SvnDock.FileEvents", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            Self.log.error("Could not start a working copy file stream")
            continuation.finish()
            return events
        }
        let lease = FileEventLease(stream)
        continuation.onTermination = { _ in lease.stop() }
        return events
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "SvnDock", category: "file-events")

    private static func resolvedPath(_ path: String) -> String? {
        guard let bytes = realpath(path, nil) else { return nil }
        defer { free(bytes) }
        return String(cString: bytes)
    }

    private static let releaseContext: CFAllocatorReleaseCallBack = { pointer in
        if let pointer { Unmanaged<FileEventSink>.fromOpaque(pointer).release() }
    }

    private static let receive: FSEventStreamCallback = { _, context, count, paths, flags, _ in
        guard let context else { return }
        let sink = Unmanaged<FileEventSink>.fromOpaque(context).takeUnretainedValue()
        let values = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        let changedEntry = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                                  | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagRootChanged)
        let rescanRoot = UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        let batch = (0..<count).compactMap { index -> CopyFileEvent? in
            let flag = flags[index]
            guard flag & UInt32(kFSEventStreamEventFlagHistoryDone) == 0 else { return nil }
            if flag & rescanRoot != 0 { return .init(path: sink.root) }
            let path = sink.registrablePath(String(cString: values[index]))
            return .init(path: path, changesDirectoryEntry: flag & changedEntry != 0)
        }
        if !batch.isEmpty, case .dropped = sink.continuation.yield(batch) {
            sink.continuation.yield([.init(path: sink.root)])
        }
    }
}

private final class FileEventSink: Sendable {
    let root: String
    let kernelRoot: String
    let continuation: AsyncStream<[CopyFileEvent]>.Continuation

    init(root: String, kernelRoot: String, continuation: AsyncStream<[CopyFileEvent]>.Continuation) {
        self.root = root
        self.kernelRoot = kernelRoot
        self.continuation = continuation
    }

    func registrablePath(_ path: String) -> String {
        guard !root.utf8.elementsEqual(kernelRoot.utf8), let relative = SharedPath.relative(path, under: kernelRoot) else { return path }
        return relative == "." ? root : root + "/" + relative
    }
}

// Stream teardown runs once in AsyncStream's termination handler. Its callback only sees the immutable sink.
private final class FileEventLease: @unchecked Sendable {
    private let stream: FSEventStreamRef

    init(_ stream: FSEventStreamRef) { self.stream = stream }

    func stop() {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
