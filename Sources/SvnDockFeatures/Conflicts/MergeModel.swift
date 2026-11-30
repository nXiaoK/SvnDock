import CompareKit
import Foundation
import Observation
import SvnKit

public enum MergeChoice: Sendable, Equatable {
    case mine, theirs, mineThenTheirs, theirsThenMine

    var resolution: MergeDocument.Resolution {
        switch self {
        case .mine: .mine
        case .theirs: .theirs
        case .mineThenTheirs: .mineThenTheirs
        case .theirsThenMine: .theirsThenMine
        }
    }
}

protocol MergeReading: Sendable {
    func readMerge(_ path: ChangePath) async throws -> FileConflictSnapshot
}

extension EngineReader: MergeReading {
    func readMerge(_ path: ChangePath) async throws -> FileConflictSnapshot {
        try await workingCopyEngine().fileConflict(at: RelativePath(path.value))
    }
}

struct TextMergeInput: Sendable {
    let snapshot: FileConflictSnapshot
    let details: ConflictDetails
    let base: TextDocument
    let mine: TextDocument
    let theirs: TextDocument

    init(_ snapshot: FileConflictSnapshot) throws {
        guard snapshot.description.kinds == [.text],
              let mine = snapshot.mine.bytes, let base = snapshot.base.bytes, let theirs = snapshot.theirs.bytes else {
            throw MergeLoadError.unavailable
        }
        self.snapshot = snapshot
        details = ConflictDetails(snapshot.description)
        self.mine = try TextDocument.decode(mine)
        self.base = try TextDocument.decode(base, preferring: self.mine.encoding)
        self.theirs = try TextDocument.decode(theirs, preferring: self.mine.encoding)
    }
}

enum MergeLoadError: Error {
    case unavailable
}

@MainActor
@Observable
public final class MergeModel {
    public struct ScrollRequest: Sendable, Equatable {
        public let id = UUID()
        public let block: Int
    }

    public private(set) var path: ChangePath?
    public private(set) var display: MergeDisplay?
    public private(set) var layoutDisplay: MergeDisplay?
    public private(set) var issue: CopyIssue?
    public private(set) var currentBlock: Int?
    public private(set) var scrollRequest: ScrollRequest?
    public var isPresented: Bool { path != nil }
    public var details: ConflictDetails? { input?.details }
    public var conflictCount: Int { conflicts.count }
    public var resolvedCount: Int { conflictCount - remainingCount }
    public var remainingCount: Int { document?.unresolvedCount ?? 0 }
    public private(set) var automaticCount = 0

    private(set) var input: TextMergeInput?
    private(set) var document: MergeDocument?
    let reader: (any MergeReading)?
    private let activity: CopyActivity
    private let loadTask = LatestTask()
    private let renderTask = LatestTask()
    private var session = UUID()
    private var conflicts: [Int] = []
    private var expanded: Set<Int> = []

    init(reader: (any MergeReading)?, activity: CopyActivity) {
        self.reader = reader
        self.activity = activity
    }

    func open(_ path: ChangePath) {
        guard path != self.path else { return }
        self.path = path
        reload()
    }

    @discardableResult
    public func reload() -> Task<Void, Never>? {
        guard let path, let reader else { return nil }
        clearContent()
        return loadTask.start { [weak self] in
            guard let self else { return }
            do {
                let stop = loadTask.stopper { [weak self] in self?.issue = .init(
                    action: .readConflict, reason: .fileUnavailable, path: path) }
                let snapshot = try await activity.perform(.readConflict, stage: .readingFile, detail: path.value, stop: stop) {
                    try await reader.readMerge(path)
                }
                let text = try await Self.prepare(snapshot, session: session)
                try Task.checkCancellation()
                input = text.0
                document = text.1
                conflicts = text.2
                automaticCount = text.3
                currentBlock = conflicts.first
                scrollRequest = currentBlock.map { .init(block: $0) }
                display = text.4
                layoutDisplay = display
            } catch {
                guard !Task.isCancelled else { return }
                issue = .init(error: error, action: .readConflict, path: path)
            }
        }
    }

    func clearContent() {
        renderTask.cancel()
        issue = nil
        session = UUID()
        input = nil
        document = nil
        display = nil
        currentBlock = nil
        scrollRequest = nil
        conflicts = []
        automaticCount = 0
        expanded = []
    }

    public func close() {
        loadTask.cancel()
        clearContent()
        path = nil
        layoutDisplay = nil
    }

    public func canNavigate(_ offset: Int) -> Bool { neighbor(offset) != nil }

    public func navigate(_ offset: Int) {
        guard let block = neighbor(offset) else { return }
        currentBlock = block
        scrollRequest = .init(block: block)
    }

    private func neighbor(_ offset: Int) -> Int? {
        guard let currentBlock else { return nil }
        if offset < 0 { return conflicts.last { $0 < currentBlock } }
        if offset > 0 { return conflicts.first { $0 > currentBlock } }
        return nil
    }

    public func select(row: Int, of id: UUID) {
        guard let display, display.id == id, row >= 0, row < display.rowCount else { return }
        currentBlock = display.blocks(in: row..<(row + 1)).first?.id
    }

    public func canResolve(_ block: Int?) -> Bool {
        guard let block, let document, document.blocks.indices.contains(block) else { return false }
        if case .conflict = document.blocks[block].kind { return true }
        return false
    }

    public func resolve(_ block: Int? = nil, with choice: MergeChoice) {
        guard let block = block ?? currentBlock, canResolve(block), var document,
              document.blocks[block].resolution != choice.resolution else { return }
        document.resolve(block, with: choice.resolution)
        currentBlock = block
        setDocument(document)
    }

    public func resolveAll(with choice: MergeChoice) {
        guard var document, conflicts.contains(where: { document.blocks[$0].resolution != choice.resolution }) else { return }
        document.resolveAll(with: choice.resolution)
        setDocument(document)
    }

    public func expand(row: Int, of id: UUID) {
        guard let display, display.id == id, row >= 0, row < display.rowCount,
              let block = display.blocks(in: row..<(row + 1)).first, expanded.insert(block.id).inserted else { return }
        render()
    }

    private func setDocument(_ document: MergeDocument) {
        self.document = document
        render()
    }

    private func render() {
        guard let document, let input else { return }
        renderTask.start { [weak self, session, expanded] in
            let display = await Self.makeDisplay(document, input: input, session: session, expanded: expanded)
            guard let self, !Task.isCancelled else { return }
            self.display = display
            layoutDisplay = display
        }
    }

    public func waitForContent() async { await loadTask.wait() }
    public func waitForLayout() async { await renderTask.wait() }

    @concurrent private static func prepare(_ snapshot: FileConflictSnapshot, session: UUID) async throws
        -> (TextMergeInput, MergeDocument, [Int], Int, MergeDisplay) {
        let input = try TextMergeInput(snapshot)
        let document = ThreeWayMerge.merge(base: input.base, mine: input.mine, theirs: input.theirs)
        let conflicts = document.blocks.indices.filter {
            if case .conflict = document.blocks[$0].kind { return true }
            return false
        }
        let automatic = document.blocks.count { [.mineOnly, .theirsOnly, .sameChange].contains($0.kind) }
        let display = MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: session, expanded: [])
        return (input, document, conflicts, automatic, display)
    }

    @concurrent private static func makeDisplay(_ document: MergeDocument, input: TextMergeInput, session: UUID,
                                                expanded: Set<Int>) async -> MergeDisplay {
        MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: session, expanded: expanded)
    }
}
