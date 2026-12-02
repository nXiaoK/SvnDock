import Foundation

public struct SvnError: Error, Sendable {
    public enum Kind: String, Codable, Sendable {
        case outOfDate, conflicted, authenticationRequired, authenticationFailed, forbidden
        case certificateUntrusted, network, timeout, workingCopyLocked, hookRejected
        case lockedByOther, notAWorkingCopy, pathNotFound, changedOnDisk
        case relocationRepositoryMismatch, relocationPathMismatch
        case executableMissing, unsupportedVersion, workingCopyFormatUnsupported, cancelled, other
    }

    public let kind: Kind
    public let codes: [Int]
    public let paths: [RelativePath]
    public let detail: String
    public let invocationID: UUID
    // A signal can interrupt a transaction even without a diagnostic code.
    let interrupted: Bool

    public var authenticationRealm: String? {
        guard [.authenticationRequired, .authenticationFailed, .forbidden].contains(kind) else { return nil }
        return extraction(Self.realmPattern)
    }

    public var lockOwner: String? {
        guard kind == .lockedByOther else { return nil }
        return extraction(Self.lockOwnerPattern)
    }

    public var hookOutput: String? {
        guard kind == .hookRejected else { return nil }
        let lines = detail.split(whereSeparator: \.isNewline)
        let output = lines.drop(while: { $0.hasPrefix("svn:") }).joined(separator: "\n")
        return output.isEmpty ? nil : output
    }

    init(kind: Kind, codes: [Int] = [], paths: [RelativePath] = [], detail: String = "",
         invocationID: UUID = UUID(), interrupted: Bool = false) {
        self.kind = kind
        self.codes = codes
        self.paths = paths
        self.detail = SvnRedaction.clean(detail)
        self.invocationID = invocationID
        self.interrupted = interrupted
    }

    private static let mapping: [Int: Kind] = [
        155011: .outOfDate, 160028: .outOfDate, 170004: .outOfDate,
        155015: .conflicted,
        170001: .authenticationRequired, 215004: .authenticationRequired, 175013: .forbidden,
        170013: .network, 175002: .network, 60: .network, 61: .network,
        230001: .certificateUntrusted,
        155004: .workingCopyLocked, 155037: .workingCopyLocked,
        165001: .hookRejected, 160035: .lockedByOther, 160037: .lockedByOther, 195022: .lockedByOther,
        155007: .notAWorkingCopy, 155021: .workingCopyFormatUnsupported, 155036: .workingCopyFormatUnsupported,
        2: .pathNotFound, 155010: .pathNotFound, 160013: .pathNotFound, 195012: .pathNotFound
    ]

    static func classify(_ codes: [Int], suppliedCredentials: Bool) -> Kind {
        let kinds = codes.compactMap { mapping[$0] }
        // Transport wrappers often precede the actual cause.
        let kind = kinds.last { $0 != .network } ?? kinds.last ?? .other
        return kind == .authenticationRequired && suppliedCredentials ? .authenticationFailed : kind
    }

    private static let codePattern = try? NSRegularExpression(pattern: #"(?m)^(?:svn: )?E([0-9]{6}):"#)
    private static let realmPattern = try? NSRegularExpression(pattern: #"(?im)\b(?:authentication realm|realm):[ \t]*([^\r\n]+)"#)
    private static let lockOwnerPattern = try? NSRegularExpression(pattern: #"(?i)\b(?:lock owned by|locked by user|locked by)\s+'([^']+)'"#)

    private func extraction(_ pattern: NSRegularExpression?) -> String? {
        let range = NSRange(detail.startIndex..., in: detail)
        guard let match = pattern?.firstMatch(in: detail, range: range),
              let value = Range(match.range(at: 1), in: detail) else { return nil }
        let trimmed = detail[value].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func errorCodes(in text: String) -> [Int] {
        let range = NSRange(text.startIndex..., in: text)
        return codePattern?.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }
        } ?? []
    }
}

enum SvnRedaction {
    private static let rules: [(NSRegularExpression, String)] = [
        (#"(?i)([a-z][a-z0-9+.-]*://)[^\s/?#"'<>]+@"#, "$1"),
        (#"(?i)([?&](?:password|passwd|token|access_token|api_key)=)[^&#\s]+"#, "$1[redacted]"),
        (#"(?i)((?:--)?(?:password|passwd|authorization|token)\s*[:=]\s*|--(?:password|authorization)\s+)(?:"[^"]*"|'[^']*'|[^\s&]+)"#, "$1[redacted]")
    ].compactMap { pattern, replacement in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
    }

    static func clean(_ value: String, secret: String? = nil) -> String {
        guard rules.count == 3 else { return "[redacted]" }
        var result = value
        for (pattern, replacement) in rules {
            result = pattern.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                       withTemplate: replacement)
        }
        if let secret, !secret.isEmpty {
            result = result.replacingOccurrences(of: secret, with: "[redacted]")
        }
        return result
    }
}
