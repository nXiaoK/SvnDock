import Foundation

extension WorkingCopyEngine {
    public static func checkout(_ request: CheckoutRequest, client: SvnClient,
                                events: @escaping @Sendable (TransferEvent) -> Void = { _ in }) async throws -> URL {
        try await client.checkout(request, events: events)
    }

    public func update(to revision: RevisionSpec, comparisonDirectory: URL? = nil,
                       events: @escaping @Sendable (TransferEvent) -> Void = { _ in }) async throws -> UpdateResult {
        try await withWrite { info in
            let credentials = await self.client.session.credential(for: info.repositoryRootURL)
            guard let comparisonDirectory else {
                return try await self.client.update(to: revision, in: self.copy, credentials: credentials, events: events)
            }
            var target = revision
            if revision == .head, let url = info.url,
               let remote = try? await self.client.repositoryInfo(at: url, directory: self.copy.localPath, credentials: credentials),
               let number = remote.revision {
                target = .number(number)
            }
            let capture = WorkingCopyUpdateCapture(directory: comparisonDirectory, root: self.copy.localPath)
            let candidates = (try? await self.client.updateComparisonPaths(to: target, in: self.copy, credentials: credentials)) ?? []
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
            let status = try await self.targetStatus(targets)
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
            let deletion = try SVNMissingDeletion(executableURL: self.client.executableURL,
                                                   runner: self.client.loggedRunner(workingCopyID: self.copy.id))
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
                    let undo = try SVNAdditionUndo(executableURL: self.client.executableURL,
                                                  runner: self.client.loggedRunner(workingCopyID: self.copy.id))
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

    public func ignore(_ rule: IgnoreRule) async throws {
        try await ignore([rule])
    }

    public func ignore(_ rules: [IgnoreRule]) async throws {
        guard !rules.isEmpty else { return }
        try await withWrite { root in
            let scopes = try rules.map { rule in
                guard let scope = Self.ignoreScope(rule) else { throw SvnError(kind: .changedOnDisk, paths: [rule.path]) }
                return scope
            }
            let targets = Array(Set(scopes.map(\.target)))
            try self.checkBoundary(targets)
            let statuses = try await self.targetStatus(targets)
            let stale = targets.filter { statuses[$0]?.status != .unversioned }
            guard stale.isEmpty else { throw SvnError(kind: .changedOnDisk, paths: stale) }
            let groups = Dictionary(grouping: scopes, by: \.parent)
            let parents = groups.keys.sorted { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }
            _ = try await self.validatedInfos(parents, root: root)
            for parent in parents {
                guard let entries = groups[parent] else { continue }
                let props = try await self.client.properties(of: [parent], in: self.copy, names: ["svn:ignore"])
                let previous = props.first?.value(forProperty: "svn:ignore") ?? ""
                let existing = previous.components(separatedBy: .newlines).filter { !$0.isEmpty }
                var seen = Set(existing)
                let additions = entries.map(\.pattern).filter { seen.insert($0).inserted }
                if !additions.isEmpty {
                    try self.checkBoundary([parent] + entries.map(\.target))
                    _ = try await self.client.run(.setIgnore(path: parent.value, patterns: existing + additions),
                                                  in: self.copy, paths: [parent])
                }
            }
        }
    }

    public func resolve(_ resolution: ConflictResolution) async throws {
        try await withWrite { root in
            let path = resolution.path
            try self.checkBoundary([path])
            let statuses = try await self.targetStatus([path])
            guard let entry = statuses[path], Self.isConflicted(entry) else {
                throw SvnError(kind: .changedOnDisk, paths: [path])
            }
            _ = try await self.validatedInfos([path], root: root)
            let accept: SVNConflictChoice
            switch resolution.choice {
            case let .accept(choice):
                accept = choice
            case let .merged(expected, result):
                guard entry.status == .conflicted, entry.propertyStatus != .conflicted, !entry.isTreeConflicted else {
                    throw SvnError(kind: .changedOnDisk, paths: [path])
                }
                try SafeFileWriter.replace(path, in: self.copy.localPath, expected: expected, with: result)
                accept = .working
            case let .properties(edits):
                guard entry.propertyStatus == .conflicted, entry.status != .conflicted, !entry.isTreeConflicted,
                      !edits.isEmpty else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
                for edit in edits { try await self.client.setProperty(edit, at: path, in: self.copy) }
                accept = .working
            }
            try self.checkBoundary([path])
            _ = try await self.client.run(.resolve(paths: [path.value], accept: accept), in: self.copy, paths: [path])
            let current = try await self.targetStatus([path])
            guard current[path].map(Self.isConflicted) != true else {
                throw SvnError(kind: .conflicted, paths: [path])
            }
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

    private static func isConflicted(_ entry: StatusEntry) -> Bool {
        entry.isTreeConflicted || entry.status == .conflicted || entry.propertyStatus == .conflicted
    }

    private static func topLevel(_ paths: [RelativePath]) -> [RelativePath] {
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

    private static func ignoreScope(_ rule: IgnoreRule) -> (target: RelativePath, parent: RelativePath, pattern: String)? {
        let target: RelativePath
        let isExtension: Bool
        switch rule.scope {
        case .item:
            target = rule.path
            isExtension = false
        case .fileExtension:
            target = rule.path
            isExtension = true
        case .containingDirectory:
            guard let parent = rule.path.parent else { return nil }
            target = parent
            isExtension = false
        }
        guard let parent = target.parent, let leaf = target.value.split(separator: "/").last else { return nil }
        var literal = String(leaf)
        if isExtension {
            guard let dot = literal.lastIndex(of: "."), dot != literal.startIndex else { return nil }
            literal = String(literal[dot...])
            guard literal.count > 1 else { return nil }
        }
        let quoted = literal.map { character -> String in
            switch character {
            case "[", "*", "?": "[\(character)]"
            case "\\": "\\\\"
            default: String(character)
            }
        }.joined()
        return (target, parent, isExtension ? "*" + quoted : quoted)
    }
}
