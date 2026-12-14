import Foundation

extension WorkingCopyEngine {
    public static func checkout(_ request: CheckoutRequest, client: SvnClient,
                                events: @escaping @Sendable (TransferEvent) -> Void = { _ in }) async throws -> URL {
        try await client.checkout(request, events: events)
    }

    public func listRemoteChildren(at subpath: String? = nil) async throws
        -> (entries: [SVNListEntry], checkedOut: Set<String>, partial: Set<String>) {
        let validatedSubpath: String?
        if let subpath, !subpath.isEmpty {
            validatedSubpath = try SVNCheckout.validatedChildNames([subpath]).first
        } else {
            validatedSubpath = nil
        }
        return try await lane.withRead {
            let info = try await self.validateRoot()
            guard var url = info.url else { throw SvnError(kind: .pathNotFound) }
            if let validatedSubpath {
                for segment in validatedSubpath.split(separator: "/") {
                    url = url.appendingPathComponent(String(segment), isDirectory: true)
                }
            }
            let entries = try await self.client.listChildren(at: url, revision: .head)
            let localDir = validatedSubpath.map { self.copy.localPath.appendingPathComponent($0) } ?? self.copy.localPath
            var checkedOut: Set<String> = []
            var partial: Set<String> = []
            if FileManager.default.fileExists(atPath: localDir.path) {
                let localInfos = try await self.client.immediateChildrenInfo(in: self.copy, at: validatedSubpath)
                let root = Self.physicalPath(self.copy.localPath) + "/"
                let rawRoot = self.copy.localPath.standardizedFileURL.path + "/"
                let prefix = validatedSubpath.map { $0 + "/" } ?? ""
                for item in localInfos {
                    let depth = item.depth?.lowercased()
                    if depth == "exclude" { continue }
                    let relative: String
                    if item.path.hasPrefix(root) {
                        relative = String(item.path.dropFirst(root.count))
                    } else if item.path.hasPrefix(rawRoot) {
                        relative = String(item.path.dropFirst(rawRoot.count))
                    } else {
                        relative = item.path
                    }
                    guard !relative.isEmpty, relative != ".", relative != validatedSubpath else { continue }
                    if !prefix.isEmpty {
                        guard relative.hasPrefix(prefix) else { continue }
                        let remainder = relative.dropFirst(prefix.count)
                        guard !remainder.isEmpty, !remainder.contains("/") else { continue }
                    } else if relative.contains("/") {
                        continue
                    }
                    if item.kind == .directory, let depth, depth != "infinity" {
                        partial.insert(relative)
                    } else {
                        checkedOut.insert(relative)
                    }
                }
            }
            return (entries, checkedOut, partial)
        }
    }

    public func updateSparseChildren(include: [String], exclude: [String],
                                     events: @escaping @Sendable (TransferEvent) -> Void = { _ in }) async throws -> UpdateResult {
        let toInclude = try SVNCheckout.validatedChildNames(include)
        let toExclude = try SVNCheckout.validatedChildNames(exclude)
        guard !toInclude.isEmpty || !toExclude.isEmpty else { return UpdateResult(revision: nil, items: []) }
        return try await withWrite { info in
            for name in toExclude {
                let target = try RelativePath(name)
                try self.checkBoundary([target])
                let statuses = try await self.client.status(
                    in: self.copy,
                    options: SVNStatusOptions(showRemoteUpdates: false, includeIgnored: true, paths: [target.value])
                )
                if !statuses.entries.isEmpty {
                    throw SvnError(kind: .changedOnDisk, paths: [target],
                                   detail: "「\(name)」包含未提交的本地修改或未纳管文件，请先提交、还原或清理后再排除。")
                }
            }
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            return try await self.client.updateSparseChildren(include: toInclude, exclude: toExclude,
                                                              in: self.copy, credentials: credentials, events: events)
        }
    }

    /// Pins `revision` to a number and asks the repository which paths an update to it will change.
    public func planUpdate(to revision: RevisionSpec) async throws -> UpdatePlan {
        try await lane.withRead {
            try await self.updatePlan(to: revision, info: try await self.validateRoot())
        }
    }

    private func updatePlan(to revision: RevisionSpec, info: SVNInfo) async throws -> UpdatePlan {
        let credentials = await self.client.session.credential(for: info.repositoryRootURL)
        var target = revision
        if revision == .head, let url = info.url,
           let remote = try? await self.client.repositoryInfo(at: url, directory: self.copy.localPath, credentials: credentials),
           let number = remote.revision {
            target = .number(number)
        }
        try Task.checkCancellation()
        let paths = try? await self.client.updateComparisonPaths(to: target, in: self.copy, credentials: credentials)
        try Task.checkCancellation()
        // A root-only summary can be spurious. Check HEAD for actual incoming changes in that case.
        let checkRemote = revision == .head && paths == [.root]
        guard target != .head, paths?.isEmpty == true || checkRemote else {
            return .init(revision: target, paths: paths, changesNothing: false)
        }
        // Even an empty repository diff can restore missing files. Check the current working copy
        // before skipping its snapshot, reusing the remote status call when one is needed.
        let status = try? await client.scanStatus(in: copy, options: .init(showRemoteUpdates: checkRemote, ignoreExternals: true),
                                                  credentials: checkRemote ? credentials : nil)
        try Task.checkCancellation()
        let changesNothing = status?.entries.contains {
            $0.status == .missing || $0.status == .incomplete || $0.hasIncomingChange
        } == false
        return .init(revision: target, paths: paths, changesNothing: changesNothing)
    }

    /// A `plan` read for the same revision replaces the prediction this update would otherwise repeat.
    public func update(to revision: RevisionSpec, comparisonDirectory: URL? = nil, following plan: UpdatePlan? = nil,
                       events: @escaping @Sendable (TransferEvent) -> Void = { _ in }) async throws -> UpdateResult {
        try await withWrite { info in
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            guard let comparisonDirectory else {
                return try await self.client.update(to: plan?.revision ?? revision, in: self.copy, credentials: credentials,
                                                    events: events)
            }
            let plan = if let plan { plan } else { try await self.updatePlan(to: revision, info: info) }
            let target = plan.revision
            let capture = WorkingCopyUpdateCapture(directory: comparisonDirectory, root: self.copy.localPath)
            let candidates = plan.paths ?? []
            let before = (try? capture.prepare(paths: candidates)) ?? [:]
            try Task.checkCancellation()
            let result = try await self.client.update(to: target, in: self.copy, credentials: credentials, events: events)
            // After SVN succeeds, finish the result even if cancellation arrived while it exited.
            return capture.finish(result, before: before)
        }
    }

    public func reverseMerge(revision: Int, expectedPaths: [RelativePath] = []) async throws -> UpdateResult {
        try await withWrite { info in
            guard let url = info.url else { throw SvnError(kind: .changedOnDisk) }
            try self.checkBoundary(expectedPaths)
            let states = try await self.targetStatus(expectedPaths, includeUnchanged: true)
            guard states.values.allSatisfy({ !$0.isSwitched && $0.isFileExternal != true }) else {
                throw SvnError(kind: .changedOnDisk, paths: expectedPaths)
            }
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            try self.checkBoundary(expectedPaths)
            let result = try await self.client.reverseMerge(revision, from: url, in: self.copy, credentials: credentials, events: { _ in })
            let reported = Set(result.items.lazy.filter { $0.action == .conflicted }.map(\.path))
            let remaining = try await self.targetStatus(expectedPaths).values.filter(Self.isConflicted)
            let additional = remaining.compactMap(\.relativePath).filter { !reported.contains($0) }
                .map { UpdateResult.Item(path: $0, action: .conflicted) }
            return .init(revision: result.revision, items: result.items + additional, comparisons: result.comparisons)
        }
    }

    public func cleanup() async throws {
        try await withWrite { _ in _ = try await self.client.run(.cleanup, in: self.copy) }
    }

    public func add(_ paths: [RelativePath]) async throws {
        guard !paths.isEmpty else { return }
        try await withWrite { root in
            let targets = Self.topLevel(paths)
            try self.checkBoundary(targets)
            let status = try await self.localWriteStatuses(targets)
            for target in targets {
                guard status[target]?.status == .unversioned, let parent = target.parent else {
                    throw SvnError(kind: .changedOnDisk, paths: [target])
                }
                try await self.validateEnclosingVersionedDirectory(parent, root: root)
            }
            try self.checkBoundary(targets)
            _ = try await self.client.run(.add(paths: targets.map(\.value), parents: true, force: false, depth: nil),
                                          in: self.copy, paths: targets)
        }
    }

    public func scheduleDelete(_ paths: [RelativePath]) async throws {
        guard !paths.isEmpty else { return }
        try await withWrite { _ in
            let client = await self.client
            let deletion = try SVNMissingDeletion(executableURL: client.executableURL,
                                                   runner: client.loggedRunner(workingCopyID: self.copy.id))
            do {
                try await deletion.run(targets: paths.map(\.value), in: self.copy)
            } catch is SVNMissingDeletionError {
                throw SvnError(kind: .changedOnDisk, paths: paths)
            }
        }
    }

    public func revert(_ plan: RevertPlan) async throws {
        guard !plan.paths.isEmpty else { return }
        try await withWrite { root in
            let paths = Array(Set(plan.paths))
            let statuses = try await self.targetStatus(paths)
            let infos = try await self.validatedInfos(paths, root: root)
            var recursive: [RelativePath] = []
            var shallow: [RelativePath] = []
            for path in paths {
                guard let entry = statuses[path], let info = infos[path],
                      entry.hasLocalChanges && !Self.isConflicted(entry),
                      entry.status != .unversioned && entry.status != .ignored,
                      plan.expected[path].map({ $0 == entry.status }) != false else {
                    throw SvnError(kind: .changedOnDisk, paths: [path])
                }
                if info.schedule == "add" {
                    let client = await self.client
                    let undo = try SVNAdditionUndo(executableURL: client.executableURL,
                                                   runner: client.loggedRunner(workingCopyID: self.copy.id))
                    do {
                        _ = try await undo.validatedTargets([path.value], in: self.copy, missingOnly: entry.status == .missing)
                    } catch is SVNAdditionUndoError {
                        throw SvnError(kind: .changedOnDisk, paths: [path])
                    }
                    recursive.append(path)
                } else if info.kind == .directory && (entry.status == .missing || entry.status == .deleted) {
                    recursive.append(path)
                } else {
                    shallow.append(path)
                }
            }
            let roots = Self.topLevel(recursive)
            let rootSet = Set(roots)
            let shallowTargets = shallow.filter { !Self.hasAncestor($0, in: rootSet) }
            for (targets, depth) in [(roots, SVNDepth.infinity), (shallowTargets, SVNDepth.empty)] where !targets.isEmpty {
                try self.checkBoundary(targets)
                _ = try await self.client.run(.revert(paths: targets.map(\.value), depth: depth),
                                              in: self.copy, paths: targets)
            }
        }
    }

    public func revertHunk(_ edit: WorkingFileEdit) async throws -> UndoToken {
        try await withWrite { root in
            let selected = try await self.targetStatus([edit.path])
            guard let entry = selected[edit.path], entry.status == .modified, !Self.isConflicted(entry),
                  edit.range.lowerBound >= 0, edit.range.upperBound <= edit.expected.count else {
                throw SvnError(kind: .changedOnDisk, paths: [edit.path])
            }
            _ = try await self.validatedInfos([edit.path], root: root)
            var replacement = edit.expected
            replacement.replaceSubrange(edit.range, with: edit.replacement)
            let fingerprint = try SafeFileWriter.replace(edit.path, in: self.copy.localPath, expected: edit.expected,
                                                         with: replacement, fingerprint: edit.fingerprint)
            return UndoToken(workingCopyID: self.copy.id, path: edit.path, expected: replacement,
                             original: edit.expected, fingerprint: fingerprint)
        }
    }

    public func undo(_ token: UndoToken) async throws {
        try await withWrite { root in
            guard token.workingCopyID == self.copy.id else { throw SvnError(kind: .changedOnDisk, paths: [token.path]) }
            let status = try await self.targetStatus([token.path])
            guard status[token.path].map(Self.isConflicted) != true else {
                throw SvnError(kind: .changedOnDisk, paths: [token.path])
            }
            _ = try await self.validatedInfos([token.path], root: root)
            try SafeFileWriter.replace(token.path, in: self.copy.localPath, expected: token.expected, with: token.original,
                                       fingerprint: token.fingerprint)
        }
    }

    func withWrite<Value: Sendable>(_ operation: @Sendable (SVNInfo) async throws -> Value) async throws -> Value {
        do {
            return try await lane.withWrite {
                let root = try await self.validateRoot()
                return try await self.performWrite(root, operation: operation)
            }
        } catch is CancellationError {
            throw SvnError(kind: .cancelled)
        }
    }

    private func performWrite<Value: Sendable>(_ root: SVNInfo,
                                                operation: @Sendable (SVNInfo) async throws -> Value) async throws -> Value {
        defer { observedStatus = nil }
        return try await operation(root)
    }

    func targetStatus(_ paths: [RelativePath], includeUnchanged: Bool = false) async throws -> [RelativePath: StatusEntry] {
        var result: [RelativePath: StatusEntry] = [:]
        for batch in Self.targetBatches(paths) {
            let snapshot = try await client.status(in: copy, options: .init(includeIgnored: true,
                                                                           includeUnchanged: includeUnchanged, ignoreExternals: true,
                                                                           depth: .empty, paths: batch.map(\.value)))
            for entry in snapshot.entries {
                if let path = entry.relativePath { result[path] = entry }
            }
        }
        return result
    }

    func localWriteStatuses(_ paths: [RelativePath]) async throws -> [RelativePath: StatusEntry] {
        let targets = Set(paths)
        var artifacts: Set<RelativePath> = []
        var statuses: [RelativePath: StatusEntry] = [:]
        for (index, batch) in Self.targetBatches(paths).enumerated() {
            // The first status invocation also finds the victims. Explicit targets still cover
            // files inside unversioned directories, which a root scan does not descend into.
            let arguments = (index == 0 ? [.root] + batch : batch).map(\.value)
            let snapshot = try await client.status(in: copy, options: .init(
                includeIgnored: true, ignoreExternals: true, depth: index == 0 ? nil : .empty, paths: arguments))
            if index == 0 { artifacts = try await conflictArtifactPaths(in: snapshot.entries) }
            for entry in snapshot.entries {
                if let path = entry.relativePath, targets.contains(path) { statuses[path] = entry }
            }
        }
        let rejected = targets.intersection(artifacts)
        guard rejected.isEmpty else { throw SvnError(kind: .changedOnDisk, paths: Array(rejected)) }
        return statuses
    }

    func validatedInfos(_ paths: [RelativePath], root: SVNInfo) async throws -> [RelativePath: SVNInfo] {
        guard !paths.isEmpty else { return [:] }
        try checkBoundary(paths)
        let infos = try await client.info(at: paths, in: copy)
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        let indexed = try Dictionary(infos.map { info in (try RelativePath(resolver.relativePath(info.path)), info) },
                                     uniquingKeysWith: { first, _ in first })
        for path in paths {
            guard let info = indexed[path] else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            try validateOwnership(info, of: path, root: root)
        }
        return indexed
    }

    private func validateEnclosingVersionedDirectory(_ path: RelativePath, root: SVNInfo) async throws {
        var candidate: RelativePath? = path
        while let current = candidate {
            let infos: [SVNInfo]
            do {
                infos = try await client.info(at: [current], in: copy)
            } catch let error where error.kind == .pathNotFound || error.codes.contains(200009) {
                candidate = current.parent
                continue
            }
            guard let info = infos.first, info.kind == .directory else {
                throw SvnError(kind: .changedOnDisk, paths: [path])
            }
            try validateOwnership(info, of: current, root: root)
            return
        }
        throw SvnError(kind: .changedOnDisk, paths: [path])
    }

    private func validateOwnership(_ info: SVNInfo, of path: RelativePath, root: SVNInfo) throws {
        guard let url = root.url, let reported = info.url, root.repositoryUUID == info.repositoryUUID,
              info.workingCopyRootURL.map(Self.physicalPath) == Self.physicalPath(copy.localPath) else {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
        let expected = try RepositoryTarget(repositoryRoot: url, path: path, revision: .head).url
        guard Self.sameRepositoryURL(reported, expected) else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
    }

    static func sameRepositoryURL(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme == rhs.scheme && lhs.host == rhs.host && lhs.port == rhs.port
            && lhs.path.utf8.elementsEqual(rhs.path.utf8)
    }

    nonisolated func checkBoundary(_ paths: [RelativePath]) throws {
        let root = Self.physicalPath(copy.localPath)
        for path in paths {
            let value = copy.localPath.appendingPathComponent(path.value)
            let parent = path == .root ? copy.localPath : value.deletingLastPathComponent()
            guard SVNPath.contains(Self.physicalPath(parent), under: root),
                  SVNPath.contains(Self.physicalPath(value), under: root) else {
                throw SvnError(kind: .changedOnDisk, paths: [path])
            }
        }
    }

    static func isConflicted(_ entry: StatusEntry) -> Bool {
        entry.isTreeConflicted || entry.status == .conflicted || entry.propertyStatus == .conflicted
    }

    static func topLevel(_ paths: [RelativePath]) -> [RelativePath] {
        let unique = Set(paths)
        return unique.filter { !hasAncestor($0, in: unique) }.sorted { $0.value < $1.value }
    }

    static func hasAncestor(_ path: RelativePath, in paths: Set<RelativePath>) -> Bool {
        var ancestor = path.parent
        while let current = ancestor {
            if paths.contains(current) { return true }
            ancestor = current.parent
        }
        return false
    }
}
