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
    public enum Mode: Sendable, CaseIterable { case blocks, free }
    public enum Confirmation: Sendable, Equatable { case leaveFreeEditing, close }

    public struct BlockEdit: Equatable, Sendable {
        public let block: Int
        public fileprivate(set) var text: String
        fileprivate let original: String
    }

    public struct FreeEdit: Sendable {
        public let mine: String
        public let theirs: String
        public fileprivate(set) var result: String
        fileprivate let original: String
    }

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
    public private(set) var mode: Mode = .blocks
    public private(set) var blockEdit: BlockEdit?
    public private(set) var freeEdit: FreeEdit?
    public private(set) var confirmation: Confirmation?
    public var isPresented: Bool { path != nil }
    public var details: ConflictDetails? { input?.details }
    public var conflictCount: Int { conflicts.count }
    public var resolvedCount: Int { conflictCount - remainingCount }
    public var remainingCount: Int { document?.unresolvedCount ?? 0 }
    public private(set) var automaticCount = 0
    public var canChooseBlocks: Bool { mode == .blocks && blockEdit == nil && display != nil }
    public var hasConflictMarkers: Bool { freeEdit.map { Self.containsConflictMarkers($0.result) } ?? false }
    public var hasUnsavedDecisions: Bool {
        document?.blocks.contains { $0.resolution != nil } == true
            || blockEdit.map { !$0.text.utf8.elementsEqual($0.original.utf8) } == true
            || hasFreeEdits
    }
    public var undoManager: UndoManager { mode == .free ? freeUndo : blockUndo }

    private(set) var input: TextMergeInput?
    private(set) var document: MergeDocument?
    let reader: (any MergeReading)?
    private let activity: CopyActivity
    private let loadTask = LatestTask()
    private let renderTask = LatestTask()
    private let editorTask = LatestTask()
    private let blockUndo = makeUndoManager()
    private let freeUndo = makeUndoManager()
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
        editorTask.cancel()
        blockUndo.removeAllActions()
        freeUndo.removeAllActions()
        mode = .blocks
        blockEdit = nil
        freeEdit = nil
        confirmation = nil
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

    func close() {
        loadTask.cancel()
        clearContent()
        path = nil
        layoutDisplay = nil
    }

    public func requestClose() {
        if hasUnsavedDecisions { confirmation = .close }
        else { close() }
    }

    public func cancelConfirmation() { confirmation = nil }

    public func confirmDiscard() {
        let action = confirmation
        confirmation = nil
        switch action {
        case .leaveFreeEditing: leaveFreeEditing()
        case .close: close()
        case nil: break
        }
    }

    public func canNavigate(_ offset: Int) -> Bool { neighbor(offset) != nil }

    public func navigate(_ offset: Int) {
        guard let block = neighbor(offset) else { return }
        currentBlock = block
        scrollRequest = .init(block: block)
    }

    private func neighbor(_ offset: Int) -> Int? {
        guard canChooseBlocks, let currentBlock else { return nil }
        if offset < 0 { return conflicts.last { $0 < currentBlock } }
        if offset > 0 { return conflicts.first { $0 > currentBlock } }
        return nil
    }

    public func select(row: Int, of id: UUID) {
        guard canChooseBlocks, let display, display.id == id, row >= 0, row < display.rowCount else { return }
        currentBlock = display.blocks(in: row..<(row + 1)).first?.id
    }

    public func canResolve(_ block: Int?) -> Bool {
        guard canChooseBlocks, let block, let document, document.blocks.indices.contains(block) else { return false }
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
        guard canChooseBlocks, var document, conflicts.contains(where: { document.blocks[$0].resolution != choice.resolution })
        else { return }
        document.resolveAll(with: choice.resolution)
        setDocument(document)
    }

    public func expand(row: Int, of id: UUID) {
        guard let display, display.id == id, row >= 0, row < display.rowCount,
              let block = display.blocks(in: row..<(row + 1)).first, expanded.insert(block.id).inserted else { return }
        render()
    }

    public func editBlock(_ index: Int? = nil) {
        guard canChooseBlocks, let document, let index = index ?? currentBlock, document.blocks.indices.contains(index) else { return }
        let original = document.resultLines(in: index).joined(separator: "\n")
        currentBlock = index
        blockEdit = .init(block: index, text: original, original: original)
        scrollRequest = .init(block: index)
        render()
    }

    public func setBlockText(_ text: String) {
        guard let previous = blockEdit?.text, !previous.utf8.elementsEqual(text.utf8) else { return }
        blockEdit?.text = text
    }

    public func finishBlockEdit() {
        guard let blockEdit, var document else { return }
        self.blockEdit = nil
        let text = Self.normalizedEditorText(blockEdit.text)
        let lines = text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if document.blocks[blockEdit.block].kind == .conflict(nil)
            || !blockEdit.text.utf8.elementsEqual(blockEdit.original.utf8) {
            document.resolve(blockEdit.block, with: .custom(lines))
            setDocument(document)
        } else {
            render()
        }
    }

    public func cancelBlockEdit() {
        guard blockEdit != nil else { return }
        blockEdit = nil
        render()
    }

    public func setMode(_ mode: Mode) {
        guard self.mode != mode, blockEdit == nil, let document, let input else { return }
        switch mode {
        case .blocks:
            if hasFreeEdits { confirmation = .leaveFreeEditing }
            else { leaveFreeEditing() }
        case .free:
            self.mode = .free
            editorTask.start { [weak self] in
                let freeEdit = await Self.prepareEditor(document, input: input)
                guard !Task.isCancelled else { return }
                self?.freeEdit = freeEdit
            }
        }
    }

    public func setFreeText(_ value: String) {
        guard let previous = freeEdit?.result, !value.utf8.elementsEqual(previous.utf8) else { return }
        registerUndo(in: freeUndo) { $0.setFreeText(previous) }
        freeEdit?.result = value
    }

    private var hasFreeEdits: Bool { freeEdit.map { !$0.result.utf8.elementsEqual($0.original.utf8) } ?? false }

    private func leaveFreeEditing() {
        editorTask.cancel()
        freeUndo.removeAllActions()
        freeEdit = nil
        mode = .blocks
    }

    private func setDocument(_ document: MergeDocument) {
        if let previous = self.document {
            registerUndo(in: blockUndo) { $0.setDocument(previous) }
        }
        self.document = document
        render()
    }

    private func render() {
        guard let document, let input else { return }
        renderTask.start { [weak self, session, expanded, editing = blockEdit?.block] in
            let display = await Self.makeDisplay(document, input: input, session: session, expanded: expanded, editing: editing)
            guard let self, !Task.isCancelled else { return }
            self.display = display
            layoutDisplay = display
        }
    }

    public func waitForContent() async { await loadTask.wait() }
    public func waitForLayout() async { await renderTask.wait() }
    public func waitForEditor() async { await editorTask.wait() }

    private static func makeUndoManager() -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.levelsOfUndo = 50
        return undo
    }

    private func registerUndo(in undo: UndoManager, perform: @escaping @MainActor @Sendable (MergeModel) -> Void) {
        let needsGroup = !undo.isUndoing && !undo.isRedoing
        if needsGroup { undo.beginUndoGrouping() }
        undo.registerUndo(withTarget: self) { target in MainActor.assumeIsolated { perform(target) } }
        if needsGroup { undo.endUndoGrouping() }
    }

    nonisolated static func normalizedEditorText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    nonisolated static func containsConflictMarkers(_ text: String) -> Bool {
        normalizedEditorText(text).split(separator: "\n").contains { line in
            let marker = line.trimmingCharacters(in: .whitespaces)
            return ["<<<<<<<", "|||||||", "=======", ">>>>>>>"].contains { prefix in
                marker == prefix || marker.hasPrefix(prefix + " ") || marker.hasPrefix(prefix + "\t")
            }
        }
    }

    @concurrent private static func prepareEditor(_ document: MergeDocument, input: TextMergeInput) async -> FreeEdit {
        let mine = input.mine.lines.joined(separator: "\n") + (input.mine.endsWithNewline ? "\n" : "")
        let theirs = input.theirs.lines.joined(separator: "\n") + (input.theirs.endsWithNewline ? "\n" : "")
        let result = document.resultLines(markingUnresolved: true).joined(separator: "\n")
            + (input.mine.endsWithNewline ? "\n" : "")
        return .init(mine: mine, theirs: theirs, result: result, original: result)
    }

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
                                                expanded: Set<Int>, editing: Int?) async -> MergeDisplay {
        MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: session, expanded: expanded, editing: editing)
    }
}
