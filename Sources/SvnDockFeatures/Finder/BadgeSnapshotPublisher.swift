import Foundation
import os
import SvnDockShared
import SvnKit

public struct FinderBadgeSettings: Codable, Equatable, Sendable {
    public var showsClean = true
    public var ignoresLineEndings = true

    public init(showsClean: Bool = true, ignoresLineEndings: Bool = true) {
        self.showsClean = showsClean
        self.ignoresLineEndings = ignoresLineEndings
    }
}

enum BadgeSnapshotBuilder {
    static func make(scan: ClassifiedScan, id: UUID, root: String, nested: [String],
                     settings: FinderBadgeSettings) -> BadgeSnapshot {
        var direct: [BadgeItem] = []
        var opaque: Set<SharedPathKey> = []
        var directories: Set<SharedPathKey> = []
        var possibleParents: Set<SharedPathKey> = []
        let natures = scan.classification.natures
        let ignoresNoise = settings.ignoresLineEndings && !natures.isEmpty

        for entry in scan.scan.status.entries {
            guard let status = status(entry), SharedPath.isRelative(entry.path),
                  nested.isEmpty || !nested.contains(where: { SharedPath.relative(entry.path, under: $0) != nil }) else { continue }
            if ignoresNoise, status == .modified, entry.propertyStatus != .modified,
               let path = entry.relativePath, natures[path] == .lineEndingsOnly { continue }
            direct.append(BadgeItem(entry.path, status))
            if entry.kind != .file { possibleParents.insert(.init(entry.path)) }
            if entry.isDirectory {
                let key = SharedPathKey(entry.path)
                directories.insert(key)
                if status == .unversioned || status == .ignored { opaque.insert(key) }
            }
        }

        if !opaque.isEmpty {
            func hidden(_ path: String) -> Bool {
                var parent = SharedPath.parent(of: path)
                while let directory = parent {
                    if opaque.contains(.init(directory)) { return true }
                    parent = SharedPath.parent(of: directory)
                }
                return false
            }
            direct.removeAll { hidden($0.path) }
            directories = directories.filter { !hidden($0.value) }
            opaque = opaque.filter { !hidden($0.value) }
            possibleParents = possibleParents.filter { !hidden($0.value) }
        }

        var aggregate: [SharedPathKey: BadgeStatus] = [:]
        for item in direct {
            guard let combined = item.status.aggregate else { continue }
            var parent = SharedPath.parent(of: item.path)
            while let directory = parent {
                let key = SharedPathKey(directory)
                if let current = aggregate[key], current.aggregatePriority >= combined.aggregatePriority { break }
                aggregate[key] = combined
                parent = SharedPath.parent(of: directory)
            }
        }

        directories.formUnion(aggregate.keys)
        direct.append(contentsOf: aggregate.compactMap { path, status in
            possibleParents.contains(path) ? nil : BadgeItem(path.value, status)
        })
        return BadgeSnapshot(workingCopyID: id, root: root, generatedAt: scan.scan.status.scannedAt,
                             items: direct, opaque: opaque.map(\.value),
                             directories: directories.map(\.value), showsClean: settings.showsClean)
    }

    private static func status(_ entry: StatusEntry) -> BadgeStatus? {
        if entry.hasConflict { return .conflict }
        switch entry.status {
        case .added: return .added
        case .deleted: return .deleted
        case .replaced: return .replaced
        case .unversioned: return .unversioned
        case .missing: return .missing
        case .ignored: return .ignored
        default: return entry.isActualChange ? .modified : nil
        }
    }
}

actor BadgeSnapshotPublisher {
    private let location: SharedLocation
    private let notifier: (any SharedChangePosting)?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "SvnDock", category: "badges")

    init(location: SharedLocation, notifier: (any SharedChangePosting)?) {
        self.location = location
        self.notifier = notifier
    }

    func publish(scan: ClassifiedScan, id: UUID, root: String, nested: [String],
                 settings: FinderBadgeSettings) -> [String]? {
        guard !Task.isCancelled else { return nil }
        let snapshot = BadgeSnapshotBuilder.make(scan: scan, id: id, root: root, nested: nested, settings: settings)
        guard !Task.isCancelled else { return nil }
        do {
            try location.writeBadgeSnapshot(snapshot)
            notifier?.postChange()
        } catch {
            log.error("Could not publish a Finder badge snapshot")
        }
        return snapshot.opaque
    }

    func remove(id: UUID) {
        do {
            try location.removeBadgeSnapshot(for: id)
            notifier?.postChange()
        } catch {
            log.error("Could not remove a Finder badge snapshot")
        }
    }
}
