import Foundation

struct CommitDraft: Codable, Equatable, Sendable {
    var message = ""
    var excluded: Set<ChangePath> = []
    var includedNoise: Set<ChangePath> = []
    var recentMessages: [String] = []
    var keepRepositoryLineEndings: Bool?

    mutating func recordSuccess(_ message: String, submittedFrom original: String, limit: Int = 20) {
        if self.message == original { self.message = "" }
        recentMessages.removeAll { $0 == message }
        recentMessages.insert(message, at: 0)
        trimRecentMessages(to: limit)
    }

    mutating func trimRecentMessages(to limit: Int) {
        if recentMessages.count > limit { recentMessages.removeLast(recentMessages.count - limit) }
    }
}

public enum CommitBlock: Equatable, Sendable {
    case nothingChecked, missingMessage, operationRunning, scopeUpdating
}

struct CommitScope: Equatable, Sendable {
    var paths: Set<ChangePath> = []
    var requiredParents: Set<ChangePath> = []
    var lineEndingCandidates: Set<ChangePath> = []
    var count: Int { paths.count - requiredParents.count }
}

struct CommitCandidates: Sendable {
    let actual: Set<ChangePath>
    let noise: Set<ChangePath>
    let conflicts: Set<ChangePath>
    private let addedDirectories: Set<ChangePath>
    private let additions: Set<ChangePath>
    private let modifiedFiles: Set<ChangePath>

    init(_ sections: [ChangeSection]) {
        let rows = sections.first { $0.kind == .changes }?.rows ?? []
        let added = rows.filter { $0.status == .added }
        actual = Set(rows.map(\.path))
        modifiedFiles = Set(rows.lazy.filter { $0.status == .modified && !$0.isDirectory }.map(\.path))
        noise = Set(sections.first { $0.kind == .lineEndings }?.rows.map(\.path) ?? [])
        conflicts = Set(sections.first { $0.kind == .conflicts }?.rows.map(\.path) ?? [])
        addedDirectories = Set(added.filter(\.isDirectory).map(\.path))
        additions = Set(added.map(\.path))
    }

    func scope(for draft: CommitDraft) -> CommitScope {
        var paths = actual.subtracting(draft.excluded).union(noise.intersection(draft.includedNoise))
        var required: Set<ChangePath> = []
        for addition in additions.intersection(paths) {
            var ancestor = addition.parent
            while let parent = ancestor, addedDirectories.contains(parent) {
                required.insert(parent)
                ancestor = parent.parent
            }
        }
        paths.formUnion(required)
        return CommitScope(paths: paths, requiredParents: required, lineEndingCandidates: modifiedFiles.intersection(paths))
    }

    func prune(_ draft: inout CommitDraft) {
        draft.excluded = draft.excluded.filter { actual.contains($0) || noise.contains($0) || conflicts.contains($0) }
        draft.includedNoise.formIntersection(noise)
    }

    func eligible(_ paths: Set<ChangePath>) -> Set<ChangePath> {
        paths.filter { actual.contains($0) || noise.contains($0) }
    }

    func shouldInclude(_ paths: Set<ChangePath>, draft: CommitDraft) -> Bool {
        paths.contains { actual.contains($0) ? draft.excluded.contains($0) : !draft.includedNoise.contains($0) }
    }

    func setIncluded(_ included: Bool, paths: Set<ChangePath>, draft: inout CommitDraft) {
        if included {
            draft.excluded.subtract(paths)
            draft.includedNoise.formUnion(paths.intersection(noise))
        } else {
            draft.excluded.formUnion(paths)
            draft.includedNoise.subtract(paths)
        }
    }

    func includeOnly(_ paths: Set<ChangePath>, draft: inout CommitDraft) {
        draft.excluded.formUnion(actual.subtracting(paths))
        draft.excluded.formUnion(draft.includedNoise.subtracting(paths))
        setIncluded(true, paths: paths, draft: &draft)
        draft.includedNoise.formIntersection(paths)
    }
}
