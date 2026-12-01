import Foundation
import Observation
import SvnKit

public struct ConflictDetails: Sendable, Equatable {
    public enum Kind: Sendable, Hashable { case text, binary, property, tree }
    public enum Operation: String, Sendable, Equatable { case update, merge, switched = "switch" }
    public enum Change: String, Sendable, Equatable {
        case edit, add, delete, replace, missing, obstruction = "obstructed", unversioned
        case movedAway = "moved-away", movedHere = "moved-here"
    }

    public struct Source: Identifiable, Sendable, Equatable {
        public var id: Kind { kind }
        public let kind: Kind
        public let operation: Operation?
        public let localChange: Change?
        public let incomingChange: Change?
        public let baseRevision: Int?
        public let incomingRevision: Int?
    }

    public let path: ChangePath
    public let sources: [Source]

    init(_ description: ConflictDescription) {
        path = ChangePath(description.path.value)
        sources = description.sources.map { source in
            let kind: Kind = switch source.kind {
            case .text: description.kinds.contains(.binary) ? .binary : .text
            case .property: .property
            case .tree: .tree
            }
            return .init(kind: kind, operation: source.operation.flatMap(Operation.init(rawValue:)),
                         localChange: source.reason.flatMap(Change.init(rawValue:)),
                         incomingChange: source.action.flatMap(Change.init(rawValue:)),
                         baseRevision: source.base?.revision, incomingRevision: source.incoming?.revision)
        }
    }
}

protocol ConflictReading: Sendable {
    func readConflict(_ path: ChangePath) async throws -> ConflictDetails
}

extension EngineReader: ConflictReading {
    func readConflict(_ path: ChangePath) async throws -> ConflictDetails {
        try await .init(workingCopyEngine().conflict(at: RelativePath(path.value)))
    }
}

@MainActor
@Observable
public final class ConflictModel {
    public private(set) var path: ChangePath?
    public private(set) var description: ConflictDetails?
    public private(set) var issue: CopyIssue?
    let reader: (any ConflictReading)?
    let activity: CopyActivity
    private let loadTask = LatestTask()

    init(reader: (any ConflictReading)?, activity: CopyActivity) {
        self.reader = reader
        self.activity = activity
    }

    func select(_ path: ChangePath?) {
        guard path != self.path else { return }
        self.path = path
        description = nil
        issue = nil
        if path == nil { loadTask.cancel() }
        else { retry() }
    }

    @discardableResult
    public func retry() -> Task<Void, Never>? {
        guard let path, let reader else { return nil }
        issue = nil
        return loadTask.start { [weak self] in
            guard let self else { return }
            do {
                let stop = loadTask.stopper { [weak self] in self?.issue = .init(
                    action: .readConflict, reason: .fileUnavailable, path: path) }
                let details = try await activity.perform(.readConflict, stage: .readingFile, detail: path.value, stop: stop) {
                    try await reader.readConflict(path)
                }
                try Task.checkCancellation()
                description = details
            } catch {
                guard !Task.isCancelled else { return }
                issue = .init(error: error, action: .readConflict, path: path)
            }
        }
    }

    public func waitForDescription() async { await loadTask.wait() }
}
