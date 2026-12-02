import Foundation
import Observation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct CopyManagementTests {
    @Test func registersTheRootOfAChildAndReportsAnInvalidFolderInPlace() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let sandbox = fixture.sandbox
        let invalid = sandbox.root.appendingPathComponent("plain-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: false)
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        #expect(app.workingCopies.isEmpty)
        let child = fixture.workingCopy.appendingPathComponent("legacy", isDirectory: true)
        let task = try #require(app.addExistingCopies([invalid, child, fixture.workingCopy]))
        await task.value
        #expect(app.workingCopies.count == 1)
        let registered = try #require(app.selected)
        #expect(registered.localURL == fixture.workingCopy.standardizedFileURL)
        #expect(registered.info?.revision == 1)
        #expect(app.workspaceIssues.first?.reason == .registrationNotWorkingCopy)
        #expect(app.workspaceIssues.first?.detail == "plain-folder")

        #expect(app.renameCopy(registered.id, to: "   ") == nil)
        await app.renameCopy(registered.id, to: "  Fixture renamed  ")?.value
        #expect(app.selected === registered)
        #expect(registered.name == "Fixture renamed")
        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await reopened.start()
        #expect(reopened.selected?.id == registered.id)
        #expect(reopened.selected?.name == "Fixture renamed")
    }

    @Test func checksOutAndRegistersThenStopsManagingWithoutRemovingTheWorkingCopy() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let sandbox = fixture.sandbox
        let destination = sandbox.root.appendingPathComponent("fixture-checkout", isDirectory: true)
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let request = try #require(CopyCheckoutRequest(repositoryAddress: fixture.repository.absoluteString,
                                                      destinationPath: destination.path, revision: 1, depth: .infinity))
        let checkedOut = try #require(app.checkout(request))
        #expect(app.activity.isPanelPresented)
        #expect(!app.canCheckout)
        await checkedOut.value
        let copy = try #require(app.selected)
        #expect(copy.localURL == destination)
        #expect(copy.info?.revision == 1)
        let record = try #require(app.activity.records.first { $0.action == .checkout })
        #expect(record.result == .succeeded)
        #expect(record.commands.contains { $0.command == "checkout" })
        #expect(record.copyID == copy.id)
        let state = sandbox.paths.stateFile(for: copy.id)
        #expect(FileManager.default.fileExists(atPath: state.path))
        let localFile = destination.appendingPathComponent("docs/page0.md")
        let contents = try Data(contentsOf: localFile)
        copy.changes.setCommitMessage("Fixture draft still debouncing")
        app.presentManagementSheet(.stopManaging(copy.id))
        #expect(app.managementSheet == .stopManaging(copy.id))
        #expect(app.selected === copy)
        await app.stopManaging(copy.id)?.value
        #expect(app.workingCopies.isEmpty)
        #expect(app.selectedID == nil)
        #expect(!FileManager.default.fileExists(atPath: state.path))
        #expect(try Data(contentsOf: localFile) == contents)
        #expect(try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).load().isEmpty)
        #expect(copy.commit() == nil)
        #expect(copy.update() == nil)
    }

    @Test func checksOutUnderTheSavedDefaultDirectoryAndPreservesAnExistingCopy() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let sandbox = fixture.sandbox
        let directory = sandbox.root.appendingPathComponent("Projects to check out", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        #expect(app.workspacePreferences.defaultCheckoutDirectory == nil)
        var preferences = app.workspacePreferences
        preferences.defaultCheckoutDirectory = directory
        app.setWorkspacePreferences(preferences)
        await app.flushDrafts()

        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await reopened.start()
        #expect(reopened.workspacePreferences.defaultCheckoutDirectory == directory)
        let address = fixture.repository.appendingPathComponent("docs", isDirectory: true).absoluteString
        let destination = directory.appendingPathComponent("docs", isDirectory: true)
        let request = try #require(CopyCheckoutRequest(repositoryAddress: address, destinationPath: nil,
                                                      defaultDirectory: reopened.workspacePreferences.defaultCheckoutDirectory))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let checkout = try #require(reopened.checkout(request))
        await checkout.value
        #expect(reopened.selected?.localURL == destination)
        let page = destination.appendingPathComponent("page0.md")
        let data = try Data(contentsOf: page)
        #expect(String(decoding: data, as: UTF8.self).contains("line changed upstream"))

        let duplicate = try #require(reopened.checkout(request))
        await duplicate.value
        #expect(reopened.workspaceIssues.first?.reason == .checkoutLocation(.notEmpty))
        #expect(reopened.workingCopies.count == 1)
        #expect(try Data(contentsOf: page) == data)
    }

    @Test func suggestsOnlyASingleDecodedFolderName() throws {
        let sandbox = try Sandbox()
        let parent = sandbox.root
        let prefix = "https://svn.example.test/svn"
        #expect(CopyCheckoutRequest.suggestedDestination(for: prefix + "/demo/", in: parent)?.path == parent.path + "/demo")
        let encodedAddress = prefix + "/%E6%B5%8B%E8%AF%95%20demo%20/"
        let request = try #require(CopyCheckoutRequest(repositoryAddress: encodedAddress, destinationPath: nil,
                                                      defaultDirectory: parent))
        #expect(request.request.destination.path == parent.path + "/测试 demo ")
        #expect(CopyCheckoutRequest.suggestedDestination(for: encodedAddress, in: parent) == request.request.destination)

        for address in ["https://svn.example.test/", prefix + "/%2e%2e", prefix + "/other%2Fdemo",
                        prefix + "/demo%00", "invalid-address"] {
            #expect(CopyCheckoutRequest.suggestedDestination(for: address, in: parent) == nil)
        }
    }

    @Test func stoppingCheckoutFromActivityCancelsTheTransferAndRemovesTheStagingDirectory() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let sandbox = fixture.sandbox
        let destination = sandbox.root.appendingPathComponent("cancelled-checkout", isDirectory: true)
        let (started, announce) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let runner = CheckoutGate(announce: announce)
        let client = try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory,
                                   log: TestSvnLog(), runner: runner)
        let app = AppModel(paths: sandbox.paths, client: client)
        await app.start()
        let request = try #require(CopyCheckoutRequest(repositoryAddress: fixture.repository.absoluteString,
                                                      destinationPath: destination.path, depth: .empty))
        let checkout = try #require(app.checkout(request))
        _ = try await firstEvent(in: started)
        let progress = try #require(app.activity.running.first { $0.action == .checkout })
        #expect(progress.write?.canStop == true)
        app.activity.stop(progress.id)
        await checkout.value
        #expect(app.activity.records.first { $0.action == .checkout }?.result == .cancelled)
        #expect(app.workingCopies.isEmpty)
        #expect(app.workspaceIssues.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try !FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
            .contains { $0.hasPrefix(".svndock-checkout-") })
    }
}

private struct CheckoutGate: ProcessRunning {
    let announce: AsyncStream<Bool>.Continuation

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        try await run(invocation, onOutput: { _ in })
    }

    func run(_ invocation: ProcessInvocation,
             onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void) async throws -> ProcessResult {
        guard invocation.arguments.first == "checkout" else {
            return try await ProcessRunner().run(invocation, onOutput: onOutput)
        }
        let (waiting, release) = AsyncStream<Bool>.makeStream()
        defer { release.finish() }
        announce.yield(true)
        var iterator = waiting.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
        throw EventWaitError.streamEnded
    }
}
