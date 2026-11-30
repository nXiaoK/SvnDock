import Foundation
import SvnDockCore

struct RevisionPathPresentation: Sendable {
    struct Node: Identifiable, Sendable {
        let path: String
        let name: String
        let change: SVNChangedPath?
        let children: [Node]?
        var id: String { path }
    }

    let commonDirectory: String
    let roots: [Node]

    init(changes: [SVNChangedPath]) {
        var prefix = changes.first.map { $0.path.split(separator: "/").dropLast().map(String.init) } ?? []
        for change in changes.dropFirst() {
            let parts = change.path.split(separator: "/").dropLast().map(String.init)
            prefix = Array(zip(prefix, parts).prefix { $0 == $1 }.map(\.0))
        }
        commonDirectory = "/" + prefix.joined(separator: "/")
        var indexed: [String: SVNChangedPath] = [:]
        var children: [String: Set<String>] = [:]
        for change in changes {
            if indexed[change.path] == nil { indexed[change.path] = change }
            let parts = change.path.split(separator: "/").map(String.init)
            guard parts.count > prefix.count else { continue }
            for count in (prefix.count + 1)...parts.count {
                let path = "/" + parts.prefix(count).joined(separator: "/")
                let parent = "/" + parts.prefix(count - 1).joined(separator: "/")
                children[parent, default: []].insert(path)
            }
        }
        func nodes(under path: String) -> [Node] {
            children[path, default: []].sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { child in
                let nested = nodes(under: child)
                return Node(path: child, name: String(child.split(separator: "/").last ?? ""),
                            change: indexed[child], children: nested.isEmpty ? nil : nested)
            }
        }
        roots = nodes(under: commonDirectory)
    }
}
