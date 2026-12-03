import CompareKit
import Foundation
import Observation
import SvnKit

enum CapturedComparison: Sendable {
    case files(before: ComparedFile?, after: ComparedFile?, binary: Bool = false)
    case directory(ComparedDirectory)
    case properties([ComparedProperty])
    case unavailable
}

@MainActor
@Observable
public final class CompareModel {
    public enum Content: Sendable {
        case loading(previous: CompareDisplay?)
        case text(CompareDisplay)
        case oversized(bytes: Int, lines: Int?)
        case binary(base: ComparedFile?, working: ComparedFile?)
        case properties([ComparedProperty])
        case directory(ComparedDirectory)
        case unavailable
        case failed
    }

    public struct ScrollRequest: Equatable, Sendable {
        public let id = UUID()
        public let row: Int
    }

    public private(set) var row: ChangeRow?
    public private(set) var revision: Int?
    public private(set) var content: Content = .loading(previous: nil)
    public private(set) var currentChange = 0
    public private(set) var scrollRequest: ScrollRequest?
    public private(set) var isCopyingPatch = false

    public var display: CompareDisplay? {
        if case let .text(value) = content { return value }
        return nil
    }

    /// Keeps the existing text controls mounted and hidden during a file read.
    public var layoutDisplay: CompareDisplay? {
        if case let .loading(previous) = content { return previous }
        return display
    }

    @ObservationIgnored public private(set) var viewport: CompareDisplay.Anchor?
    @ObservationIgnored private var target: CompareTarget?
    @ObservationIgnored private var capture: (@Sendable (Int?) async throws -> CapturedComparison)?
    @ObservationIgnored private var captureAction: ActivityAction?
    @ObservationIgnored private var directoryPaths: [ChangePath] = []
    @ObservationIgnored private var input: Input?
    @ObservationIgnored private var rendered: Rendered?
    @ObservationIgnored private var choices = DecodingChoices()
    @ObservationIgnored public private(set) var options = ComparisonOptions()
    @ObservationIgnored private var forceLoad = false
    @ObservationIgnored private var firstVisibleRow = 0
    @ObservationIgnored var onFinished: ((ActivityAction, ChangePath, Result<Void, any Error>) -> Void)?
    @ObservationIgnored var onBytesRead: (() -> Void)?
    @ObservationIgnored var onDisplay: ((CompareDisplay) -> Void)?

    private let root: URL
    private let reader: (any ContentReading)?
    private let activity: CopyActivity
    private let loadTask = LatestTask()
    private let renderTask = LatestTask()
    private let patchTask = LatestTask()
    private nonisolated static let byteLimit = 8 * 1_024 * 1_024
    private nonisolated static let lineLimit = 200_000

    init(root: URL, reader: (any ContentReading)?, activity: CopyActivity) {
        self.root = root
        self.reader = reader
        self.activity = activity
    }

    func show(_ target: CompareTarget?, paths: [ChangePath], rescan: Bool = false) {
        guard target != self.target || rescan else { return }
        if self.target?.row.path != target?.row.path {
            reset(keepingLayout: target != nil)
        }
        self.target = target
        directoryPaths = paths
        if row != target?.row { row = target?.row }
        if revision != target?.baseRevision { revision = target?.baseRevision }
        guard let target else { return }
        load(target, recording: !rescan || input == nil)
    }

    func showCaptured(_ row: ChangeRow?, action: ActivityAction? = nil,
                      read: (@Sendable (Int?) async throws -> CapturedComparison)? = nil) {
        reset(keepingLayout: row != nil)
        self.row = row
        capture = read
        captureAction = action
        if let read { loadCaptured(read) }
    }

    private func reset(keepingLayout: Bool) {
        loadTask.cancel()
        renderTask.cancel()
        patchTask.cancel()
        capture = nil
        captureAction = nil
        input = nil
        rendered = nil
        choices = .init()
        forceLoad = false
        viewport = nil
        scrollRequest = nil
        firstVisibleRow = 0
        currentChange = 0
        isCopyingPatch = false
        content = .loading(previous: keepingLayout ? layoutDisplay : nil)
    }

    @discardableResult
    private func loadCaptured(_ read: @escaping @Sendable (Int?) async throws -> CapturedComparison) -> Task<Void, Never> {
        loadTask.start { [weak self, forceLoad, row, captureAction] in
            guard let self else { return }
            let limit = forceLoad ? nil : Self.byteLimit
            do {
                let result: CapturedComparison
                if let action = captureAction, let row {
                    let stop = loadTask.stopper { [weak self] in self?.content = .unavailable }
                    result = try await activity.perform(action, stage: .readingFile, detail: row.path.value, stop: stop) {
                        try await read(limit)
                    }
                } else {
                    result = try await read(limit)
                }
                try Task.checkCancellation()
                let payload: Input.Payload = switch result {
                case let .files(before, after, binary):
                    .files(.init(base: before, working: after, fingerprint: nil, isBinary: binary))
                case .directory(let directory): .directory(directory)
                case .properties(let properties): .properties(properties)
                case .unavailable: .unavailable
                }
                input = Input(target: nil, kind: .unknown, payload: payload)
                render()
                if let action = captureAction, let row { onFinished?(action, row.path, .success(())) }
            } catch {
                guard !Task.isCancelled else { return }
                content = captureAction != nil ? .failed : .unavailable
                if let action = captureAction, let row { onFinished?(action, row.path, .failure(error)) }
            }
        }
    }

    public func apply(_ options: ComparisonOptions) {
        let old = self.options
        self.options = options
        if old.diff != options.diff || old.sideBySide != options.sideBySide || old.context != options.context {
            render()
        }
    }

    public func waitForContent() async {
        await loadTask.wait()
        await renderTask.wait()
    }

    @discardableResult
    func retry() -> Task<Void, Never>? {
        if let capture {
            content = .loading(previous: layoutDisplay)
            return loadCaptured(capture)
        }
        guard let target else { return nil }
        if input == nil { content = .loading(previous: layoutDisplay) }
        return load(target, recording: true)
    }

    public func loadLargeFile() {
        guard case .oversized = content else { return }
        forceLoad = true
        if case let .files(files) = input?.payload,
           [files.base, files.working].compactMap({ $0 }).allSatisfy({ $0.bytes != nil }) {
            render()
        } else if let capture {
            loadCaptured(capture)
        } else if let target {
            load(target, recording: true)
        }
    }

    public func reinterpret(_ side: CompareDisplay.Side, as encoding: TextDocument.Encoding?) {
        guard case .files = input?.payload else { return }
        if side == .base { choices.base = encoding } else { choices.working = encoding }
        render()
    }

    public var canCopyPatch: Bool {
        guard reader != nil, let row else { return false }
        return row.status != .unversioned && row.status != .ignored && row.status != .missing && !isCopyingPatch
    }

    var canPrepareHunk: Bool {
        guard target?.row.status == .modified, let display, let rendered,
              !display.changes.isEmpty, display.changes.count == rendered.edits.count,
              case let .files(pair) = input?.payload,
              pair.id == rendered.decoded.pairID, pair.fingerprint?.isRegularFile == true else { return false }
        return true
    }

    func prepareHunk(_ index: Int, from displayID: UUID) -> (@Sendable () async throws -> WorkingFileEdit)? {
        guard canPrepareHunk, let rendered, rendered.display.id == displayID, rendered.edits.indices.contains(index),
              let base = rendered.decoded.base, let working = rendered.decoded.working, let row,
              case let .files(pair) = input?.payload, let fingerprint = pair.fingerprint, let bytes = pair.working?.bytes
        else { return nil }
        let edit = rendered.edits[index]
        let path = row.path
        return { try await Self.makeHunkEdit(edit, base: base, working: working, path: path,
                                            bytes: bytes, fingerprint: fingerprint) }
    }

    @concurrent
    private static func makeHunkEdit(_ edit: LineDiff.Change, base: TextDocument, working: TextDocument, path: ChangePath,
                                     bytes: Data, fingerprint: WorkingFileFingerprint) async throws -> WorkingFileEdit {
        guard let splice = working.restoringLines(edit.right, from: base, lines: edit.left) else {
            throw CompareReadError.cannotEncodeHunk
        }
        return WorkingFileEdit(path: try RelativePath(path.value), expected: bytes, range: splice.range,
                               replacement: splice.replacement, fingerprint: fingerprint)
    }

    public func copyPatch(_ receive: @escaping @MainActor (String) -> Void) {
        guard canCopyPatch, let row, let reader else { return }
        isCopyingPatch = true
        patchTask.start { [weak self] in
            guard let self else { return }
            let stop = patchTask.stopper { [weak self] in self?.isCopyingPatch = false }
            do {
                let data = try await activity.perform(.copyPatch, stage: .readingPatch, detail: row.path.value, stop: stop) {
                    try await reader.readPatch(row.path)
                }
                try Task.checkCancellation()
                receive(String(decoding: data, as: UTF8.self))
                onFinished?(.copyPatch, row.path, .success(()))
            } catch {
                if !Task.isCancelled { onFinished?(.copyPatch, row.path, .failure(error)) }
            }
            if !Task.isCancelled { isCopyingPatch = false }
        }
    }

    public func expand(_ row: Int, from displayID: UUID, by count: Int?) {
        guard let rendered, rendered.display.id == displayID, let layout = rendered.layout,
              layout.rows.indices.contains(row), case .folded = layout.rows[row].kind else { return }
        render(expanding: (row, count))
    }

    public func rememberViewport(_ anchor: CompareDisplay.Anchor?, firstVisibleRow: Int, from displayID: UUID) {
        guard display?.id == displayID else { return }
        viewport = anchor
        self.firstVisibleRow = firstVisibleRow
    }

    public func canNavigate(_ step: Int) -> Bool {
        guard let display else { return false }
        return display.changes.indices.contains(currentChange + step)
    }

    public func navigate(_ step: Int) {
        guard canNavigate(step), let display else { return }
        currentChange += step
        let row = display.changes[currentChange].lowerBound
        scrollRequest = ScrollRequest(row: row)
    }

    @discardableResult
    private func load(_ target: CompareTarget, recording: Bool) -> Task<Void, Never>? {
        guard let reader else { content = .unavailable; return nil }
        return loadTask.start { [weak self, root, input, directoryPaths, forceLoad, activity] in
            do {
                let readAndPresent: @MainActor () async throws -> Void = { [weak self] in
                    let result = try await Self.read(target, root: root, reader: reader, paths: directoryPaths,
                                                     previous: input, limit: forceLoad ? nil : Self.byteLimit)
                    try Task.checkCancellation()
                    guard let self, let result else { return }
                    self.input = result
                    renderTask.cancel()
                    let options = self.options
                    let choices = self.choices
                    if case .files = result.payload {
                        if recording { activity.setStage(.comparing) }
                        onBytesRead?()
                    }
                    let presentation = await Self.presentation(result.payload, options: options, choices: choices,
                                                               previous: rendered, forceLoad: forceLoad, expansion: nil)
                    try Task.checkCancellation()
                    // Option changes start their own render for the same cached input.
                    if options.diff == self.options.diff, options.context == self.options.context,
                       options.sideBySide == self.options.sideBySide, choices == self.choices {
                        publish(presentation)
                    }
                }
                if recording, let stop = self?.loadTask.stopper(reset: { [weak self] in
                    self?.renderTask.cancel()
                    if self?.display == nil { self?.content = .unavailable }
                }) {
                    try await activity.perform(.compare, stage: .readingFile, detail: target.row.path.value,
                                               stop: stop, operation: readAndPresent)
                } else {
                    try await readAndPresent()
                }
                try Task.checkCancellation()
                self?.onFinished?(.compare, target.row.path, .success(()))
            } catch {
                guard !Task.isCancelled, let self else { return }
                if input == nil || rendered == nil { content = .failed }
                onFinished?(.compare, target.row.path, .failure(error))
            }
        }
    }

    private func render(expanding expansion: (row: Int, count: Int?)? = nil) {
        guard let input else { return }
        renderTask.start { [weak self, input, options, choices, rendered, forceLoad] in
            let result = await Self.presentation(input.payload, options: options, choices: choices, previous: rendered,
                                                 forceLoad: forceLoad, expansion: expansion)
            guard let self, !Task.isCancelled else { return }
            publish(result)
        }
    }

    private func publish(_ result: Presentation) {
        switch result {
        case .text(let text):
            let row = viewport.flatMap { text.display.row(for: $0) } ?? firstVisibleRow
            currentChange = text.display.changes.firstIndex { $0.upperBound > row }
                ?? max(0, text.display.changes.count - 1)
            rendered = text
            content = .text(text.display)
            onDisplay?(text.display)
        case .special(let content):
            rendered = nil
            currentChange = 0
            self.content = content
        }
    }

    private struct DecodingChoices: Sendable, Equatable {
        var base: TextDocument.Encoding?
        var working: TextDocument.Encoding?
    }

    private struct Input: Sendable {
        enum Payload: Sendable {
            case files(FilePair)
            case directory(ComparedDirectory)
            case properties([ComparedProperty])
            case unavailable
        }

        let target: CompareTarget?
        let kind: CompareTarget.Kind
        let payload: Payload
    }

    private struct FilePair: Sendable {
        let id = UUID()
        let base: ComparedFile?
        let working: ComparedFile?
        let fingerprint: WorkingFileFingerprint?
        let isBinary: Bool
    }

    private struct Decoded: Sendable {
        let pairID: UUID
        let choices: DecodingChoices
        let base: TextDocument?
        let working: TextDocument?
    }

    private struct Rendered: Sendable {
        let decoded: Decoded
        let options: ComparisonOptions
        let edits: [LineDiff.Change]
        let highlights: InlineHighlights
        let layout: ComparisonLayout?
        let display: CompareDisplay
    }

    private enum Presentation: Sendable {
        case text(Rendered)
        case special(Content)
    }

    @concurrent
    private static func read(_ target: CompareTarget, root: URL, reader: any ContentReading, paths: [ChangePath],
                             previous: Input?, limit: Int?) async throws -> Input? {
        try Task.checkCancellation()
        let kind: CompareTarget.Kind
        if target.kind != .unknown { kind = target.kind }
        else if let previous, previous.target == target { kind = previous.kind }
        else if target.hasBase { kind = try await reader.readKind(target.row.path) }
        else { kind = .unknown }

        let payload: Input.Payload
        if kind == .directory {
            let properties = if target.changedProperties {
                try await reader.readProperties(target, mimeOnly: false)
            } else { [ComparedProperty]() }
            let count: Int
            if target.hasBase && !target.hasWorking {
                if previous?.target == target, case let .directory(old) = previous?.payload {
                    count = old.changedItems
                } else {
                    count = try await reader.readDescendantCount(target.row.path)
                }
            } else {
                let prefix = target.row.path.value == "." ? "" : target.row.path.value + "/"
                count = paths.count { $0 != target.row.path && $0.value.utf8.starts(with: prefix.utf8) }
            }
            let directory = ComparedDirectory(changedItems: count, properties: properties.filter { $0.base != $0.working })
            if case let .directory(old) = previous?.payload, directory == old { return nil }
            payload = .directory(directory)
        } else if target.propertiesOnly {
            let properties = try await reader.readProperties(target, mimeOnly: false).filter { $0.base != $0.working }
            if case let .properties(old) = previous?.payload, properties == old { return nil }
            payload = .properties(properties)
        } else if target.hasBase || target.hasWorking {
            let workingFile = target.hasWorking ? try CompareFileOnDisk(root: root, path: target.row.path) : nil
            let old: FilePair?
            if case let .files(pair) = previous?.payload { old = pair } else { old = nil }
            let reusesBase = target.hasBase && previous?.target?.hasBase == true
                && target.baseRevision == previous?.target?.baseRevision && target.baseModified == previous?.target?.baseModified
                && (old?.base?.bytes != nil || limit != nil)
            let reusesWorking = workingFile != nil && old?.fingerprint == workingFile?.fingerprint
                && (old?.working?.bytes != nil || limit != nil)
            let reusesMIME = previous?.target == target && old != nil && !target.changedProperties
            if previous?.target == target, (!target.hasBase || reusesBase), (!target.hasWorking || reusesWorking),
               (!target.checkMIME || reusesMIME) { return nil }

            let working = reusesWorking ? old?.working : try workingFile?.read(limit: limit)
            try Task.checkCancellation()
            let base: ComparedFile?
            if reusesBase { base = old?.base }
            else if target.hasBase { base = try await reader.readBase(target, limit: limit) }
            else { base = nil }

            let binary: Bool
            if target.checkMIME && !reusesMIME {
                let mime = try await reader.readProperties(target, mimeOnly: true).first
                binary = [mime?.base, mime?.working].contains { value in
                    if case let .text(type) = value { return !type.isEmpty && !type.hasPrefix("text/") }
                    return false
                }
            } else {
                binary = target.checkMIME && old?.isBinary == true
            }
            if previous?.target == target, (!target.hasBase || reusesBase),
               (!target.hasWorking || reusesWorking), old?.isBinary == binary { return nil }
            payload = .files(FilePair(base: base, working: working, fingerprint: workingFile?.fingerprint, isBinary: binary))
        } else {
            payload = .unavailable
        }
        return Input(target: target, kind: kind, payload: payload)
    }

    @concurrent
    private static func presentation(_ payload: Input.Payload, options: ComparisonOptions, choices: DecodingChoices,
                                     previous: Rendered?, forceLoad: Bool, expansion: (row: Int, count: Int?)?)
        async -> Presentation {
        let pair: FilePair
        switch payload {
        case .unavailable: return .special(.unavailable)
        case .properties(let properties): return .special(.properties(properties))
        case .directory(let directory): return .special(.directory(directory))
        case .files(let files): pair = files
        }
        let byteCount = max(pair.base?.byteCount ?? 0, pair.working?.byteCount ?? 0)
        if !forceLoad, byteCount > byteLimit { return .special(.oversized(bytes: byteCount, lines: nil)) }
        if pair.isBinary { return .special(.binary(base: pair.base, working: pair.working)) }

        let decoded: Decoded
        if let old = previous?.decoded, old.pairID == pair.id, old.choices == choices {
            decoded = old
        } else {
            do {
                let base = try pair.base?.bytes.map { try TextDocument.decode($0, preferring: choices.base) }
                let working = try pair.working?.bytes.map { try TextDocument.decode($0, preferring: choices.working) }
                decoded = .init(pairID: pair.id, choices: choices, base: base, working: working)
            } catch {
                return .special(.binary(base: pair.base, working: pair.working))
            }
        }
        let lineCount = max(decoded.base?.lines.count ?? 0, decoded.working?.lines.count ?? 0)
        if !forceLoad, lineCount > lineLimit { return .special(.oversized(bytes: byteCount, lines: lineCount)) }

        var edits: [LineDiff.Change] = []
        var highlights = InlineHighlights()
        var layout: ComparisonLayout?
        if let base = decoded.base, let working = decoded.working, !Task.isCancelled {
            if let previous, previous.decoded.pairID == pair.id, previous.decoded.choices == choices,
               previous.options.diff == options.diff {
                edits = previous.edits
                highlights = previous.highlights
            } else {
                edits = LineDiff.compare(base, working, options: options.diff)
                highlights = InlineHighlights(base: base, working: working, edits: edits)
            }
            if let expansion, let previous, previous.decoded.pairID == pair.id, let old = previous.layout {
                layout = old.expanding(expansion.row, by: expansion.count)
            } else if options.sideBySide {
                layout = .sideBySide(.init(left: base, right: working, changes: edits, context: options.context.lines))
            } else {
                layout = .unified(.init(left: base, right: working, changes: edits, context: options.context.lines))
            }
        }
        let display = CompareDisplay.make(base: decoded.base, working: decoded.working, options: options,
                                          edits: edits, layout: layout, highlights: highlights)
        return .text(Rendered(decoded: decoded, options: options, edits: edits, highlights: highlights,
                              layout: layout, display: display))
    }
}
