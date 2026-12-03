import Foundation
@testable import SvnDockFeatures
import SvnDockShared
import SvnKit
import Testing
import TestSupport

@MainActor
struct WorkspacePreferencesTests {
    @Test func preferencesApplyToExistingCopiesAndSurviveReopening() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let registration = RegisteredWorkingCopy(id: UUID(), path: fixture.workingCopy.path, name: "Preferences", order: 0)
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([registration])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let copy = try #require(app.selected)
        #expect(copy.changes.keepsRepositoryLineEndings)
        for index in 1...4 { copy.changes.recordSuccessfulCommit("Message \(index)", submittedFrom: "") }

        var options = app.comparisonOptions
        options.sideBySide = false
        options.ignoreLineEndings = false
        options.ignoreWhitespace = true
        options.codeFont = .menlo
        options.fontSize = 16
        options.tabWidth = 8
        options.context = .all
        app.setComparisonOptions(options)
        #expect(copy.comparisonOptions == options)

        var preferences = app.workspacePreferences
        preferences.commit.preservesRepositoryLineEndings = false
        preferences.commit.recentMessageLimit = 2
        app.setWorkspacePreferences(preferences)
        #expect(!copy.changes.keepsRepositoryLineEndings)
        #expect(copy.changes.recentCommitMessages == ["Message 4", "Message 3"])
        copy.changes.setKeepsRepositoryLineEndings(true)
        copy.changes.setCommitMessage("Preserve this draft")
        copy.changes.recordSuccessfulCommit("Message 5", submittedFrom: "")

        let executable = sandbox.root.appendingPathComponent("fixture-svn")
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: SVNExecutableLocator().locate())
        var svn = app.workspacePreferences.svn
        svn.executablePath = executable.path + "-missing"
        svn.networkTimeoutSeconds = 15
        await app.setSvnPreferences(svn).value
        await copy.changes.refresh().value
        #expect(copy.changes.phase == .failed)
        svn.executablePath = executable.path
        await app.setSvnPreferences(svn).value
        await copy.changes.refresh().value
        #expect(copy.changes.phase == .idle)
        guard case .available(let path, _) = app.svnToolStatus else {
            Issue.record("Expected SVN detection at the explicit fixture path.")
            return
        }
        #expect(path == executable.path)

        let logDirectory = try await app.prepareLogsDirectory()
        #expect(logDirectory == sandbox.paths.logs)
        try await app.clearCaches()
        #expect(copy.changes.cached == nil)
        #expect(copy.changes.lastRefreshed == nil)
        let saved = try #require(await app.store.load(id: copy.id, path: copy.localPath))
        #expect(saved.snapshot == nil)
        #expect(saved.draft?.message == "Preserve this draft")
        #expect(FileManager.default.fileExists(atPath: logDirectory.appendingPathComponent("svn.log").path))
        #expect(FileManager.default.fileExists(atPath: sandbox.configDirectory.path))

        await app.flushDrafts()
        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await reopened.start()
        #expect(reopened.comparisonOptions == options)
        #expect(reopened.workspacePreferences.svn == svn)
        #expect(reopened.workspacePreferences.commit.recentMessageLimit == 2)
        #expect(reopened.selected?.changes.keepsRepositoryLineEndings == true)
        #expect(reopened.selected?.changes.recentCommitMessages == ["Message 5", "Message 4"])
        #expect(reopened.selected?.changes.commitMessage == "Preserve this draft")
    }

    @Test func interfaceThemeDefaultsToNativeAndRoundTrips() throws {
        let defaults = try JSONEncoder().encode(WorkspacePreferences())
        #expect(!String(decoding: defaults, as: UTF8.self).contains("Theme"))
        let legacy = try JSONDecoder().decode(WorkspacePreferences.self, from: defaults)
        #expect(legacy.theme == .native)
        #expect(legacy.appearance == .system)
        #expect(legacy.automaticallyChecksForUpdates == true)

        var preferences = WorkspacePreferences()
        preferences.theme = .raycast
        preferences.appearance = .dark
        preferences.automaticallyChecksForUpdates = false
        let decoded = try JSONDecoder().decode(WorkspacePreferences.self, from: JSONEncoder().encode(preferences))
        #expect(decoded.theme == .raycast)
        #expect(decoded.appearance == .dark)
        #expect(decoded.automaticallyChecksForUpdates == false)
    }
}
