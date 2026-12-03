import CryptoKit
import Foundation

public enum SoftwareUpdateResult: Equatable, Sendable {
    case noRelease, upToDate
    case available(SoftwareUpdate)
    case incompatible(version: String, releasePage: URL, requirement: SoftwareUpdateRequirement)
}

public enum SoftwareUpdateRequirement: Equatable, Sendable {
    case architecture
    case macOS(String)
}

public enum SoftwareUpdateError: Error, Equatable, Sendable {
    case unavailable, rateLimited, invalidRelease, verificationFailed
    case installUnsupported, extractionFailed, installFailed
}

public struct SoftwareUpdate: Equatable, Sendable {
    public let version: String
    public let releasePage: URL
    public let archiveName: String
    fileprivate let expectedSHA256: String
}

public struct StagedSoftwareUpdate: Equatable, Sendable {
    public let update: SoftwareUpdate
    public let appURL: URL
    public let stagingDirectory: URL

    public init(update: SoftwareUpdate, appURL: URL, stagingDirectory: URL) {
        self.update = update
        self.appURL = appURL
        self.stagingDirectory = stagingDirectory
    }
}

public struct SoftwareUpdateService: Sendable {
    public let currentVersion: String
    private let architecture: String
    private let macOSVersion: OperatingSystemVersion
    private let session: URLSession
    private let currentAppURL: URL?
    private let expectedBundleIdentifier: String
    private let verifiesSignature: Bool

    private static let releaseSite = URL(string: "https://github.com/nXiaoK/SvnDock/releases/")!
    private static let latestRelease = releaseSite.appendingPathComponent("latest")
    private static let taggedReleases = releaseSite.appendingPathComponent("tag")

    public init() {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let bundle = Bundle.main
        self.init(currentVersion: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                  architecture: architecture, macOSVersion: ProcessInfo.processInfo.operatingSystemVersion,
                  session: Self.githubSession, currentAppURL: bundle.bundleURL,
                  expectedBundleIdentifier: bundle.bundleIdentifier ?? "com.svndock.app",
                  verifiesSignature: true)
    }

    init(currentVersion: String, architecture: String, macOSVersion: OperatingSystemVersion, session: URLSession? = nil,
         currentAppURL: URL? = nil, expectedBundleIdentifier: String = "com.svndock.app", verifiesSignature: Bool = true) {
        self.currentVersion = currentVersion
        self.architecture = architecture
        self.macOSVersion = macOSVersion
        self.session = session ?? Self.githubSession
        self.currentAppURL = currentAppURL
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.verifiesSignature = verifiesSignature
    }

    public var canInstallInPlace: Bool {
        guard let appURL = currentAppURL, appURL.pathExtension == "app" else { return false }
        let path = appURL.standardizedFileURL.path
        guard !path.contains("/AppTranslocation/") else { return false }
        let parent = appURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parent)
    }

    public func check() async throws -> SoftwareUpdateResult {
        var request = URLRequest(url: Self.latestRelease)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, let page = http.url else { throw SoftwareUpdateError.unavailable }
        let tag = page.lastPathComponent
        let isTaggedRelease = page == Self.taggedReleases.appendingPathComponent(tag)
        guard isTaggedRelease || page == Self.latestRelease else { throw SoftwareUpdateError.invalidRelease }
        if http.statusCode == 404 { return .noRelease }
        try Self.requireSuccess(http)
        guard isTaggedRelease, let current = Version(currentVersion) else {
            throw SoftwareUpdateError.invalidRelease
        }
        guard let version = Version(String(tag.dropFirst())), "v\(version.label)" == tag else { return .noRelease }
        guard version > current else { return .upToDate }

        let manifestData = try await asset(tag: tag, name: "package.json")
        guard let manifest = try? JSONDecoder().decode(PackageManifest.self, from: manifestData),
              manifest.version == version.label, let minimum = Version(manifest.minimumMacOS),
              manifest.matchesArchiveName else { throw SoftwareUpdateError.invalidRelease }
        guard manifest.architecture == architecture else {
            return .incompatible(version: version.label, releasePage: page, requirement: .architecture)
        }
        guard minimum <= Version(macOSVersion) else {
            return .incompatible(version: version.label, releasePage: page, requirement: .macOS(manifest.minimumMacOS))
        }
        let sumsData = try await asset(tag: tag, name: "SHA256SUMS")
        guard let sums = String(data: sumsData, encoding: .utf8),
              let sha256 = Self.sha256(for: manifest.archive, in: sums) else { throw SoftwareUpdateError.invalidRelease }
        return .available(SoftwareUpdate(version: version.label, releasePage: page, archiveName: manifest.archive,
                                         expectedSHA256: sha256))
    }

    public func download(_ update: SoftwareUpdate) async throws -> Data {
        let url = Self.assetURL(tag: "v\(update.version)", name: update.archiveName)
        let (temporary, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.requireAssetResponse(response)
        let sha256 = try Self.streamingSHA256(of: temporary)
        guard sha256 == update.expectedSHA256 else { throw SoftwareUpdateError.verificationFailed }
        return try Data(contentsOf: temporary, options: .mappedIfSafe)
    }

    /// Downloads, verifies, extracts, and validates the updated app bundle into a same-volume staging folder.
    public func stageInstall(_ update: SoftwareUpdate) async throws -> StagedSoftwareUpdate {
        guard canInstallInPlace, let targetApp = currentAppURL else { throw SoftwareUpdateError.installUnsupported }
        let url = Self.assetURL(tag: "v\(update.version)", name: update.archiveName)
        let (temporary, response) = try await session.download(from: url)
        let stagedTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("SvnDock-Download-\(UUID().uuidString).zip")
        do {
            try Self.requireAssetResponse(response)
            try FileManager.default.moveItem(at: temporary, to: stagedTemp)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            try? FileManager.default.removeItem(at: stagedTemp)
            throw error
        }
        do {
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: stagedTemp)
            throw error
        }
        return try await Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: stagedTemp) }
            let fileManager = FileManager.default
            let sha256 = try Self.streamingSHA256(of: stagedTemp)
            guard sha256 == update.expectedSHA256 else { throw SoftwareUpdateError.verificationFailed }
            let staging = (try? fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: targetApp, create: true))
                ?? fileManager.temporaryDirectory
                    .appendingPathComponent("SvnDock-Update-\(UUID().uuidString)", isDirectory: true)
            let extractDir = staging.appendingPathComponent("extracted", isDirectory: true)
            do {
                try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)
                guard Self.runTool("/usr/bin/ditto", arguments: ["-x", "-k", stagedTemp.path, extractDir.path]) else {
                    throw SoftwareUpdateError.extractionFailed
                }
                guard let appURL = Self.findAppBundle(in: extractDir) else {
                    throw SoftwareUpdateError.extractionFailed
                }
                let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
                guard let plistData = try? Data(contentsOf: plistURL),
                      let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                      let identifier = plist["CFBundleIdentifier"] as? String,
                      let version = plist["CFBundleShortVersionString"] as? String,
                      identifier == expectedBundleIdentifier, version == update.version else {
                    throw SoftwareUpdateError.verificationFailed
                }
                if verifiesSignature {
                    guard Self.runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path]) else {
                        throw SoftwareUpdateError.verificationFailed
                    }
                }
                return StagedSoftwareUpdate(update: update, appURL: appURL, stagingDirectory: staging)
            } catch {
                try? fileManager.removeItem(at: staging)
                throw error
            }
        }.value
    }

    private static func streamingSHA256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Spawns a detached helper that waits for the current process to exit, atomically replaces the app bundle, and relaunches it.
    public func launchRestartAndInstall(_ staged: StagedSoftwareUpdate,
                                        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
                                        relaunch: Bool = true) throws {
        guard canInstallInPlace, let targetApp = currentAppURL else { throw SoftwareUpdateError.installUnsupported }
        guard FileManager.default.fileExists(atPath: staged.appURL.path) else { throw SoftwareUpdateError.installFailed }
        let backupApp = targetApp.deletingLastPathComponent()
            .appendingPathComponent(".SvnDock-backup-\(UUID().uuidString).app")
        let script = """
        pid="$1"; target="$2"; staged="$3"; backup="$4"; stage_dir="$5"; relaunch="$6"
        i=0
        while kill -0 "$pid" 2>/dev/null; do
          i=$((i + 1))
          [ "$i" -ge 300 ] && exit 1
          sleep 0.1
        done
        mv "$target" "$backup" || exit 1
        if ! mv "$staged" "$target"; then
          mv "$backup" "$target" 2>/dev/null
          exit 1
        fi
        rm -rf "$backup" "$stage_dir" 2>/dev/null
        if [ "$relaunch" = "1" ]; then
          /usr/bin/open -n "$target"
        fi
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", script, "_",
            String(currentPID), targetApp.path, staged.appURL.path, backupApp.path,
            staged.stagingDirectory.path, relaunch ? "1" : "0"
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw SoftwareUpdateError.installFailed
        }
    }

    public func cleanupStaged(_ staged: StagedSoftwareUpdate) {
        try? FileManager.default.removeItem(at: staged.stagingDirectory)
    }

    private static func findAppBundle(in directory: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        if let direct = items.first(where: { $0.lastPathComponent == "SvnDock.app" }) { return direct }
        return items.first(where: { $0.pathExtension == "app" })
    }

    private static func runTool(_ path: String, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func asset(tag: String, name: String) async throws -> Data {
        let (data, response) = try await session.data(from: Self.assetURL(tag: tag, name: name))
        try Self.requireAssetResponse(response)
        return data
    }

    private static func assetURL(tag: String, name: String) -> URL {
        releaseSite.appendingPathComponent("download").appendingPathComponent(tag).appendingPathComponent(name)
    }

    private static func requireSuccess(_ response: HTTPURLResponse) throws {
        if response.statusCode == 429 || (response.statusCode == 403 && response.value(forHTTPHeaderField: "Retry-After") != nil) {
            throw SoftwareUpdateError.rateLimited
        }
        guard response.statusCode == 200 else { throw SoftwareUpdateError.unavailable }
    }

    private static func requireAssetResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, UpdateRedirects.isReleaseHost(http.url) else {
            throw SoftwareUpdateError.unavailable
        }
        if http.statusCode == 404 { throw SoftwareUpdateError.invalidRelease }
        try requireSuccess(http)
    }

    private static func sha256(for name: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count == 2, columns[1] == name, columns[0].utf8.count == 64,
                  columns[0].utf8.allSatisfy(isLowercaseHex) else { continue }
            return String(columns[0])
        }
        return nil
    }

    private static let githubSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "SvnDock"]
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration, delegate: UpdateRedirects(), delegateQueue: nil)
    }()
}

private final class UpdateRedirects: NSObject, URLSessionTaskDelegate {
    static func isReleaseHost(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host else { return false }
        return ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.isReleaseHost(response.url) && Self.isReleaseHost(request.url) ? request : nil)
    }
}

private struct Version: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = parts.count == 3 ? Int(parts[2]) : 0 else {
            return nil
        }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init(_ value: OperatingSystemVersion) {
        major = value.majorVersion
        minor = value.minorVersion
        patch = value.patchVersion
    }

    var label: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

private struct PackageManifest: Decodable {
    let version: String
    let sourceRevision: String
    let archive: String
    let architecture: String
    let minimumMacOS: String

    var matchesArchiveName: Bool {
        guard ["arm64", "x86_64"].contains(architecture), [40, 64].contains(sourceRevision.utf8.count),
              sourceRevision.utf8.allSatisfy(isLowercaseHex) else { return false }
        let prefix = "SvnDock-\(version)-"
        let suffix = "-\(architecture).zip"
        guard archive.hasPrefix(prefix), archive.hasSuffix(suffix) else { return false }
        let revision = archive.dropFirst(prefix.count).dropLast(suffix.count)
        return revision.count >= 7 && sourceRevision.hasPrefix(revision)
    }
}

private func isLowercaseHex(_ byte: UInt8) -> Bool {
    (48...57).contains(byte) || (97...102).contains(byte)
}
