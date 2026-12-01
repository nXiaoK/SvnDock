import AppKit
import os
import SvnDockShared

@MainActor
public protocol FinderControlling {
    var selectedItems: [URL] { get }
    var targetedItem: URL? { get }
    func setDirectories(_ urls: Set<URL>)
    func registerBadge(_ badge: FinderBadge, image: NSImage)
    func setBadge(_ badge: FinderBadge?, for url: URL)
}

@MainActor
public final class FinderSession {
    private let identity: SvnDockIdentity
    private let notifications: any SharedChangeObserving
    private let controller: any FinderControlling
    private let opener: any FinderURLOpening
    private let cache: FinderSnapshotCache
    private let delivery: FinderDelivery
    private let log: Logger
    private let tokens = FinderMenuTokens()
    private var index = FinderIndex(copies: [])
    private var receiver: Task<Void, Never>?
    private var requested: [SharedPathKey: (url: URL, badge: FinderBadge?)] = [:]
    private var observed: Set<SharedPathKey> = []

    public init(location: SharedLocation, identity: SvnDockIdentity, notifications: any SharedChangeObserving,
                controller: any FinderControlling, opener: any FinderURLOpening) {
        self.identity = identity
        self.notifications = notifications
        self.controller = controller
        self.opener = opener
        cache = FinderSnapshotCache(location: location, identity: identity)
        delivery = FinderDelivery(location: location)
        log = Logger(subsystem: identity.finderIdentifier, category: "extension")
    }

    deinit { receiver?.cancel() }

    public func start(appearance: NSAppearance) {
        guard receiver == nil else { return }
        for badge in FinderBadge.allCases {
            if let image = FinderBadgeImages.image(for: badge, appearance: appearance) {
                controller.registerBadge(badge, image: image)
            } else {
                log.error("Could not create a Finder badge image")
            }
        }
        controller.setDirectories([])
        let changes = notifications.changes()
        receiver = Task { [weak self, cache] in
            let initial = await cache.reload()
            self?.apply(initial)
            for await _ in changes {
                let replacement = await cache.reload()
                if Task.isCancelled { return }
                self?.apply(replacement)
            }
        }
    }

    public func beginObserving(_ url: URL) { observed.insert(.init(FinderIndex.registeredPath(url.path))) }

    public func endObserving(_ url: URL) {
        let directory = SharedPathKey(FinderIndex.registeredPath(url.path))
        observed.remove(directory)
        requested = requested.filter { key, _ in
            SharedPath.relative(key.value, under: directory.value) == nil
                || observed.contains { SharedPath.relative(key.value, under: $0.value) != nil }
        }
    }

    public func requestBadge(for url: URL) {
        let badge = index.lookup(url.path)?.badge
        requested[.init(FinderIndex.registeredPath(url.path))] = (url, badge)
        controller.setBadge(badge, for: url)
    }

    public func menu(for context: FinderMenuContext, target: AnyObject, action: Selector) -> NSMenu {
        let urls = context.urls(selected: controller.selectedItems, target: controller.targetedItem)
        let model = FinderMenuModel(index: index, urls: urls)
        let id = UUID()
        let now = ContinuousClock.now
        func commandItem(_ command: FinderMenuAction, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: command.title, action: action, keyEquivalent: "")
            item.target = target
            item.isEnabled = enabled
            if enabled {
                let token = tokens.retain(command, selection: model.selection, menu: id, at: now)
                item.tag = token
                item.identifier = NSUserInterfaceItemIdentifier(FinderMenuTokens.identifier(for: token))
            }
            return item
        }
        let menu = NSMenu(title: "SvnDock")
        menu.autoenablesItems = false
        let content: NSMenu
        if model.selection.root != nil {
            let parent = NSMenuItem(title: "SvnDock", action: nil, keyEquivalent: "")
            content = NSMenu(title: parent.title)
            content.autoenablesItems = false
            parent.submenu = content
            menu.addItem(parent)
        } else {
            content = menu
        }
        for row in model.rows {
            switch row {
            case .summary(let title):
                let summary = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                summary.isEnabled = false
                content.addItem(summary)
                content.addItem(.separator())
            case .command(let command, let enabled):
                content.addItem(commandItem(command, enabled: enabled))
            case .ignore(let choices):
                let parent = NSMenuItem(title: "忽略", action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: parent.title)
                submenu.autoenablesItems = false
                for choice in choices { submenu.addItem(commandItem(.init(kind: .ignore, ignoreBy: choice))) }
                parent.submenu = submenu
                content.addItem(parent)
            }
        }
        return menu
    }

    @discardableResult
    public func perform(tag: Int, identifier: String?) -> Task<Void, Never>? {
        guard let payload = tokens.take(tag: tag, identifier: identifier, at: .now) else {
            log.error("Finder menu command did not have a current selection")
            return nil
        }
        return Task { [identity, delivery, opener, log] in
            do {
                let route = try await delivery.deliver(payload.action, selection: payload.selection)
                guard let url = route.url(using: identity), opener.open(url) else {
                    log.error("Could not deliver a Finder command URL")
                    return
                }
            } catch {
                log.error("Could not write a Finder command")
            }
        }
    }

    private func apply(_ replacement: FinderIndex) {
        let previousDirectories = index.directoryURLs
        index = replacement
        if replacement.directoryURLs != previousDirectories { controller.setDirectories(replacement.directoryURLs) }
        for (key, request) in requested {
            let new = replacement.lookup(key.value)
            if request.badge != new?.badge { controller.setBadge(new?.badge, for: request.url) }
            if let new { requested[key] = (request.url, new.badge) }
            else { requested.removeValue(forKey: key) }
        }
    }
}
