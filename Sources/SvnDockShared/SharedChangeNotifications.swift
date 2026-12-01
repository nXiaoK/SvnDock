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

// Notification registration is immutable, and the notification center synchronizes removal.
private final class SharedChangeObserver: @unchecked Sendable {
    private let token: any NSObjectProtocol

    init(name: Notification.Name, continuation: AsyncStream<Void>.Continuation) {
        token = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: nil) { _ in
            continuation.yield(())
        }
    }

    func remove() { DistributedNotificationCenter.default().removeObserver(token) }
}
