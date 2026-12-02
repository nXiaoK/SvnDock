import Darwin
import Foundation

extension WorkingCopyEngine {
    public func ignore(_ rule: IgnoreRule) async throws {
        try await ignore([rule])
    }

    public func ignore(_ rules: [IgnoreRule]) async throws {
        guard !rules.isEmpty else { return }
        try await withWrite { root in
            let selections = try rules.map(IgnoreSelection.init)
            let wholeItems = Set(selections.filter { !$0.isExtension }.map(\.target))
            // An ignored directory already covers the selected items inside it.
            let relevant = selections.filter { !Self.hasAncestor($0.target, in: wholeItems) }
            let targets = relevant.map(\.target)
            try self.checkBoundary(targets)
            let statuses = try await self.localWriteStatuses(Array(Set(targets)))
            let additions = try relevant.compactMap { selection -> RelativePath? in
                guard let entry = statuses[selection.target], !Self.unsafeToIgnore(entry),
                      entry.status == .ignored || entry.status == selection.expectedStatus else {
                    throw SvnError(kind: .changedOnDisk, paths: [selection.target])
                }
                return entry.status == .added ? selection.target : nil
            }

            let groups = Dictionary(grouping: relevant, by: \.parent)
            let parents = groups.keys.sorted { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }
            try await self.validateIgnoreDirectories(parents, root: root)
            let pending = try await self.validateIgnoreAdditions(additions, root: root)
            let values = try await self.ignoreValues(in: parents, property: .directory)
            // Save the properties first. If a write fails, the additions are
            // still scheduled and already-written rules can be reused on retry.
            for parent in parents {
                let existing = Self.ignorePatterns(in: values[parent] ?? "")
                var seen = Set(existing.map { Data($0.utf8) })
                let new = (groups[parent] ?? []).map(\.pattern).filter { seen.insert(Data($0.utf8)).inserted }
                if !new.isEmpty {
                    try await self.writeIgnorePatterns(existing + new, in: parent, property: .directory)
                }
            }
            try await self.cancelIgnoredAdditions(pending)
        }
    }

    public func ignoreRules(in directory: RelativePath, property: IgnoreProperty) async throws -> String? {
        try await lane.withRead {
            let root = try await self.validateRoot()
            try await self.validateIgnoreDirectories([directory], root: root)
            return try await self.ignoreValues(in: [directory], property: property)[directory]
        }
    }

    public func saveIgnoreRules(_ text: String, replacing expected: String?, in directory: RelativePath,
                                property: IgnoreProperty, cancelPendingAdditions: Bool) async throws {
        try await withWrite { root in
            guard !text.utf8.contains(0) else {
                throw SvnError(kind: .other, paths: [directory], detail: "invalid SVN ignore pattern")
            }
            let patterns = Self.ignorePatterns(in: text)
            let proposed = patterns.isEmpty ? nil : patterns.joined(separator: "\n") + "\n"
            try await self.validateIgnoreDirectories([directory], root: root)
            var pending: [RelativePath] = []
            if cancelPendingAdditions, !patterns.isEmpty {
                let candidates = try await self.matchingIgnoreAdditions(patterns, in: directory, property: property)
                pending = try await self.validateIgnoreAdditions(candidates, root: root)
            }
            let current = try await self.ignoreValues(in: [directory], property: property)[directory].map { Data($0.utf8) }
            let alreadySaved = current == proposed.map { Data($0.utf8) }
            guard alreadySaved || current == expected.map({ Data($0.utf8) }) else {
                throw SvnError(kind: .changedOnDisk, paths: [directory])
            }
            if !alreadySaved {
                try await self.writeIgnorePatterns(patterns, in: directory, property: property)
            }
            try await self.cancelIgnoredAdditions(pending)
        }
    }

    private func ignoreValues(in directories: [RelativePath], property: IgnoreProperty) async throws -> [RelativePath: String] {
        var values: [RelativePath: String] = [:]
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        for batch in Self.targetBatches(directories) {
            let entries = try await client.properties(of: batch, in: copy, names: [property.rawValue], allowingBinaryValues: true)
            for entry in entries {
                guard let value = entry.properties.first else { continue }
                let path = try RelativePath(resolver.relativePath(entry.path))
                let bytes = value.binaryValue ?? Data(value.value.utf8)
                guard !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
                    throw SvnError(kind: .other, paths: [path], detail: "invalid SVN ignore property encoding")
                }
                values[path] = text
            }
        }
        return values
    }

    private func writeIgnorePatterns(_ patterns: [String], in directory: RelativePath, property: IgnoreProperty) async throws {
        try checkBoundary([directory])
        _ = try await client.run(.setIgnore(path: directory.value, patterns: patterns, property: property),
                                 in: copy, paths: [directory])
    }

    private func validateIgnoreDirectories(_ paths: [RelativePath], root: SVNInfo) async throws {
        let infos = try await validatedInfos(paths, root: root)
        let statuses = try await targetStatus(paths, includeUnchanged: true)
        for path in paths {
            guard infos[path]?.kind == .directory, let entry = statuses[path], !Self.unsafeToIgnore(entry),
                  [.normal, .modified, .added].contains(entry.status) else {
                throw SvnError(kind: .changedOnDisk, paths: [path])
            }
        }
    }

    private func matchingIgnoreAdditions(_ patterns: [String], in directory: RelativePath,
                                         property: IgnoreProperty) async throws -> [RelativePath] {
        let entries = try await client.status(in: copy, options: .init(
            ignoreExternals: true, depth: property == .inherited ? .infinity : .immediates, paths: [directory.value]
        )).entries
        let excluded = Set(entries.filter(Self.unsafeToIgnore).compactMap(\.relativePath))
        // SVN's filename globs match UTF-8 bytes, including for '?' and ranges.
        guard let locale = newlocale(LC_CTYPE_MASK | LC_COLLATE_MASK, "C", nil) else {
            throw SvnError(kind: .other, paths: [directory], detail: "cannot initialize filename matching locale")
        }
        let previous = uselocale(locale)
        defer {
            _ = uselocale(previous)
            freelocale(locale)
        }
        return entries.compactMap { entry in
            guard entry.status == .added, let path = entry.relativePath, path != directory, !excluded.contains(path),
                  !Self.hasAncestor(path, in: excluded), let name = path.value.split(separator: "/").last,
                  patterns.contains(where: { fnmatch($0, String(name), 0) == 0 }) else { return nil }
            return path
        }
    }

    private func validateIgnoreAdditions(_ paths: [RelativePath], root: SVNInfo) async throws -> [RelativePath] {
        let targets = Self.topLevel(paths)
        guard !targets.isEmpty else { return [] }
        _ = try await validatedInfos(targets, root: root)
        let undo = try SVNAdditionUndo(executableURL: client.executableURL, runner: client.loggedRunner(workingCopyID: copy.id))
        do {
            _ = try await undo.validatedTargets(targets.map(\.value), in: copy, missingOnly: false)
        } catch is SVNAdditionUndoError {
            throw SvnError(kind: .changedOnDisk, paths: targets)
        }
        return targets
    }

    private func cancelIgnoredAdditions(_ paths: [RelativePath]) async throws {
        guard !paths.isEmpty else { return }
        try checkBoundary(paths)
        _ = try await client.run(.revert(paths: paths.map(\.value), depth: .infinity), in: copy, paths: paths)
    }

    private static func unsafeToIgnore(_ entry: StatusEntry) -> Bool {
        entry.isCopied || entry.isSwitched || entry.status == .external || entry.isFileExternal == true || isConflicted(entry)
    }

    private static func ignorePatterns(in text: String) -> [String] {
        text.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 }).map { String(decoding: $0, as: UTF8.self) }
    }
}

private struct IgnoreSelection {
    let target: RelativePath
    let parent: RelativePath
    let isExtension: Bool
    let pattern: String
    let expectedStatus: SVNStatus

    init(_ rule: IgnoreRule) throws {
        let invalid = SvnError(kind: .changedOnDisk, paths: [rule.path])
        guard let target = rule.scope == .containingDirectory ? rule.path.parent : rule.path,
              let parent = target.parent, let leaf = target.value.split(separator: "/").last,
              !leaf.utf8.contains(where: { $0 == 10 || $0 == 13 }) else { throw invalid }
        var literal = leaf
        let isExtension = rule.scope == .fileExtension
        if isExtension {
            guard let dot = literal.lastIndex(of: "."), dot != literal.startIndex else { throw invalid }
            literal = literal[dot...]
            guard literal.count > 1 else { throw invalid }
        }
        let quoted = literal.map { character -> String in
            switch character {
            case "[", "*", "?": "[\(character)]"
            case "\\": "\\\\"
            default: String(character)
            }
        }.joined()
        self.target = target
        self.parent = parent
        self.isExtension = isExtension
        pattern = isExtension ? "*" + quoted : quoted
        expectedStatus = rule.cancelsAddition ? .added : .unversioned
    }
}
