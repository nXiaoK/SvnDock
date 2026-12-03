import Foundation
import SvnKit

public enum ConflictSide: String, CaseIterable, Sendable { case mine, theirs }
public enum ConflictPropertyChoice: String, CaseIterable, Sendable { case mine, theirs, custom }
public enum TreeConflictChoice: String, CaseIterable, Sendable { case keepWorking, takeIncomingDeletion, keepLocalOverIncoming }

public enum OtherConflictContent: Sendable {
    public struct Versions: Sendable {
        public let mine: ComparedFile
        public let theirs: ComparedFile
    }

    public struct Property: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let mine: ComparedProperty.Value?
        public let theirs: ComparedProperty.Value?
    }

    public struct Tree: Sendable {
        public let isPresent: Bool
        public let isScheduledAddition: Bool
        public let allowsIncomingDeletion: Bool
        public let isLocalObstruction: Bool

        public var choices: [TreeConflictChoice] {
            if isLocalObstruction { return [.keepLocalOverIncoming] }
            return allowsIncomingDeletion ? [.keepWorking, .takeIncomingDeletion] : [.keepWorking]
        }
    }

    case binary(Versions)
    case properties([Property])
    case tree(Tree)
    init?(_ source: ConflictSnapshot) {
        switch source {
        case .text(let snapshot), .binary(let snapshot):
            self = .binary(.init(mine: Self.version(snapshot.mine), theirs: Self.version(snapshot.theirs)))
        case .properties(let snapshot):
            self = .properties(snapshot.items.map { .init(name: $0.name, mine: Self.value($0.mine), theirs: Self.value($0.theirs)) })
        case .tree(let snapshot):
            self = .tree(.init(isPresent: snapshot.isPresent, isScheduledAddition: snapshot.isScheduledAddition,
                              allowsIncomingDeletion: snapshot.allowsIncomingDeletion,
                              isLocalObstruction: snapshot.isLocalObstruction))
        case .combined: return nil
        }
    }

    private static func version(_ observation: ConflictFileObservation) -> ComparedFile {
        .init(bytes: observation.bytes, byteCount: observation.fingerprint.size, modifiedAt: observation.fingerprint.modifiedAt)
    }

    private static func value(_ property: SVNProperty?) -> ComparedProperty.Value? {
        property.map { $0.binaryValue.map(ComparedProperty.Value.binary) ?? .text($0.value) }
    }
}

extension ConflictSnapshot {
    var description: ConflictDescription {
        switch self {
        case .text(let snapshot), .binary(let snapshot): snapshot.description
        case .properties(let snapshot): snapshot.description
        case .tree(let snapshot): snapshot.description
        case .combined(let description, _): description
        }
    }
}
