import Darwin
import Foundation
import SvnDockShared
import SvnKit

public enum FinderCommandRejection: String, Codable, Sendable {
    case expired, outsideRoot, tooLarge, unregisteredRoot, invalidDocument, unavailable
}

actor FinderInboxReceiver {
    enum Delivery: Sendable {
        case command(FinderCommand, copyID: UUID, paths: Set<ChangePath>)
        case rejection(FinderCommandRejection)
    }

    nonisolated let identity: SvnDockIdentity
    private let inbox: FinderInbox

    init(location: SharedLocation, identity: SvnDockIdentity) {
        self.identity = identity
        inbox = FinderInbox(location: location)
    }

    func pendingIDs() throws -> [UUID] { try inbox.pendingIDs() }

    func receive(_ id: UUID, registrations: [RegisteredWorkingCopy], at now: Date) -> Delivery? {
        let command: FinderCommand
        do {
            guard let read = try inbox.consume(id) else { return nil }
            command = read
        } catch FinderInbox.Failure.tooLarge {
            return .rejection(.tooLarge)
        } catch {
            return .rejection(.invalidDocument)
        }
        let age = now.timeIntervalSince(command.createdAt)
        guard (0...300).contains(age) else { return .rejection(.expired) }

        let registered = registrations.map { entry in
            (entry.id, URL(fileURLWithPath: entry.path, isDirectory: true).standardizedFileURL.path)
        }
        let root = command.root
        guard SharedPath.isAbsolute(root), let copy = registered.first(where: { root.utf8.elementsEqual($0.1.utf8) }) else {
            return .rejection(.unregisteredRoot)
        }
        let nested = registered.filter { $0.0 != copy.0 && SharedPath.relative($0.1, under: root) != nil }.map(\.1)
        var selected: Set<ChangePath> = []
        for path in command.paths {
            guard SharedPath.isAbsolute(path), let relative = SharedPath.relative(path, under: root),
                  let target = try? RelativePath(relative),
                  !nested.contains(where: { SharedPath.relative(path, under: $0) != nil }),
                  Self.hasSafeParents(relative, below: root) else { return .rejection(.outsideRoot) }
            selected.insert(ChangePath(target.value))
        }
        return .command(command, copyID: copy.0, paths: selected)
    }

    /// SVN can act on the leaf symlink itself. An intermediate symlink could redirect a target outside the copy.
    private static func hasSafeParents(_ relative: String, below root: String) -> Bool {
        var parent = root == "/" ? "" : root
        for component in relative.utf8.split(separator: 0x2F).dropLast() {
            parent += "/" + String(decoding: component, as: UTF8.self)
            var metadata = stat()
            if lstat(parent, &metadata) == 0 {
                guard metadata.st_mode & S_IFMT == S_IFDIR else { return false }
            } else {
                // Missing descendants may still have pending changes or valid BASE history.
                return errno == ENOENT
            }
        }
        return true
    }
}

extension AppModel {
    public func recognizesFinderURL(_ url: URL) -> Bool { finderRoute(url) != nil }

    public func receiveFinderURLs(_ urls: [URL]) async {
        guard loadState == .ready else { return }
        for route in urls.compactMap(finderRoute) {
            switch route {
            case .open(let id):
                if let id, workingCopies.contains(where: { $0.id == id && $0.isManaged }) { select(id) }
            case .command(let id):
                await receiveFinderCommand(id)
            }
        }
    }

    public func consumePendingFinderCommands() async {
        guard let finderInbox, loadState == .ready else { return }
        do {
            for id in try await finderInbox.pendingIDs() { await receiveFinderCommand(id) }
        } catch {
            await activity.recordFinderRejection(.invalidDocument)
        }
    }

    private func finderRoute(_ url: URL) -> FinderRoute? {
        finderInbox.flatMap { FinderRoute(url: url, identity: $0.identity) }
    }

    private func receiveFinderCommand(_ id: UUID) async {
        guard let finderInbox, let delivery = await finderInbox.receive(id, registrations: registrationEntries(), at: .now) else { return }
        switch delivery {
        case .rejection(let reason):
            await activity.recordFinderRejection(reason)
        case .command(let command, let copyID, let paths):
            guard let copy = workingCopies.first(where: { $0.id == copyID && $0.isManaged }) else {
                await activity.recordFinderRejection(.unregisteredRoot)
                return
            }
            select(copyID, refresh: false)
            let handled = await copy.performFinderCommand(command.kind, paths: paths, ignoreBy: command.ignoreBy)
            if !handled {
                await activity.recordFinderRejection(.unavailable, copyID: copy.id, copyName: copy.name)
            }
        }
    }
}

extension WorkingCopyModel {
    func performFinderCommand(_ kind: FinderCommand.Kind, paths: Set<ChangePath>,
                              ignoreBy: FinderCommand.IgnoreBy?) async -> Bool {
        if kind == .update {
            revealFinderPaths(paths)
            guard let task = update() else { return false }
            await task.value
            return true
        }
        if [.refresh, .commit, .compare, .add, .revert, .ignore, .resolve].contains(kind) {
            await changes.refresh().value
            guard isManaged, changes.phase == .idle else { return false }
        }
        revealFinderPaths(paths)
        switch kind {
        case .open, .refresh: return true
        case .update: return false
        case .commit:
            guard changes.acceptsDraftEdits else { return false }
            changes.requestCommitFocus()
        case .compare:
            guard paths.count == 1, let path = paths.first, let target = changes.localTarget(at: path),
                  target.row.status == .modified, !target.row.isDirectory else { return false }
            await changes.compare.waitForContent()
        case .history:
            guard paths.count <= 1 else { return false }
            if let path = paths.first, path.value != "." {
                return await showFinderHistory(path)
            }
            await showHistory()?.value
        case .add:
            guard let task = performLocal(.add, at: paths) else { return false }
            await task.value
        case .revert:
            return prepareFinderRevert(paths)
        case .ignore:
            guard paths.count == 1 else { return false }
            let action: LocalCopyAction = ignoreBy == .fileExtension ? .ignoreExtension : .ignoreItem
            return confirmFinderEdit(action, paths: paths)
        case .resolve:
            guard let path = changes.conflictPaths.first(where: paths.contains) else { return false }
            showConflict(path)
            await conflict.waitForDescription()
            openConflictResolution()
            return merge.path == path && merge.isPresented
        }
        return true
    }

    private func prepareFinderRevert(_ paths: Set<ChangePath>) -> Bool {
        guard let action = [LocalCopyAction.revert, .restoreMissing, .clearMissingAddition]
            .first(where: { !localTargets($0, at: paths).isEmpty }) else { return false }
        return confirmFinderEdit(action, paths: paths)
    }

    private func confirmFinderEdit(_ action: LocalCopyAction, paths: Set<ChangePath>) -> Bool {
        guard localConfirmation == nil, !localTargets(action, at: paths).isEmpty else { return false }
        performLocal(action, at: paths, confirm: true)
        return localConfirmation?.action == action
    }
}
