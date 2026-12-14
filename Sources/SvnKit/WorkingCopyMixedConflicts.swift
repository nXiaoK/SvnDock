import Foundation

extension WorkingCopyEngine {
    struct MixedFileWrite {
        let original: ConflictFileObservation
        let bytes: Data
    }

    func resolveMixedConflict(_ choices: [ConflictResolution.Choice], at path: RelativePath,
                              entry: StatusEntry) async throws {
        let description = try await readConflictDescription(path)
        let changed = SvnError(kind: .changedOnDisk, paths: [path])
        guard description.kinds.count > 1, choices.count == description.kinds.count else { throw changed }
        var remaining = description.kinds
        var file: MixedFileWrite?
        var edits: [ConflictResolution.Property] = []
        var oldProperties: [String: Data] = [:]

        for choice in choices {
            switch choice {
            case let .merged(snapshot, result):
                guard remaining.remove(.text) != nil, snapshot.description == description else { throw changed }
                let current = try await revalidateArtifacts(snapshot, at: path)
                guard current.working == snapshot.working, current.working.bytes != nil else { throw changed }
                file = .init(original: current.working, bytes: result)
            case let .binary(snapshot, side):
                let kind: ConflictDescription.Kind = description.kinds.contains(.text) ? .text : .binary
                guard remaining.remove(kind) != nil, snapshot.description == description else { throw changed }
                let limit = kind == .binary ? Self.conflictPreviewByteLimit : Int.max
                let current = try await revalidateArtifacts(snapshot, at: path, limit: limit)
                guard current.working == snapshot.working else { throw changed }
                let selected = side == .mine ? current.mine : current.theirs
                if selected.path != path {
                    let replacement = try SafeFileWriter.observe(selected.path, in: copy.localPath)
                    let original = try SafeFileWriter.observe(path, in: copy.localPath)
                    guard replacement.fingerprint == selected.fingerprint, let bytes = replacement.bytes,
                          original.fingerprint == current.working.fingerprint else { throw changed }
                    file = .init(original: original, bytes: bytes)
                }
            case let .propertyConflict(snapshot, requested):
                guard remaining.remove(.property) != nil, snapshot.description == description else { throw changed }
                try await validatePropertyEdits(snapshot, edits: requested, at: path)
                oldProperties = snapshot.working
                edits = requested.filter { snapshot.working[$0.name] != $0.bytes }
            case .tree(let snapshot, .keepWorking):
                let current = try observeTreeConflict(description, entry: entry)
                guard remaining.remove(.tree) != nil, snapshot.description == description, snapshot.entry == entry,
                      current.isPresent == snapshot.isPresent, !current.isLocalObstruction else { throw changed }
            default: throw changed
            }
        }
        guard remaining.isEmpty else { throw changed }
        try await applyResolution(description, file: file, edits: edits, oldProperties: oldProperties)
    }

    func applyResolution(_ description: ConflictDescription, file: MixedFileWrite? = nil,
                         edits: [ConflictResolution.Property], oldProperties: [String: Data]) async throws {
        let path = description.path
        var attemptedEdits: [ConflictResolution.Property] = []
        var writtenFile: WorkingFileFingerprint?
        var attemptedMark = false
        do {
            for edit in edits {
                // A cancelled child can have written the property before exiting.
                attemptedEdits.append(edit)
                try await client.setProperty(edit, at: path, in: copy)
            }
            if let file, let original = file.original.bytes {
                writtenFile = try SafeFileWriter.replace(path, in: copy.localPath, expected: original,
                                                         with: file.bytes, fingerprint: file.original.fingerprint)
            }
            guard try await readConflictDescription(path) == description else {
                throw SvnError(kind: .changedOnDisk, paths: [path])
            }
            attemptedMark = true
            if description.kinds == [.property] {
                try await markResolved(path, accepting: .working)
            } else {
                // Mark the prepared working state without choosing a side for any category.
                _ = try await client.run(.markResolvedWorking(path: path.value), in: copy, paths: [path])
                try await verifyResolved(path)
            }
        } catch {
            // Keep the write lease while reconciling even when the caller cancelled the operation.
            let recovery = Task { [attemptedMark, attemptedEdits, writtenFile] in
                if attemptedMark, (try? await verifyResolved(path)) != nil { return true }
                guard (try? await readConflictDescription(path)) == description else { return false }
                if let file, let original = file.original.bytes, let writtenFile {
                    _ = try? SafeFileWriter.replace(path, in: copy.localPath, expected: file.bytes,
                                                     with: original, fingerprint: writtenFile)
                }
                for edit in attemptedEdits.reversed() {
                    guard let current = try? await propertyIndex(at: path, base: false),
                          current[edit.name]?.bytes == edit.bytes else { continue }
                    try? await client.setProperty(.init(name: edit.name, bytes: oldProperties[edit.name]),
                                                  at: path, in: copy)
                }
                return false
            }
            if await recovery.value { return }
            throw error
        }
    }
}
