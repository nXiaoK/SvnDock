import Foundation
import SvnDockShared
@testable import SvnDockFeatures
@testable import SvnKit
import Testing
import TestSupport

@MainActor
struct RecoveryTests {
    @Test func relocatesAfterSigningInAtTheNewAddressAndRetainsTheDraft() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let original = try #require(copy.info?.repositoryURL)
        let edited = ChangePath("docs/page1.md")
        let bytes = try Data(contentsOf: copy.localURL.appendingPathComponent(edited.value))
        copy.changes.setCommitMessage("fixture migration draft")
        await copy.changes.setIncluded(false, for: [edited])?.value
        await copy.checkServer().value
        #expect(copy.incoming != nil)
        copy.setMode(.history)
        await copy.history.waitForPage()
        copy.history.setSelection([1])
        await copy.history.detail.waitForDetail()
        #expect(copy.history.detail.entry?.repository == original)

        try await fixture.withSvnserve { repository in
            let request = try #require(CopyRelocationRequest(repositoryAddress: repository.absoluteString))
            let write = try #require(app.relocateCopy(copy.id, to: request))
            #expect(!copy.canRelocateRepository)
            await write.value
            #expect(copy.info?.repositoryURL == original)
            #expect(copy.issues.first?.action == .relocate)
            #expect(copy.issues.first?.reason == .authentication)
            let prompt = try #require(app.credentials.prompt)
            #expect(prompt.server == "127.0.0.1:\(try #require(repository.port))")
            let login = try #require(app.credentials.submit(username: "fixture", password: "fixture-password", remember: false))
            await login.value
            await copy.history.waitForPage()
            await copy.history.detail.waitForDetail()
            #expect(app.credentials.prompt == nil)
            #expect(copy.issues.isEmpty)
            #expect(copy.info?.repositoryURL == repository)
            #expect(copy.history.selection == [1])
            #expect(copy.history.detail.entry?.repository == repository)
            #expect(copy.incoming == nil)
            #expect(copy.changes.commitMessage == "fixture migration draft")
            #expect(!copy.changes.outline.commitScope.paths.contains(edited))
            #expect(try Data(contentsOf: copy.localURL.appendingPathComponent(edited.value)) == bytes)
            let record = try #require(app.activity.records.first { $0.action == .relocate && $0.result == .succeeded })
            #expect(record.commands.contains { $0.command == "relocate" })
            await copy.checkServer().value
            #expect(copy.incoming != nil)
            #expect(copy.issues.isEmpty)

            copy.setMode(.changes)
            await app.flushDrafts()
            let reopened = AppModel(paths: fixture.sandbox.paths, svnConfigDirectory: fixture.sandbox.configDirectory)
            await reopened.start()
            #expect(reopened.selectedID == copy.id)
            #expect(reopened.selected?.info?.repositoryURL == repository)
            #expect(reopened.selected?.changes.commitMessage == "fixture migration draft")
        }
    }

    @Test func authenticationAutomaticallyRetriesCheckoutAndServerChecksWithoutPersistingThePassword() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let sandbox = fixture.sandbox
        let right = "fixture-password"
        let wrong = "fixture-incorrect-password"
        let runner = PasswordChannelProbe(secrets: [right, wrong])
        let client = try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory,
                                   log: DefaultSvnLog(directory: sandbox.paths.logs), runner: runner)
        let app = AppModel(paths: sandbox.paths, client: client)
        await app.start()
        try await fixture.withSvnserve { repository in
            let destination = sandbox.root.appendingPathComponent("authenticated-copy", isDirectory: true)
            let request = try #require(CopyCheckoutRequest(repositoryAddress: repository.absoluteString,
                                                          destinationPath: destination.path))
            await app.checkout(request)?.value
            let prompt = try #require(app.credentials.prompt)
            let port = try #require(repository.port)
            #expect(prompt.server == "127.0.0.1:\(port)")
            #expect(!prompt.isSwitchingAccount)
            #expect(app.workingCopies.isEmpty)
            await app.credentials.submit(username: "fixture", password: wrong, remember: false)?.value
            #expect(app.credentials.failure == .credentialsRejected)
            #expect(app.credentials.prompt?.id == prompt.id)
            #expect(app.workingCopies.isEmpty)
            await app.credentials.submit(username: "fixture", password: right, remember: false)?.value
            #expect(app.credentials.prompt == nil)
            #expect(app.workspaceIssues.isEmpty)
            let copy = try #require(app.selected)
            #expect(copy.localURL == destination)
            await copy.checkServer().value
            #expect(copy.incoming?.count == 0)

            let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
            await reopened.start()
            let savedCopy = try #require(reopened.selected)
            await savedCopy.checkServer().value
            #expect(savedCopy.issues.first?.reason == .authentication)
            #expect(reopened.credentials.prompt != nil)
            await reopened.credentials.submit(username: "fixture", password: right, remember: false)?.value
            #expect(reopened.credentials.prompt == nil)
            #expect(savedCopy.issues.isEmpty)
            #expect(savedCopy.incoming?.count == 0)
            await reopened.flushDrafts()

            let browsing = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
            await browsing.start()
            let browserCopy = try #require(browsing.selected)
            browserCopy.setMode(.history)
            await browserCopy.history.waitForPage()
            #expect(browserCopy.history.revisions.isEmpty)
            #expect(browserCopy.issues.first?.action == .history)
            #expect(browserCopy.issues.first?.reason == .authentication)
            #expect(browsing.credentials.prompt != nil)
            await browsing.credentials.submit(username: "fixture", password: right, remember: false)?.value
            #expect(browsing.credentials.prompt == nil)
            #expect(browserCopy.issues.isEmpty)
            #expect(browserCopy.history.revisions.map(\.number) == [2, 1])

            // Exercise the engine's remembered path with production storage disabled by the test harness.
            _ = try await client.login(at: repository, credentials: .init(username: "fixture", password: right), remember: true)
            #expect(await client.session.credential(for: repository) == nil)
            await browsing.flushDrafts()
        }
        let invocations = await runner.authenticated
        #expect(invocations.count >= 4)
        #expect(await !runner.sawPasswordOutsideStdin)
        #expect(invocations.allSatisfy { $0.passwordOnStdin && $0.storageDisabled })
        try assertNoStoredPasswords(in: [sandbox.paths.state, sandbox.paths.logs, sandbox.configDirectory],
                                    secrets: [right, wrong])
    }

    private func assertNoStoredPasswords(in directories: [URL], secrets: [String]) throws {
        for directory in directories {
            guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            else { continue }
            for case let location as URL in files {
                guard try location.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let bytes = try Data(contentsOf: location)
                #expect(!secrets.contains { bytes.range(of: Data($0.utf8)) != nil })
            }
        }
    }

    @Test func exposesAndRunsEveryApplicableRecovery() async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let sandbox = fixture.sandbox
        let id = UUID()
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: id, path: fixture.workingCopy.path, name: "Recovery fixture", order: 0)])
        let repository = try #require(URL(string: "https://svn.example.test/fixture"))
        let reader = RecoveryReader(repository: repository)
        let workspace = RecoveryWorkspace()
        let app = AppModel(paths: sandbox.paths, copyManager: workspace) { _, _ in reader }
        await app.start()
        let copy = try #require(app.selected)

        for (kind, action, recovery) in [
            (SvnError.Kind.network, ActivityAction.checkServer, CopyIssue.Recovery.retry),
            (.timeout, .checkServer, .retry),
            (.notAWorkingCopy, .refresh, .retry),
            (.changedOnDisk, .refresh, .retry),
            (.pathNotFound, .refresh, .retry),
            (.workingCopyLocked, .checkServer, .cleanupAndRetry)
        ] {
            let issue = try report(kind, action: action, to: copy)
            #expect(issue.recovery == recovery)
            #expect(app.canRecover(issue, for: copy))
            let retry = try #require(app.recover(issue, for: copy))
            await retry.value
            #expect(!copy.issues.contains { $0.id == issue.id })
        }
        #expect(await reader.cleanups == 1)
        #expect(await reader.incomingReads == 3)

        let conflicts = try report(.conflicted, action: .refresh, to: copy)
        #expect(conflicts.recovery == .resolveConflicts)
        #expect(app.canRecover(conflicts, for: copy))
        await app.recover(conflicts, for: copy)?.value
        #expect(copy.changes.selection == [ChangePath("src/Invoice.java")])
        #expect(copy.changes.expansion[.section(.conflicts)] == true)

        let hook = try report(.hookRejected, action: .commit, detail: "svn: E165001: Hook rejected:\nRequire a change ticket", to: copy)
        #expect(hook.recovery == .editAndRetry)
        #expect(hook.hookOutput == "Require a change ticket")
        #expect(app.canRecover(hook, for: copy))
        _ = app.recover(hook, for: copy)
        #expect(copy.changes.commitFocusRequest != nil)

        let lock = try report(.lockedByOther, action: .commit, detail: "The path was locked by user 'fixture-owner'.", to: copy)
        #expect(lock.lockOwner == "fixture-owner")
        #expect(lock.recovery == nil)
        #expect(!app.canRecover(lock, for: copy))
        #expect(app.recover(lock, for: copy) == nil)

        let certificate = try report(.certificateUntrusted, action: .checkServer, detail: "Untrusted fixture certificate", to: copy)
        #expect(certificate.recovery == .certificateHelp)
        #expect(app.canRecover(certificate, for: copy))
        _ = app.recover(certificate, for: copy)
        guard case let .certificate(help) = app.recoverySheet else { Issue.record("Expected certificate guidance"); return }
        #expect(help.server == "svn.example.test")
        var terminalCommand: String?
        await app.launchCertificateGuide(help) { terminalCommand = $0; return true }?.value
        #expect(terminalCommand == "'fixture'\\''s svn' 'info' '--' 'https://svn.example.test/fixture'")
        app.dismissRecoverySheet()

        for kind in [SvnError.Kind.executableMissing, .unsupportedVersion] {
            let settings = try report(kind, action: .refresh, detail: "1.9.0", to: copy)
            #expect(settings.recovery == .settings)
            #expect(app.canRecover(settings, for: copy))
            await app.recover(settings, for: copy)?.value
            #expect(app.recoverySheet?.id == settings.id)
            #expect(app.svnToolStatus == .available(path: "/fixture/svn", version: "1.14.5"))
            await app.retryFromSvnSettings()?.value
            #expect(app.recoverySheet == nil)
            #expect(!copy.issues.contains { $0.id == settings.id })
        }

        let format = try report(.workingCopyFormatUnsupported, action: .refresh, to: copy)
        #expect(format.recovery == .upgradeWorkingCopy)
        #expect(app.canRecover(format, for: copy))
        _ = app.recover(format, for: copy)
        guard case let .upgrade(prompt) = app.recoverySheet else { Issue.record("Expected upgrade confirmation"); return }
        #expect(await reader.upgrades == 0)
        await app.upgrade(prompt)?.value
        #expect(await reader.upgrades == 1)
        #expect(!copy.issues.contains { $0.id == format.id })

        let other = try report(.other, action: .compare, detail: "Unexpected fixture detail", to: copy)
        #expect(other.recovery == .copyDetails)
        var copied: String?
        _ = app.recover(other, for: copy) { copied = $0 }
        #expect(copied == "Unexpected fixture detail")

        let required = try report(.authenticationRequired, action: .checkServer, detail: "Authentication realm: Fixture realm", to: copy)
        #expect(required.recovery == .signIn)
        #expect(app.credentials.prompt?.realm == "Fixture realm")
        app.credentials.dismiss()
        let forbidden = try report(.forbidden, action: .checkServer, to: copy)
        #expect(forbidden.recovery == .switchAccount)
        #expect(app.canRecover(forbidden, for: copy))
        _ = app.recover(forbidden, for: copy)
        #expect(app.credentials.prompt?.isSwitchingAccount == true)
        await app.credentials.submit(username: "fixture", password: "remembered-test", remember: true)?.value
        #expect(await workspace.rememberChoices == [true])
        #expect(copy.issues.filter { $0.action == .checkServer }.isEmpty)

        let expired = try report(.outOfDate, action: .commit, to: copy)
        #expect(expired.recovery == .updateAndRetry)
    }

    private func report(_ kind: SvnError.Kind, action: ActivityAction, detail: String = "",
                        to copy: WorkingCopyModel) throws -> CopyIssue {
        copy.operationFinished(action, result: .failure(SvnError(kind: kind, detail: detail)))
        return try #require(copy.issues.first)
    }
}

private actor PasswordChannelProbe: ProcessRunning {
    struct Observation: Sendable {
        let passwordOnStdin: Bool
        let storageDisabled: Bool
    }

    let secrets: [String]
    private(set) var authenticated: [Observation] = []
    private(set) var sawPasswordOutsideStdin = false

    init(secrets: [String]) { self.secrets = secrets }

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        record(invocation)
        return try await ProcessRunner().run(invocation)
    }

    func run(_ invocation: ProcessInvocation, onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void) async throws
        -> ProcessResult {
        record(invocation)
        return try await ProcessRunner().run(invocation, onOutput: onOutput)
    }

    private func record(_ invocation: ProcessInvocation) {
        let external = invocation.arguments + Array(invocation.environment.values)
            + invocation.argumentFiles.map { String(decoding: $0.contents, as: UTF8.self) }
        if external.contains(where: { value in secrets.contains { value.contains($0) } }) {
            sawPasswordOutsideStdin = true
        }
        guard invocation.arguments.contains("--password-from-stdin") else { return }
        let input = String(decoding: invocation.standardInput ?? Data(), as: UTF8.self)
        authenticated.append(.init(passwordOnStdin: secrets.contains { input == $0 + "\n" },
                                   storageDisabled: invocation.arguments.contains("--no-auth-cache")
                                       && invocation.arguments.contains("config:auth:password-stores=")))
    }
}

private actor RecoveryReader: CopyReader, LocalCopyEditing, UpgradingWorkingCopy {
    let repository: URL
    private(set) var incomingReads = 0
    private(set) var cleanups = 0
    private(set) var upgrades = 0

    init(repository: URL) { self.repository = repository }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        .init(info: .init(branch: "trunk", revision: 2, repositoryURL: repository),
              status: .init(entries: [.init(path: "src/Invoice.java", kind: .file, status: .conflicted, revision: 2)], scannedAt: .now))
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification { .init(natures: [:], cache: .init()) }

    func readIncoming() async throws -> IncomingStatus {
        incomingReads += 1
        return .init(count: 0, checkedAt: .now)
    }

    func apply(_ request: LocalEditRequest) async throws {
        if case .cleanup = request { cleanups += 1 }
    }

    func revertHunk(_ edit: WorkingFileEdit) async throws -> UndoToken { throw EventWaitError.streamEnded }
    func undo(_ token: UndoToken) async throws { throw EventWaitError.streamEnded }
    func upgrade() async throws { upgrades += 1 }
}

private actor RecoveryWorkspace: WorkingCopyManaging, RepositorySigningIn, SvnToolInspecting {
    private(set) var rememberChoices: [Bool] = []

    func root(of directory: URL) async throws -> URL { directory }
    func checkout(_ request: CheckoutRequest, events: @escaping @Sendable (TransferEvent) -> Void) async throws -> URL {
        throw EventWaitError.streamEnded
    }

    func signIn(to repository: URL, credentials: SvnCredentials, remember: Bool) async throws {
        rememberChoices.append(remember)
    }

    func inspectTool() async throws -> (path: String, version: String) { ("/fixture/svn", "1.14.5") }
    func trustInstructions(for repository: URL) async throws -> [String] {
        ["fixture's svn", "info", "--", repository.absoluteString]
    }
}
