import Foundation
import os
import SvnKit

extension Fixture {
    public func withSvnserve<Value: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: (URL) async throws -> Value
    ) async throws -> Value {
        let svn = try SVNExecutableLocator().locate()
        let server = svn.deletingLastPathComponent().appendingPathComponent("svnserve")
        let script = Sandbox.repositoryRoot.appendingPathComponent("Scripts/fixtures/serve-fixture.py")
        let (ports, port) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let output = OSAllocatedUnfairLock(initialState: Data())
        let serving = Task {
            defer { port.finish() }
            let result = try await ProcessRunner().run(.init(
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["python3", script.path, root.path, server.path],
                currentDirectoryURL: root
            )) { chunk in
                guard chunk.stream == .standardOutput else { return }
                output.withLock { bytes in
                    bytes.append(chunk.data)
                    if let end = bytes.firstIndex(of: 0x0a),
                       let number = Int(String(decoding: bytes[..<end], as: UTF8.self)) {
                        port.yield(number)
                    }
                }
            }
            throw TestCommandFailure(command: "svnserve", result: result)
        }
        do {
            // Starting the server is not a timed check. Leave room for a fully loaded parallel round.
            let number = try await firstEvent(in: ports, timeout: .seconds(60))
            var address = URLComponents()
            address.scheme = "svn"
            address.host = "127.0.0.1"
            address.port = number
            address.path = "/repo"
            guard let url = address.url else { throw EventWaitError.streamEnded }
            let result = try await body(url)
            serving.cancel()
            _ = await serving.result
            return result
        } catch {
            serving.cancel()
            let serverResult = await serving.result
            if case EventWaitError.streamEnded = error, case let .failure(serverError) = serverResult,
               !(serverError is CancellationError) {
                throw serverError
            }
            throw error
        }
    }
}
