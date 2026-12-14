import Foundation
import Observation
import SvnKit

public enum CopyUpdateAction: String, Codable, CaseIterable, Sendable {
    case conflicted, skipped, obstructed, updated, merged, added, deleted, replaced
}

public struct CopyUpdateItem: Identifiable, Codable, Equatable, Sendable {
    public var id: ChangePath { path }
    public let path: ChangePath
    public let action: CopyUpdateAction
    public let isDirectory: Bool

    var row: ChangeRow {
        let status: ChangeRow.Status = switch action {
        case .conflicted, .skipped, .obstructed: .conflict
        case .updated, .merged: .modified
        case .added: .added
        case .deleted: .deleted
        case .replaced: .replaced
        }
        return ChangeRow(path: path, status: status, isDirectory: isDirectory, whitespaceOnly: false)
    }
}

public struct CopyUpdateGroup: Identifiable, Codable, Equatable, Sendable {
    public var id: CopyUpdateAction { action }
    public let action: CopyUpdateAction
    public let items: [CopyUpdateItem]
}

public struct CopyUpdateReport: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let revision: Int?
    public let groups: [CopyUpdateGroup]

    public var count: Int { groups.reduce(0) { $0 + $1.items.count } }
    public var conflictCount: Int { groups.first { $0.action == .conflicted }?.items.count ?? 0 }
    /// Paths SVN left at their previous revision, typically because they were still in conflict.
    public var skippedCount: Int { groups.first { $0.action == .skipped }?.items.count ?? 0 }

    init(id: UUID, result: UpdateResult) {
        self.id = id
        revision = result.revision
        var paths: [RelativePath: CopyUpdateAction] = [:]
        for item in result.items {
            let action: CopyUpdateAction = switch item.action {
            case .conflicted: .conflicted
            case .obstructed: .obstructed
            case .skipped: .skipped
            case .updated, .restored: .updated
            case .merged: .merged
            case .added: .added
            case .deleted: .deleted
            case .replaced: .replaced
            }
            let previous = paths[item.path]
            if previous == .conflicted || previous == .skipped
                || previous == .obstructed && action != .conflicted && action != .skipped { continue }
            paths[item.path] = previous == .deleted && action == .added ? .replaced : action
        }
        let ordered = paths.sorted { $0.key.value.utf8.lexicographicallyPrecedes($1.key.value.utf8) }
        var grouped: [CopyUpdateAction: [CopyUpdateItem]] = [:]
        for (path, action) in ordered {
            let comparison = result.comparisons[path]
            let isDirectory = comparison?.before.isDirectory == true || comparison?.after.isDirectory == true
            grouped[action, default: []].append(.init(path: ChangePath(path.value), action: action, isDirectory: isDirectory))
        }
        groups = CopyUpdateAction.allCases.compactMap { action in
            grouped[action].map { CopyUpdateGroup(action: action, items: $0) }
        }
    }
}

@MainActor
@Observable
public final class UpdateResultsModel {
    public private(set) var report: CopyUpdateReport?
    public private(set) var selectedPath: ChangePath?
    public var selectedConflict: ChangePath? {
        guard let selectedPath,
              report?.groups.first(where: { $0.action == .conflicted })?.items.contains(where: { $0.path == selectedPath }) == true
        else { return nil }
        return selectedPath
    }
    public let compare: CompareModel

    private let store: WorkingCopyStateStore

    init(root: URL, store: WorkingCopyStateStore, activity: CopyActivity) {
        self.store = store
        compare = CompareModel(root: root, reader: nil, activity: activity)
    }

    func show(_ report: CopyUpdateReport?) {
        guard self.report?.id != report?.id else { return }
        self.report = report
        select(nil)
    }

    public func select(_ path: ChangePath?) {
        guard let report, let path else {
            selectedPath = nil
            compare.showCaptured(nil)
            return
        }
        guard path != selectedPath,
              let item = report.groups.lazy.flatMap(\.items).first(where: { $0.path == path }) else { return }
        selectedPath = path
        let root = store.updateArchive(report.id)
        compare.showCaptured(item.row) { limit in
            try await Self.read(path, in: root, limit: limit)
        }
    }

    public func waitForComparison() async { await compare.waitForContent() }

    @concurrent
    private static func read(_ path: ChangePath, in directory: URL, limit: Int?) async throws -> CapturedComparison {
        let data = try Data(contentsOf: directory.appendingPathComponent("files.json"))
        let versions = try JSONDecoder().decode([RelativePath: UpdatedFileComparison].self, from: data)
        guard let version = versions[try RelativePath(path.value)] else { return .unavailable }
        if version.before.isDirectory || version.after.isDirectory {
            return .directory(.init(changedItems: 0, properties: []))
        }
        guard !version.before.isUnavailable, !version.after.isUnavailable else { return .unavailable }

        func file(_ version: UpdatedFileVersion) throws -> ComparedFile? {
            guard case let .file(id, size, modifiedAt) = version else { return nil }
            if let limit, size > limit { return .init(bytes: nil, byteCount: size, modifiedAt: modifiedAt) }
            let source = try CompareFileOnDisk(root: directory, path: ChangePath(id.uuidString)).read(limit: limit)
            return .init(bytes: source.bytes, byteCount: source.byteCount, modifiedAt: modifiedAt)
        }

        return .files(before: try file(version.before), after: try file(version.after))
    }
}

private extension UpdatedFileVersion {
    var isDirectory: Bool {
        if case .directory = self { return true }
        return false
    }

    var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }
}
