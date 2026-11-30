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

struct HistoryPreferences: Codable, Sendable {
    var selection: Set<Int> = []
    var anchor: HistoryScrollAnchor?
    var loadedCount = 0
    var search: String?
    var filters: HistoryFilters?
    var startingRevision: Int?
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
    public var hasMore: Bool { nextBeforeRevision != nil }
    public var canRetryPage: Bool { failedPage != nil && !isLoading }
    public var isAvailable: Bool { reader != nil }

    private let reader: (any HistoryReading)?
    private let activity: CopyActivity
    private let pageTask = LatestTask()
    private var nextBeforeRevision: Int?
    private var failedPage: HistoryPageRequest?
    private var didLoad = false
    private var workingRevision: Int?
    private var countedIncoming: (revision: Int, count: Int)?
    private let restoredCount: Int
    @ObservationIgnored var onFinished: ((ActivityAction, Result<Void, any Error>) -> Void)?
    @ObservationIgnored var onStateChanged: (() -> Void)?

    init(root: URL, reader: (any HistoryReading)?, revisionReader: (any RevisionHistoryReading)?,
         preferences: HistoryPreferences, workingRevision: Int?, activity: CopyActivity) {
        self.reader = reader
        self.activity = activity
        detail = RevisionDetailModel(root: root, reader: revisionReader, activity: activity)
        self.workingRevision = workingRevision
        selection = Set(preferences.selection.sorted().suffix(2))
        scrollAnchor = preferences.anchor
        restoredCount = preferences.loadedCount
        let search = preferences.search ?? ""
        activeSearch = search
        searchText = search
        filters = preferences.filters ?? .init()
        startingRevision = preferences.startingRevision
    }

    var preferences: HistoryPreferences {
        .init(selection: selection, anchor: scrollAnchor, loadedCount: didLoad ? revisions.count : restoredCount,
              search: activeSearch, filters: filters, startingRevision: startingRevision)
    }

    func loadIfNeeded() {
        if !didLoad, failedPage == nil, !isLoading { refresh() }
        updateDetail()
    }

    @discardableResult
    public func refresh() -> Task<Void, Never>? {
        let limit = min(10_000, max(HistoryPageRequest.pageSize, didLoad ? revisions.count : restoredCount))
        return load(.init(limit: limit, startingRevision: startingRevision, search: activeSearch, filters: filters,
                          locatesRevision: missingRevision != nil))
    }

    @discardableResult
    public func loadNextPage() -> Task<Void, Never>? {
        guard !isLoading, failedPage == nil, let nextBeforeRevision else { return nil }
        return load(.init(beforeRevision: nextBeforeRevision, search: activeSearch, filters: filters))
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
        return changeQuery(search: text, filters: filters)
    }

    @discardableResult
    public func clearSearch() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: filters)
    }

    @discardableResult
    public func setFilters(_ filters: HistoryFilters) -> Task<Void, Never>? {
        changeQuery(search: activeSearch, filters: filters)
    }

    @discardableResult
    public func clearQuery() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: .init())
    }

    @discardableResult
    func showLatest() -> Task<Void, Never>? {
        searchText = ""
        return changeQuery(search: "", filters: .init(), force: true)
    }

    @discardableResult
    public func jump(to revision: Int) -> Task<Void, Never>? {
        searchText = "r" + String(revision)
        if !isLoading, activeSearch.isEmpty, filters.isEmpty, revisions.contains(where: { $0.number == revision }) {
            reveal(revision)
            return nil
        }
        return changeQuery(search: "", filters: .init(), revision: revision, force: true)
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

    private func changeQuery(search: String, filters: HistoryFilters, revision: Int? = nil,
                             force: Bool = false) -> Task<Void, Never>? {
        guard force || activeSearch != search || self.filters != filters || startingRevision != revision else { return nil }
        activeSearch = search
        self.filters = filters
        startingRevision = revision
        missingRevision = nil
        pendingReveal = nil
        nextBeforeRevision = nil
        countedIncoming = nil
        updateList()
        return load(.init(startingRevision: revision, search: search, filters: filters,
                          locatesRevision: revision != nil, resetsSelection: true))
    }

    public func setSelection(_ selection: Set<Int>) {
        guard selection.count <= 2, self.selection != selection else { return }
        self.selection = selection
        updateDetail()
        onStateChanged?()
    }

    private func updateDetail() {
        detail.show(selection.count == 1 ? selection.first : nil)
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
        detail.show(nil)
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
                    let markerBase = request.search.isEmpty && request.filters.isEmpty
                        && request.startingRevision == nil && request.beforeRevision == nil ? base : nil
                    return try await reader.readHistoryPage(request, workingRevision: markerBase)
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
                    setSelection(selection.intersection(page.rows.map(\.number)))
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

    private func updateList() {
        var items = revisions.map(HistoryListItem.revision)
        var count: Int?
        if activeSearch.isEmpty, filters.isEmpty, startingRevision == nil,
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
