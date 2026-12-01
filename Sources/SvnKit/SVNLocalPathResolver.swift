import Darwin
import Foundation

/// Lexical containment preserves the original spelling of each SVN target.
/// Callers additionally check symlink boundaries inside mutation leases.
public struct SVNLocalPathResolver: Sendable {
    private let rootComponents: [String]
    private let physicalRootComponents: [String]?

    public init(rootURL: URL) throws {
        let root = rootURL.standardizedFileURL
        guard root.isFileURL, root.path.hasPrefix("/"), !root.path.contains("\0") else {
            throw SVNCommandBuilderError.workingCopyIsNotAbsoluteFileURL
        }
        rootComponents = root.pathComponents
        // Retain physical aliases such as /tmp and /private/tmp even after a
        // selected descendant is deleted. Resolve the root, never each target.
        physicalRootComponents = root.path.withCString { path in
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return ["/"] + String(cString: resolved).split(separator: "/").map(String.init)
        }
    }

    public func relativePath(_ path: String) throws -> String {
        guard !path.isEmpty, !path.contains("\0") else {
            throw SVNCommandBuilderError.invalidArgument(path.isEmpty ? "path cannot be empty" : "NUL bytes are not allowed")
        }
        var components = path.hasPrefix("/") ? ["/"] : rootComponents
        for component in path.split(separator: "/").map(String.init) {
            switch component {
            case ".": continue
            case "..":
                if components.count > 1 { components.removeLast() }
            default: components.append(component)
            }
        }
        let rootCount: Int
        if components.starts(with: rootComponents) {
            rootCount = rootComponents.count
        } else if let physicalRootComponents, components.starts(with: physicalRootComponents) {
            rootCount = physicalRootComponents.count
        } else {
            throw SVNCommandBuilderError.pathOutsideWorkingCopy(path)
        }
        let relative = components.dropFirst(rootCount)
        return relative.isEmpty ? "." : relative.joined(separator: "/")
    }
}
