import Foundation

public struct WorkspacePreferences: Codable, Equatable, Sendable {
    public var runsInBackground = true
    public var showsMenuBarIcon = true
    public var refreshesAfterFileChanges = true
    public var badges = FinderBadgeSettings()

    public init() {}
}

struct WorkspacePreferencesDocument: Codable {
    let schemaVersion: Int
    let preferences: WorkspacePreferences
}
