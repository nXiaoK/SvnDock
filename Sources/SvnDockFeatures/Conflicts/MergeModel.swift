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
    func readMerge(_ path: ChangePath) async throws -> ConflictSnapshot
}

extension EngineReader: MergeReading {
    func readMerge(_ path: ChangePath) async throws -> ConflictSnapshot {
        try await workingCopyEngine().conflictForResolution(at: RelativePath(path.value))
    }
}

struct TextMergeInput: Sendable {
    let snapshot: FileConflictSnapshot
    let details: ConflictDetails
    let base: TextDocument
    let mine: TextDocument
    let theirs: TextDocument

    init(_ snapshot: FileConflictSnapshot) throws {
        guard snapshot.description.kinds.contains(.text),
              let mine = snapshot.mine.bytes, let base = snapshot.base.bytes, let theirs = snapshot.theirs.bytes else {
            throw MergeLoadError.unavailable
        }
        self.snapshot = snapshot
        details = ConflictDetails(snapshot.description)
        self.mine = try TextDocument.decode(mine)
        self.base = try TextDocument.decode(base)
        self.theirs = try TextDocument.decode(theirs)
    }
}

enum MergeLoadError: Error {
    case unavailable
}

@MainActor
@Observable
public final class MergeModel {
    public enum Mode: Sendable, CaseIterable { case blocks, free }
    public enum Confirmation: Sendable, Equatable { case leaveFreeEditing, close, removeTreeFile }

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
        /// Lines of seven equals signs that belong to the file, such as a heading underline.
        fileprivate let ownSeparators: Int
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
    public private(set) var saveProblem: MergeSaveProblem?
    public private(set) var isSaving = false
    public var isPresented: Bool { path != nil }
    public private(set) var details: ConflictDetails?
    public private(set) var otherConflict: OtherConflictContent?
    public private(set) var binaryChoice: ConflictSide?
    public private(set) var propertyChoices: [String: ConflictPropertyChoice] = [:]
    public private(set) var customProperties: [String: String] = [:]
    public private(set) var treeChoice: TreeConflictChoice?
    public var conflictCount: Int { conflicts.count }
    public var resolvedCount: Int { conflictCount - remainingCount }
    public var remainingCount: Int { document?.unresolvedCount ?? 0 }
    public private(set) var automaticCount = 0
    public var canChooseBlocks: Bool { isEditable && mode == .blocks && blockEdit == nil && display != nil }
    public var isEditable: Bool { !isSaving && receipt == nil }
    public var hasWrittenResult: Bool { receipt != nil }
    public var conflictProgress: (current: Int, total: Int)? {
        guard !additionalCategories.isEmpty || !stagedChoices.isEmpty else { return nil }
        return (stagedChoices.count + 1, stagedChoices.count + 1 + additionalCategories.count)
    }
    public var hasMoreConflictCategories: Bool { !additionalCategories.isEmpty }
    public var outputFormat: MergeOutputFormat? {
        input.map { .init(encoding: $0.mine.encoding, lineEnding: $0.base.lineEndings.uniform ?? $0.mine.lineEndings.uniform,
                          usesRepositoryLineEnding: $0.base.lineEndings.uniform != nil) }
    }
    public var hasConflictMarkers: Bool {
        freeEdit.map { Self.containsConflictMarkers($0.result, ownSeparators: $0.ownSeparators) } ?? false
    }
    public var hasUnsavedDecisions: Bool {
        document?.blocks.contains { $0.resolution != nil } == true
            || blockEdit.map { !$0.text.utf8.elementsEqual($0.original.utf8) } == true
            || hasFreeEdits || binaryChoice != nil || !propertyChoices.isEmpty || treeChoice != nil || !stagedChoices.isEmpty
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
    private var queuedPaths: ArraySlice<ChangePath> = []
    private var receipt: MergeWriteReceipt?
    private var otherSnapshot: ConflictSnapshot?
    private var additionalCategories: ArraySlice<ConflictSnapshot> = []
    private var stagedChoices: [ConflictResolution.Choice] = []

    init(reader: (any MergeReading)?, activity: CopyActivity) {
        self.reader = reader
        self.activity = activity
    }

    func open(_ path: ChangePath) {
        guard path != self.path else { return }
        self.path = path
        reload()
    }

    func beginBatch(_ paths: [ChangePath]) {
        guard let first = paths.first else { return }
        queuedPaths = paths.dropFirst()
        open(first)
    }

    func nextConflict(stillConflicted: Set<ChangePath>) -> ChangePath? {
        while let next = queuedPaths.popFirst() {
            if stillConflicted.contains(next) { return next }
        }
        return nil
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
                let result = try await activity.perform(.readConflict, stage: .readingFile, detail: path.value, stop: stop) {
                    try await reader.readMerge(path)
                }
                try Task.checkCancellation()
                let snapshot: ConflictSnapshot
                if case .combined(_, let categories) = result, let first = categories.first {
                    additionalCategories = categories.dropFirst()
                    snapshot = first
                } else {
                    snapshot = result
                }
                if case .text(let file) = snapshot {
                    do {
                        let text = try await Self.prepare(file, session: session)
                        try Task.checkCancellation()
                        installText(text)
                    } catch is TextDocument.DecodingError {
                        try Task.checkCancellation()
                        installOther(snapshot)
                    }
                } else {
                    try Task.checkCancellation()
                    installOther(snapshot)
                }
            } catch {
                guard !Task.isCancelled else { return }
                issue = .init(error: error, action: .readConflict, path: path)
            }
        }
    }

    private func installText(_ text: PreparedTextMerge) {
        input = text.input
        details = text.input.details
        document = text.document
        conflicts = text.conflicts
        automaticCount = text.automaticCount
        currentBlock = conflicts.first
        scrollRequest = currentBlock.map { .init(block: $0) }
        display = text.display
        layoutDisplay = display
    }

    private func installOther(_ snapshot: ConflictSnapshot) {
        otherSnapshot = snapshot
        details = ConflictDetails(snapshot.description)
        otherConflict = OtherConflictContent(snapshot)
    }

    private func clearContent() {
        additionalCategories = []
        stagedChoices = []
        clearCategory()
    }

    private func clearCategory() {
        renderTask.cancel()
        editorTask.cancel()
        blockUndo.removeAllActions()
        freeUndo.removeAllActions()
        mode = .blocks
        blockEdit = nil
        freeEdit = nil
        confirmation = nil
        saveProblem = nil
        isSaving = false
        receipt = nil
        details = nil
        otherConflict = nil
        otherSnapshot = nil
        binaryChoice = nil
        propertyChoices = [:]
        customProperties = [:]
        treeChoice = nil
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
        queuedPaths = []
    }

    public func requestClose() {
        guard !isSaving else { return }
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
        case .removeTreeFile: break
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
        setDocument(document, immediateBlock: block)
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

    public func canCollapse(row: Int, of id: UUID) -> Bool {
        guard let display, display.id == id, let block = display.blocks(in: row..<(row + 1)).first else { return false }
        return expanded.contains(block.id) && block.kind == .unchanged && block.editorRows == nil
    }

    public func collapse(row: Int, of id: UUID) {
        guard canCollapse(row: row, of: id), let block = display?.blocks(in: row..<(row + 1)).first else { return }
        expanded.remove(block.id)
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
        guard isEditable, self.mode != mode, blockEdit == nil, let document, let input else { return }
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
        guard isEditable, let previous = freeEdit?.result, !value.utf8.elementsEqual(previous.utf8) else { return }
        registerUndo(in: freeUndo) { $0.setFreeText(previous) }
        freeEdit?.result = value
        if case .conflictMarkers = saveProblem { saveProblem = nil }
    }

    private var hasFreeEdits: Bool { freeEdit.map { !$0.result.utf8.elementsEqual($0.original.utf8) } ?? false }

    private func leaveFreeEditing() {
        editorTask.cancel()
        freeUndo.removeAllActions()
        freeEdit = nil
        mode = .blocks
    }

    private func setDocument(_ document: MergeDocument, immediateBlock: Int? = nil) {
        guard isEditable else { return }
        if let previous = self.document {
            registerUndo(in: blockUndo) { $0.setDocument(previous) }
        }
        self.document = document
        render(immediateBlock: immediateBlock)
    }

    private func render(immediateBlock: Int? = nil) {
        guard let document, let input else { return }
        if let block = immediateBlock, let previous = display,
           input.mine.lines.count <= 2_500, input.theirs.lines.count <= 2_500,
           previous.blocks[block].rows.count <= 12 {
            // A small decision can be published immediately without an extra run-loop turn.
            renderTask.cancel()
            let next = MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: session,
                                         expanded: expanded, editing: blockEdit?.block, reusing: previous)
            display = next
            layoutDisplay = next
            return
        }
        renderTask.start { [weak self, session, expanded, editing = blockEdit?.block, previous = display] in
            let display = await Self.makeDisplay(document, input: input, session: session,
                                                 expanded: expanded, editing: editing, reusing: previous)
            guard let self, !Task.isCancelled else { return }
            self.display = display
            layoutDisplay = display
        }
    }

    public func waitForContent() async { await loadTask.wait() }
    public func waitForLayout() async { await renderTask.wait() }
    public func waitForEditor() async { await editorTask.wait() }

    public func chooseBinary(_ side: ConflictSide) {
        guard isEditable, case .binary = otherConflict else { return }
        binaryChoice = side
    }

    public func chooseProperty(_ name: String, as choice: ConflictPropertyChoice?) {
        guard isEditable, case .properties(let properties) = otherConflict,
              let property = properties.first(where: { $0.name == name }) else { return }
        propertyChoices[name] = choice
        if choice == .custom, customProperties[name] == nil {
            if case .text(let value) = property.mine { customProperties[name] = value }
            else { customProperties[name] = "" }
        }
    }

    public func editProperty(_ name: String, value: String) {
        guard isEditable, propertyChoices[name] == .custom else { return }
        customProperties[name] = value
    }

    public func chooseTree(_ choice: TreeConflictChoice) {
        guard isEditable, case .tree(let tree) = otherConflict, tree.choices.contains(choice) else { return }
        treeChoice = choice
    }

    func requestTreeDeletion() { confirmation = .removeTreeFile }

    var canSave: Bool {
        guard !isSaving, confirmation == nil, blockEdit == nil else { return false }
        if receipt != nil { return true }
        if let otherConflict {
            switch otherConflict {
            case .binary: return binaryChoice != nil
            case .properties(let items): return propertyChoices.count == items.count
            case .tree: return treeChoice != nil
            }
        }
        guard display != nil else { return false }
        return mode == .free ? freeEdit != nil : remainingCount == 0
    }

    func startSaving() {
        isSaving = true
        saveProblem = nil
    }

    func stopSaving() { isSaving = false }

    func makeResolution() async throws -> ConflictResolution {
        guard let path else { throw MergeLoadError.unavailable }
        let relative = try RelativePath(path.value)
        if let receipt { return .init(path: relative, choice: .finishMerge(receipt)) }
        let choice: ConflictResolution.Choice
        if let otherSnapshot {
            choice = try otherResolution(otherSnapshot)
        } else {
            guard let input, let document else { throw MergeLoadError.unavailable }
            let result = try await Self.encodeResult(document, input: input, free: freeEdit)
            choice = .merged(input.snapshot, result: result)
        }
        if !hasMoreConflictCategories, !stagedChoices.isEmpty {
            return .init(path: relative, choice: .combined(stagedChoices + [choice]))
        }
        return .init(path: relative, choice: choice)
    }

    func stageConflictChoice(_ choice: ConflictResolution.Choice) -> Bool {
        guard let next = additionalCategories.popFirst() else { return false }
        stagedChoices.append(choice)
        clearCategory()
        installOther(next)
        return true
    }

    private func otherResolution(_ snapshot: ConflictSnapshot) throws -> ConflictResolution.Choice {
        let choice: ConflictResolution.Choice
        switch snapshot {
        case .binary(let file), .text(let file):
            guard let binaryChoice else { throw MergeLoadError.unavailable }
            choice = .binary(file, binaryChoice == .mine ? .mine : .theirs)
        case .properties(let properties):
            let edits = try properties.items.map { property -> ConflictResolution.Property in
                let bytes: Data?
                switch propertyChoices[property.name] {
                case .mine: bytes = property.mine.map { $0.binaryValue ?? Data($0.value.utf8) }
                case .theirs: bytes = property.theirs.map { $0.binaryValue ?? Data($0.value.utf8) }
                case .custom: bytes = Data((customProperties[property.name] ?? "").utf8)
                case nil: throw MergeLoadError.unavailable
                }
                return .init(name: property.name, bytes: bytes)
            }
            choice = .propertyConflict(properties, edits: edits)
        case .tree(let tree):
            guard let treeChoice else { throw MergeLoadError.unavailable }
            let strategy: ConflictResolution.TreeStrategy = switch treeChoice {
            case .keepWorking: .keepWorking
            case .takeIncomingDeletion: .acceptIncomingDeletion
            case .keepLocalOverIncoming: .keepLocalOverIncoming
            }
            choice = .tree(tree, strategy)
        case .combined:
            throw MergeLoadError.unavailable
        }
        return choice
    }

    func didFailToSave(_ error: any Error, path: ChangePath) {
        switch error {
        case MergeSaveError.conflictMarkers: saveProblem = .conflictMarkers
        case MergeSaveError.cannotEncode: saveProblem = .cannotEncode
        case let failure as MergeMarkFailure:
            receipt = failure.receipt
            saveProblem = .writtenNeedsMark(.init(error: failure.cause, action: .resolveConflict, path: path))
        case let failure as SvnError where failure.kind == .changedOnDisk || failure.kind == .pathNotFound:
            saveProblem = receipt == nil ? .changedOnDisk
                : .writtenNeedsMark(.init(error: failure, action: .resolveConflict, path: path))
        default:
            let issue = CopyIssue(error: error, action: .resolveConflict, path: path)
            saveProblem = receipt == nil ? .command(issue) : .writtenNeedsMark(issue)
        }
    }

    @concurrent private static func encodeResult(_ document: MergeDocument, input: TextMergeInput, free: FreeEdit?) async throws -> Data {
        let lines: [String]
        let endsWithNewline: Bool
        if let free {
            guard !containsConflictMarkers(free.result, ownSeparators: free.ownSeparators) else {
                throw MergeSaveError.conflictMarkers
            }
            let normalized = normalizedEditorText(free.result)
            endsWithNewline = normalized.hasSuffix("\n")
            let content = endsWithNewline ? normalized.dropLast() : normalized[...]
            lines = normalized.isEmpty ? [] : content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        } else {
            lines = document.resultLines(markingUnresolved: false)
            endsWithNewline = input.mine.endsWithNewline
        }
        guard let bytes = input.mine.encoded(lines: lines, lineEnding: input.base.lineEndings.uniform,
                                             endsWithNewline: endsWithNewline) else { throw MergeSaveError.cannotEncode }
        return bytes
    }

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

    /// The separator of a conflict looks like an ordinary line of the file. It only counts as a
    /// marker when the text holds more of them than the file had before the markers were added.
    nonisolated static func containsConflictMarkers(_ text: String, ownSeparators: Int) -> Bool {
        var separators = 0
        for line in normalizedEditorText(text).split(separator: "\n") {
            let marker = line.trimmingCharacters(in: .whitespaces)
            if marker == "=======" { separators += 1 }
            if ["<<<<<<<", "|||||||", ">>>>>>>"].contains(where: { prefix in
                marker == prefix || marker.hasPrefix(prefix + " ") || marker.hasPrefix(prefix + "\t")
            }) { return true }
        }
        return separators > ownSeparators
    }

    nonisolated static func ownSeparators(in marked: [String], of document: MergeDocument) -> Int {
        marked.count { $0.trimmingCharacters(in: .whitespaces) == "=======" } - document.unresolvedCount
    }

    @concurrent private static func prepareEditor(_ document: MergeDocument, input: TextMergeInput) async -> FreeEdit {
        let mine = input.mine.lines.joined(separator: "\n") + (input.mine.endsWithNewline ? "\n" : "")
        let theirs = input.theirs.lines.joined(separator: "\n") + (input.theirs.endsWithNewline ? "\n" : "")
        let marked = document.resultLines(markingUnresolved: true)
        let result = marked.joined(separator: "\n") + (input.mine.endsWithNewline ? "\n" : "")
        return .init(mine: mine, theirs: theirs, result: result, original: result,
                     ownSeparators: ownSeparators(in: marked, of: document))
    }

    private struct PreparedTextMerge: Sendable {
        let input: TextMergeInput
        let document: MergeDocument
        let conflicts: [Int]
        let automaticCount: Int
        let display: MergeDisplay
    }

    @concurrent private static func prepare(_ snapshot: FileConflictSnapshot, session: UUID) async throws -> PreparedTextMerge {
        let input = try TextMergeInput(snapshot)
        let document = ThreeWayMerge.merge(base: input.base, mine: input.mine, theirs: input.theirs)
        let conflicts = document.blocks.indices.filter {
            if case .conflict = document.blocks[$0].kind { return true }
            return false
        }
        let automatic = document.blocks.count { [.mineOnly, .theirsOnly, .sameChange].contains($0.kind) }
        let display = MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: session, expanded: [])
        return .init(input: input, document: document, conflicts: conflicts, automaticCount: automatic, display: display)
    }

    @concurrent private static func makeDisplay(_ document: MergeDocument, input: TextMergeInput, session: UUID,
                                                expanded: Set<Int>, editing: Int?, reusing previous: MergeDisplay?) async -> MergeDisplay {
        MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: session,
                          expanded: expanded, editing: editing, reusing: previous)
    }
}
