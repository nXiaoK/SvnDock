import Darwin
import Foundation

public actor WorkingCopyEngine {
    let copy: WorkingCopy
    private(set) var client: SvnClient
    let lane = WorkingCopyLane()
    private var identity: Identity?
    let stateFile: URL?
    var classificationState: ClassificationState
    var observedStatus: StatusSnapshot?
    let journalDirectory: URL?
    var pendingCommits: [UUID: PendingCommit] = [:]
    private var clientGeneration = 0

    public init(root: URL, id: WorkingCopyID, client: SvnClient, stateFile: URL? = nil, journalDirectory: URL? = nil,
                classificationCache: ClassificationCache? = nil) {
        copy = WorkingCopy(id: id, localPath: root)
        self.client = client
        self.stateFile = stateFile
        self.journalDirectory = journalDirectory
        var state = ClassificationState.load(from: stateFile)
        if let classificationCache { state.entries = classificationCache.entries }
        self.classificationState = state
    }

    public func adoptClient(_ client: SvnClient, generation: Int) async throws {
        guard generation > clientGeneration else { return }
        try await lane.withWrite { await self.replaceClient(client, generation: generation) }
    }

    private func replaceClient(_ client: SvnClient, generation: Int) {
        guard generation > clientGeneration else { return }
        self.client = client
        clientGeneration = generation
    }

    public func info() async throws -> WorkingCopyInfo {
        try await lane.withRead { try await self.validateRoot() }
    }

    public func upgrade() async throws {
        try await lane.withWrite { try await self.upgradeIfNeeded() }
    }

    private func upgradeIfNeeded() async throws {
        let physical = Self.physicalPath(copy.localPath)
        var root = stat()
        guard lstat(physical, &root) == 0, root.st_mode & S_IFMT == S_IFDIR else {
            throw SvnError(kind: .notAWorkingCopy)
        }
        do {
            _ = try await validateRoot()
            return
        } catch let failure as SvnError where failure.kind == .workingCopyFormatUnsupported {
            var current = stat()
            var admin = stat()
            guard physical == Self.physicalPath(copy.localPath),
                  lstat(physical, &current) == 0, current.st_dev == root.st_dev, current.st_ino == root.st_ino,
                  lstat(physical + "/.svn", &admin) == 0, admin.st_mode & S_IFMT == S_IFDIR,
                  identity.map({ $0.device == current.st_dev && $0.inode == current.st_ino }) != false else {
                throw SvnError(kind: .changedOnDisk)
            }
            _ = try await client.run(.upgrade, in: copy)
            _ = try await validateRoot()
            observedStatus = nil
        }
    }

    public func status(includeIgnored: Bool = false) async throws -> StatusSnapshot {
        try await statusWithInfo(includeIgnored: includeIgnored).snapshot
    }

    public func statusWithInfo(includeIgnored: Bool = false) async throws -> (info: WorkingCopyInfo, snapshot: StatusSnapshot) {
        try await lane.withRead {
            try await self.scanStatus(includeIgnored: includeIgnored)
        }
    }

    public func baseContent(of path: RelativePath) async throws -> Data {
        try await lane.withRead {
            _ = try await self.validateRoot()
            return try await self.client.baseContent(of: path, in: self.copy)
        }
    }

    public func basePreview(of path: RelativePath, limit: Int) async throws -> (data: Data?, byteCount: Int) {
        try await lane.withRead {
            _ = try await self.validateRoot()
            return try await self.client.basePreview(of: path, in: self.copy, limit: limit)
        }
    }

    public func nodeKind(of path: RelativePath) async throws -> SVNNodeKind {
        try await lane.withRead {
            _ = try await self.validateRoot()
            return try await self.client.info(at: [path], in: self.copy).first?.kind ?? .unknown
        }
    }

    public func descendantCount(of path: RelativePath) async throws -> Int {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let entries = try await self.client.info(at: [path], in: self.copy, depth: .infinity)
            return max(0, entries.count - 1)
        }
    }

    public func comparisonProperties(of path: RelativePath, base: Bool, working: Bool, names: Set<String>? = nil)
        async throws -> (base: [SVNProperty], working: [SVNProperty]) {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let left = base ? try await self.client.comparisonProperties(of: path, in: self.copy, atBase: true, names: names) : []
            let right = working ? try await self.client.comparisonProperties(of: path, in: self.copy, atBase: false, names: names) : []
            return (left, right)
        }
    }

    public func content(of target: RepositoryTarget) async throws -> Data {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: target.url)
            return try await self.client.content(of: target, in: self.copy, credentials: credentials)
        }
    }

    public func rawDiff(of path: RelativePath) async throws -> Data {
        try await lane.withRead {
            _ = try await self.validateRoot()
            return try await self.client.rawDiff(of: path, in: self.copy)
        }
    }

    public func incoming() async throws -> IncomingSummary {
        try await lane.withRead { try await self.incoming(info: try await self.validateRoot()) }
    }

    func incoming(info: SVNInfo) async throws -> IncomingSummary {
        let credentials = await client.session.credential(for: info.repositoryRootURL)
        let status = try await client.scanStatus(in: copy, options: .init(showRemoteUpdates: true, ignoreExternals: true),
                                                 credentials: credentials)
        let entries = status.entries.filter { entry in
            if entry.repositoryPropertyStatus?.isLocalChange == true { return true }
            guard let remote = entry.repositoryStatus, remote.isLocalChange else { return false }
            return remote != .modified || !entry.isDirectory
        }
        return .init(workingRevision: info.revision, repositoryRevision: status.repositoryRevision, entries: entries)
    }

    public func log(_ query: LogQuery, pinnedTo pin: RepositoryPin? = nil) async throws -> LogPage {
        try await lane.withRead {
            let info = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            guard query.limit > 0, query.limit <= 10_000, (query.beforeRevision ?? 0) >= 0 else {
                throw SvnError(kind: .other, paths: [query.path], detail: "invalid log limit or cursor")
            }
            if let cursor = query.beforeRevision, cursor <= 1 {
                return .init(entries: [], nextBeforeRevision: nil, startsAtBase: false)
            }
            let target = try Self.pinnedTarget(pin, root: info.repositoryRootURL)
            let sparseScope: (url: URL, paths: [String])?
            if query.path == .root, target == nil, let sparseTargets = try await self.sparseCheckedOutTargets(rootInfo: info) {
                if sparseTargets.isEmpty {
                    return .init(entries: [], nextBeforeRevision: nil, startsAtBase: false)
                }
                guard let url = info.url else { throw SvnError(kind: .notAWorkingCopy) }
                sparseScope = (url, sparseTargets)
            } else {
                sparseScope = nil
            }
            if query.isFiltered {
                return try await self.filteredLog(query, info: info, target: target,
                                                  sparseScope: sparseScope, credentials: credentials)
            }
            let entries: [SVNLogEntry]
            let startsAtBase: Bool
            if let sparseScope {
                let result = try await self.sparseLog(
                    query, sparseScope: sparseScope,
                    baseRevision: info.revision, credentials: credentials
                )
                entries = result.entries
                startsAtBase = result.startsAtBase
            } else {
                do {
                    entries = try await self.client.log(query, in: self.copy, target: target, credentials: credentials)
                    startsAtBase = false
                } catch let error as SvnError where error.kind == .pathNotFound && pin == nil
                    && query.beforeRevision == nil && query.startingRevision == nil && query.path != .root {
                    let fallback = LogQuery(path: query.path, limit: query.limit)
                    entries = try await self.client.log(fallback, in: self.copy, startAtBase: true, credentials: credentials)
                    startsAtBase = true
                }
            }
            let candidate = entries.last?.revision
            let next = entries.count == query.limit && (candidate ?? 0) > 1 ? candidate : nil
            return .init(entries: entries, nextBeforeRevision: next, startsAtBase: startsAtBase)
        }
    }

    public func countIncomingRevisions(after base: Int, through newest: Int) async throws -> Int {
        guard base >= 0, newest > base else { return 0 }
        return try await lane.withRead {
            let info = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            if let sparseTargets = try await self.sparseCheckedOutTargets(rootInfo: info) {
                if sparseTargets.isEmpty { return 0 }
                guard let url = info.url else { throw SvnError(kind: .notAWorkingCopy) }
                do {
                    return try await self.client.countRevisions(
                        from: newest, through: base + 1, in: self.copy,
                        repositoryURL: url, sparsePaths: sparseTargets, credentials: credentials
                    )
                } catch let error as SvnError where error.kind == .pathNotFound {
                    var seen: Set<Int> = []
                    for path in sparseTargets {
                        try Task.checkCancellation()
                        if let revisions = try? await self.client.revisionNumbers(
                            from: newest, through: base + 1, in: self.copy,
                            repositoryURL: url, sparsePaths: [path], credentials: credentials
                        ) {
                            seen.formUnion(revisions)
                        }
                    }
                    return seen.count
                }
            }
            return try await self.client.countRevisions(from: newest, through: base + 1, in: self.copy,
                                                        credentials: credentials)
        }
    }

    public func revision(_ number: Int) async throws -> RevisionDetail {
        try await lane.withRead {
            let info = try await self.validateRoot()
            guard let root = info.repositoryRootURL else { throw SvnError(kind: .notAWorkingCopy) }
            let credentials = await self.client.session.credential(for: root)
            let entry = try await self.client.revisionLog(number, repositoryRoot: root, in: self.copy, credentials: credentials)
            let summary = try await self.client.revisionSummary(number, repositoryRoot: root, in: self.copy, credentials: credentials)
            var details = try SVNRevisionDetails.combining(repositoryRootURL: root, entry: entry, summary: summary)
            for directory in details.deletedCopyDirectoriesToExpand {
                try Task.checkCancellation()
                let descendants = try await self.client.deletedCopySummary(directory, revision: number, repositoryRoot: root, in: self.copy, credentials: credentials)
                details = try details.addingDeletedCopyDescendants(descendants, of: directory)
            }
            let checkoutPath = try info.url.map { try SVNRepositoryPath.path(for: $0.absoluteString, in: root) }
            return .init(repositoryRootURL: root, entry: details.entry, changes: details.changes, checkoutPath: checkoutPath)
        }
    }

    public func blame(of path: RelativePath, at revision: RevisionSpec) async throws -> [BlameLine] {
        try await lane.withRead {
            let info = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            return try await self.client.blame(of: path, at: revision, in: self.copy, credentials: credentials)
        }
    }

    public func conflict(at path: RelativePath) async throws -> ConflictDescription {
        try await lane.withRead {
            _ = try await self.validateRoot()
            return try await self.readConflictDescription(path)
        }
    }

    public func fileConflict(at path: RelativePath, byteLimit: Int = .max) async throws -> FileConflictSnapshot {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let description = try await self.readConflictDescription(path)
            return try await self.observeFileConflict(description, byteLimit: byteLimit)
        }
    }

    func readConflictDescription(_ path: RelativePath) async throws -> ConflictDescription {
        let infos = try await client.info(at: [path], in: copy)
        guard let info = infos.first, let sources = info.conflictSources,
              info.workingCopyRootURL.map(Self.physicalPath) == Self.physicalPath(copy.localPath) else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        let kinds = Set(sources.map { source -> ConflictDescription.Kind in
            switch source.kind {
            case .text: info.textConflictFiles == nil ? .binary : .text
            case .property: .property
            case .tree: .tree
            }
        })
        let root = copy.localPath
        let files: ConflictDescription.Artifacts?
        if let base = info.conflictBasePath, let theirs = info.conflictTheirsPath {
            let mine = info.textConflictFiles?.minePath ?? path.value
            files = try .init(base: Self.conflictFile(base, beside: path, root: root),
                              mine: Self.conflictFile(mine, beside: path, root: root),
                              theirs: Self.conflictFile(theirs, beside: path, root: root))
        } else {
            files = nil
        }
        let property = try info.propertyConflictPath.flatMap { raw -> URL? in
            let reported = try Self.conflictFile(raw, beside: path, root: root)
            // SVN 1.14 can report the incoming text copy as the property reject file.
            return [files?.base, files?.mine, files?.theirs].contains(reported) ? nil : reported
        }
        return .init(path: path, kinds: kinds, sources: sources, fileArtifacts: files, propertyArtifact: property)
    }

    func observeFileConflict(_ description: ConflictDescription, byteLimit: Int) throws -> FileConflictSnapshot {
        let path = description.path
        guard let files = description.fileArtifacts else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let root = copy.localPath
        let base = try observeConflictArtifact(files.base, limit: byteLimit)
        let theirs = try observeConflictArtifact(files.theirs, limit: byteLimit)
        let working = try SafeFileWriter.observe(path, in: root, limit: byteLimit)
        let mine = files.mine == root.appendingPathComponent(path.value) ? working : try observeConflictArtifact(files.mine, limit: byteLimit)
        return .init(description: description, base: base, mine: mine, theirs: theirs, working: working)
    }

    func observeConflictArtifact(_ url: URL, limit: Int) throws -> ConflictFileObservation {
        let root = copy.localPath
        let relative = try RelativePath(SVNLocalPathResolver(rootURL: root).relativePath(url.path))
        return try SafeFileWriter.observe(relative, in: root, limit: limit)
    }

    func validateRoot() async throws -> SVNInfo {
        let (info, current) = try await readRootIdentity()
        if let identity, identity != current { throw SvnError(kind: .changedOnDisk) }
        identity = current
        return info
    }

    func forgetRootIdentity() { identity = nil }

    func confirmRelocation(from source: URL, to destination: URL, checkout: URL) async throws -> Bool {
        let (info, current) = try await readRootIdentity()
        guard let identity, identity.device == current.device, identity.inode == current.inode,
              identity.repositoryUUID == current.repositoryUUID, let repository = info.repositoryRootURL else {
            throw SvnError(kind: .changedOnDisk)
        }
        if identity == current, Self.sameRepositoryURL(repository, source) { return false }
        guard Self.sameRepositoryURL(repository, destination), Self.sameRepositoryURL(current.url, checkout) else {
            throw SvnError(kind: .changedOnDisk)
        }
        self.identity = current
        relocateCommitVerification(from: source, to: repository)
        return true
    }

    private func readRootIdentity() async throws -> (SVNInfo, Identity) {
        let root = copy.localPath
        guard root.isFileURL, root.path.hasPrefix("/") else { throw SvnError(kind: .notAWorkingCopy) }
        let physical = Self.physicalPath(root)
        var metadata = stat()
        let info: SVNInfo
        do {
            info = try await client.info(in: copy)
        } catch let failure where failure.kind == .other && lstat(physical, &metadata) != 0 {
            throw SvnError(kind: .notAWorkingCopy, codes: failure.codes, detail: failure.detail,
                           invocationID: failure.invocationID)
        }
        guard info.kind == .directory, info.workingCopyRootURL.map(Self.physicalPath) == physical,
              let repositoryUUID = info.repositoryUUID, let url = info.url,
              lstat(physical, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else {
            throw SvnError(kind: .notAWorkingCopy)
        }
        return (info, Identity(device: metadata.st_dev, inode: metadata.st_ino, repositoryUUID: repositoryUUID, url: url))
    }

    static func physicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func conflictFile(_ raw: String, beside path: RelativePath, root: URL) throws -> URL {
        let relative = try RelativePath(SVNLocalPathResolver(rootURL: root).relativePath(raw))
        guard relative.parent == path.parent else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let physicalRoot = physicalPath(root)
        let file = root.appendingPathComponent(relative.value)
        let parent = file.deletingLastPathComponent()
        var metadata = stat()
        guard SVNPath.contains(physicalPath(parent), under: physicalRoot),
              lstat(file.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        return file
    }

    private struct Identity: Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let repositoryUUID: String
        let url: URL
    }
}
