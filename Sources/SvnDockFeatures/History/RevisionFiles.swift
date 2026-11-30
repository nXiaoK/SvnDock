import Foundation
import SvnKit

public struct HistoryFileVersion: Codable, Equatable, Sendable {
    public let path: ChangePath
    public let revision: Int
}

public struct RevisionFileChange: Identifiable, Equatable, Sendable {
    public var id: ChangePath { path }
    public let path: ChangePath
    public let localPath: ChangePath?
    public let status: ChangeRow.Status
    public let isDirectory: Bool
    public let isMove: Bool
    public let origin: HistoryFileVersion?
    public let before: HistoryFileVersion?
    public let after: HistoryFileVersion?
    let propertiesOnly: Bool
    let originLocalPath: ChangePath?

    public var displayPath: ChangePath { localPath ?? path }

    var compareRow: ChangeRow {
        .init(path: displayPath, status: isMove ? .replaced : status, isDirectory: isDirectory, whitespaceOnly: false)
    }

    init(_ change: SVNChangedPath, older: Int, newer: Int, checkoutPath: String?) throws {
        let path = ChangePath(try SVNRepositoryPath.validate(change.path))
        self.path = path
        localPath = Self.localPath(change.path, under: checkoutPath)
        status = switch change.action {
        case .added: .added
        case .deleted: .deleted
        case .replaced: .replaced
        case .modified, .unknown: .modified
        }
        isDirectory = change.kind == .directory
        isMove = change.isMove
        propertiesOnly = change.propertiesOnly == true
        if (change.comparesCopySource || change.deletesCopySource),
           let source = change.copyFromPath, let sourceRevision = change.copyFromRevision {
            origin = .init(path: ChangePath(try SVNRepositoryPath.validate(source)), revision: sourceRevision)
        } else {
            origin = nil
        }
        originLocalPath = change.isMove ? change.copyFromPath.flatMap { Self.localPath($0, under: checkoutPath) } : nil
        before = origin ?? (change.action == .added ? nil : .init(path: path, revision: older))
        after = change.action == .deleted ? nil : .init(path: path, revision: newer)
    }

    private static func localPath(_ path: String, under root: String?) -> ChangePath? {
        guard let root else { return nil }
        if root == "/" { return .init(path == "/" ? "." : String(path.dropFirst())) }
        if root.utf8.elementsEqual(path.utf8) { return .init(".") }
        let prefix = (root + "/").utf8
        guard path.utf8.starts(with: prefix) else { return nil }
        return .init(String(decoding: path.utf8.dropFirst(prefix.count), as: UTF8.self))
    }
}

public struct RevisionRange: Equatable, Sendable {
    public let older: Int
    public let newer: Int
}

public struct RevisionEntry: Sendable {
    enum Subject: Sendable {
        case revision(RevisionRow), range(RevisionRange)
    }

    let subject: Subject
    public let message: String
    public let changes: [RevisionFileChange]
    let primaryPath: ChangePath?
    let repository: URL
    let impact: RevisionImpact

    init(subject: Subject, message: String, changes: [RevisionFileChange], primaryPath: ChangePath?, repository: URL) {
        self.subject = subject
        self.message = message
        self.changes = changes
        self.primaryPath = primaryPath
        self.repository = repository
        impact = RevisionImpact(changes)
    }

    public var revision: RevisionRow? {
        if case .revision(let row) = subject { row } else { nil }
    }

    public var range: RevisionRange? {
        if case .range(let range) = subject { range } else { nil }
    }
}

struct RevisionImpact: Sendable {
    let paths: Set<ChangePath>
    let files: Int
    let directories: Int

    init(_ changes: [RevisionFileChange]) {
        var paths: Set<ChangePath> = []
        var files = 0
        var directories = 0
        for change in changes where change.localPath != nil || change.originLocalPath != nil {
            if let path = change.localPath { paths.insert(path) }
            if let path = change.originLocalPath { paths.insert(path) }
            if change.isDirectory { directories += 1 }
            else { files += 1 }
        }
        self.paths = paths
        self.files = files
        self.directories = directories
    }
}

public struct RevisionFileNode: Identifiable, Sendable {
    public enum ID: Hashable, Sendable {
        case group(ChangePath), change(ChangePath)
    }

    public let id: ID
    public let name: String
    public let directory: String
    public let change: RevisionFileChange?
    public let children: [RevisionFileNode]
}

public struct RevisionFiles: Sendable {
    public let id = UUID()
    public let commonDirectory: String
    public let roots: [RevisionFileNode]
    public let pathCount: Int
    public let rowCount: Int
    public let selectable: [ChangePath]

    static let empty = RevisionFiles(commonDirectory: "", roots: [], pathCount: 0, rowCount: 0, selectable: [])

    @concurrent
    static func project(_ changes: [RevisionFileChange], filter: String, style: ChangeViewStyle) async -> RevisionFiles {
        guard !Task.isCancelled else { return .empty }
        let common = commonDirectory(in: changes)
        let prefixCount = common.count
        let matching = filter.isEmpty ? changes : changes.filter {
            $0.displayPath.value.localizedStandardContains(filter)
        }
        let roots: [RevisionFileNode]
        switch style {
        case .flat:
            roots = matching.map { change in
                let relative = change.displayPath.components.dropFirst(prefixCount).dropLast().joined(separator: "/")
                return RevisionFileNode(id: .change(change.id), name: change.displayPath.name, directory: relative,
                                        change: change, children: [])
            }
        case .tree:
            let root = Branch(path: .init("."))
            for change in matching { root.insert(change, dropping: prefixCount) }
            roots = root.nodes()
        }
        var count = 0
        var selectable: [ChangePath] = []
        func visit(_ nodes: [RevisionFileNode]) {
            for node in nodes {
                count += 1
                if let change = node.change { selectable.append(change.id) }
                visit(node.children)
            }
        }
        visit(roots)
        return .init(commonDirectory: common.joined(separator: "/"), roots: roots, pathCount: matching.count,
                     rowCount: count, selectable: selectable)
    }

    private static func commonDirectory(in changes: [RevisionFileChange]) -> [String] {
        guard let first = changes.first else { return [] }
        var common = Array(first.displayPath.components.dropLast())
        for change in changes.dropFirst() {
            let directories = change.displayPath.components.dropLast()
            let count = zip(common, directories).prefix { $0.utf8.elementsEqual($1.utf8) }.count
            common.removeLast(common.count - count)
            if common.isEmpty { break }
        }
        return common
    }

    private final class Branch {
        let path: ChangePath
        var changes: [RevisionFileChange] = []
        var children: [ChangePath: Branch] = [:]

        init(path: ChangePath) { self.path = path }

        func insert(_ change: RevisionFileChange, dropping prefix: Int) {
            var branch = self
            var path = ""
            for component in change.displayPath.components.dropFirst(prefix) {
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
            branch.changes.append(change)
        }

        func nodes() -> [RevisionFileNode] {
            changes.map { leaf($0, children: []) } + childNodes()
        }

        private func childNodes() -> [RevisionFileNode] {
            children.values.sorted { $0.path.value.utf8.lexicographicallyPrecedes($1.path.value.utf8) }.flatMap { $0.collapse() }
        }

        private func collapse() -> [RevisionFileNode] {
            if !changes.isEmpty {
                let children = childNodes()
                return changes.enumerated().map { leaf($0.element, children: $0.offset == 0 ? children : []) }
            }
            var end = self
            var name = path.name
            while end.children.count == 1, let child = end.children.values.first, child.changes.isEmpty {
                end = child
                name += "/" + child.path.name
            }
            return [.init(id: .group(end.path), name: name, directory: "", change: nil, children: end.childNodes())]
        }

        private func leaf(_ change: RevisionFileChange, children: [RevisionFileNode]) -> RevisionFileNode {
            .init(id: .change(change.id), name: change.displayPath.name, directory: "", change: change, children: children)
        }
    }
}
