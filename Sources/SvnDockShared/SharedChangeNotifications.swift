import Foundation

public protocol SharedChangePosting: Sendable {
    func postChange()
}

public protocol SharedChangeObserving: Sendable {
    func changes() -> AsyncStream<Void>
}

public struct DistributedSharedChanges: SharedChangePosting, SharedChangeObserving {
    private let name: Notification.Name

    public init(identity: SvnDockIdentity) {
        name = Notification.Name(identity.sharedChangeNotification)
    }

    public func postChange() {
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil,
                                                                    deliverImmediately: true)
    }

    public func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observer = SharedChangeObserver(name: name, continuation: continuation)
            continuation.onTermination = { _ in observer.remove() }
        }
    }
}

// The observer and its continuation are immutable. The notification center synchronizes registration and removal.
private final class SharedChangeObserver: NSObject, @unchecked Sendable {
    private let name: Notification.Name
    private let continuation: AsyncStream<Void>.Continuation

    init(name: Notification.Name, continuation: AsyncStream<Void>.Continuation) {
        self.name = name
        self.continuation = continuation
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(received(_:)), name: name,
                                                            object: nil, suspensionBehavior: .deliverImmediately)
    }

    @objc private func received(_ notification: Notification) { continuation.yield(()) }

    func remove() { DistributedNotificationCenter.default().removeObserver(self, name: name, object: nil) }
}
