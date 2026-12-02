import Foundation

public struct WorkspacePreferences: Codable, Equatable, Sendable {
    public var runsInBackground = true
    public var showsMenuBarIcon = true
    public var refreshesAfterFileChanges = true
    public var badges = FinderBadgeSettings()
    public var defaultCheckoutDirectory: URL?
    private var savedCommit: CommitPreferences?
    private var savedSVN: SvnPreferences?
    private var sawInitialGuide: Bool?

    public var hasSeenFirstRunGuide: Bool {
        get { sawInitialGuide == true }
        set { sawInitialGuide = newValue ? true : nil }
    }

    public var commit: CommitPreferences {
        get { savedCommit ?? .init() }
        set { savedCommit = newValue == .init() ? nil : newValue.clamped }
    }

    public var svn: SvnPreferences {
        get { savedSVN ?? .init() }
        set { savedSVN = newValue == .init() ? nil : newValue.clamped }
    }

    public init() {}
}

public struct CommitPreferences: Codable, Equatable, Sendable {
    public var preservesRepositoryLineEndings = true
    public var recentMessageLimit = 20

    public init() {}

    var clamped: Self {
        var value = self
        value.recentMessageLimit = min(100, max(0, recentMessageLimit))
        return value
    }
}

public struct SvnPreferences: Codable, Equatable, Sendable {
    public var executablePath = ""
    public var networkTimeoutSeconds = 60

    public init() {}

    var clamped: Self {
        var value = self
        value.executablePath = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        value.networkTimeoutSeconds = min(300, max(5, networkTimeoutSeconds))
        return value
    }
}

struct WorkspacePreferencesDocument: Codable {
    let schemaVersion: Int
    let preferences: WorkspacePreferences
}
