import Foundation
import SvnDockCore

/// Immutable SVN/disk snapshots are transformed outside the service actor.
/// Working-copy scheduling, filesystem leases and badge publication stay in
/// CoreSvnDockService; these tasks never issue SVN commands or publish state.
enum SvnDockStatusMapper {
    static func status(_ listing: StatusListingSnapshot, in copy: SvnDockCore.WorkingCopy) async throws -> SvnDockStatusSnapshot {
        try await transform {
            let context = Context(copy: copy)
            let switchedPaths = Set(listing.entries.filter(\.isSwitched).map { context.relativePath($0.path) })
            var entries: [SvnDockStatusEntry] = []
            entries.reserveCapacity(listing.entries.count)
            for entry in listing.entries {
                try Task.checkCancellation()
                let fileURL = entry.fileURL(relativeTo: copy)
                guard var value = context.statusEntry(entry, fileURL: fileURL,
                    missingInfo: entry.status == .missing || entry.status == .deleted
                        ? listing.missingInfoByPath[fileURL.path] : nil) else { continue }
                var ancestor = value.relativePath
                while true {
                    if switchedPaths.contains(ancestor) { value.switchedAncestorPath = ancestor; break }
                    if ancestor == "." { break }
                    let parent = (ancestor as NSString).deletingLastPathComponent
                    ancestor = parent.isEmpty ? "." : parent
                }
                entries.append(value)
            }
            let snapshot = SvnDockStatusSnapshot(entries: entries, finderBadgeWarning: listing.finderBadgeWarning)
            try Task.checkCancellation()
            return snapshot
        }
    }

    static func directory(_ listing: DirectoryListingSnapshot, in copy: SvnDockCore.WorkingCopy) async throws -> [SvnDockStatusEntry] {
        try await transform {
            let context = Context(copy: copy)
            var statusByPath: [String: SvnDockCore.StatusEntry] = [:]
            for entry in listing.statusEntries {
                try Task.checkCancellation()
                let fileURL = entry.fileURL(relativeTo: copy).standardizedFileURL
                guard fileURL.lastPathComponent != ".svn",
                      fileURL.deletingLastPathComponent().standardizedFileURL == listing.directoryURL else { continue }
                statusByPath[fileURL.path] = entry
            }
            var entries: [SvnDockStatusEntry] = []
            entries.reserveCapacity(listing.diskChildren.count + statusByPath.count)
            for child in listing.diskChildren {
                try Task.checkCancellation()
                let entry = statusByPath.removeValue(forKey: child.fileURL.path)
                entries.append(SvnDockStatusEntry(
                    workingCopyID: copy.id,
                    relativePath: entry.map { context.relativePath($0.path) } ?? context.relativePath(child.fileURL),
                    nodeKind: child.isDirectory && !child.isSymbolicLink ? .directory : .file,
                    isSymbolicLink: child.isSymbolicLink,
                    status: entry.map(directoryStatusKind) ?? .unversioned,
                    repositoryStatus: entry?.repositoryStatus.map(statusKind),
                    conflictKinds: entry.map(conflictKinds(for:)) ?? [],
                    changelist: entry?.changelist,
                    fileSize: child.fileSize, modifiedAt: child.modifiedAt,
                    workingCopySchedule: listing.missingInfoByPath[child.fileURL.path]?.schedule,
                    workingCopyRevision: entry?.revision,
                    hasPropertyChanges: entry.map { $0.propertyStatus != .none && $0.propertyStatus != .normal } ?? false
                ))
            }
            // Scheduled deletions and missing nodes have no disk row.
            for (path, entry) in statusByPath {
                try Task.checkCancellation()
                let missingInfo = listing.missingInfoByPath[path]
                entries.append(SvnDockStatusEntry(
                    workingCopyID: copy.id, relativePath: context.relativePath(entry.path),
                    nodeKind: nodeKind(missingInfo?.kind ?? entry.kind, resourceValues: nil),
                    status: directoryStatusKind(entry), repositoryStatus: entry.repositoryStatus.map(statusKind),
                    conflictKinds: conflictKinds(for: entry), changelist: entry.changelist,
                    workingCopySchedule: missingInfo?.schedule, workingCopyRevision: entry.revision,
                    hasPropertyChanges: entry.propertyStatus != .none && entry.propertyStatus != .normal
                ))
            }
            entries.sort { lhs, rhs in
                if lhs.nodeKind != rhs.nodeKind { return lhs.nodeKind == .directory }
                let order = lhs.fileName.localizedStandardCompare(rhs.fileName)
                return order == .orderedSame ? lhs.relativePath < rhs.relativePath : order == .orderedAscending
            }
            try Task.checkCancellation()
            return entries
        }
    }

    static func remoteStatus(_ entries: [SvnDockCore.StatusEntry], in copy: SvnDockCore.WorkingCopy) async throws -> SvnDockRemoteStatusSnapshot {
        try await transform {
            let context = Context(copy: copy)
            var changes: [SvnDockRemoteStatusEntry] = []
            for entry in entries {
                try Task.checkCancellation()
                let status = entry.repositoryStatus ?? .none
                let property = entry.repositoryPropertyStatus ?? .none
                let propertiesChanged = property != .normal && property != .none
                guard status != .normal && status != .none || propertiesChanged else { continue }
                changes.append(.init(relativePath: context.relativePath(entry.path), status: statusKind(status),
                                     propertiesChanged: propertiesChanged))
            }
            let snapshot = SvnDockRemoteStatusSnapshot(entries: changes)
            try Task.checkCancellation()
            return snapshot
        }
    }

    static func statusKind(_ status: SVNStatus) -> SvnDockStatusKind {
        switch status {
        case .modified, .merged, .incomplete: .modified
        case .added: .added
        case .deleted: .deleted
        case .replaced: .replaced
        case .conflicted: .conflicted
        case .unversioned: .unversioned
        case .missing: .missing
        case .ignored: .ignored
        case .external: .external
        case .obstructed, .unknown: .obstructed
        case .none, .normal: .clean
        }
    }

    static func conflictKinds(for entry: SvnDockCore.StatusEntry) -> Set<SvnDockConflictKind> {
        var kinds = Set<SvnDockConflictKind>()
        if entry.status == .conflicted { kinds.insert(.text) }
        if entry.propertyStatus == .conflicted { kinds.insert(.property) }
        if entry.isTreeConflicted { kinds.insert(.tree) }
        return kinds
    }

    private static func directoryStatusKind(_ entry: SvnDockCore.StatusEntry) -> SvnDockStatusKind {
        if entry.isTreeConflicted || entry.status == .conflicted || entry.propertyStatus == .conflicted { return .conflicted }
        if entry.status == .normal || entry.status == .none { return entry.propertyStatus.isLocalChange ? .modified : .clean }
        return statusKind(entry.status)
    }

    private static func nodeKind(_ kind: SVNNodeKind, resourceValues: URLResourceValues?, isSymbolicLink: Bool = false) -> SvnDockNodeKind {
        if isSymbolicLink { return .file }
        switch kind {
        case .file: return .file
        case .directory: return .directory
        case .unknown: return resourceValues?.isDirectory == true ? .directory : .file
        }
    }

    private static func transform<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated, operation: operation)
        let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        return value
    }

    private struct Context {
        let copy: SvnDockCore.WorkingCopy
        let resolver: SVNLocalPathResolver?
        let rootComponents: [String]

        init(copy: SvnDockCore.WorkingCopy) {
            self.copy = copy
            resolver = try? SVNLocalPathResolver(rootURL: copy.localPath)
            rootComponents = copy.localPath.standardizedFileURL.pathComponents
        }

        func relativePath(_ path: String) -> String {
            // XML spelling remains the execution identity, including NFC.
            guard path.hasPrefix("/") else { return path }
            return (try? resolver?.relativePath(path)) ?? path
        }

        func relativePath(_ fileURL: URL) -> String {
            let components = fileURL.standardizedFileURL.pathComponents
            guard components.starts(with: rootComponents) else { return fileURL.lastPathComponent }
            let relative = components.dropFirst(rootComponents.count).joined(separator: "/")
            return relative.isEmpty ? "." : relative
        }

        func statusEntry(_ entry: SvnDockCore.StatusEntry, fileURL: URL, missingInfo: MissingStatusInfo?) -> SvnDockStatusEntry? {
            let effectiveStatus: SvnDockStatusKind
            if entry.isTreeConflicted || entry.status == .conflicted || entry.propertyStatus == .conflicted {
                effectiveStatus = .conflicted
            } else if entry.status == .normal || entry.status == .none {
                if entry.propertyStatus.isLocalChange { effectiveStatus = .modified }
                else if let remote = entry.repositoryStatus, remote.isLocalChange { effectiveStatus = .clean }
                else { return nil }
            } else { effectiveStatus = statusKind(entry.status) }
            guard effectiveStatus != .ignored && effectiveStatus != .clean else { return nil }
            let values = entry.status == .missing ? nil : try? fileURL.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey
            ])
            let isSymbolicLink = values?.isSymbolicLink == true
            return SvnDockStatusEntry(
                workingCopyID: copy.id, relativePath: relativePath(entry.path),
                nodeKind: nodeKind(missingInfo?.kind ?? entry.kind, resourceValues: values, isSymbolicLink: isSymbolicLink),
                isSymbolicLink: isSymbolicLink, status: effectiveStatus,
                repositoryStatus: entry.repositoryStatus.map(statusKind), conflictKinds: conflictKinds(for: entry),
                changelist: entry.changelist, fileSize: values?.fileSize.map { Int64($0) }, modifiedAt: values?.contentModificationDate,
                workingCopySchedule: missingInfo?.schedule, workingCopyRevision: entry.revision,
                hasPropertyChanges: entry.propertyStatus != .none && entry.propertyStatus != .normal
            )
        }
    }
}

struct DirectoryDiskChild: Sendable {
    let fileURL: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let fileSize: Int64?
    let modifiedAt: Date?
}

struct MissingStatusInfo: Sendable {
    let schedule: String?
    let kind: SVNNodeKind
}

struct StatusListingSnapshot: Sendable {
    let entries: [SvnDockCore.StatusEntry]
    let missingInfoByPath: [String: MissingStatusInfo]
    let finderBadgeWarning: String?
}

struct DirectoryListingSnapshot: Sendable {
    let directoryURL: URL
    let diskChildren: [DirectoryDiskChild]
    let statusEntries: [SvnDockCore.StatusEntry]
    let missingInfoByPath: [String: MissingStatusInfo]
}
