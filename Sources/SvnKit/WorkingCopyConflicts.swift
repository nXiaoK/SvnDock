import Foundation

extension WorkingCopyEngine {
    func conflictArtifactPaths(in entries: [StatusEntry]) async throws -> Set<RelativePath> {
        let victims = Set(entries.lazy.filter {
            $0.isFileExternal != true && ($0.status == .conflicted || $0.propertyStatus == .conflicted)
        }.compactMap(\.relativePath))
        guard !victims.isEmpty else { return [] }
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        let root = Self.physicalPath(copy.localPath)
        var artifacts: Set<RelativePath> = []
        for batch in Self.targetBatches(victims.sorted { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }) {
            for info in try await client.info(at: batch, in: copy)
                where info.workingCopyRootURL.map(Self.physicalPath) == root {
                for raw in [info.conflictBasePath, info.conflictMinePath ?? info.textConflictFiles?.minePath,
                            info.conflictTheirsPath, info.propertyConflictPath].compactMap({ $0 }) {
                    if let path = try? RelativePath(resolver.relativePath(raw)), path != .root, !victims.contains(path) {
                        artifacts.insert(path)
                    }
                }
            }
        }
        return artifacts
    }

    public func resolve(_ resolution: ConflictResolution) async throws {
        try await withWrite { root in try await self.resolveInLane(resolution, root: root) }
    }

    private func resolveInLane(_ resolution: ConflictResolution, root: SVNInfo) async throws {
        let path = resolution.path
        try checkBoundary([path])
        let entry = try await targetStatus([path])[path]
        if case .finishMerge(let receipt) = resolution.choice {
            try await finishMerge(receipt, at: path, root: root, entry: entry)
            return
        }
        guard let entry, Self.isConflicted(entry) else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        _ = try await validatedInfos([path], root: root)
        switch resolution.choice {
        case let .accept(choice):
            let kinds = [entry.status == .conflicted, entry.propertyStatus == .conflicted, entry.isTreeConflicted]
            guard kinds.filter({ $0 }).count == 1 else { throw SvnError(kind: .conflicted, paths: [path]) }
            try await markResolved(path, accepting: choice)
        case let .merged(snapshot, result):
            guard Self.hasOnlyFileConflict(entry) else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            try await saveMerge(snapshot, result: result, at: path)
        case let .properties(edits):
            guard entry.propertyStatus == .conflicted, entry.status != .conflicted, !entry.isTreeConflicted,
                  !edits.isEmpty else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            let description = try await readConflictDescription(path)
            let working = try await propertyIndex(at: path, base: false).mapValues(\.bytes)
            try await applyResolution(description, edits: edits, oldProperties: working)
        case let .binary(snapshot, side):
            guard Self.hasOnlyFileConflict(entry), snapshot.description.path == path,
                  snapshot.description.kinds == [.binary] || snapshot.description.kinds == [.text]
            else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            let limit = snapshot.description.kinds == [.binary] ? Self.conflictPreviewByteLimit : .max
            let current = try await revalidateArtifacts(snapshot, at: path, limit: limit)
            guard current.working == snapshot.working else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            try await markResolved(path, accepting: side == .mine ? .mineFull : .theirsFull)
        case let .propertyConflict(snapshot, edits):
            try await resolveProperties(snapshot, edits: edits, at: path, entry: entry)
        case let .tree(snapshot, choice):
            try await resolveTree(snapshot, choice: choice, at: path, entry: entry)
        case let .combined(choices):
            try await resolveMixedConflict(choices, at: path, entry: entry)
        case .finishMerge:
            break
        }
    }

    private static func hasOnlyFileConflict(_ entry: StatusEntry) -> Bool {
        entry.status == .conflicted && entry.propertyStatus != .conflicted && !entry.isTreeConflicted
    }

    private func saveMerge(_ snapshot: FileConflictSnapshot, result: Data, at path: RelativePath) async throws {
        guard snapshot.description.path == path, snapshot.description.kinds == [.text],
              let expected = snapshot.working.bytes else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let current = try await revalidateArtifacts(snapshot, at: path)
        guard current.working == snapshot.working else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let fingerprint = try SafeFileWriter.replace(path, in: copy.localPath, expected: expected, with: result,
                                                     fingerprint: snapshot.working.fingerprint)
        let receipt = MergeWriteReceipt(original: snapshot, written: .init(path: path, bytes: result, fingerprint: fingerprint))
        do {
            try await markResolved(path, accepting: .working)
        } catch {
            throw MergeMarkFailure(receipt: receipt, cause: error)
        }
    }

    private func finishMerge(_ receipt: MergeWriteReceipt, at path: RelativePath, root: SVNInfo,
                             entry: StatusEntry?) async throws {
        do {
            guard receipt.written.path == path else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            if let entry, Self.isConflicted(entry) {
                guard Self.hasOnlyFileConflict(entry) else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
                _ = try await validatedInfos([path], root: root)
                let current = try await revalidateArtifacts(receipt.original, at: path)
                guard current.working == receipt.written else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
                try await markResolved(path, accepting: .working)
            } else {
                // A previous mark may have succeeded before status verification failed.
                guard try SafeFileWriter.observe(path, in: copy.localPath) == receipt.written
                else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            }
        } catch {
            throw MergeMarkFailure(receipt: receipt, cause: error)
        }
    }

    func revalidateArtifacts(_ snapshot: FileConflictSnapshot, at path: RelativePath,
                                     limit: Int = .max) async throws -> FileConflictSnapshot {
        let description = try await readConflictDescription(path)
        guard snapshot.description == description else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let current = try observeFileConflict(description, byteLimit: limit)
        guard current.base == snapshot.base, current.mine == snapshot.mine, current.theirs == snapshot.theirs
        else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        return current
    }

    func markResolved(_ path: RelativePath, accepting choice: SVNConflictChoice) async throws {
        try checkBoundary([path])
        _ = try await client.run(.resolve(paths: [path.value], accept: choice), in: copy, paths: [path])
        try await verifyResolved(path)
    }

    func verifyResolved(_ path: RelativePath) async throws {
        let current = try await targetStatus([path])
        guard current[path].map(Self.isConflicted) != true else { throw SvnError(kind: .conflicted, paths: [path]) }
    }

    private func resolveProperties(_ snapshot: PropertyConflictSnapshot, edits: [ConflictResolution.Property],
                                   at path: RelativePath, entry: StatusEntry) async throws {
        guard entry.propertyStatus == .conflicted, entry.status != .conflicted, !entry.isTreeConflicted,
              try await readConflictDescription(path) == snapshot.description
        else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        try await validatePropertyEdits(snapshot, edits: edits, at: path)
        let changes = edits.filter { snapshot.working[$0.name] != $0.bytes }
        try await applyResolution(snapshot.description, edits: changes, oldProperties: snapshot.working)
    }

    func validatePropertyEdits(_ snapshot: PropertyConflictSnapshot, edits: [ConflictResolution.Property],
                               at path: RelativePath) async throws {
        guard edits.count == snapshot.items.count, Set(edits.map(\.name)) == Set(snapshot.items.map(\.name)),
              try await propertyIndex(at: path, base: false).mapValues(\.bytes) == snapshot.working
        else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        if let artifact = snapshot.description.propertyArtifact,
           try observeConflictArtifact(artifact, limit: Self.conflictPreviewByteLimit) != snapshot.artifact {
            throw SvnError(kind: .changedOnDisk, paths: [path])
        }
    }

    private func resolveTree(_ snapshot: TreeConflictSnapshot, choice: ConflictResolution.TreeStrategy,
                             at path: RelativePath, entry: StatusEntry) async throws {
        let description = try await readConflictDescription(path)
        guard entry == snapshot.entry, snapshot.description == description, description.kinds == [.tree]
        else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        let current = try observeTreeConflict(description, entry: entry)
        guard current.isPresent == snapshot.isPresent else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        switch choice {
        case .keepWorking:
            guard !current.isLocalObstruction else { throw SvnError(kind: .conflicted, paths: [path]) }
            try await markResolved(path, accepting: .working)
        case .keepLocalOverIncoming:
            guard snapshot.isLocalObstruction, current.isLocalObstruction
            else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            try await keepLocalOverIncoming(path)
        case .acceptIncomingDeletion:
            guard let file = snapshot.removableFile, current.removableFile == file
            else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
            _ = try await client.run(.revert(paths: [path.value], depth: .empty), in: copy, paths: [path])
            try await verifyResolved(path)
            guard !FileManager.default.fileExists(atPath: copy.localPath.appendingPathComponent(path.value).path)
            else { throw SvnError(kind: .changedOnDisk, paths: [path]) }
        }
    }
}
