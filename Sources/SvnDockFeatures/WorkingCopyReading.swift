import Foundation
import SvnKit

public struct CopyInfo: Codable, Equatable, Sendable {
    public let branch: String?
    public let revision: Int?
    public let repositoryURL: URL?
    let repositoryRootURL: URL?

    init(branch: String?, revision: Int?, repositoryURL: URL?, repositoryRootURL: URL? = nil) {
        self.branch = branch
        self.revision = revision
        self.repositoryURL = repositoryURL
        self.repositoryRootURL = repositoryRootURL
    }
}

public struct CopyCounts: Equatable, Sendable {
    public var changes = 0
    public var conflicts = 0
    public var lineEndings = 0
    public var unversioned = 0
}

public struct IncomingStatus: Codable, Equatable, Sendable {
    /// Paths the next update will change.
    public let count: Int
    /// Revisions the working copy is behind. Absent when nothing is incoming or the log could not be read.
    public let revisions: Int?
    public let checkedAt: Date

    public init(count: Int, revisions: Int? = nil, checkedAt: Date) {
        self.count = count
        self.revisions = revisions
        self.checkedAt = checkedAt
    }

    /// Revisions to update through, when the log reported any.
    public var pendingRevisions: Int? {
        guard count > 0, let revisions, revisions > 0 else { return nil }
        return revisions
    }
}

struct CopyScan: Codable, Sendable {
    let info: CopyInfo
    let status: StatusSnapshot
    let includesIgnored: Bool?

    init(info: CopyInfo, status: StatusSnapshot, includesIgnored: Bool = false) {
        self.info = info
        self.status = status
        self.includesIgnored = includesIgnored
    }
}

struct CopyClassification: Codable, Sendable {
    let natures: [RelativePath: ChangeNature]
    let cache: ClassificationCache
}

struct ClassifiedScan: Codable, Sendable {
    let scan: CopyScan
    let classification: CopyClassification
}

extension StatusEntry {
    var hasConflict: Bool { isTreeConflicted || status == .conflicted || propertyStatus == .conflicted }

    var isActualChange: Bool {
        switch status {
        case .modified, .added, .deleted, .replaced, .merged: true
        case .normal, .none: propertyStatus == .modified
        default: false
        }
    }

    var needsClassification: Bool {
        status == .modified && kind == .file && !hasConflict && isFileExternal != true
    }
}

protocol StatusReading: Sendable {
    func readStatus(includeIgnored: Bool) async throws -> CopyScan
}

protocol ChangeClassifying: Sendable {
    func classify(_ scan: CopyScan) async throws -> CopyClassification
}

protocol IncomingReading: Sendable {
    func readIncoming() async throws -> IncomingStatus
}

typealias CopyReader = StatusReading & ChangeClassifying & IncomingReading

actor EngineReader: CopyReader, ContentReading, Committing, Updating, SparseManaging {
    let root: URL
    private let id: UUID
    private let session: SvnSession
    private var cache: ClassificationCache?
    private let journalDirectory: URL
    private var engine: WorkingCopyEngine?
    private var engineGeneration = -1

    init(root: URL, id: UUID, session: SvnSession, cache: ClassificationCache?, journalDirectory: URL) {
        self.root = root
        self.id = id
        self.session = session
        self.cache = cache
        self.journalDirectory = journalDirectory
    }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        let result = try await workingCopyEngine().statusWithInfo(includeIgnored: includeIgnored)
        let info = result.info
        let url = RepositoryDisplay.withoutUserInfo(info.url)
        let root = RepositoryDisplay.withoutUserInfo(info.repositoryRootURL)
        let branch = url.flatMap { url in root.map { Self.branch(url, below: $0) } }
        return .init(info: .init(branch: branch, revision: info.revision, repositoryURL: url, repositoryRootURL: root),
                     status: result.snapshot,
                     includesIgnored: includeIgnored)
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification {
        let paths = scan.status.entries.lazy.filter(\.needsClassification).compactMap(\.relativePath)
        let result = try await workingCopyEngine().classify(Array(paths), observing: scan.status.scannedAt)
        return .init(natures: result.natures.filter { $0.value != .unknown }, cache: result.cache)
    }

    func readIncoming() async throws -> IncomingStatus {
        let engine = try await workingCopyEngine()
        let summary = try await engine.incoming()
        var revisions: Int?
        if !summary.entries.isEmpty, let base = summary.workingRevision, let newest = summary.repositoryRevision {
            revisions = try? await engine.countIncomingRevisions(after: base, through: newest)
        }
        return IncomingStatus(count: summary.entries.count, revisions: revisions, checkedAt: .now)
    }

    func readBase(_ target: CompareTarget, limit: Int?) async throws -> ComparedFile {
        let engine = try await workingCopyEngine()
        let path = try RelativePath(target.row.path.value)
        if let limit {
            let preview = try await engine.basePreview(of: path, limit: limit)
            return .init(bytes: preview.data, byteCount: preview.byteCount, modifiedAt: target.baseModified)
        }
        let bytes = try await engine.baseContent(of: path)
        return .init(bytes: bytes, byteCount: bytes.count, modifiedAt: target.baseModified)
    }

    func readKind(_ path: ChangePath) async throws -> CompareTarget.Kind {
        switch try await workingCopyEngine().nodeKind(of: RelativePath(path.value)) {
        case .file: .file
        case .directory: .directory
        case .unknown: .unknown
        }
    }

    func readDescendantCount(_ path: ChangePath) async throws -> Int {
        try await workingCopyEngine().descendantCount(of: RelativePath(path.value))
    }

    func readProperties(_ target: CompareTarget, mimeOnly: Bool) async throws -> [ComparedProperty] {
        let path = try RelativePath(target.row.path.value)
        let sides = try await workingCopyEngine().comparisonProperties(
            of: path, base: target.hasBase, working: target.hasWorking, names: mimeOnly ? ["svn:mime-type"] : nil)
        return ComparedProperty.pairing(sides.base, sides.working)
    }

    func readPatch(_ path: ChangePath) async throws -> Data {
        try await workingCopyEngine().rawDiff(of: RelativePath(path.value))
    }

    func workingCopyEngine() async throws -> WorkingCopyEngine {
        let configuration = try await session.configuration()
        if let engine {
            if configuration.generation > engineGeneration {
                try await engine.adoptClient(configuration.client, generation: configuration.generation)
                engineGeneration = max(engineGeneration, configuration.generation)
            }
            return engine
        }
        let newEngine = WorkingCopyEngine(root: root, id: id, client: configuration.client, journalDirectory: journalDirectory,
                                          classificationCache: cache)
        engineGeneration = configuration.generation
        engine = newEngine
        cache = nil
        return newEngine
    }

    func clearClassificationCache() async throws {
        cache = nil
        try await engine?.clearClassificationCache()
    }

    private static func branch(_ checkout: URL, below repositoryRoot: URL) -> String {
        guard let child = URLComponents(url: checkout, resolvingAgainstBaseURL: false)?.path,
              let root = URLComponents(url: repositoryRoot, resolvingAgainstBaseURL: false)?.path else { return "" }
        let components = child.split(separator: "/")
        let rootComponents = root.split(separator: "/")
        guard components.starts(with: rootComponents) else { return "" }
        return components.dropFirst(rootComponents.count).joined(separator: "/")
    }
}

extension EngineReader {
    func previewLineEndings(_ paths: Set<ChangePath>) async throws -> CommitLineEndingPreview {
        let preview = try await workingCopyEngine().previewLineEndingPreservation(paths.map { try RelativePath($0.value) })
        return .init(eligible: Set(preview.eligible.map { ChangePath($0.value) }),
                     skipped: Set(preview.skipped.map { ChangePath($0.value) }))
    }

    func commit(_ request: CommitRequest, events: @escaping @Sendable (TransferEvent) -> Void) async -> CommitAttempt {
        do {
            let engine = try await workingCopyEngine()
            switch await engine.commit(request, events: events) {
            case .committed(let revision): return .committed(revision: revision)
            case .failed(let error): return .failed(error)
            case .uncertain(let error): return .uncertain(error)
            }
        } catch {
            return .failed(error)
        }
    }

    func verify(_ request: CommitRequest, since base: Int) async -> CommitVerification {
        guard let engine = try? await workingCopyEngine() else { return .unknown }
        return await engine.verifyUncertainCommit(request, since: base)
    }

    func recoverLineEndings() async throws -> [LineEndingRecovery] {
        guard FileManager.default.fileExists(atPath: journalDirectory.path) else { return [] }
        return try await workingCopyEngine().recoverLineEndings()
    }

    func planUpdate(to revision: Int?) async throws -> UpdatePlan {
        try await workingCopyEngine().planUpdate(to: revision.map(RevisionSpec.number) ?? .head)
    }

    func update(to revision: Int?, following plan: UpdatePlan?, comparisonDirectory: URL,
                events: @escaping @Sendable (TransferEvent) -> Void) async throws -> UpdateResult {
        try await workingCopyEngine().update(to: revision.map(RevisionSpec.number) ?? .head,
                                            comparisonDirectory: comparisonDirectory, following: plan, events: events)
    }

    func listRemoteChildren(at subpath: String?) async throws
        -> (entries: [SVNListEntry], checkedOut: Set<String>, partial: Set<String>) {
        try await workingCopyEngine().listRemoteChildren(at: subpath)
    }

    func updateSparseChildren(include: [String], exclude: [String],
                              events: @escaping @Sendable (TransferEvent) -> Void) async throws -> UpdateResult {
        try await workingCopyEngine().updateSparseChildren(include: include, exclude: exclude, events: events)
    }
}

actor SvnSession {
    struct Configuration: Sendable {
        let client: SvnClient
        let generation: Int
    }

    private let detect: @Sendable (SvnPreferences, SvnClient?) async throws -> SvnClient
    private var lastSuccessful: SvnClient?
    private var detection: Task<SvnClient, any Error>?
    private var preferences = SvnPreferences()
    private var generation = 0

    init(detect: @escaping @Sendable () async throws -> SvnClient) {
        self.detect = { _, _ in try await detect() }
    }

    init(configuring detect: @escaping @Sendable (SvnPreferences, SvnClient?) async throws -> SvnClient) {
        self.detect = detect
    }

    func updatePreferences(_ preferences: SvnPreferences) {
        guard preferences != self.preferences else { return }
        self.preferences = preferences
        generation += 1
        detection?.cancel()
        detection = nil
    }

    func client() async throws -> SvnClient { try await configuration().client }

    func configuration() async throws -> Configuration {
        while true {
            let version = generation
            let pending = detection ?? Task { [detect, preferences, lastSuccessful] in
                try await detect(preferences, lastSuccessful)
            }
            detection = pending
            let result = await pending.result
            try Task.checkCancellation()
            guard version == generation else { continue }
            switch result {
            case .success(let client):
                lastSuccessful = client
                return .init(client: client, generation: version)
            case .failure(let error):
                detection = nil
                throw error
            }
        }
    }
}
