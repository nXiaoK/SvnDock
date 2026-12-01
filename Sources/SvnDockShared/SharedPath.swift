import Foundation

public enum SharedPath {
    public static func isAbsolute(_ path: String) -> Bool {
        guard path.utf8.first == 0x2F else { return false }
        return path == "/" || validComponents(path.utf8.dropFirst())
    }

    public static func isRelative(_ path: String) -> Bool {
        path == "." || validComponents(path.utf8[...])
    }

    /// Returns a byte-preserving relative path, or "." for the root itself.
    public static func relative(_ path: String, under root: String) -> String? {
        if path.utf8.elementsEqual(root.utf8) { return "." }
        guard path.utf8.starts(with: root.utf8) else { return nil }
        var tail = path.utf8.dropFirst(root.utf8.count)
        if root != "/" {
            guard tail.first == 0x2F else { return nil }
            tail = tail.dropFirst()
        }
        return tail.isEmpty ? nil : String(decoding: tail, as: UTF8.self)
    }

    private static func validComponents(_ path: String.UTF8View.SubSequence) -> Bool {
        !path.isEmpty && !path.contains(0) && path.split(separator: 0x2F, omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && !$0.elementsEqual([0x2E]) && !$0.elementsEqual([0x2E, 0x2E]) }
    }
}
