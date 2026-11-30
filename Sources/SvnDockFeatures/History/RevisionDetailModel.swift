import CompareKit
import Foundation
import Observation

@MainActor
@Observable
public final class RevisionDetailModel {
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

    private let reader: (any RevisionHistoryReading)?
    private let activity: CopyActivity
    private let loadTask = LatestTask()
    private let projectTask = LatestTask()
    private let patchTask = LatestTask()
    private var revision: Int?
    private var scope: HistoryScope?
    private var loadFailed = false
    @ObservationIgnored private var failedPatch: (@MainActor (String) -> Void)?
    @ObservationIgnored var onFinished: ((ActivityAction, Result<Void, any Error>) -> Void)?

    init(root: URL, reader: (any RevisionHistoryReading)?, activity: CopyActivity) {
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
        guard let file = selectedFile else { return false }
        return !file.isDirectory && file.localPath != nil
    }

    public var canCopyPatch: Bool { entry != nil && !isCopyingPatch }

    public func waitForDetail() async { await loadTask.wait() }

    func show(_ revision: Int?, scope: HistoryScope? = nil) {
        guard self.revision != revision || self.scope != scope else { return }
        self.revision = revision
        self.scope = scope
        loadTask.cancel()
        projectTask.cancel()
        patchTask.cancel()
        entry = nil
        files = .empty
        fileStatistics = [:]
        selectedFile = nil
        usesWorkingCopy = false
        compare.showCaptured(nil)
        isLoading = false
        isCopyingPatch = false
        loadFailed = false
        failedPatch = nil
        for action in [ActivityAction.revisionDetail, .historyComparison, .revisionPatch] {
            onFinished?(action, .success(()))
        }
        if let revision { load(revision) }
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
        guard canCopyPatch, let revision, let reader else { return nil }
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
        case .revisionDetail: loadFailed && !isLoading && revision != nil
        case .historyComparison:
            if case .failed = compare.content { true } else { false }
        case .revisionPatch: failedPatch != nil && !isCopyingPatch
        default: false
        }
    }

    func retry(_ action: ActivityAction) -> Task<Void, Never>? {
        switch action {
        case .revisionDetail: return revision.flatMap(load)
        case .historyComparison: return compare.retry()
        case .revisionPatch: return failedPatch.flatMap(copyPatch)
        default: return nil
        }
    }

    @discardableResult
    private func load(_ revision: Int) -> Task<Void, Never>? {
        guard let reader else { return nil }
        isLoading = true
        loadFailed = false
        return loadTask.start { [weak self, scope] in
            guard let self else { return }
            let stop = loadTask.stopper { [weak self] in self?.isLoading = false }
            do {
                let (entry, files) = try await activity.perform(.revisionDetail, stage: .readingHistory,
                                                                detail: String(revision), stop: stop) {
                    let entry = try await reader.readRevision(revision, scope: scope)
                    let files = await RevisionFiles.project(entry.changes, filter: trimmedFileFilter, style: style)
                    return (entry, files)
                }
                try Task.checkCancellation()
                self.entry = entry
                self.files = files
                isLoading = false
                let prefer = entry.primaryPath.flatMap { path in entry.changes.first { $0.id == path } }
                    ?? entry.changes.first { !$0.isDirectory && $0.status == .modified }
                    ?? entry.changes.first { !$0.isDirectory } ?? entry.changes.first
                selectFile(prefer?.id)
                onFinished?(.revisionDetail, .success(()))
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                loadFailed = true
                onFinished?(.revisionDetail, .failure(error))
            }
        }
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
