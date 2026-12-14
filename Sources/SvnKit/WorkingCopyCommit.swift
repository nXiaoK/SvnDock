import Foundation

struct PendingCommit: Sendable {
    let verification: CommitVerificationPlan
    let error: SvnError
    var confirmedRevision: Int?
}

struct CommitVerificationPlan: Sendable {
    let repository: URL
    let previousHead: Int
    let paths: Set<RelativePath>
    let author: String?
}

struct LineEndingPreviewEntry: Sendable {
    let fingerprint: WorkingFileFingerprint
    let revision: Int
    let source: URL
    let properties: SVNPropertyListEntry?
    let convertible: Bool
}

extension WorkingCopyEngine {
    public func commit(_ request: CommitRequest,
                       events: @escaping @Sendable (TransferEvent) -> Void = { _ in }) async -> CommitOutcome {
        do {
            return try await withWrite { root in await self.commitWithinLease(request, root: root, events: events) }
        } catch {
            return .failed(Self.commitError(error, paths: request.paths))
        }
    }

    public func verifyUncertainCommit(_ request: CommitRequest, since base: Int) async -> CommitVerification {
        guard base >= 0 else { return .unknown }
        do {
            return try await withWrite { root in try await self.verifyWithinLease(request, root: root, since: base) }
        } catch {
            return .unknown
        }
    }

    public func recoverLineEndings() async throws -> [LineEndingRecovery] {
        guard let journalDirectory, FileManager.default.fileExists(atPath: journalDirectory.path) else { return [] }
        return try await withWrite { root in try self.lineEndingJournal(for: root)?.recover() ?? [] }
    }

    public func previewLineEndingPreservation(_ paths: [RelativePath]) async throws -> LineEndingPreservationPreview {
        guard !paths.isEmpty else { return .init() }
        return try await lane.withRead {
            _ = try await self.validateRoot()
            return try await self.previewWithinLease(paths)
        }
    }

    private func previewWithinLease(_ paths: [RelativePath]) async throws -> LineEndingPreservationPreview {
        var preview = LineEndingPreservationPreview()
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        for batch in Self.targetBatches(paths) {
            // A mixed-revision checkout can change an individual BASE without changing the root revision.
            // A local property edit can also change value while still reporting the same modified status.
            let infos = try await client.info(at: batch, in: copy)
            let properties = try await lineEndingProperties(batch)
            for info in infos {
                try Task.checkCancellation()
                let path = try RelativePath(resolver.relativePath(info.path))
                guard info.kind == .file, let revision = info.revision, let source = info.url,
                      let fingerprint = try? SafeFileWriter.observe(path, in: copy.localPath, limit: 0).fingerprint
                else { continue }
                let values = properties[path]
                guard Self.isTextFile(values) else { continue }
                let convertible: Bool
                if let cached = lineEndingPreviews[path], cached.fingerprint == fingerprint,
                   cached.revision == revision, cached.source == source, cached.properties == values {
                    convertible = cached.convertible
                } else {
                    guard let edit = try await lineEndingEdit(path) else { continue }
                    guard fingerprint == (try? SafeFileWriter.observe(path, in: copy.localPath, limit: 0).fingerprint)
                    else { continue }
                    convertible = edit.replacement != nil
                    lineEndingPreviews[path] = .init(fingerprint: fingerprint, revision: revision, source: source, properties: values,
                                                     convertible: convertible)
                }
                guard convertible else { continue }
                if values?.value(forProperty: "svn:eol-style") != nil {
                    preview.skipped.insert(path)
                } else {
                    preview.eligible.insert(path)
                }
            }
        }
        return preview
    }

    private func commitWithinLease(_ request: CommitRequest, root: SVNInfo,
                                   events: @escaping @Sendable (TransferEvent) -> Void) async -> CommitOutcome {
        guard !request.paths.isEmpty, !request.message.isEmpty else {
            return .failed(SvnError(kind: .other, paths: request.paths, detail: "empty commit selection or message"))
        }
        if let previous = pendingCommits[request.id] {
            if let revision = previous.confirmedRevision { return .committed(revision: revision) }
            return .uncertain(previous.error)
        }
        let progress = TransferProgress(events: events)
        let journal = lineEndingJournal(for: root)
        var staged: [LineEndingJournal.Entry] = []
        var pending: CommitVerificationPlan?
        let outcome: CommitOutcome
        do {
            guard let repository = root.repositoryRootURL else { throw SvnError(kind: .changedOnDisk) }
            let credentials = await client.session.credential(for: repository)
            var validatedCopy = copy
            validatedCopy.repositoryURL = root.url
            validatedCopy.repositoryUUID = root.repositoryUUID
            let planner = try SVNSelectedCommit(executableURL: client.executableURL, runner: client.loggedRunner(workingCopyID: copy.id))
            let selection = try await planner.prepare(targets: request.paths.map(\.value), in: validatedCopy,
                                                       includingRequiredParents: request.expected == nil)
            let head = try await repositoryHead(repository, credentials: credentials)
            let deletedDirectories = Set(selection.paths.filter { path in
                selection.entries[path]?.status == .deleted && selection.infos[path]?.kind == .directory
            })
            let logPaths = try Set(selection.paths.filter { !Self.hasAncestor($0, in: deletedDirectories) }.map { path in
                guard let item = selection.infos[path]?.url else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
                return try Self.repositoryPath(item, in: repository)
            })
            let knownUsername = await client.session.username(for: repository)
            let fileUsername = repository.isFileURL ? request.author ?? NSUserName() : nil
            pending = CommitVerificationPlan(repository: repository, previousHead: head, paths: logPaths,
                                             author: knownUsername ?? fileUsername ?? request.author)
            if request.keepRepositoryLineEndings {
                let files = selection.paths.filter {
                    selection.entries[$0]?.status == .modified && selection.infos[$0]?.kind == .file
                }
                // Previews are advisory. Read current properties, working bytes and BASE in the write lane.
                for batch in Self.targetBatches(files) {
                    let properties = try await lineEndingProperties(batch)
                    for path in batch {
                        try Task.checkCancellation()
                        guard Self.canPreserveLineEndings(properties[path]),
                              let edit = try await lineEndingEdit(path),
                              let replacement = edit.replacement else { continue }
                        guard let journal else {
                            throw SvnError(kind: .other, paths: [path], detail: "line-ending journal directory is required")
                        }
                        staged.append(try journal.prepare(path: path, original: edit.original, replacement: replacement))
                    }
                }
            }
            _ = try await validateRoot()
            // An external property edit can leave the SVN status at "modified" throughout preparation.
            for batch in Self.targetBatches(staged.map(\.path)) {
                let current = try await lineEndingProperties(batch)
                for path in batch where !Self.canPreserveLineEndings(current[path]) {
                    throw SvnError(kind: .changedOnDisk, paths: [path])
                }
            }
            if let expected = request.expected {
                // Network and line-ending preparation may have taken time since the initial scan.
                let current = try await targetStatus(selection.paths)
                guard expected.count == selection.paths.count else { throw SvnError(kind: .changedOnDisk) }
                for path in selection.paths {
                    guard let entry = current[path], !Self.isConflicted(entry), !entry.isSwitched,
                          entry.isFileExternal != true, expected[path] == CommitChange(entry) else {
                        throw SvnError(kind: .changedOnDisk, paths: [path])
                    }
                }
            }
            try checkBoundary(selection.paths)
            let result = try await client.run(
                .commit(paths: selection.paths.map(\.value), message: request.message, keepLocks: false, depth: .empty),
                in: copy, paths: selection.paths, network: true, credentials: credentials,
                username: fileUsername, onOutput: { progress.consume($0) }
            )
            events(.commitCommandFinished(result.finishedAt))
            progress.finish()
            guard let revision = Self.committedRevision(in: result.process.standardOutputString) else {
                throw SvnError(kind: .changedOnDisk, paths: selection.paths, invocationID: result.id)
            }
            outcome = .committed(revision: revision)
        } catch {
            let failure = Self.commitError(error, paths: request.paths)
            if let pending, progress.transactionStarted && (failure.interrupted || failure.kind == .network) {
                pendingCommits[request.id] = .init(verification: pending, error: failure)
                outcome = .uncertain(failure)
            } else {
                outcome = .failed(failure)
            }
        }
        if let journal {
            for entry in staged.reversed() { events(.lineEndings(journal.restore(entry))) }
        }
        events(.lineEndingsRestored(.now))
        return outcome
    }

    private func verifyWithinLease(_ request: CommitRequest, root: SVNInfo, since base: Int) async throws -> CommitVerification {
        guard let repository = root.repositoryRootURL else { return .unknown }
        let credentials = await client.session.credential(for: repository)
        guard let pending = pendingCommits[request.id],
              Self.sameRepositoryURL(pending.verification.repository, repository) else { return .unknown }
        if let revision = pending.confirmedRevision { return .committed(revision: revision) }
        let expected = pending.verification
        let head = try await repositoryHead(repository, credentials: credentials)
        let previous = max(base, expected.previousHead)
        if head <= previous {
            pendingCommits.removeValue(forKey: request.id)
            return .notCommitted
        }
        guard let author = expected.author else { return .unknown }

        let history = try await client.commitHistory(from: previous + 1, through: head, repository: repository,
                                                     in: copy, credentials: credentials)
        let matches = history.filter { entry in
            guard entry.author == author, entry.message == request.message else { return false }
            let actual = entry.changedPaths.compactMap { change in
                (try? SVNRepositoryPath.validate(change.path)).flatMap { try? RelativePath($0) }
            }
            return actual.count == entry.changedPaths.count && Set(actual) == expected.paths
        }
        if matches.count > 1 { return .unknown }
        if let match = matches.first {
            pendingCommits[request.id]?.confirmedRevision = match.revision
            return .committed(revision: match.revision)
        }
        pendingCommits.removeValue(forKey: request.id)
        return .notCommitted
    }

    private func repositoryHead(_ repository: URL, credentials: SvnCredentials?) async throws -> Int {
        let info = try await client.repositoryInfo(at: repository, directory: copy.localPath, credentials: credentials)
        guard let revision = info.revision else { throw SvnError(kind: .other, detail: "repository revision is missing") }
        return revision
    }

    private func lineEndingProperties(_ paths: [RelativePath]) async throws -> [RelativePath: SVNPropertyListEntry] {
        let entries = try await client.properties(of: paths, in: copy, names: ["svn:eol-style", "svn:mime-type"])
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        var properties: [RelativePath: SVNPropertyListEntry] = [:]
        for entry in entries {
            let path = try RelativePath(resolver.relativePath(entry.path))
            properties[path] = entry
        }
        return properties
    }

    private static func canPreserveLineEndings(_ properties: SVNPropertyListEntry?) -> Bool {
        isTextFile(properties) && properties?.value(forProperty: "svn:eol-style") == nil
    }

    private static func isTextFile(_ properties: SVNPropertyListEntry?) -> Bool {
        properties?.value(forProperty: "svn:mime-type")?.hasPrefix("text/") ?? true
    }

    private func lineEndingEdit(_ path: RelativePath) async throws -> (original: Data, replacement: Data?)? {
        guard let working = try? SafeFileWriter.read(path, in: copy.localPath) else { return nil }
        let base = try await client.baseContent(of: path, in: copy)
        return (working, LineEndingConversion.preserving(base: base, working: working))
    }

    private nonisolated func lineEndingJournal(for root: SVNInfo) -> LineEndingJournal? {
        guard let journalDirectory, let uuid = root.repositoryUUID else { return nil }
        return LineEndingJournal(directory: journalDirectory, workingCopyID: copy.id, repositoryUUID: uuid, root: copy.localPath)
    }

    static func repositoryPath(_ item: URL, in root: URL) throws -> RelativePath {
        try RelativePath(SVNRepositoryPath.validate(SVNRepositoryPath.path(for: item.absoluteString, in: root)))
    }

    func relocateCommitVerification(from source: URL, to destination: URL) {
        pendingCommits = pendingCommits.mapValues { pending in
            let plan = pending.verification
            guard Self.sameRepositoryURL(plan.repository, source) else { return pending }
            return .init(verification: .init(repository: destination, previousHead: plan.previousHead,
                                             paths: plan.paths, author: plan.author),
                         error: pending.error, confirmedRevision: pending.confirmedRevision)
        }
    }

    private static func committedRevision(in output: String) -> Int? {
        output.split(whereSeparator: \.isNewline).reversed().compactMap { line in
            guard line.hasPrefix("Committed revision "), line.hasSuffix(".") else { return nil as Int? }
            return Int(line.dropFirst("Committed revision ".count).dropLast())
        }.first
    }

    private static func commitError(_ error: any Error, paths: [RelativePath]) -> SvnError {
        if let typed = error as? SvnError { return typed }
        if error is CancellationError { return SvnError(kind: .cancelled, paths: paths) }
        let kind: SvnError.Kind = error is SVNSelectedCommitError ? .changedOnDisk : .other
        return SvnError(kind: kind, paths: paths, detail: String(describing: error))
    }
}
