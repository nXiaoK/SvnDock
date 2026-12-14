import Foundation
import Testing
import TestSupport
@testable import SvnKit

struct PropertyConflictRecoveryTests {
    @Test(arguments: [false, true])
    func failedMarkRollsBackOnlyOurPropertyValue(externalEdit: Bool) async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let path = try RelativePath("config/app.properties")
        let runner = FailedPropertyMark(fixture: fixture, externalEdit: externalEdit)
        let client = try makeClient(fixture.sandbox, log: DefaultSvnLog(directory: fixture.sandbox.paths.logs), runner: runner)
        let engine = WorkingCopyEngine(root: fixture.workingCopy, id: UUID(), client: client)
        guard case .properties(let snapshot) = try await engine.conflictForResolution(at: path) else {
            Issue.record("Expected a property conflict")
            return
        }
        let resolution = ConflictResolution(path: path, choice: .propertyConflict(snapshot, edits: [
            .init(name: "owner", value: "reviewed")
        ]))
        await withSvnError(.workingCopyLocked) { try await engine.resolve(resolution) }
        let owner = try await fixture.svn(["propget", "--strict", "owner", "--", path.value]).standardOutputString
        if externalEdit {
            #expect(owner == "external")
            await withSvnError(.changedOnDisk) { try await engine.resolve(resolution) }
        } else {
            #expect(owner == "team-c")
            try await engine.resolve(resolution)
            #expect(try await fixture.svn(["propget", "--strict", "owner", "--", path.value]).standardOutputString == "reviewed")
        }
    }
}

private actor FailedPropertyMark: ProcessRunning {
    let fixture: Fixture
    let externalEdit: Bool
    private var failed = false

    init(fixture: Fixture, externalEdit: Bool) {
        self.fixture = fixture
        self.externalEdit = externalEdit
    }

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        if invocation.arguments.first == "resolve", !failed {
            failed = true
            if externalEdit {
                _ = try await fixture.svn(["propset", "owner", "external", "--", "config/app.properties"])
            }
            return .init(terminationStatus: 1, terminationReason: .exit, standardOutput: Data(),
                         standardError: Data("svn: E155004: fixture could not mark the conflict\n".utf8))
        }
        return try await ProcessRunner().run(invocation)
    }
}
