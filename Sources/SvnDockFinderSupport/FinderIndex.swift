import Foundation
import SvnDockShared

public enum FinderBadge: String, CaseIterable, Sendable {
    case clean, modified, added, deleted, conflict, unversioned

    init?(status: BadgeStatus) {
        switch status {
        case .modified, .replaced, .aggregateModified: self = .modified
        case .added: self = .added
        case .deleted, .missing: self = .deleted
        case .conflict, .aggregateConflict: self = .conflict
        case .unversioned, .aggregateUnversioned: self = .unversioned
        case .ignored: return nil
        }
    }
}

struct FinderIndex: Sendable {
    struct Lookup: Sendable {
        let path: String
        let registration: RegisteredWorkingCopy
        let status: BadgeStatus?
        let badge: FinderBadge?
        let isDirectory: Bool
        let isVersioned: Bool
        let summary: String
    }

    private struct Copy: Sendable {
        let registration: RegisteredWorkingCopy
        let snapshot: IndexedBadgeSnapshot?
    }

    private let roots: [SharedPathKey: Copy]
    let directoryURLs: Set<URL>

    init(copies: [(RegisteredWorkingCopy, BadgeSnapshot?)]) {
        self.init(indexed: copies.map { ($0, $1.map(IndexedBadgeSnapshot.init)) })
    }

    init(indexed: [(RegisteredWorkingCopy, IndexedBadgeSnapshot?)]) {
        var roots: [SharedPathKey: Copy] = [:]
        var directories: Set<URL> = []
        for (registration, snapshot) in indexed {
            let url = URL(fileURLWithPath: registration.path, isDirectory: true).standardizedFileURL
            directories.insert(url)
            roots[.init(url.path)] = Copy(registration: registration, snapshot: snapshot)
        }
        self.roots = roots
        directoryURLs = directories
    }

    func lookup(_ path: String) -> Lookup? {
        let path = Self.registeredPath(path)
        guard let (root, copy) = matchingRoot(path), let relative = SharedPath.relative(path, under: root) else { return nil }
        let snapshot = copy.snapshot
        let isRoot = relative == "."
        guard let snapshot else {
            return .init(path: path, registration: copy.registration, status: nil, badge: nil, isDirectory: isRoot,
                         isVersioned: isRoot, summary: "状态待刷新")
        }
        let key = SharedPathKey(relative)
        let status = snapshot.items[key]
        let inOpaque = snapshot.isBelowOpaque(relative)
        let badge: FinderBadge?
        if inOpaque { badge = nil }
        else if let status { badge = FinderBadge(status: status) }
        else { badge = snapshot.showsClean ? .clean : nil }
        return .init(path: path, registration: copy.registration, status: inOpaque ? nil : status, badge: badge,
                     isDirectory: isRoot || snapshot.directories.contains(key),
                     isVersioned: !inOpaque && status != .ignored && status != .unversioned,
                     summary: snapshot.summary)
    }

    static func registeredPath(_ path: String) -> String {
        // Match the system path aliases standardized when a root is registered.
        for alias in ["/private/var", "/private/tmp", "/private/etc"] {
            if path == alias || path.hasPrefix(alias + "/") { return String(path.dropFirst("/private".count)) }
        }
        return path
    }

    private func matchingRoot(_ path: String) -> (String, Copy)? {
        guard path.hasPrefix("/") else { return nil }
        var candidate = path
        while true {
            if let copy = roots[.init(candidate)] { return (candidate, copy) }
            guard candidate != "/", let parent = SharedPath.parent(of: candidate), parent != "." else { return nil }
            candidate = parent.isEmpty ? "/" : parent
        }
    }
}

struct IndexedBadgeSnapshot: Sendable {
    let items: [SharedPathKey: BadgeStatus]
    let directories: Set<SharedPathKey>
    private let opaquePrefixes: [String]
    private let opaqueRoot: Bool
    let showsClean: Bool
    let summary: String

    init(_ snapshot: BadgeSnapshot) {
        var items = [SharedPathKey: BadgeStatus](minimumCapacity: snapshot.items.count)
        var changes = 0
        var conflicts = 0
        for item in snapshot.items {
            items[.init(item.path)] = item.status
            switch item.status {
            case .conflict: conflicts += 1
            case .modified, .added, .deleted, .replaced, .missing: changes += 1
            default: break
            }
        }
        self.items = items
        directories = Set(snapshot.directories.map(SharedPathKey.init))
        let opaque = Set(snapshot.opaque.map(SharedPathKey.init))
        opaqueRoot = opaque.contains(.init("."))
        opaquePrefixes = snapshot.opaque.filter { path in
            guard path != "." else { return false }
            var parent = SharedPath.parent(of: path)
            while let directory = parent {
                if opaque.contains(.init(directory)) { return false }
                parent = SharedPath.parent(of: directory)
            }
            return true
        }.map { $0 + "/" }.sorted(by: SharedPath.bytePrecedes)
        showsClean = snapshot.showsClean
        if conflicts > 0 { summary = "\(conflicts.formatted(.number.locale(Locale(identifier: "zh_CN")))) 个冲突" }
        else if changes > 0 { summary = "\(changes.formatted(.number.locale(Locale(identifier: "zh_CN")))) 个变更" }
        else { summary = "没有更改" }
    }

    func isBelowOpaque(_ path: String) -> Bool {
        if opaqueRoot { return path != "." }
        // Prefixes are disjoint and end in "/". The only possible containing prefix
        // is the last one that sorts before this path.
        var lower = 0
        var upper = opaquePrefixes.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if SharedPath.bytePrecedes(opaquePrefixes[middle], path) { lower = middle + 1 }
            else { upper = middle }
        }
        return lower > 0 && path.utf8.starts(with: opaquePrefixes[lower - 1].utf8)
    }
}
