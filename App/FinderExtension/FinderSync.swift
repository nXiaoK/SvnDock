import AppKit
import FinderSync
import SvnDockFinderSupport
import SvnDockShared

// The only mutable Swift state is isolated to MainActor, including all accesses from Finder's callbacks.
final class FinderSync: FIFinderSync, @unchecked Sendable {
    @MainActor private var session: FinderSession?

    override init() {
        super.init()
        onMain {
            let controller = SystemFinderController()
            guard let identity = SvnDockIdentity(bundle: Bundle(for: FinderSync.self)),
                  let location = SharedLocation.forFinderExtension(),
                  let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua) else {
                controller.setDirectories([])
                return
            }
            let session = FinderSession(location: location, identity: identity, notifications: DistributedSharedChanges(identity: identity),
                                        controller: controller, opener: WorkspaceOpener())
            self.session = session
            session.start(appearance: appearance)
        }
    }

    override func beginObservingDirectory(at url: URL) { onMain { session?.beginObserving(url) } }
    override func endObservingDirectory(at url: URL) { onMain { session?.endObserving(url) } }
    override func requestBadgeIdentifier(for url: URL) { onMain { session?.requestBadge(for: url) } }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let context: FinderMenuContext = switch menuKind {
        case .contextualMenuForItems: .items
        case .contextualMenuForContainer: .container
        case .contextualMenuForSidebar: .sidebar
        case .toolbarItemMenu: .toolbar
        @unknown default: .unsupported
        }
        return onMain { FinderCallbackObject(value: session?.menu(for: context, target: self, action: #selector(runCommand(_:)))) }.value
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        let sender = FinderCallbackObject(value: item)
        onMain { _ = session?.perform(tag: sender.value.tag, identifier: sender.value.identifier?.rawValue) }
    }

    private func onMain<Value: Sendable>(_ work: @MainActor () -> Value) -> Value {
        if Thread.isMainThread { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync(execute: work)
    }
}

// Carries a Finder callback argument or reply. Swift accesses the AppKit object only on MainActor.
private struct FinderCallbackObject<Value>: @unchecked Sendable {
    let value: Value
}

@MainActor
private struct SystemFinderController: FinderControlling {
    private let controller = FIFinderSyncController.default()

    var selectedItems: [URL] { controller.selectedItemURLs() ?? [] }
    var targetedItem: URL? { controller.targetedURL() }
    func setDirectories(_ urls: Set<URL>) { controller.directoryURLs = urls }
    func registerBadge(_ badge: FinderBadge, image: NSImage) {
        controller.setBadgeImage(image, label: badge.label, forBadgeIdentifier: badge.rawValue)
    }
    func setBadge(_ badge: FinderBadge?, for url: URL) { controller.setBadgeIdentifier(badge?.rawValue ?? "", for: url) }
}

@MainActor
private struct WorkspaceOpener: FinderURLOpening {
    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
}
