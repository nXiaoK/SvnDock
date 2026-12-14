import Foundation
import SvnKit

/// Used for view state and identity. Preserve the spelling of paths reported by SVN.
public struct ChangePath: Hashable, Codable, Sendable {
    public let value: String

    public init(_ value: String) { self.value = value }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.value.utf8.elementsEqual(rhs.value.utf8) }

    public func hash(into hasher: inout Hasher) {
        for byte in value.utf8 { hasher.combine(byte) }
    }

    public var name: String { components.last ?? value }

    var parent: Self? {
        guard value != "." else { return nil }
        guard let slash = value.utf8.lastIndex(of: 0x2F) else { return .init(".") }
        return .init(String(decoding: value.utf8[..<slash], as: UTF8.self))
    }

    public var directory: String {
        guard let parent, parent.value != "." else { return "" }
        return parent.value
    }

    var components: [String] {
        value == "." ? [] : value.utf8.split(separator: 0x2F).map { String(decoding: $0, as: UTF8.self) }
    }
}

public enum ChangeSectionKind: String, CaseIterable, Codable, Hashable, Sendable {
    case conflicts, changes, lineEndings, unversioned, missing, ignored

    public func opensByDefault(count: Int) -> Bool {
        switch self {
        case .conflicts, .changes: true
        case .unversioned: count <= 20
        case .lineEndings, .missing, .ignored: false
        }
    }

    var allowsCommit: Bool { self == .changes || self == .lineEndings }
}

public enum ChangeMark: Sendable, Equatable {
    case unavailable, unchecked, checked, mixed

    fileprivate mutating func combine(_ other: Self) {
        if self == .unavailable { self = other }
        else if other != .unavailable, self != other { self = .mixed }
    }
}
public enum ChangeViewStyle: String, Codable, Sendable { case flat, tree }
public enum ChangeSortOrder: String, Codable, Sendable { case path, name }

public struct ChangeRow: Equatable, Sendable {
    public enum Status: CaseIterable, Hashable, Sendable {
        case modified, added, deleted, replaced, conflict, unversioned, missing, ignored
    }

    public let path: ChangePath
    public let status: Status
    public let isDirectory: Bool
    public let whitespaceOnly: Bool
}

public struct SelectedStatusCount: Identifiable, Equatable, Sendable {
    public var id: ChangeRow.Status { status }
    public let status: ChangeRow.Status
    public let count: Int
}

public struct ChangeSectionReveal: Equatable, Sendable {
    public let id = UUID()
    public let section: ChangeSectionKind
    public let node: ChangeNodeID

    public init(section: ChangeSectionKind, node: ChangeNodeID? = nil) {
        self.section = section
        self.node = node ?? .section(section)
    }
}

public struct ChangeSection: Equatable, Sendable {
    public let kind: ChangeSectionKind
    public let rows: [ChangeRow]
    public var count: Int { rows.count }
}

public struct ChangeGroup: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var paths: Set<ChangePath>

    public init(id: UUID = UUID(), name: String, paths: Set<ChangePath> = []) {
        self.id = id
        self.name = name
        self.paths = paths
    }
}

public enum ChangeNodeID: Codable, Hashable, Sendable {
    case section(ChangeSectionKind)
    case folder(ChangeSectionKind, ChangePath)
    case group(UUID)
    case groupFolder(UUID, ChangePath)
    case path(ChangePath)
}

public struct ChangeScrollAnchor: Codable, Equatable, Sendable {
    public let node: ChangeNodeID
    public let offset: Double

    public init(node: ChangeNodeID, offset: Double) {
        self.node = node
        self.offset = offset
    }
}

public final class ChangeOutlineNode: NSObject, Sendable {
    public struct Row: Equatable, Sendable {
        public let name: String
        public let directory: String
        public let isDirectory: Bool
        public let change: ChangeRow?
        public let mark: ChangeMark
        public let excluded: Bool
        public let requiredParent: Bool
    }

    public enum Content: Equatable, Sendable {
        case section(ChangeSectionKind, count: Int, mark: ChangeMark)
        case group(id: UUID, name: String, count: Int, mark: ChangeMark)
        case row(Row)
    }

    public let id: ChangeNodeID
    public let content: Content
    public let isSection: Bool
    public let children: [ChangeOutlineNode]
    public let expandableChildren: [ChangeOutlineNode]

    init(id: ChangeNodeID, content: Content, children: [ChangeOutlineNode]) {
        self.id = id
        self.content = content
        switch id {
        case .section, .group: isSection = true
        case .folder, .groupFolder, .path: isSection = false
        }
        self.children = children
        expandableChildren = children.filter { !$0.children.isEmpty }
    }

    public var childCount: Int { children.count }

    public func child(at index: Int) -> ChangeOutlineNode { children[index] }

    func matches(_ other: ChangeOutlineNode) -> Bool {
        self === other || (id == other.id && content == other.content && children.count == other.children.count
            && zip(children, other.children).allSatisfy { $0.matches($1) })
    }

    fileprivate var mark: ChangeMark {
        switch content {
        case .section(_, _, let mark): mark
        case .group(_, _, _, let mark): mark
        case .row(let row): row.mark
        }
    }
}

public struct ChangesProjection: Sendable {
    public let id = UUID()
    public let sections: [ChangeSection]
    public let roots: [ChangeOutlineNode]
    public let counts: CopyCounts?
    public let filter: String
    public let provisional: Bool
    let commitScope: CommitScope
    private let nodes: [ChangeNodeID: (item: ChangeOutlineNode, parent: ChangeNodeID?)]

    static let empty = Self(sections: [], roots: [], counts: nil, filter: "", provisional: false, commitScope: .init())

    init(sections: [ChangeSection], roots: [ChangeOutlineNode], counts: CopyCounts?, filter: String,
         provisional: Bool, commitScope: CommitScope) {
        self.sections = sections
        self.roots = roots
        self.counts = counts
        self.filter = filter
        self.provisional = provisional
        self.commitScope = commitScope
        var index: [ChangeNodeID: (ChangeOutlineNode, ChangeNodeID?)] = [:]
        index.reserveCapacity(sections.reduce(roots.count) { $0 + $1.count })
        func add(_ item: ChangeOutlineNode, parent: ChangeNodeID?) {
            index[item.id] = (item, parent)
            for child in item.children { add(child, parent: item.id) }
        }
        for root in roots { add(root, parent: nil) }
        nodes = index
    }

    public func node(_ id: ChangeNodeID) -> ChangeOutlineNode? { nodes[id]?.item }
    public func parent(of id: ChangeNodeID) -> ChangeNodeID? { nodes[id]?.parent }

    func keepingIdentityIfEqual(to previous: Self) -> Self {
        if filter == previous.filter, counts == previous.counts, provisional == previous.provisional,
           commitScope == previous.commitScope, roots.count == previous.roots.count,
           zip(roots, previous.roots).allSatisfy({ $0.matches($1) }) {
            return previous
        }
        return self
    }
}

struct ChangesOptions: Codable, Equatable, Sendable {
    var style: ChangeViewStyle = .flat
    var sort: ChangeSortOrder = .path
    var showIgnored = false
    var filter = ""
    var selection: Set<ChangePath> = []
    var expansion: [ChangeNodeID: Bool] = [:]
    var scrollAnchor: ChangeScrollAnchor?
    var composerEditorHeight: Double?
    var groups: [ChangeGroup] = []
}

extension ChangesOptions {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = try container.decodeIfPresent(ChangeViewStyle.self, forKey: .style) ?? .flat
        sort = try container.decodeIfPresent(ChangeSortOrder.self, forKey: .sort) ?? .path
        showIgnored = try container.decodeIfPresent(Bool.self, forKey: .showIgnored) ?? false
        filter = try container.decodeIfPresent(String.self, forKey: .filter) ?? ""
        selection = try container.decodeIfPresent(Set<ChangePath>.self, forKey: .selection) ?? []
        expansion = try container.decodeIfPresent([ChangeNodeID: Bool].self, forKey: .expansion) ?? [:]
        scrollAnchor = try container.decodeIfPresent(ChangeScrollAnchor.self, forKey: .scrollAnchor)
        composerEditorHeight = try container.decodeIfPresent(Double.self, forKey: .composerEditorHeight)
        groups = try container.decodeIfPresent([ChangeGroup].self, forKey: .groups) ?? []
    }
}

struct ChangesData: Sendable {
    let sections: [ChangeSection]
    let paths: Set<ChangePath>
    let counts: CopyCounts?
    let hasIncompleteUpdate: Bool
    let provisional: Bool
    let comparisonTargets: [ChangePath: CompareTarget]
    let changedPaths: [ChangePath]
    let commitCandidates: CommitCandidates

    init(_ scan: CopyScan, natures: [RelativePath: ChangeNature], provisional: Bool) {
        self.provisional = provisional
        var bySection: [ChangeSectionKind: [ChangeRow]] = [:]
        var targets: [ChangePath: CompareTarget] = [:]
        var commitChanges: [ChangePath: CommitChange] = [:]
        var incomplete = false
        for entry in scan.status.entries where entry.isFileExternal != true && entry.status != .external {
            if entry.status == .incomplete { incomplete = true }
            guard let relative = entry.relativePath,
                  let row = Self.row(entry, relative, nature: natures[relative]),
                  targets[row.change.path] == nil else { continue }
            targets[row.change.path] = CompareTarget(row: row.change, entry: entry, nature: natures[relative])
            if !provisional, row.section.allowsCommit { commitChanges[row.change.path] = CommitChange(entry) }
            bySection[row.section, default: []].append(row.change)
        }
        bySection[.missing] = bySection[.missing].map { Self.topmost($0) }
        bySection[.unversioned] = bySection[.unversioned].map { Self.topmost($0) }
        let sections = ChangeSectionKind.allCases.compactMap { kind -> ChangeSection? in
            guard let rows = bySection[kind], !rows.isEmpty else { return nil }
            return ChangeSection(kind: kind, rows: rows)
        }
        self.sections = sections
        hasIncompleteUpdate = incomplete
        commitCandidates = CommitCandidates(provisional ? [] : sections, changes: commitChanges)
        paths = Set(sections.flatMap { $0.rows.map(\.path) })
        comparisonTargets = targets
        changedPaths = Array(targets.keys)
        counts = provisional ? nil : CopyCounts(changes: bySection[.changes]?.count ?? 0,
                                                conflicts: bySection[.conflicts]?.count ?? 0,
                                                lineEndings: bySection[.lineEndings]?.count ?? 0,
                                                unversioned: bySection[.unversioned]?.count ?? 0)
    }

    func project(options: ChangesOptions, filter: String, draft: CommitDraft = .init()) -> ChangesProjection {
        let scope = commitCandidates.scope(for: draft)
        let visible = sections.compactMap { section -> ChangeSection? in
            guard section.kind != .ignored || options.showIgnored else { return nil }
            let rows = filter.isEmpty ? section.rows : section.rows.filter { $0.path.value.localizedStandardContains(filter) }
            guard !rows.isEmpty else { return nil }
            return ChangeSection(kind: section.kind, rows: rows.sorted { lhs, rhs in
                Self.precedes(lhs.path, rhs.path, order: options.sort)
            })
        }
        let committableRowsByPath: [ChangePath: ChangeRow] = visible
            .filter { $0.kind.allowsCommit }
            .flatMap(\.rows)
            .reduce(into: [:]) { $0[$1.path] = $1 }
        var claimedByGroup: Set<ChangePath> = []
        let groupNodes: [ChangeOutlineNode] = options.groups.compactMap { group in
            let rows = group.paths.compactMap { path -> ChangeRow? in
                guard !claimedByGroup.contains(path), let row = committableRowsByPath[path] else { return nil }
                claimedByGroup.insert(path)
                return row
            }.sorted { Self.precedes($0.path, $1.path, order: options.sort) }
            guard !rows.isEmpty || filter.isEmpty else { return nil }
            let marks = SectionCommitMarks(available: true, provisional: provisional,
                                           scope: scope, excluded: draft.excluded)
            let children: [ChangeOutlineNode]
            switch options.style {
            case .flat:
                children = rows.map { marks.fileNode($0, directory: $0.path.directory) }
            case .tree:
                children = ChangeTree(rows: rows, folderID: { .groupFolder(group.id, $0) },
                                      marks: marks, order: options.sort).nodes()
            }
            let mark = children.reduce(into: ChangeMark.unavailable) { $0.combine($1.mark) }
            return ChangeOutlineNode(id: .group(group.id),
                                     content: .group(id: group.id, name: group.name, count: rows.count, mark: mark),
                                     children: children)
        }
        var roots: [ChangeOutlineNode] = []
        var insertedDefaultChanges = false
        var insertedGroups = false
        func appendGroupsIfNeeded() {
            guard !insertedGroups, !groupNodes.isEmpty else { return }
            if !insertedDefaultChanges, filter.isEmpty {
                insertedDefaultChanges = true
                roots.append(makeSectionNode(kind: .changes, rows: [], options: options, scope: scope, draft: draft))
            }
            insertedGroups = true
            roots.append(contentsOf: groupNodes)
        }
        for section in visible {
            let rows = section.kind.allowsCommit
                ? section.rows.filter { !claimedByGroup.contains($0.path) }
                : section.rows
            if section.kind == .changes {
                if !rows.isEmpty || (!groupNodes.isEmpty && filter.isEmpty) {
                    insertedDefaultChanges = true
                    roots.append(makeSectionNode(kind: .changes, rows: rows, options: options, scope: scope, draft: draft))
                }
                appendGroupsIfNeeded()
                continue
            }
            if section.kind != .conflicts { appendGroupsIfNeeded() }
            guard !rows.isEmpty else { continue }
            roots.append(makeSectionNode(kind: section.kind, rows: rows, options: options, scope: scope, draft: draft))
        }
        appendGroupsIfNeeded()
        return ChangesProjection(sections: visible, roots: roots, counts: counts, filter: filter,
                                 provisional: provisional, commitScope: scope)
    }

    private func makeSectionNode(kind: ChangeSectionKind, rows: [ChangeRow], options: ChangesOptions,
                                 scope: CommitScope, draft: CommitDraft) -> ChangeOutlineNode {
        let marks = SectionCommitMarks(available: kind.allowsCommit, provisional: provisional,
                                       scope: scope, excluded: draft.excluded)
        let children: [ChangeOutlineNode]
        switch options.style {
        case .flat:
            children = rows.map { marks.fileNode($0, directory: $0.path.directory) }
        case .tree:
            children = ChangeTree(rows: rows, folderID: { .folder(kind, $0) },
                                  marks: marks, order: options.sort).nodes()
        }
        let mark = children.reduce(into: ChangeMark.unavailable) { $0.combine($1.mark) }
        return ChangeOutlineNode(id: .section(kind),
                                 content: .section(kind, count: rows.count, mark: mark), children: children)
    }

    private static func row(_ entry: StatusEntry, _ relative: RelativePath,
                            nature: ChangeNature?) -> (section: ChangeSectionKind, change: ChangeRow)? {
        let section: ChangeSectionKind
        let status: ChangeRow.Status
        if entry.hasConflict {
            section = .conflicts
            status = .conflict
        } else {
            switch entry.status {
            case .unversioned: (section, status) = (.unversioned, .unversioned)
            case .missing: (section, status) = (.missing, .missing)
            case .ignored: (section, status) = (.ignored, .ignored)
            case .added: (section, status) = (.changes, .added)
            case .deleted: (section, status) = (.changes, .deleted)
            case .replaced: (section, status) = (.changes, .replaced)
            default:
                guard entry.isActualChange else { return nil }
                section = nature == .lineEndingsOnly && entry.propertyStatus != .modified ? .lineEndings : .changes
                status = .modified
            }
        }
        return (section, ChangeRow(path: .init(relative.value), status: status, isDirectory: entry.isDirectory,
                                   whitespaceOnly: nature == .whitespaceOnly && entry.propertyStatus != .modified))
    }

    private static func topmost(_ rows: [ChangeRow]) -> [ChangeRow] {
        let indexed = Set(rows.map(\.path))
        var ancestors: Set<ChangePath> = []
        for row in rows {
            var path = row.path.parent
            while let parent = path {
                if indexed.contains(parent) { ancestors.insert(parent) }
                path = parent.parent
            }
        }
        return rows.compactMap { row in
            var path = row.path.parent
            while let parent = path {
                if indexed.contains(parent) { return nil }
                path = parent.parent
            }
            if ancestors.contains(row.path), !row.isDirectory {
                return ChangeRow(path: row.path, status: row.status, isDirectory: true, whitespaceOnly: row.whitespaceOnly)
            }
            return row
        }
    }

    static func precedes(_ lhs: ChangePath, _ rhs: ChangePath, order: ChangeSortOrder) -> Bool {
        if order == .name {
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            if comparison != .orderedSame { return comparison == .orderedAscending }
        }
        return lhs.value.utf8.lexicographicallyPrecedes(rhs.value.utf8)
    }

}

private struct SectionCommitMarks {
    let available: Bool
    let provisional: Bool
    let scope: CommitScope
    let excluded: Set<ChangePath>

    func fileNode(_ row: ChangeRow, directory: String, children: [ChangeOutlineNode] = []) -> ChangeOutlineNode {
        let included = available && scope.paths.contains(row.path)
        let initial: ChangeMark = available ? (included ? .checked : .unchecked) : .unavailable
        let mark = children.reduce(into: initial) { $0.combine($1.mark) }
        return .init(id: .path(row.path), content: .row(.init(name: row.path.name, directory: directory,
                     isDirectory: row.isDirectory, change: row, mark: mark,
                     excluded: available && !provisional && !included && excluded.contains(row.path),
                     requiredParent: available && scope.requiredParents.contains(row.path))), children: children)
    }
}

private struct ChangeTree {
    private final class Branch {
        let path: ChangePath
        var change: ChangeRow?
        var children: [ChangePath: Branch] = [:]

        init(path: ChangePath) { self.path = path }

        func insert(_ row: ChangeRow) {
            var branch = self
            var path = ""
            for component in row.path.components {
                if !path.isEmpty { path += "/" }
                path += component
                let key = ChangePath(path)
                if let child = branch.children[key] {
                    branch = child
                } else {
                    let child = Branch(path: key)
                    branch.children[key] = child
                    branch = child
                }
            }
            branch.change = row
        }
    }

    let rows: [ChangeRow]
    let folderID: (ChangePath) -> ChangeNodeID
    let marks: SectionCommitMarks
    let order: ChangeSortOrder

    func nodes() -> [ChangeOutlineNode] {
        let root = Branch(path: .init("."))
        for row in rows { root.insert(row) }
        let children = nodes(of: root)
        if let rootChange = root.change {
            return [marks.fileNode(rootChange, directory: "")] + children
        }
        return children
    }

    private func nodes(of parent: Branch) -> [ChangeOutlineNode] {
        parent.children.values.sorted { ChangesData.precedes($0.path, $1.path, order: order) }
            .map { node(for: $0) }
    }

    private func node(for original: Branch) -> ChangeOutlineNode {
        var branch = original
        var name = original.path.name
        while branch.change == nil, branch.children.count == 1, let child = branch.children.values.first,
              child.change == nil {
            branch = child
            name += "/" + child.path.name
        }
        let children = nodes(of: branch)
        if let change = branch.change {
            return marks.fileNode(change, directory: "", children: children)
        }
        let mark = children.reduce(into: ChangeMark.unavailable) { $0.combine($1.mark) }
        let row = ChangeOutlineNode.Row(name: name, directory: "", isDirectory: true, change: nil, mark: mark,
                                        excluded: false, requiredParent: false)
        return ChangeOutlineNode(id: folderID(branch.path), content: .row(row), children: children)
    }
}
