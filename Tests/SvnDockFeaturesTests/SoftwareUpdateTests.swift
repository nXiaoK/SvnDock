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

    private func service(_ session: URLSession, current: String = "1.0.0", architecture: String = "arm64",
                         macOS: Int = 14) -> SoftwareUpdateService {
        SoftwareUpdateService(currentVersion: current, architecture: architecture,
                              macOSVersion: .init(majorVersion: macOS, minorVersion: 0, patchVersion: 0), session: session)
    }
}
