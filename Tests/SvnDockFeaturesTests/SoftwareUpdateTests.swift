import CryptoKit
import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

struct SoftwareUpdateTests {
    @Test func comparesVersionsNumericallyAndDownloadsTheVerifiedArchive() async throws {
        let session = SoftwareReleaseFixture.available.session()
        defer { session.invalidateAndCancel() }
        let result = try await service(session, current: "1.0.9").check()
        guard case .available(let update) = result else {
            Issue.record("Expected a compatible update for version 1.0.9.")
            return
        }
        #expect(update.version == SoftwareReleaseFixture.version)
        #expect(update.archiveName == SoftwareReleaseFixture.archiveName)
        #expect(update.releasePage.path == "/nXiaoK/SvnDock/releases/tag/v1.0.10")
        #expect(try await service(session).download(update) == SoftwareReleaseFixture.archive)
        #expect(try await service(session, current: "1.0.10").check() == .upToDate)
        #expect(try await service(session, current: "1.1.0").check() == .upToDate)
    }

    @Test func offersNoDownloadForAnIncompatibleArchitectureOrSystem() async throws {
        let session = SoftwareReleaseFixture.available.session()
        defer { session.invalidateAndCancel() }
        let architecture = try await service(session, architecture: "x86_64").check()
        let system = try await service(session, macOS: 13).check()
        guard case .incompatible(_, _, .architecture) = architecture, case .incompatible(_, _, .macOS("14.0")) = system else {
            Issue.record("Expected an incompatible result for each unsupported platform.")
            return
        }
    }

    @Test(arguments: [SoftwareReleaseFixture.noRelease, .prerelease])
    func ignoresUnpublishedAndPrereleaseVersions(_ fixture: SoftwareReleaseFixture) async throws {
        let session = fixture.session()
        defer { session.invalidateAndCancel() }
        #expect(try await service(session).check() == .noRelease)
    }

    @Test func reportsGitHubRateLimiting() async throws {
        let rateLimited = SoftwareReleaseFixture.rateLimited.session()
        defer { rateLimited.invalidateAndCancel() }
        await #expect(throws: SoftwareUpdateError.rateLimited) { try await service(rateLimited).check() }
    }

    @Test(arguments: [SoftwareReleaseFixture.foreignReleasePage, .invalidManifest, .missingChecksum])
    func rejectsInvalidReleaseInformation(_ fixture: SoftwareReleaseFixture) async throws {
        let session = fixture.session()
        defer { session.invalidateAndCancel() }
        await #expect(throws: SoftwareUpdateError.invalidRelease) { try await service(session).check() }
    }

    @Test func rejectsAnArchiveWithTheRightSizeAndWrongDigest() async throws {
        let session = SoftwareReleaseFixture.invalidArchive.session()
        defer { session.invalidateAndCancel() }
        let updater = service(session)
        guard case .available(let update) = try await updater.check() else {
            Issue.record("Expected a valid manifest before the download.")
            return
        }
        await #expect(throws: SoftwareUpdateError.verificationFailed) { try await updater.download(update) }
    }

    @Test func stagesAndAppliesInPlaceUpdateToWritableBundle() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SvnDock-UpdateTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let installedApp = root.appendingPathComponent("SvnDock.app", isDirectory: true)
        try makeDummyApp(at: installedApp, version: "1.0.9")

        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let newApp = sourceDir.appendingPathComponent("SvnDock.app", isDirectory: true)
        try makeDummyApp(at: newApp, version: "1.0.10")
        let zipURL = root.appendingPathComponent("SvnDock-1.0.10-abcdef0-arm64.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", newApp.path, zipURL.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        let zipData = try Data(contentsOf: zipURL)

        let session = CustomArchiveProtocol.session(archive: zipData)
        defer { session.invalidateAndCancel() }
        let updater = SoftwareUpdateService(currentVersion: "1.0.9", architecture: "arm64",
                                            macOSVersion: .init(majorVersion: 14, minorVersion: 0, patchVersion: 0),
                                            session: session, currentAppURL: installedApp,
                                            expectedBundleIdentifier: "com.svndock.app", verifiesSignature: false)
        #expect(updater.canInstallInPlace)
        guard case .available(let update) = try await updater.check() else {
            Issue.record("Expected an update to be available.")
            return
        }
        let staged = try await updater.stageInstall(update)
        defer { updater.cleanupStaged(staged) }
        #expect(FileManager.default.fileExists(atPath: staged.appURL.path))

        // Pass a finished child process PID so the helper replaces immediately without killing the test host.
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try sleeper.run()
        sleeper.waitUntilExit()
        try updater.launchRestartAndInstall(staged, currentPID: sleeper.processIdentifier, relaunch: false)

        // Wait briefly for the detached replacement script to finish swapping the bundle in /tmp.
        let plistURL = installedApp.appendingPathComponent("Contents/Info.plist")
        var updatedVersion: String?
        for _ in 0..<40 {
            if let data = try? Data(contentsOf: plistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let version = plist["CFBundleShortVersionString"] as? String, version == "1.0.10" {
                updatedVersion = version
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(updatedVersion == "1.0.10")
    }

    @MainActor
    @Test func automaticCheckHonorsEnabledPreference() async throws {
        let session = SoftwareReleaseFixture.available.session()
        defer { session.invalidateAndCancel() }
        let model = SoftwareUpdateModel(service: service(session, current: "1.0.9"))
        await model.checkAutomaticallyIfNeeded(enabled: false)
        #expect(model.phase == .idle)
        await model.checkAutomaticallyIfNeeded(enabled: true)
        #expect(model.availableUpdate?.version == SoftwareReleaseFixture.version)
    }

    @MainActor
    @Test func restartToApplyRecoversIfTerminationDoesNotOccur() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SvnDock-RestartRecover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let installedApp = root.appendingPathComponent("SvnDock.app", isDirectory: true)
        try makeDummyApp(at: installedApp, version: "1.0.9")
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let newApp = sourceDir.appendingPathComponent("SvnDock.app", isDirectory: true)
        try makeDummyApp(at: newApp, version: "1.0.10")
        let zipURL = root.appendingPathComponent("SvnDock-1.0.10-abcdef0-arm64.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", newApp.path, zipURL.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        let zipData = try Data(contentsOf: zipURL)

        let session = CustomArchiveProtocol.session(archive: zipData)
        defer { session.invalidateAndCancel() }
        let updater = SoftwareUpdateService(currentVersion: "1.0.9", architecture: "arm64",
                                            macOSVersion: .init(majorVersion: 14, minorVersion: 0, patchVersion: 0),
                                            session: session, currentAppURL: installedApp,
                                            expectedBundleIdentifier: "com.svndock.app", verifiesSignature: false)
        let model = SoftwareUpdateModel(service: updater)
        await model.check()
        let update = try #require(model.availableUpdate)
        await model.install(update)
        guard case .readyToRestart(let staged) = model.installPhase else {
            Issue.record("Expected readyToRestart phase.")
            return
        }
        defer { updater.cleanupStaged(staged) }

        var terminated = false
        model.restartToApply(terminationTimeout: .milliseconds(100)) { terminated = true }
        #expect(terminated)
        #expect(model.installPhase == .restarting)
        for _ in 0..<40 where model.installPhase == .restarting {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.installPhase == .readyToRestart(staged))
    }

    private func makeDummyApp(at appURL: URL, version: String) throws {
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.svndock.app",
            "CFBundleShortVersionString": version,
            "CFBundleName": "SvnDock"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private func service(_ session: URLSession, current: String = "1.0.0", architecture: String = "arm64",
                         macOS: Int = 14) -> SoftwareUpdateService {
        SoftwareUpdateService(currentVersion: current, architecture: architecture,
                              macOSVersion: .init(majorVersion: macOS, minorVersion: 0, patchVersion: 0), session: session)
    }
}

private final class CustomArchiveProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var archiveData = Data()

    static func session(archive: Data) -> URLSession {
        archiveData = archive
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CustomArchiveProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let archiveName = "SvnDock-1.0.10-abcdef0-arm64.zip"
        let (replyURL, data): (URL, Data)
        switch url.lastPathComponent {
        case "latest":
            replyURL = url.deletingLastPathComponent().appendingPathComponent("tag/v1.0.10")
            data = Data()
        case "package.json":
            replyURL = url
            data = (try? JSONSerialization.data(withJSONObject: [
                "version": "1.0.10", "architecture": "arm64", "archive": archiveName,
                "sourceRevision": "abcdef0123456789abcdef0123456789abcdef01", "minimumMacOS": "14.0"
            ])) ?? Data()
        case "SHA256SUMS":
            replyURL = url
            let digest = SHA256.hash(data: Self.archiveData).map { String(format: "%02x", $0) }.joined()
            data = Data("\(digest)  \(archiveName)\n".utf8)
        case archiveName:
            replyURL = url
            data = Self.archiveData
        default:
            replyURL = url
            data = Data()
        }
        let response = HTTPURLResponse(url: replyURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
