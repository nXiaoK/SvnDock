import Foundation

/// A target inside a working copy. Its UTF-8 spelling is preserved for SVN.
public struct RelativePath: Hashable, Codable, Sendable, CustomStringConvertible {
    public let value: String

    public static let root = Self(validated: ".")

    public init(_ value: String) throws {
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        guard value == "." || (!value.contains("\0") && components.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".svn"
        })) else { throw SVNCommandBuilderError.invalidArgument("invalid working copy relative path") }
        self.value = value
    }

    private init(validated value: String) { self.value = value }

    public var description: String { value }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.utf8.elementsEqual(rhs.value.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        for byte in value.utf8 { hasher.combine(byte) }
    }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    var pegEscaped: String { value.contains("@") ? value + "@" : value }

    var parent: Self? {
        guard self != .root else { return nil }
        guard let slash = value.lastIndex(of: "/") else { return .root }
        return Self(validated: String(value[..<slash]))
    }
}
