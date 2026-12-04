import CompareKit
import Foundation
import Observation

@MainActor
@Observable
public final class RevisionDetailModel {
    private enum Request: Equatable {
        case revision(Int), range(RevisionRange)

        init?(_ selection: Set<Int>) {
            let sorted = selection.sorted()
            guard let older = sorted.first, older > 0 else { return nil }
            switch sorted.count {
            case 1: self = .revision(older)
            case 2: self = .range(.init(older: older, newer: sorted[1]))
            default: return nil
            }
        }

        var action: ActivityAction {
            switch self {
            case .revision: .revisionDetail
            case .range: .revisionRange
            }
        }
    }

    public private(set) var entry: RevisionEntry?
    public private(set) var isLoading = false
    public private(set) var files = RevisionFiles.empty
    public private(set) var style = ChangeViewStyle.flat
    public private(set) var fileFilter = ""
    public private(set) var selectedFile: RevisionFileChange?
    public private(set) var usesWorkingCopy = false
    public private(set) var filesHeight: Double?
    public private(set) var collapsedGroups: Set<RevisionFileNode.ID> = []
    public private(set) var fileStatistics: [ChangePath: LineDiff.Statistics] = [:]
    public private(set) var isCopyingPatch = false
    public let compare: CompareModel
    private let root: URL

    /// Keeps the previous selection's views mounted and hidden while the next one loads.
    public var layoutEntry: RevisionEntry? { entry ?? retained?.entry }
    public var layoutFiles: RevisionFiles { entry == nil ? retained?.files ?? files : files }
    public var layoutFile: RevisionFileChange? { entry == nil ? retained?.selectedFile : selectedFile }

    private var retained: (entry: RevisionEntry, files: RevisionFiles, selectedFile: RevisionFileChange?)?
    private let reader: (any RevisionHistoryReading)?
    private let activity: CopyActivity
    private let loadTask = LatestTask()
    private let projectTask = LatestTask()
    private let patchTask = LatestTask()
    private var request: Request?
    private var scope: HistoryScope?
    private var loadFailed = false
    @ObservationIgnored private var failedPatch: (@MainActor (String) -> Void)?
    @ObservationIgnored var onFinished: ((ActivityAction, Result<Void, any Error>) -> Void)?

    init(root: URL, reader: (any RevisionHistoryReading)?, activity: CopyActivity) {
        self.root = root
        self.reader = reader
        self.activity = activity
        compare = CompareModel(root: root, reader: nil, activity: activity)
        compare.onFinished = { [weak self] action, _, result in self?.onFinished?(action, result) }
        compare.onDisplay = { [weak self] display in
            guard let self, !usesWorkingCopy, let path = selectedFile?.id else { return }
            if fileStatistics[path] != display.statistics { fileStatistics[path] = display.statistics }
        }
    }

    public var canCompareWorkingCopy: Bool {
        guard entry?.revision != nil, let file = selectedFile else { return false }
        return !file.isDirectory && file.localPath != nil
    }

    public var canCopyPatch: Bool { entry?.revision != nil && !isCopyingPatch }

    public func waitForDetail() async { await loadTask.wait() }

    func show(_ selection: Set<Int>, scope: HistoryScope? = nil) {
        let request = Request(selection)
        guard self.request != request || self.scope != scope else { return }
        self.request = request
        self.scope = scope
        loadTask.cancel()
        projectTask.cancel()
        patchTask.cancel()
        let retained = request == nil ? nil
            : entry.map { (entry: $0, files: files, selectedFile: selectedFile) } ?? self.retained
        entry = nil
        files = .empty
        fileStatistics = [:]
        selectedFile = nil
        usesWorkingCopy = false
        // Stop the previous comparison. Its row keeps the text views in place for the next file.
        compare.showCaptured(retained == nil ? nil : compare.row)
        self.retained = retained
        isLoading = false
        isCopyingPatch = false
        loadFailed = false
        failedPatch = nil
        for action in [ActivityAction.revisionDetail, .revisionRange, .historyComparison, .revisionPatch] {
            onFinished?(action, .success(()))
        }
        if let request { load(request) }
    }

    @discardableResult
    public func setFileFilter(_ filter: String) -> Task<Void, Never>? {
        guard filter != fileFilter else { return nil }
        fileFilter = filter
        return projectFiles()
    }

    @discardableResult
    public func setStyle(_ style: ChangeViewStyle) -> Task<Void, Never>? {
        guard style != self.style else { return nil }
        self.style = style
        return projectFiles()
    }

    public func rememberFilesHeight(_ value: Double) {
        if value.isFinite, value > 0 { filesHeight = value }
    }

    public func resetFilesHeight() {
        filesHeight = nil
    }

    public func setFileGroup(_ id: RevisionFileNode.ID, expanded: Bool) {
        if expanded { collapsedGroups.remove(id) }
        else { collapsedGroups.insert(id) }
    }

    public func selectFile(_ id: ChangePath?) {
        guard selectedFile?.id != id else { return }
        selectedFile = id.flatMap { key in entry?.changes.first { $0.id == key } }
        if !canCompareWorkingCopy { usesWorkingCopy = false }
        showComparison()
    }

    public func toggleWorkingCopyComparison() {
        guard canCompareWorkingCopy else { return }
        usesWorkingCopy.toggle()
        showComparison()
    }

    public func canSelectNeighbor(_ step: Int) -> Bool {
        guard let selectedFile, let index = files.selectable.firstIndex(of: selectedFile.id) else { return false }
        return files.selectable.indices.contains(index + step)
    }

    public func selectNeighbor(_ step: Int) {
        guard canSelectNeighbor(step), let selectedFile, let index = files.selectable.firstIndex(of: selectedFile.id) else { return }
        selectFile(files.selectable[index + step])
    }

    @discardableResult
    public func copyPatch(_ receive: @escaping @MainActor (String) -> Void) -> Task<Void, Never>? {
        guard canCopyPatch, case .revision(let revision) = request, let reader else { return nil }
        isCopyingPatch = true
        failedPatch = nil
        return patchTask.start { [weak self] in
            guard let self else { return }
            let stop = patchTask.stopper { [weak self] in self?.isCopyingPatch = false }
            do {
                let patch = try await activity.perform(.revisionPatch, stage: .readingPatch, stop: stop) {
                    try await reader.readRevisionPatch(revision)
                }
                try Task.checkCancellation()
                isCopyingPatch = false
                onFinished?(.revisionPatch, .success(()))
                receive(patch)
            } catch {
                guard !Task.isCancelled else { return }
                isCopyingPatch = false
                failedPatch = receive
                onFinished?(.revisionPatch, .failure(error))
            }
        }
    }

    func canRetry(_ action: ActivityAction) -> Bool {
        switch action {
        case .revisionDetail, .revisionRange: loadFailed && !isLoading && request?.action == action
        case .historyComparison:
            if case .failed = compare.content { true } else { false }
        case .revisionPatch: failedPatch != nil && !isCopyingPatch
        default: false
        }
    }

    func retry(_ action: ActivityAction) -> Task<Void, Never>? {
        switch action {
        case .revisionDetail, .revisionRange: return request.flatMap(load)
        case .historyComparison: return compare.retry()
        case .revisionPatch: return failedPatch.flatMap(copyPatch)
        default: return nil
        }
    }

    @discardableResult
    private func load(_ request: Request) -> Task<Void, Never>? {
        guard let reader else { return nil }
        isLoading = true
        loadFailed = false
        return loadTask.start { [weak self, scope] in
            guard let self else { return }
            let stop = loadTask.stopper { [weak self] in
                self?.dropRetained()
                self?.isLoading = false
            }
            do {
                let (entry, files) = try await activity.perform(request.action, stage: .readingHistory, stop: stop) {
                    let entry: RevisionEntry
                    switch request {
                    case .revision(let number): entry = try await reader.readRevision(number, scope: scope)
                    case .range(let range): entry = try await reader.readRevisionRange(range, scope: scope)
                    }
                    let files = await RevisionFiles.project(entry.changes, filter: trimmedFileFilter, style: style)
                    return (entry, files)
                }
                try Task.checkCancellation()
                self.entry = entry
                self.files = files
                retained = nil
                isLoading = false
                selectedFile = entry.primaryPath.flatMap { path in entry.changes.first { $0.id == path } }
                    ?? entry.changes.first { !$0.isDirectory && $0.status == .modified }
                    ?? entry.changes.first { !$0.isDirectory } ?? entry.changes.first
                showComparison()
                onFinished?(request.action, .success(()))
            } catch {
                guard !Task.isCancelled else { return }
                dropRetained()
                isLoading = false
                loadFailed = true
                onFinished?(request.action, .failure(error))
            }
        }
    }

    private func dropRetained() {
        guard retained != nil else { return }
        retained = nil
        compare.showCaptured(nil)
    }

    private var trimmedFileFilter: String { fileFilter.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func projectFiles() -> Task<Void, Never>? {
        guard let entry else { return nil }
        return projectTask.start { [weak self, filter = trimmedFileFilter, style] in
            let files = await RevisionFiles.project(entry.changes, filter: filter, style: style)
            guard !Task.isCancelled else { return }
            self?.files = files
        }
    }

    public func setComparisonOptions(_ options: ComparisonOptions) {
        compare.apply(options)
    }

    public func usesWorkingCopy(for change: RevisionFileChange) -> Bool {
        usesWorkingCopy && !change.isDirectory && change.localPath != nil
    }

    public func makeStandaloneFileCompare(for change: RevisionFileChange) -> CompareModel? {
        guard let reader, let entry else { return nil }
        let prefix = (change.path.value + "/").utf8
        let count = change.isDirectory ? entry.changes.count { $0.path.value.utf8.starts(with: prefix) } : 0
        let request = RevisionComparisonRequest(repository: entry.repository, change: change, descendantCount: count,
                                                useWorkingCopy: usesWorkingCopy(for: change))
        let standalone = CompareModel(root: root, reader: nil, activity: activity)
        standalone.apply(compare.options)
        standalone.showCaptured(change.compareRow, action: .historyComparison) { limit in
            try await reader.compareRevisionFile(request, limit: limit)
        }
        return standalone
    }

    private func showComparison() {
        onFinished?(.historyComparison, .success(()))
        guard let reader, let entry, let change = selectedFile else {
            compare.showCaptured(nil)
            return
        }
        let prefix = (change.path.value + "/").utf8
        let count = change.isDirectory ? entry.changes.count { $0.path.value.utf8.starts(with: prefix) } : 0
        let request = RevisionComparisonRequest(repository: entry.repository, change: change, descendantCount: count,
                                                useWorkingCopy: usesWorkingCopy)
        compare.showCaptured(change.compareRow, action: .historyComparison) { limit in
            try await reader.compareRevisionFile(request, limit: limit)
        }
    }
}
