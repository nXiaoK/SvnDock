import Darwin
import Foundation
import SvnKit

public struct CommitHookGate: Sendable {
    public enum Phase: String { case beforeCommit = "pre-commit", afterCommit = "post-commit" }

    private let sandbox: Sandbox
    private let hooks: URL
    private let ready: URL
    private let resume: URL

    public init(_ fixture: Fixture, phase: Phase) throws {
        sandbox = fixture.sandbox
        hooks = fixture.repository.appendingPathComponent("hooks", isDirectory: true)
        ready = hooks.appendingPathComponent("svndock-ready")
        resume = hooks.appendingPathComponent("svndock-resume")
        guard mkfifo(ready.path, 0o600) == 0, mkfifo(resume.path, 0o600) == 0 else {
            throw POSIXError(.EIO)
        }
        let file = hooks.appendingPathComponent(phase.rawValue)
        let script = """
        #!/bin/sh
        hooks="$(dirname "$0")"
        printf ready > "$hooks/svndock-ready"
        exec /bin/cat "$hooks/svndock-resume" > /dev/null
        """
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    public func observe() -> (events: AsyncStream<Void>, task: Task<Void, Never>) {
        let (events, announce) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            defer { announce.finish() }
            _ = try? await ProcessRunner().run(.init(executableURL: URL(fileURLWithPath: "/bin/cat"),
                arguments: [ready.path], currentDirectoryURL: hooks)) { chunk in
                if chunk.stream == .standardOutput { announce.yield(()) }
            }
        }
        return (events, task)
    }

    public func allowCommit() async throws {
        _ = try await sandbox.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "printf resume > \"$1\"", "hook", resume.path],
                                  in: hooks)
    }
}
