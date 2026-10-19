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

    public var guidance: String? {
        switch self {
        case .authentication:
            "SVN 认证未完成。请在终端运行 svn info <仓库地址> 完成认证后重试。SvnDock 不接收或保存密码。"
        case .serverCertificate:
            "SVN 服务器证书尚未被信任。请核对服务器身份，并在终端运行 svn info <仓库地址> 检查和确认信任后重试。"
        case .connection:
            "无法连接 SVN 服务器。请检查仓库地址、网络与代理设置后重试。"
        case .workingCopyLocked:
            "SVN 工作副本已被锁定。请先等待其他 SVN 操作结束，必要时执行“清理”后重试。"
        case .other: nil
        }
    }

    public static func userFacingMessage(for standardError: String) -> String {
        guard let guidance = Self(standardError: standardError).guidance else { return standardError }
        return guidance + "\n\n" + standardError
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
