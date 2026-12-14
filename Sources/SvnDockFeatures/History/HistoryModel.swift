import Foundation
import Observation

public struct RevisionRow: Identifiable, Equatable, Sendable {
    public let number: Int
    public let author: String?
    public let date: Date?
    public let subject: String

    public var id: Int { number }
}

public enum HistoryListItem: Identifiable, Equatable, Sendable {
    public enum ID: Hashable, Codable, Sendable {
        case revision(Int), workingCopy
    }

    case revision(RevisionRow), workingCopy(Int)

    public var id: ID {
        switch self {
        case .revision(let row): .revision(row.number)
        case .workingCopy: .workingCopy
        }
    }
}

public struct HistoryScrollAnchor: Equatable, Codable, Sendable {
    public let item: HistoryListItem.ID
    public let offset: Double

    public init(item: HistoryListItem.ID, offset: Double) {
        self.item = item
        self.offset = offset
    }
}

public struct HistoryFilters: Equatable, Codable, Sendable {
    public let author: String?
    public let from: Date?
    public let before: Date?

    public init(author: String? = nil, from: Date? = nil, before: Date? = nil) {
        let author = author?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = author?.isEmpty == false ? author : nil
        self.from = from
        self.before = before
    }

    public var isEmpty: Bool { author == nil && from == nil && before == nil }
}

public struct HistoryReveal: Sendable {
    public let id = UUID()
    public let revision: Int
}

public struct HistoryScope: Codable, Equatable, Sendable {
    public let path: ChangePath
    public let isDirectory: Bool
    let pin: HistoryFileVersion?
}

struct HistoryPreferences: Codable, Sendable {
    var selection: Set<Int> = []
    var anchor: HistoryScrollAnchor?
    var loadedCount = 0
    var search: String?
    var filters: HistoryFilters?
    var startingRevision: Int?
    var scope: HistoryScope?
}

struct HistoryPageRequest: Equatable, Sendable {
    static let pageSize = 100
    var limit = Self.pageSize
    var beforeRevision: Int?
    var startingRevision: Int?
    var search = ""
    var filters = HistoryFilters()
    var locatesRevision = false
    var resetsSelection = false
    var scope: HistoryScope?
    var selectsFirst = false
    var retainingRevision: Int?
}

struct HistoryPage: Sendable {
    let rows: [RevisionRow]
    let nextBeforeRevision: Int?
    let incomingCount: Int?
}

protocol HistoryReading: Sendable {
    func readHistoryPage(_ request: HistoryPageRequest, workingRevision: Int?) async throws -> HistoryPage
}

@MainActor
@Observable
public final class HistoryModel {
    public let detail: RevisionDetailModel
    public let blame: BlameModel
    public private(set) var revisions: [RevisionRow] = []
    public private(set) var items: [HistoryListItem] = []
    public private(set) var listID = UUID()
    public private(set) var selection: Set<Int>
    public private(set) var scrollAnchor: HistoryScrollAnchor?
    public private(set) var incomingCount: Int?
    public private(set) var isLoading = false
    public private(set) var searchText: String
    public private(set) var activeSearch: String
    public private(set) var filters: HistoryFilters
    public private(set) var startingRevision: Int?
    public private(set) var missingRevision: Int?
    public private(set) var pendingReveal: HistoryReveal?
    public private(set) var scope: HistoryScope?
    public var hasMore: Bool { nextBeforeRevision != nil }
    public var canRetryPage: Bool { failedPage != nil && !isLoading }
    public var isAvailable: Bool { reader != nil }

    private let reader: (any HistoryReading)?
    private let activity: CopyActivity
    private let pageTask = LatestTask()
    private var nextBeforeRevision: Int?
    private var failedPage: HistoryPageRequest?
    private var didLoad = false
    private var needsRefresh = false
    private var workingRevision: Int?
    private var countedIncoming: (revision: Int, count: Int)?
    private let restoredCount: Int
    private let root: URL
    private let revisionReader: (any RevisionHistoryReading)?
    @ObservationIgnored var onFinished: ((ActivityAction, Result<Void, any Error>) -> Void)?
    @ObservationIgnored var onStateChanged: (() -> Void)?

    init(root: URL, reader: (any HistoryReading)?, revisionReader: (any RevisionHistoryReading)?, blameReader: (any BlameReading)?,
         preferences: HistoryPreferences, workingRevision: Int?, activity: CopyActivity) {
        self.root = root
        self.revisionReader = revisionReader
        self.reader = reader
        self.activity = activity
        detail = RevisionDetailModel(root: root, reader: revisionReader, activity: activity)
        blame = BlameModel(reader: blameReader, activity: activity)
        self.workingRevision = workingRevision
        selection = Set(preferences.selection.sorted().suffix(2))
        scrollAnchor = preferences.anchor
        restoredCount = preferences.loadedCount
        let search = preferences.search ?? ""
        activeSearch = search
        searchText = search
        filters = preferences.filters ?? .init()
        startingRevision = preferences.startingRevision
        scope = preferences.scope
    }

    public func makeStandaloneDetail(revision: Int) -> RevisionDetailModel {
        let standalone = RevisionDetailModel(root: root, reader: revisionReader, activity: activity)
        standalone.setComparisonOptions(detail.compare.options)
        standalone.show([revision], scope: scope)
        return standalone
    }

    var preferences: HistoryPreferences {
        .init(selection: selection, anchor: scrollAnchor, loadedCount: didLoad ? revisions.count : restoredCount,
              search: activeSearch, filters: filters, startingRevision: startingRevision, scope: scope)
    }

    func loadIfNeeded() {
        if !didLoad || needsRefresh, failedPage == nil, !isLoading { refresh() }
        updateDetail()
    }

    func didCommit(visible: Bool) {
        guard startingRevision == nil, scope?.pin == nil, didLoad || isLoading || failedPage != nil else { return }
        pageTask.cancel()
        isLoading = false
        failedPage = nil
        needsRefresh = true
        if visible { refresh() }
    }

    func refreshIfLoaded() {
        guard didLoad else { return }
        let limit = min(10_000, max(HistoryPageRequest.pageSize, revisions.count))
        _ = load(.init(limit: limit, startingRevision: startingRevision, search: activeSearch, filters: filters,
                       locatesRevision: missingRevision != nil, resetsSelection: true, scope: scope))
    }

    @discardableResult
    public func refresh() -> Task<Void, Never>? {
        let limit = min(10_000, max(HistoryPageRequest.pageSize, didLoad ? revisions.count : restoredCount))
        let anchorRevision: Int? = if case let .revision(revision) = scrollAnchor?.item { revision } else { nil }
        let loaded = min(anchorRevision ?? Int.max, selection.min() ?? Int.max)
        return load(.init(limit: limit, startingRevision: startingRevision, search: activeSearch, filters: filters,
                          locatesRevision: missingRevision != nil, scope: scope,
                          retainingRevision: didLoad && loaded != Int.max ? loaded : nil))
    }

    @discardableResult
    public func loadNextPage() -> Task<Void, Never>? {
        guard !isLoading, failedPage == nil, let nextBeforeRevision else { return nil }
        return load(.init(beforeRevision: nextBeforeRevision, search: activeSearch, filters: filters, scope: scope))
    }

    @discardableResult
    public func retryPage() -> Task<Void, Never>? {
        guard !isLoading, let failedPage else { return nil }
        return load(failedPage)
    }

    public func waitForPage() async { await pageTask.wait() }

    public func setSearchText(_ text: String) { searchText = text }

    @discardableResult
    public func submitSearch() -> Task<Void, Never>? {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.first.map { $0 == "r" || $0 == "R" } == true ? String(text.dropFirst()) : text
        if !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }), let revision = Int(digits) {
            return jump(to: revision)
        }
        searchText = text
        return changeQuery(search: text, filters: filters, scope: scope)
    }

    @discardableResult
    public func clearSearch() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: filters, scope: scope)
    }

    @discardableResult
    public func setFilters(_ filters: HistoryFilters) -> Task<Void, Never>? {
        changeQuery(search: activeSearch, filters: filters, scope: scope)
    }

    @discardableResult
    public func clearQuery() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: .init(), scope: scope)
    }

    @discardableResult
    func showLatest() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: .init(), scope: nil, force: true)
    }

    @discardableResult
    public func jump(to revision: Int) -> Task<Void, Never>? {
        jump(to: revision, scope: scope)
    }

    func jumpInWorkingCopy(to revision: Int) -> Task<Void, Never>? {
        jump(to: revision, scope: nil)
    }

    private func jump(to revision: Int, scope: HistoryScope?) -> Task<Void, Never>? {
        searchText = "r" + String(revision)
        if !isLoading, self.scope == scope, activeSearch.isEmpty, filters.isEmpty, revisions.contains(where: { $0.number == revision }) {
            reveal(revision)
            return nil
        }
        return changeQuery(search: "", filters: .init(), scope: scope, revision: revision, force: true)
    }

    @discardableResult
    public func clearScope() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: .init(), scope: nil)
    }

    @discardableResult
    public func scopeToFile(_ file: RevisionFileChange) -> Task<Void, Never>? {
        guard let version = file.after ?? file.before else { return nil }
        let scope = HistoryScope(path: file.displayPath, isDirectory: file.isDirectory, pin: version)
        return openScope(scope)
    }

    func openWorkingFile(_ path: ChangePath, isDirectory: Bool, annotate: Bool) -> Task<Void, Never>? {
        let scope = HistoryScope(path: path, isDirectory: isDirectory, pin: nil)
        let page = openScope(scope)
        guard annotate, !isDirectory else { return page }
        return Task { [weak self] in
            await page?.value
            guard let self, self.scope == scope else { return }
            await detail.waitForDetail()
            guard self.scope == scope, let file = detail.selectedFile else { return }
            await showBlame(for: file)?.value
        }
    }

    private func openScope(_ scope: HistoryScope) -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: .init(), scope: scope, selectsFirst: true, force: true)
    }

    @discardableResult
    public func showBlame(for file: RevisionFileChange) -> Task<Void, Never>? {
        guard scope?.isDirectory == false, !file.isDirectory, file.id == detail.selectedFile?.id,
              let version = file.after ?? file.before, let repository = detail.entry?.repository else { return nil }
        return blame.show(.init(version: version, repository: repository))
    }

    @discardableResult
    public func followBlame(_ line: BlameRow) -> Task<Void, Never>? {
        guard let revision = line.revision else { return nil }
        blame.close()
        return jump(to: revision)
    }

    public func didReveal(_ request: HistoryReveal) {
        if pendingReveal?.id == request.id { pendingReveal = nil }
    }

    private func reveal(_ revision: Int) {
        scrollAnchor = .init(item: .revision(revision), offset: 0)
        pendingReveal = .init(revision: revision)
        setSelection([revision])
        onStateChanged?()
    }

    private func changeQuery(search: String, filters: HistoryFilters, scope: HistoryScope?, revision: Int? = nil,
                             selectsFirst: Bool = false, force: Bool = false) -> Task<Void, Never>? {
        guard force || activeSearch != search || self.filters != filters || self.scope != scope
            || startingRevision != revision else { return nil }
        if self.scope != scope { blame.close() }
        self.scope = scope
        activeSearch = search
        self.filters = filters
        startingRevision = revision
        missingRevision = nil
        pendingReveal = nil
        nextBeforeRevision = nil
        countedIncoming = nil
        updateList()
        return load(.init(startingRevision: revision, search: search, filters: filters,
                          locatesRevision: revision != nil, resetsSelection: true, scope: scope, selectsFirst: selectsFirst))
    }

    public func setSelection(_ selection: Set<Int>) {
        guard selection.count <= 2, self.selection != selection else { return }
        self.selection = selection
        blame.close()
        updateDetail()
        onStateChanged?()
    }

    private func updateDetail() {
        detail.show(selection, scope: scope)
    }

    public func rememberScroll(_ anchor: HistoryScrollAnchor?, persist: Bool = false) {
        if scrollAnchor != anchor { scrollAnchor = anchor }
        if persist { onStateChanged?() }
    }

    func setWorkingRevision(_ revision: Int?) {
        guard workingRevision != revision else { return }
        workingRevision = revision
        updateList()
    }

    func stop() {
        pageTask.cancel()
        isLoading = false
        detail.show([])
        blame.close()
    }

    func repositoryRelocated(reload: Bool) {
        stop()
        failedPage = nil
        countedIncoming = nil
        nextBeforeRevision = nil
        if reload {
            refresh()
            updateDetail()
        } else {
            didLoad = false
        }
    }

    private func load(_ request: HistoryPageRequest) -> Task<Void, Never>? {
        guard let reader else { return nil }
        isLoading = true
        failedPage = nil
        return pageTask.start { [weak self] in
            guard let self else { return }
            let base = workingRevision
            let stop = pageTask.stopper { [weak self] in self?.isLoading = false }
            do {
                let page = try await activity.perform(.history, stage: .readingHistory, stop: stop) {
                    let markerBase = request.scope == nil && request.search.isEmpty && request.filters.isEmpty
                        && request.startingRevision == nil && request.beforeRevision == nil ? base : nil
                    return try await Self.readPage(request, from: reader, workingRevision: markerBase)
                }
                try Task.checkCancellation()
                if request.locatesRevision, page.rows.first?.number != request.startingRevision {
                    missingRevision = request.startingRevision
                    isLoading = false
                    onFinished?(.history, .success(()))
                    return
                }
                if let before = request.beforeRevision {
                    revisions.append(contentsOf: page.rows.filter { $0.number < before })
                } else {
                    revisions = page.rows
                    needsRefresh = false
                    countedIncoming = base.flatMap { base in page.incomingCount.map { (base, $0) } }
                }
                nextBeforeRevision = page.nextBeforeRevision
                didLoad = true
                isLoading = false
                updateList()
                if request.locatesRevision, let revision = request.startingRevision {
                    reveal(revision)
                } else if request.resetsSelection {
                    scrollAnchor = nil
                    let selection = request.selectsFirst
                        ? Set(page.rows.prefix(1).map(\.number))
                        : selection.intersection(page.rows.map(\.number))
                    setSelection(selection)
                    updateDetail()
                }
                if request.resetsSelection { onStateChanged?() }
                onFinished?(.history, .success(()))
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                failedPage = request
                onFinished?(.history, .failure(error))
            }
        }
    }

    @concurrent
    private static func readPage(_ request: HistoryPageRequest, from reader: any HistoryReading,
                                 workingRevision: Int?) async throws -> HistoryPage {
        let first = try await reader.readHistoryPage(request, workingRevision: workingRevision)
        guard let retained = request.retainingRevision else { return first }
        var rows = first.rows
        var next = first.nextBeforeRevision
        while let cursor = next, cursor > retained {
            try Task.checkCancellation()
            let page = try await reader.readHistoryPage(
                .init(beforeRevision: cursor, search: request.search, filters: request.filters, scope: request.scope),
                workingRevision: nil
            )
            rows.append(contentsOf: page.rows.filter { $0.number < cursor })
            next = page.nextBeforeRevision.flatMap { $0 < cursor ? $0 : nil }
        }
        return .init(rows: rows, nextBeforeRevision: next, incomingCount: first.incomingCount)
    }

    private func updateList() {
        var items = revisions.map(HistoryListItem.revision)
        var count: Int?
        if scope == nil, activeSearch.isEmpty, filters.isEmpty, startingRevision == nil,
           let base = workingRevision, !revisions.isEmpty {
            if let boundary = revisions.firstIndex(where: { $0.number <= base }) {
                items.insert(.workingCopy(base), at: boundary)
                count = boundary
            } else if !hasMore {
                items.append(.workingCopy(base))
                count = revisions.count
            } else if countedIncoming?.revision == base {
                count = countedIncoming?.count
            }
        }
        if incomingCount != count { incomingCount = count }
        if self.items != items {
            self.items = items
            listID = UUID()
        }
    }
}
