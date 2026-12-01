import Foundation
import SvnDockShared

extension AppModel {
    func configureFinderRoots() {
        guard badgePublisher != nil else { return }
        let roots = workingCopies.map { $0.localURL.standardizedFileURL.path }
        for (copy, root) in zip(workingCopies, roots) {
            let nested = roots.compactMap { candidate -> String? in
                guard let relative = SharedPath.relative(candidate, under: root), relative != "." else { return nil }
                return relative
            }.sorted()
            if let fileEventSource {
                if copy.fileRefresh == nil {
                    copy.fileRefresh = CopyFileRefresh(root: root, clock: MonotonicFileClock(), isAvailable: { [weak copy] in
                        guard let copy else { return false }
                        return copy.isManaged && copy.operation == nil && !copy.isRefreshing
                    }, refresh: { [weak copy] in
                        copy?.changes.refresh(reason: .fileEvents)
                    })
                }
                copy.fileRefresh?.excluding(nested: nested)
                if workspacePreferences.refreshesAfterFileChanges {
                    copy.fileRefresh?.start(source: fileEventSource)
                } else {
                    copy.fileRefresh?.stop()
                }
            }
            if copy.nestedFinderRoots != nested {
                copy.nestedFinderRoots = nested
                publishBadges(for: copy)
            }
        }
    }

    @discardableResult
    func publishBadges(for copy: WorkingCopyModel) -> Task<Void, Never>? {
        guard let badgePublisher, let scan = copy.changes.cached, copy.isManaged else { return nil }
        let id = copy.id
        let root = copy.localURL.standardizedFileURL.path
        let nested = copy.nestedFinderRoots
        let settings = workspacePreferences.badges
        return copy.badgePublication.start { [weak copy] in
            let opaque = await badgePublisher.publish(scan: scan, id: id, root: root, nested: nested, settings: settings)
            if !Task.isCancelled, let opaque { copy?.fileRefresh?.setOpaque(opaque) }
        }
    }
}
