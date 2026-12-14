import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct CommitExecutionTests {
    @Test func commitsExactlyTheDefaultScopeAndPreservesRepositoryLineEndings() async throws {
        struct Expected: Decodable { let contentChanged: [String]; let added: [String] }
        let fixture = try await Sandbox().fixture(.eolNoise)
        let expected: Expected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = try #require(expected.contentChanged.first)
        let file = fixture.workingCopy.appendingPathComponent(path)
        let original = try Data(contentsOf: file)
        #expect(copy.changes.selection.isEmpty)
        #expect(copy.changes.checkedCount == 5)
        #expect(copy.changes.counts?.lineEndings == 1_970)
        await copy.waitForCommitOptions()
        #expect(copy.lineEndingPreview.eligibleCount == 4)
        #expect(copy.changes.keepsRepositoryLineEndings)
        let clock = ContinuousClock()
        let started = clock.now
        let heartbeat = MainActorHeartbeat()
        var milestones: [(CommitMilestone, ContinuousClock.Instant)] = []
        copy.onCommitMilestone = { milestones.append(($0, $1)) }
        copy.changes.setCommitMessage("  保持仓库的 CRLF\n\n只提交真正的修改  ")
        let commit = try #require(copy.commit())
        await commit.value
        let finished = clock.now
        let gap = try #require(await heartbeat.stop())
        if PerformanceBudget.isIsolated { #expect(gap <= .milliseconds(50)) }
        let commands = app.activity.records.first { $0.action == .commit }?.commands
            .map { "\($0.command) \(Int($0.duration * 1_000)) ms" }.joined(separator: ", ") ?? ""
        let timeline = milestones.map { "\($0.0.rawValue) at \(started.duration(to: $0.1))" }.joined(separator: ", ")
        print("M2 commit and refresh: longest main-actor gap \(gap)"
              + (heartbeat.longestProbeAt.map { " queued \(started.duration(to: $0))" } ?? "")
              + " into \(started.duration(to: finished)); phases: \(timeline); svn: \(commands)")
        #expect(milestones.map(\.0) == [.svnFinished, .restorationFinished, .refreshFinished, .draftSaved])
        #expect(milestones.map(\.1) == milestones.map(\.1).sorted())

        #expect(copy.lastCommitResult == .committed(.init(revision: 2, count: 5, verified: false)))
        #expect(copy.changes.commitMessage.isEmpty)
        #expect(copy.changes.recentCommitMessages == ["保持仓库的 CRLF\n\n只提交真正的修改"])
        #expect(copy.changes.counts?.changes == 0)
        #expect(copy.changes.counts?.lineEndings == 1_974)
        #expect(copy.lineEndingPreview.eligibleCount == 0)
        #expect(copy.changes.sections.first { $0.kind == .lineEndings }?.rows.contains { $0.path.value == path } == true)
        #expect(try await changedPaths(fixture, revision: 2) == Set(expected.contentChanged + expected.added))
        #expect(try Data(contentsOf: file) == original)
        let repositoryBytes = try await fixture.svn(["cat", "-r", "2", "--", path]).standardOutput
        #expect(String(decoding: repositoryBytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
                == String(decoding: original, as: UTF8.self))
        #expect(repositoryBytes.indices.filter { repositoryBytes[$0] == 0x0a }.allSatisfy {
            $0 > repositoryBytes.startIndex && repositoryBytes[$0 - 1] == 0x0d
        })
        let patch = try await fixture.svn(["diff", "--internal-diff", "-x", "-u", "-c", "2", "--", path]).standardOutput
        let lines = String(decoding: patch, as: UTF8.self).split(whereSeparator: \.isNewline)
        #expect(lines.count { $0.hasPrefix("+") && !$0.hasPrefix("+++") } == 1)
        #expect(lines.count { $0.hasPrefix("-") && !$0.hasPrefix("---") } == 1)

        let reopened = AppModel(paths: fixture.sandbox.paths, svnConfigDirectory: fixture.sandbox.configDirectory)
        await reopened.start()
        #expect(reopened.selected?.changes.recentCommitMessages == copy.changes.recentCommitMessages)
        #expect(reopened.selected?.changes.commitMessage.isEmpty == true)
        print("M2 default commit: revision r2 includes 4 modifications and 1 addition; 1,970 EOL-only files excluded")
    }

    @Test func commitsOnlyTwoSelectedFilesAndCanSendWorkingLineEndings() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let paths = Set(try #require(copy.changes.sections.first?.rows.prefix(2)).map(\.path))
        copy.changes.setSelection(paths)
        await copy.changes.onlyCommitPaths(paths)?.value
        await copy.waitForCommitOptions()
        #expect(copy.changes.checkedCount == 2)
        #expect(copy.lineEndingPreview.eligibleCount == 1)
        copy.changes.setKeepsRepositoryLineEndings(false)
        copy.changes.setCommitMessage("提交所选的示例文件")
        await copy.commit()?.value
        #expect(try await changedPaths(fixture, revision: 2) == Set(paths.map(\.value)))
        #expect(copy.changes.counts?.changes == 2)
        let modified = try #require(paths.first { $0.name != "NewFeature.java" })
        #expect(!(try await fixture.svn(["cat", "-r", "2", "--", modified.value]).standardOutput.contains(0x0d)))
    }

    @Test(arguments: [false, true])
    func stoppedTransactionConfirmsOutcomeAndPreservesOtherCopyReads(committed: Bool) async throws {
        let sandbox = try Sandbox()
        async let target = sandbox.fixture(.unicode)
        async let other = sandbox.fixture(.incoming)
        let (fixture, incoming) = try await (target, other)
        let app = try await writeFixtureApp([fixture, incoming])
        let copy = try #require(app.selected)
        let stoppedPath = ChangePath("at@sign.txt")
        let siblingPath = ChangePath("semi;colon.txt")
        copy.changes.setSelection([siblingPath])
        await copy.changes.compare.waitForContent()
        let initialDisplay = try #require(copy.changes.compare.display)
        copy.setMode(.history)
        await copy.history.waitForPage()
        copy.history.setSelection([1])
        await copy.history.detail.waitForDetail()
        let cachedHistory = try #require(copy.history.detail.entry)
        copy.setMode(.changes)

        let gate = try CommitHookGate(fixture, phase: committed ? .afterCommit : .beforeCommit)
        let ready = gate.observe()
        defer { ready.task.cancel() }
        await copy.changes.onlyCommitPaths([stoppedPath])?.value
        copy.changes.setCommitMessage("测试停止事务")
        let commit = try #require(copy.commit())
        defer { copy.stopWrite() }
        _ = try await firstEvent(in: ready.events)
        #expect(copy.operation?.action == .commit)
        #expect(!copy.changes.acceptsDraftEdits)
        #expect(copy.changes.compare.display?.id == initialDisplay.id)
        var options = app.comparisonOptions
        options.sideBySide.toggle()
        app.setComparisonOptions(options)
        await copy.changes.compare.waitForContent()
        #expect(copy.changes.compare.display?.id != initialDisplay.id)

        let otherCopy = try #require(app.workingCopies.last)
        app.select(otherCopy.id)
        await otherCopy.refresh()
        otherCopy.changes.setSelection([ChangePath("docs/page1.md")])
        await otherCopy.changes.compare.waitForContent()
        #expect(otherCopy.changes.compare.display != nil)
        #expect(otherCopy.changes.acceptsDraftEdits)
        #expect(copy.operation != nil)
        copy.changes.setSelection([stoppedPath])
        #expect(copy.changes.selection == [stoppedPath])

        copy.setMode(.history)
        app.select(copy.id)
        let reload = try #require(copy.history.refresh())
        #expect(copy.operation?.action == .commit)
        #expect(copy.history.isLoading)
        #expect(copy.history.revisions.map(\.number) == [1])
        #expect(copy.history.detail.entry?.revision == cachedHistory.revision)

        copy.stopWrite()
        await commit.value
        await reload.value
        if committed {
            #expect(copy.lastCommitResult == .committed(.init(revision: 2, count: 1, verified: true)))
            await copy.history.waitForPage()
            #expect(copy.history.revisions.map(\.number) == [2, 1])
            #expect(copy.changes.commitMessage.isEmpty)
            #expect(try await changedPaths(fixture, revision: 2) == [stoppedPath.value])
        } else {
            #expect(copy.lastCommitResult == .notCommitted(verified: true))
            #expect(copy.changes.commitMessage == "测试停止事务")
            #expect((try await fixture.svn(["info", "--show-item", "revision", "-r", "HEAD", "--", fixture.repository.absoluteString]))
                .standardOutputString.trimmingCharacters(in: .whitespacesAndNewlines) == "1")
        }
        #expect(copy.operation == nil)
    }

    @Test func updatesAndRetriesTheFailedSelectionAndHoldsForConflicts() async throws {
        for canMerge in [true, false] {
            let fixture = try await Sandbox().fixture(.incoming)
            let local = "docs/page0.md"
            if canMerge {
                let file = fixture.workingCopy.appendingPathComponent(local)
                try Data("# page 0 (local)\n\nline\n".utf8).write(to: file)
            }
            let app = try await writeFixtureApp([fixture])
            let copy = try #require(app.selected)
            await copy.changes.onlyCommitPaths([ChangePath(local)])?.value
            copy.changes.setCommitMessage("重试过期的文件")
            await copy.commit()?.value
            let stale = try #require(copy.issues.first)
            #expect(stale.reason == .outOfDate)
            #expect(copy.canRecover(stale))
            let retry = try #require(copy.retry(stale))
            await retry.value
            #expect(!copy.issues.contains { $0.id == stale.id })
            if canMerge {
                #expect(copy.lastCommitResult == .committed(.init(revision: 3, count: 1, verified: false)))
                #expect(try await changedPaths(fixture, revision: 3) == [local])
                #expect(copy.changes.commitMessage.isEmpty)
            } else {
                let conflict = try #require(copy.issues.first { $0.reason == .conflicted(1) })
                #expect(conflict.path == ChangePath(local))
                let report = try #require(copy.latestUpdate)
                copy.showUpdateResult(report)
                copy.updateResults.select(ChangePath(local))
                #expect(copy.updateResults.selectedConflict == ChangePath(local))
                await copy.retry(conflict)?.value
                await copy.conflict.waitForDescription()
                #expect(copy.conflict.description?.path == ChangePath(local))
                #expect(copy.updateResults.report == nil)
                #expect(copy.changes.commitMessage == "重试过期的文件")
            }
        }
    }

    enum DraftEdit: CaseIterable { case selection, message, lineEndings }

    @Test(arguments: DraftEdit.allCases)
    func editingTheDraftInvalidatesThePreviousRetry(edit: DraftEdit) async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let first = ChangePath("docs/page0.md")
        let second = ChangePath("docs/page1.md")
        try Data("# page 0 (local)\n\nline\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(first.value))
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.changes.onlyCommitPaths([first, second])?.value
        copy.changes.setCommitMessage("Original draft")
        await copy.commit()?.value
        let issue = try #require(copy.issues.first { $0.reason == .outOfDate })
        try #require(copy.canRecover(issue))
        switch edit {
        case .selection: await copy.changes.setIncluded(false, for: [second])?.value
        case .message: copy.changes.setCommitMessage("Revised draft")
        case .lineEndings: copy.changes.setKeepsRepositoryLineEndings(false)
        }
        #expect(!copy.canRecover(issue))
        #expect(copy.retry(issue) == nil)
        #expect(copy.resumeIssue(issue) == nil)
        #expect(copy.canCommit)
        #expect(!copy.issues.contains { $0.id == issue.id })
        let head = try await fixture.svn(["info", "--show-item", "revision", "--", fixture.repository.absoluteString])
        #expect(head.standardOutputString.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
    }

    @Test func updateAndRetryStopsWhenASelectedPathChangesOperation() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        try Data("# page 0 (local)\n\nline\n".utf8).write(to: fixture.workingCopy.appendingPathComponent("docs/page0.md"))
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        copy.changes.setCommitMessage("Two local edits")
        await copy.commit()?.value
        let issue = try #require(copy.issues.first { $0.reason == .outOfDate })
        _ = try await fixture.svn(["delete", "--force", "--", "docs/page1.md"])
        let retry = try #require(copy.retry(issue))
        await retry.value
        #expect(copy.issues.first?.reason == .changedOnDisk)
        #expect(copy.changes.commitMessage == "Two local edits")
        #expect(app.activity.records.count { $0.action == .commit } == 1)
    }

    @Test func opensLatestHistoryWhenCommitVerificationIsUnavailable() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let sandbox = fixture.sandbox
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([
            .init(id: UUID(), path: fixture.workingCopy.path, name: "history fixture", order: 0)
        ])
        let client = try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory,
                                   log: DefaultSvnLog(directory: sandbox.paths.logs), runner: VerificationLogFailure())
        let app = AppModel(paths: sandbox.paths, client: client, localCommitAuthor: "fixture")
        await app.start()
        let copy = try #require(app.selected)
        let path = ChangePath("at@sign.txt")
        await copy.showFileHistory(path)?.value
        await copy.history.detail.waitForDetail()
        #expect(copy.history.scope?.path == path)
        copy.setMode(.changes)

        let gate = try CommitHookGate(fixture, phase: .afterCommit)
        let ready = gate.observe()
        defer { ready.task.cancel() }
        await copy.changes.onlyCommitPaths([path])?.value
        let message = "待核对的提交说明"
        copy.changes.setCommitMessage(message)
        let commit = try #require(copy.commit())
        defer { copy.stopWrite() }
        _ = try await firstEvent(in: ready.events)
        copy.stopWrite()
        await commit.value
        #expect(copy.lastCommitResult == .uncertain)
        #expect(copy.changes.commitMessage == message)
        #expect(copy.hasUnconfirmedDraft)

        await copy.showHistory()?.value
        #expect(copy.mode == .history)
        #expect(copy.history.scope == nil)
        #expect(copy.history.revisions.map(\.number) == [2, 1])
        #expect(copy.changes.commitMessage == message)
        #expect(copy.lastCommitResult == .uncertain)
    }

    private func changedPaths(_ fixture: Fixture, revision: Int) async throws -> Set<String> {
        let output = try await fixture.svn(["log", "--xml", "--verbose", "-r", String(revision),
                                            "--", fixture.repository.absoluteString]).standardOutput
        let history = try SVNXMLParser.parseLog(output)
        let entry = try #require(history.first)
        return Set(entry.changedPaths.map { String($0.path.dropFirst()) })
    }
}

private struct VerificationLogFailure: ProcessRunning {
    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        if invocation.arguments.first == "log", invocation.arguments.contains("--verbose"), invocation.arguments.contains("2:2") {
            return .init(terminationStatus: 1, terminationReason: .exit, standardOutput: Data(),
                         standardError: Data("svn: E170013: Verification fixture unavailable\n".utf8))
        }
        return try await ProcessRunner().run(invocation)
    }

    func run(_ invocation: ProcessInvocation, onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void) async throws
        -> ProcessResult {
        try await ProcessRunner().run(invocation, onOutput: onOutput)
    }
}

@MainActor
func writeFixtureApp(_ fixtures: [Fixture]) async throws -> AppModel {
    let sandbox = try #require(fixtures.first?.sandbox)
    try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save(fixtures.enumerated().map { index, fixture in
        .init(id: UUID(), path: fixture.workingCopy.path, name: fixture.root.lastPathComponent, order: index)
    })
    let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, localCommitAuthor: "fixture")
    await app.start()
    return app
}
