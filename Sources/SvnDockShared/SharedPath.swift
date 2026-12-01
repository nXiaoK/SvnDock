import Darwin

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

    public static func parent(of path: String) -> String? {
        guard path != "." else { return nil }
        guard let separator = path.utf8.lastIndex(of: 0x2F) else { return "." }
        return String(decoding: path.utf8[..<separator], as: UTF8.self)
    }

    public static func bytePrecedes(_ lhs: String, _ rhs: String) -> Bool {
        var left = lhs
        var right = rhs
        return left.withUTF8 { first in
            right.withUTF8 { second in
                let sharedCount = min(first.count, second.count)
                let order = sharedCount > 0 ? memcmp(first.baseAddress, second.baseAddress, sharedCount) : 0
                return order == 0 ? first.count < second.count : order < 0
            }
        }
    }

    private static func validComponents(_ path: String.UTF8View.SubSequence) -> Bool {
        var length = 0
        var onlyDots = true
        for byte in path {
            switch byte {
            case 0: return false
            case 0x2F:
                guard length > 2 || (length > 0 && !onlyDots) else { return false }
                length = 0
                onlyDots = true
            default:
                length += 1
                if byte != 0x2E { onlyDots = false }
            }
        }
        return length > 2 || (length > 0 && !onlyDots)
    }
}

/// Filesystem keys distinguish byte spellings that Swift String equality treats as equivalent.
public struct SharedPathKey: Hashable, Sendable {
    public let value: String

    public init(_ value: String) { self.value = value }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.utf8.elementsEqual(rhs.value.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        var bytes = value
        bytes.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}
