import Darwin
import Foundation
import SvnDockContracts

@_silgen_name("flock")
func badgePublicationFlock(_ descriptor: Int32, _ operation: Int32) -> Int32

#if SVNDOCK_LOCAL_SIGNED_BUILD && SVNDOCK_PORTABLE_SIGNED_BUILD
#error("Choose either a current-account local build or a portable ad-hoc build, not both.")
#endif

enum SharedContainerError: LocalizedError {
    case invalidApplicationGroupConfiguration
    case invalidLocalSharedDirectoryConfiguration
    case invalidPortableAccountDirectory
    case missingApplicationGroup(String)
    case unsupportedSchema(file: String, version: Int)
    case invalidRootDocument
    case cannotCreateQueue(Error)
    case cannotEncodeRequest(Error)
    case commandTooLarge
    case cannotWriteRequest(Error)
    case invalidBadgeRequestDirectory
    case invalidBadgeDocument

    var errorDescription: String? {
        switch self {
        case .invalidApplicationGroupConfiguration:
            return "The Release build is missing a valid SvnDockAppGroupIdentifier."
        case .invalidLocalSharedDirectoryConfiguration:
            return "The local signed build is missing a valid absolute SvnDockLocalSharedDirectory path."
        case .invalidPortableAccountDirectory:
            return "Unable to resolve the signed-in account's private directory for the portable Finder extension."
        case .missingApplicationGroup(let identifier):
            return "The App Group container is unavailable: \(identifier)"
        case .unsupportedSchema(let file, let version):
            return "Unsupported schema version \(version) in \(file)"
        case .invalidRootDocument:
            return "The registered roots document contains no valid roots"
        case .cannotCreateQueue(let error):
            return "Cannot create the Finder command queue: \(error.localizedDescription)"
        case .cannotEncodeRequest(let error):
            return "Cannot encode the Finder command: \(error.localizedDescription)"
        case .commandTooLarge:
            return "The Finder selection exceeds the shared command transfer size. Open SvnDock to choose the operation's scope."
        case .cannotWriteRequest(let error):
            return "Cannot write the Finder command: \(error.localizedDescription)"
        case .invalidBadgeRequestDirectory:
            return "The Finder badge request directory must be private and owned by the current user."
        case .invalidBadgeDocument:
            return "The Finder badge document has invalid ownership or relative paths."
        }
    }
}

/// Owns all I/O performed by the Finder extension.
///
/// Files are versioned, bounded, and replace-only. The extension
/// never touches `.svn`, invokes a process, or communicates with a repository.
final class SharedContainer: SharedStateLoading {
    static let appGroupInfoKey = "SvnDockAppGroupIdentifier"
    static let localSharedDirectoryInfoKey = "SvnDockLocalSharedDirectory"
    static let defaultAppGroupIdentifier = "group.com.svndock.shared"
    static let relativeDirectory = "Library/Application Support/SvnDock"
    static let rootsFileName = "registered-roots.json"
    static let badgeFileName = "badge-snapshot.json"
    static let queueDirectoryName = "command-queue"
    static let badgeRequestDirectoryName = "finder-badge-requests"

    /// Avoid decoding an unexpectedly large/corrupt file in Finder's process.
    private static let maximumSharedFileSize = 8 * 1_024 * 1_024

    let appGroupIdentifier: String
    let containerURL: URL?

    private let configurationError: SharedContainerError?
    private let localSharedDirectoryURL: URL?
    private let fileManager: FileManager
    private let encoder: JSONEncoder

    init(bundle: Bundle = .main, fileManager: FileManager = .default) {
        let configuredIdentifier = (bundle.object(
            forInfoDictionaryKey: Self.appGroupInfoKey
        ) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIdentifier: String
        let resolvedConfigurationError: SharedContainerError?
        let resolvedLocalSharedDirectoryURL: URL?

        #if SVNDOCK_PORTABLE_SIGNED_BUILD
        resolvedIdentifier = configuredIdentifier ?? Self.defaultAppGroupIdentifier
        do {
            resolvedLocalSharedDirectoryURL = try Self.portableSignedDirectory()
            resolvedConfigurationError = nil
        } catch {
            resolvedLocalSharedDirectoryURL = nil
            resolvedConfigurationError = .invalidPortableAccountDirectory
        }
        #elseif SVNDOCK_LOCAL_SIGNED_BUILD
        let configuredLocalPath = (bundle.object(
            forInfoDictionaryKey: Self.localSharedDirectoryInfoKey
        ) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configuredLocalPath,
           configuredLocalPath.hasPrefix("/"),
           !configuredLocalPath.contains("$(") {
            resolvedIdentifier = configuredIdentifier ?? Self.defaultAppGroupIdentifier
            resolvedConfigurationError = nil
            resolvedLocalSharedDirectoryURL = URL(
                fileURLWithPath: configuredLocalPath,
                isDirectory: true
            ).standardizedFileURL
        } else {
            resolvedIdentifier = ""
            resolvedConfigurationError = .invalidLocalSharedDirectoryConfiguration
            resolvedLocalSharedDirectoryURL = nil
        }
        #else
        if let configuredIdentifier,
           configuredIdentifier.hasPrefix("group."),
           configuredIdentifier.count > "group.".count,
           !configuredIdentifier.contains("$(") {
            resolvedIdentifier = configuredIdentifier
            resolvedConfigurationError = nil
        } else {
            #if DEBUG
            // SwiftPM and preview builds do not process the Xcode Info.plist.
            resolvedIdentifier = Self.defaultAppGroupIdentifier
            resolvedConfigurationError = nil
            #else
            resolvedIdentifier = ""
            resolvedConfigurationError = .invalidApplicationGroupConfiguration
            #endif
        }
        resolvedLocalSharedDirectoryURL = nil
        #endif
        self.appGroupIdentifier = resolvedIdentifier
        self.configurationError = resolvedConfigurationError
        self.localSharedDirectoryURL = resolvedLocalSharedDirectoryURL
        self.fileManager = fileManager
        if resolvedConfigurationError == nil,
           resolvedLocalSharedDirectoryURL == nil {
            self.containerURL = fileManager.containerURL(
                forSecurityApplicationGroupIdentifier: resolvedIdentifier
            )
        } else {
            self.containerURL = nil
        }
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    var sharedDirectoryURL: URL? {
        localSharedDirectoryURL
            ?? containerURL?.appendingPathComponent(Self.relativeDirectory, isDirectory: true)
    }

    #if SVNDOCK_PORTABLE_SIGNED_BUILD
    /// Mirrors the Core resolver while retaining the Finder/Core dependency
    /// boundary. NSHomeDirectory may point into the extension's sandbox; the
    /// account database supplies the home matched by its narrow entitlement.
    static func portableSignedDirectory() throws -> URL {
        let realUserID = getuid()
        let effectiveUserID = geteuid()
        guard realUserID != 0, realUserID == effectiveUserID else {
            throw SharedContainerError.invalidPortableAccountDirectory
        }
        var account = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 64 * 1_024)
        let accountHome: String? = buffer.withUnsafeMutableBufferPointer { storage in
            guard getpwuid_r(realUserID, &account, storage.baseAddress, storage.count, &result) == 0,
                  let home = result?.pointee.pw_dir else { return nil }
            return String(cString: home)
        }
        return try portableSignedDirectory(accountHome: accountHome, realUserID: realUserID, effectiveUserID: effectiveUserID)
    }

    static func portableSignedDirectory(accountHome: String?, realUserID: uid_t, effectiveUserID: uid_t) throws -> URL {
        guard realUserID != 0, realUserID == effectiveUserID,
              let accountHome, accountHome.hasPrefix("/"), !accountHome.contains("\0") else {
            throw SharedContainerError.invalidPortableAccountDirectory
        }
        let home = URL(fileURLWithPath: accountHome, isDirectory: true).standardizedFileURL
        guard home.path != "/", home.path != "/var/empty", home.path != "/dev/null" else {
            throw SharedContainerError.invalidPortableAccountDirectory
        }
        return home.appendingPathComponent(Self.relativeDirectory, isDirectory: true)
    }
    #endif

    var registeredRootsURL: URL? {
        sharedDirectoryURL?.appendingPathComponent(Self.rootsFileName, isDirectory: false)
    }

    var badgeSnapshotURL: URL? {
        sharedDirectoryURL?.appendingPathComponent(Self.badgeFileName, isDirectory: false)
    }

    var commandQueueURL: URL? {
        sharedDirectoryURL?.appendingPathComponent(Self.queueDirectoryName, isDirectory: true)
    }

    func loadRegisteredRoots() throws -> [RegisteredRoot] {
        try validateConfiguration()
        guard let url = registeredRootsURL else {
            throw SharedContainerError.missingApplicationGroup(appGroupIdentifier)
        }
        guard let document: RegisteredRootsDocument = try readJSONIfPresent(
            RegisteredRootsDocument.self,
            from: url
        ) else {
            return []
        }
        guard document.schemaVersion == RegisteredRootsDocument.currentSchemaVersion else {
            throw SharedContainerError.unsupportedSchema(
                file: Self.rootsFileName,
                version: document.schemaVersion
            )
        }

        // Reject relative paths and remove duplicate/nested textual aliases.
        var seen = Set<String>()
        return document.roots.compactMap { root in
            guard root.enabled, let url = root.canonicalURL else { return nil }
            let path = url.path
            guard seen.insert(path).inserted else { return nil }
            return RegisteredRoot(
                id: root.id,
                path: path,
                displayName: root.displayName,
                enabled: true
            )
        }
    }

    func loadBadgeSnapshot() throws -> BadgeSnapshotDocument {
        try validateConfiguration()
        guard let url = badgeSnapshotURL else {
            throw SharedContainerError.missingApplicationGroup(appGroupIdentifier)
        }
        struct Version: Decodable { let schemaVersion: Int }
        if let version: Version = try readJSONIfPresent(Version.self, from: url), version.schemaVersion == 2 {
            return try loadShardedBadgeSnapshot(from: url)
        }
        guard let document: BadgeSnapshotDocument = try readJSONIfPresent(
            BadgeSnapshotDocument.self,
            from: url
        ) else {
            return BadgeSnapshotDocument(
                schemaVersion: BadgeSnapshotDocument.currentSchemaVersion,
                generatedAt: nil,
                entries: [:]
            )
        }
        guard document.schemaVersion == BadgeSnapshotDocument.currentSchemaVersion else {
            throw SharedContainerError.unsupportedSchema(
                file: Self.badgeFileName,
                version: document.schemaVersion
            )
        }

        var canonicalEntries: [String: BadgeKind] = [:]
        canonicalEntries.reserveCapacity(document.entries.count)
        for (path, kind) in document.entries where path.hasPrefix("/") {
            canonicalEntries[URL(fileURLWithPath: path).standardizedFileURL.path] = kind
        }
        let registrations = try loadRegisteredRoots()
        let owners = (document.entryOwners ?? [:]).reduce(into: [String: UUID]()) { result, entry in
            guard entry.key.hasPrefix("/") else { return }
            result[URL(fileURLWithPath: entry.key).standardizedFileURL.path] = entry.value
        }
        var trustedDates: [String: String] = [:]
        for root in registrations {
            let paths = canonicalEntries.keys.filter { path in
                RegisteredRootResolver.deepestRoot(containing: URL(fileURLWithPath: path), among: registrations)?.id == root.id
            }
            if !paths.isEmpty, paths.allSatisfy({ owners[$0] == root.id }) {
                trustedDates[root.path] = document.perRootUpdatedAt?[root.path]
            }
        }
        return BadgeSnapshotDocument(
            schemaVersion: document.schemaVersion,
            generatedAt: document.generatedAt,
            entries: canonicalEntries,
            directEntries: document.directEntries.map { entries in
                var canonical: [String: BadgeKind] = [:]
                for (path, kind) in entries where path.hasPrefix("/") {
                    canonical[URL(fileURLWithPath: path).standardizedFileURL.path] = kind
                }
                return canonical
            },
            perRootUpdatedAt: trustedDates,
            entryOwners: owners,
            rootOwners: Dictionary(uniqueKeysWithValues: registrations.filter { trustedDates[$0.path] != nil }.map { ($0.path, $0.id) })
        )
    }

    private func loadShardedBadgeSnapshot(from url: URL) throws -> BadgeSnapshotDocument {
        guard let index: FinderBadgeSnapshotIndexDocument = try readJSONIfPresent(FinderBadgeSnapshotIndexDocument.self, from: url),
              index.schemaVersion == 2, let directory = sharedDirectoryURL else {
            throw SharedContainerError.invalidBadgeDocument
        }
        let registrations = try loadRegisteredRoots()
        var entries: [String: BadgeKind] = [:]
        var direct: [String: BadgeKind] = [:]
        var dates: [String: String] = [:]
        var rootOwners: [String: UUID] = [:]
        var owners = Set<UUID>()
        for root in index.roots where registrations.contains(where: { $0.id == root.id && $0.path == root.path }) {
            guard owners.insert(root.id).inserted else { throw SharedContainerError.invalidBadgeDocument }
            let shardURL = directory.appendingPathComponent("badge-snapshots", isDirectory: true)
                .appendingPathComponent(root.id.uuidString.lowercased()).appendingPathExtension("json")
            guard let shard: FinderBadgeSnapshotShardDocument = try readJSONIfPresent(
                FinderBadgeSnapshotShardDocument.self, from: shardURL, limit: FinderBadgeSnapshotShardDocument.maximumBytes) else { continue }
            guard shard.schemaVersion == 2, shard.workingCopyID == root.id, shard.rootPath == root.path else {
                throw SharedContainerError.invalidBadgeDocument
            }
            let nested = registrations.filter { $0.path != root.path && $0.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") }
            for record in shard.entries {
                guard (2...3).contains(record.count), let badge = BadgeKind(rawValue: record[1]) else {
                    throw SharedContainerError.invalidBadgeDocument
                }
                let relative = record[0]
                let components = relative.split(separator: "/", omittingEmptySubsequences: false)
                guard relative == "." || (!relative.hasPrefix("/") && !relative.contains("\0")
                    && components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })) else {
                    throw SharedContainerError.invalidBadgeDocument
                }
                let path = relative == "." ? root.path : root.path + (root.path.hasSuffix("/") ? "" : "/") + relative
                guard !nested.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { continue }
                entries[path] = badge
                if record.count == 3 {
                    guard let exact = BadgeKind(rawValue: record[2]) else { throw SharedContainerError.invalidBadgeDocument }
                    direct[path] = exact
                }
            }
            dates[root.path] = shard.updatedAt
            rootOwners[root.path] = root.id
        }
        return .init(schemaVersion: BadgeSnapshotDocument.currentSchemaVersion, generatedAt: index.generatedAt,
                     entries: entries, directEntries: direct, perRootUpdatedAt: dates, rootOwners: rootOwners)
    }

    /// Writes a bounded observation heartbeat, never a command or app wakeup.
    /// The Core reader checks ownership, mode, schema, root and path boundaries.
    func writeBadgeRequest(instanceID: UUID, directories: [FinderBadgeDirectoryRequest]) throws {
        try validateConfiguration()
        guard let sharedDirectoryURL else {
            throw SharedContainerError.missingApplicationGroup(appGroupIdentifier)
        }
        let directory = sharedDirectoryURL.appendingPathComponent(Self.badgeRequestDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        var attributes = stat()
        guard lstat(directory.path, &attributes) == 0,
              attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              attributes.st_uid == getuid(), attributes.st_mode & 0o777 == 0o700 else {
            throw SharedContainerError.invalidBadgeRequestDirectory
        }
        let data = try FinderBadgeRequestDocument.encoded(id: instanceID, directories: directories)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        let destination = directory.appendingPathComponent(instanceID.uuidString.lowercased()).appendingPathExtension("json")
        let publicationLock = open(directory.appendingPathComponent(".publication.lock").path,
                                   O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard publicationLock >= 0 else { throw SharedContainerError.invalidBadgeRequestDirectory }
        defer { close(publicationLock) }
        var lockInfo = stat()
        guard fstat(publicationLock, &lockInfo) == 0,
              lockInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), lockInfo.st_nlink == 1,
              lockInfo.st_uid == geteuid(), lockInfo.st_mode & 0o077 == 0 else {
            throw SharedContainerError.invalidBadgeRequestDirectory
        }
        while badgePublicationFlock(publicationLock, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            // Observation hints are refreshed periodically. Skip this publish
            // rather than block Finder while the App removes expired hints.
            if errno == EWOULDBLOCK || errno == EAGAIN { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = badgePublicationFlock(publicationLock, LOCK_UN) }
        guard rename(temporary.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Atomically adds a request to the append-only inbox. The main app must
    /// independently validate every request before consuming it.
    @discardableResult
    func enqueue(_ request: FinderCommandRequest) throws -> URL {
        try validateConfiguration()
        guard let queueURL = commandQueueURL else {
            throw SharedContainerError.missingApplicationGroup(appGroupIdentifier)
        }
        do {
            try fileManager.createDirectory(
                at: queueURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw SharedContainerError.cannotCreateQueue(error)
        }

        let data: Data
        do {
            data = try encoder.encode(request)
        } catch {
            throw SharedContainerError.cannotEncodeRequest(error)
        }
        guard data.count <= FinderSharedSchema.maximumCommandBytes else { throw SharedContainerError.commandTooLarge }

        let destination = queueURL
            .appendingPathComponent(request.id.uuidString.lowercased(), isDirectory: false)
            .appendingPathExtension("json")
        do {
            try data.write(to: destination, options: [.atomic])
            try? fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: destination.path
            )
        } catch {
            throw SharedContainerError.cannotWriteRequest(error)
        }
        return destination
    }

    private func validateConfiguration() throws {
        if let configurationError {
            throw configurationError
        }
    }

    private func readJSONIfPresent<T: Decodable>(
        _ type: T.Type, from url: URL, limit: Int = SharedContainer.maximumSharedFileSize
    ) throws -> T? {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_uid == geteuid(), metadata.st_nlink == 1,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw SharedContainerError.invalidBadgeDocument
        }
        guard metadata.st_size <= limit else { return nil }
        var data = Data()
        while data.count <= limit {
            guard let chunk = try handle.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= limit else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

}

protocol SharedStateLoading: AnyObject {
    var registeredRootsURL: URL? { get }
    var badgeSnapshotURL: URL? { get }
    func loadRegisteredRoots() throws -> [RegisteredRoot]
    func loadBadgeSnapshot() throws -> BadgeSnapshotDocument
}

/// Thread-safe in-memory view used by Finder callbacks. File revisions avoid
/// reading and decoding the same snapshot for every directory/menu callback.
/// Snapshot access is protected by `lock`; badge reloads are ordered by
/// `reloadLock`. A synchronous registry validation can advance independently,
/// and an older background reload cannot overwrite that newer root identity.
final class SharedStateStore: @unchecked Sendable {
    private let container: any SharedStateLoading
    private let lock = NSLock()
    // Keep file reads ordered without blocking the fast in-memory badge path.
    private let reloadLock = NSLock()
    private let reloadQueue = DispatchQueue(label: "com.svndock.finder.snapshot-loader", qos: .utility)
    private var reloadScheduled = false
    private var reloadRequested = false
    private var roots: [RegisteredRoot] = []
    private var badgeEntries: [String: BadgeKind] = [:]
    private var directBadgeEntries: [String: BadgeKind] = [:]
    private var rootUpdateDates: [String: Date] = [:]
    private var badgeRootOwners: [String: UUID] = [:]
    private var rootsRevision: SharedFileRevision?
    private var badgesRevision: SharedFileRevision?

    init(container: any SharedStateLoading) {
        self.container = container
    }

    func scheduleReload(notifying target: NSObject, selector: Selector) {
        lock.lock()
        guard !reloadScheduled else { reloadRequested = true; lock.unlock(); return }
        reloadScheduled = true
        lock.unlock()
        let notification = SharedStateReloadNotification(target: target, selector: selector)
        reloadQueue.async { [self] in
            while true {
                reload()
                lock.lock()
                let again = reloadRequested
                reloadRequested = false
                if !again { reloadScheduled = false }
                lock.unlock()
                notification.post()
                if !again { return }
            }
        }
    }

    /// Commands revalidate the small registry synchronously before enqueueing;
    /// activating a cached menu never waits for badge decoding.
    func reloadRegisteredRoots() {
        let revision = container.registeredRootsURL.flatMap(SharedFileRevision.init)
        lock.lock()
        let unchanged = revision != nil && revision == rootsRevision
        lock.unlock()
        guard !unchanged else { return }
        let loaded = (try? container.loadRegisteredRoots()) ?? []
        lock.lock()
        let previous = (badgeEntries, directBadgeEntries, rootUpdateDates, badgeRootOwners)
        roots = loaded
        rootsRevision = revision
        badgeEntries = [:]
        directBadgeEntries = [:]
        rootUpdateDates = [:]
        badgeRootOwners = [:]
        badgesRevision = nil
        lock.unlock()
        withExtendedLifetime(previous) {}
    }

    @discardableResult
    func reload() -> [RegisteredRoot] {
        reloadLock.lock()
        defer { reloadLock.unlock() }

        // Inspect before reading. If an atomic replacement races the read,
        // the next reload sees the new identity and refreshes again.
        let currentRootsRevision = container.registeredRootsURL.flatMap(SharedFileRevision.init)
        let currentBadgesRevision = container.badgeSnapshotURL.flatMap(SharedFileRevision.init)
        lock.lock()
        let cachedRootsRevision = rootsRevision
        let cachedBadgesRevision = badgesRevision
        lock.unlock()
        let rootsChanged = currentRootsRevision == nil || currentRootsRevision != cachedRootsRevision
        let badgesChanged = rootsChanged || currentBadgesRevision == nil || currentBadgesRevision != cachedBadgesRevision
        let loadedRoots = rootsChanged ? (try? container.loadRegisteredRoots()) ?? [] : nil
        let loadedBadges = badgesChanged ? (try? container.loadBadgeSnapshot())
            ?? BadgeSnapshotDocument(schemaVersion: 1, generatedAt: nil, entries: [:]) : nil

        let loadedDates = loadedBadges.map { ($0.perRootUpdatedAt ?? [:]).compactMapValues(FinderBadgeFreshness.date(from:)) }
        let latestRootsRevision = container.registeredRootsURL.flatMap(SharedFileRevision.init)
        lock.lock()
        let previous = (roots, badgeEntries, directBadgeEntries, rootUpdateDates, badgeRootOwners)
        let canApply = rootsRevision == cachedRootsRevision && latestRootsRevision == currentRootsRevision
        if let loadedRoots, canApply {
            roots = loadedRoots
            rootsRevision = currentRootsRevision
        }
        if let loadedBadges, canApply {
            badgeEntries = loadedBadges.entries
            directBadgeEntries = loadedBadges.directEntries ?? [:]
            rootUpdateDates = loadedDates ?? [:]
            badgeRootOwners = loadedBadges.rootOwners ?? [:]
        }
        if canApply { badgesRevision = currentBadgesRevision }
        let result = roots
        lock.unlock()
        // Release large old dictionaries after the swap lock is available to
        // menu and badge callbacks; their destruction is proportional to size.
        withExtendedLifetime(previous) {}
        return result
    }

    func registeredRoots() -> [RegisteredRoot] {
        lock.lock()
        defer { lock.unlock() }
        return roots
    }

    func badge(for url: URL) -> BadgeKind? {
        let path = url.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return badgeEntries[path]
    }

    func directBadge(for url: URL) -> BadgeKind? {
        lock.lock()
        defer { lock.unlock() }
        return directBadgeEntries[url.standardizedFileURL.path]
    }

    func badgeIdentifier(for url: URL, at now: Date = Date()) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !url.standardizedFileURL.pathComponents.contains(".svn"),
              let root = RegisteredRootResolver.deepestRoot(containing: url, among: roots) else {
            return FinderBadgeIdentifier.none
        }
        guard badgeRootOwners[root.path] == root.id,
              FinderBadgeFreshness.isFresh(rootUpdateDates[root.path], at: now) else {
            return FinderBadgeIdentifier.stale
        }
        return badgeEntries[url.standardizedFileURL.path]?.finderBadgeIdentifier ?? FinderBadgeIdentifier.unknown
    }

    func isFresh(for url: URL, at now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let root = RegisteredRootResolver.deepestRoot(containing: url, among: roots) else { return false }
        return badgeRootOwners[root.path] == root.id && FinderBadgeFreshness.isFresh(rootUpdateDates[root.path], at: now)
    }

    func root(containing url: URL) -> RegisteredRoot? {
        lock.lock()
        defer { lock.unlock() }
        return RegisteredRootResolver.deepestRoot(containing: url, among: roots)
    }
}

/// The background loader only posts an Objective-C main-thread selector; it
/// never reads or mutates the Finder extension's UI bookkeeping.
private final class SharedStateReloadNotification: @unchecked Sendable {
    private weak var target: NSObject?
    private let selector: Selector

    init(target: NSObject, selector: Selector) {
        self.target = target
        self.selector = selector
    }

    func post() {
        target?.performSelector(onMainThread: selector, with: nil, waitUntilDone: false)
    }
}

/// Inode identity catches atomic replacement even when size and modification
/// time are preserved. Nanosecond change times also cover in-place rewrites.
private struct SharedFileRevision: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init?(url: URL) {
        var value = stat()
        guard url.isFileURL,
              lstat(url.path, &value) == 0,
              (value.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            return nil
        }
        device = value.st_dev
        inode = value.st_ino
        size = value.st_size
        modifiedSeconds = value.st_mtimespec.tv_sec
        modifiedNanoseconds = value.st_mtimespec.tv_nsec
        changedSeconds = value.st_ctimespec.tv_sec
        changedNanoseconds = value.st_ctimespec.tv_nsec
    }
}
