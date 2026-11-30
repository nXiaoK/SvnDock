import Foundation

/// Classification uses SVN's stable error codes, never localized prose.
/// A category alone does not prove that a failed mutation had no side effects.
public enum SVNFailureCategory: String, Codable, Sendable {
    case authentication
    case serverCertificate
    case connection
    case workingCopyLocked
    case other

    public init(standardError: String) {
        if standardError.contains("E230001") {
            self = .serverCertificate
        } else if standardError.contains("E215004") || standardError.contains("E170001") {
            self = .authentication
        } else if standardError.contains("E155004") {
            self = .workingCopyLocked
        } else if standardError.contains("E170013") || standardError.contains("E175002") {
            self = .connection
        } else {
            self = .other
        }
    }

    /// Contains no raw output, repository URL, credential or selected path.
    public var safePreflightSummary: String {
        switch self {
        case .authentication: "SVN authentication is required before this command can run."
        case .serverCertificate: "The SVN server certificate must be verified and trusted before this command can run."
        case .connection: "The SVN server could not be reached before this command started."
        case .workingCopyLocked: "The SVN working copy was locked before this command started."
        case .other: "A read-only SVN preflight failed before this command started."
        }
    }
}
