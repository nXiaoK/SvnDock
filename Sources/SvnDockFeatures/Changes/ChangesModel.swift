import Foundation
import Observation

@MainActor
@Observable
public final class ChangesModel {
    public enum Phase: Sendable { case idle, refreshing, classifying, failed }

    public private(set) var phase: Phase = .idle
    public private(set) var info: CopyInfo?
    public private(set) var lastRefreshed: Date?
    public private(set) var outline: ChangesProjection
    public let compare: CompareModel
    public var sections: [ChangeSection] { outline.sections }
    public var counts: CopyCounts? { outline.counts }
    public var filter: String { options.filter }
    public var style: ChangeViewStyle { options.style }
    public var sort: ChangeSortOrder { options.sort }
    public var showIgnored: Bool { options.showIgnored }
    public private(set) var selection: Set<ChangePath>
    public var selectionSummary: [SelectedStatusCount] {
        var counts: [ChangeRow.Status: Int] = [:]
        for path in selection {
            if let status = data?.comparisonTargets[path]?.row.status { counts[status, default: 0] += 1 }
        }
        return ChangeRow.Status.allCases.compactMap { status in
            counts[status].map { SelectedStatusCount(status: status, count: $0) }
        }
    }
    public var expansion: [ChangeNodeID: Bool] { outline.filter.isEmpty ? options.expansion : filteredExpansion }
    public var scrollAnchor: ChangeScrollAnchor? { outline.filter.isEmpty ? savedAnchor : filteredAnchor }
    public var pendingSectionReveal: ChangeSectionReveal? {
        sectionReveal?.id == revealedSectionID ? nil : sectionReveal
    }

    @ObservationIgnored var onStateChanged: (() -> Void)?
    @ObservationIgnored var onRefreshFinished: ((Result<Void, any Error>) -> Void)?
    @ObservationIgnored private(set) var cached: ClassifiedScan?
    @ObservationIgnored private var savedAnchor: ChangeScrollAnchor?
    @ObservationIgnored private var filteredAnchor: ChangeScrollAnchor?
    @ObservationIgnored private var revealedSectionID: UUID?
    private var options: ChangesOptions
    private var filteredExpansion: [ChangeNodeID: Bool] = [:]
    private var appliedFilter: String
    private var sectionReveal: ChangeSectionReveal?
    private var data: ChangesData?
    private var comparisonActive = false
    private var comparisonNeedsRescan = false
    private let reader: any StatusReading & ChangeClassifying
    private let slots: RefreshSlots
    private let activity: CopyActivity
    private let refreshTask = LatestTask()
    private let projectionTask = LatestTask()
    private let filterTask = LatestTask()

    init(restored: RestoredCopy, reader: any StatusReading & ChangeClassifying, slots: RefreshSlots, activity: CopyActivity) {
        let options = restored.state.changes ?? ChangesOptions()
        self.options = options
        selection = options.selection
        savedAnchor = options.scrollAnchor
        appliedFilter = Self.trimmed(options.filter)
        cached = restored.state.snapshot
        info = cached?.scan.info
        lastRefreshed = cached?.scan.status.scannedAt
        data = restored.changes
        outline = restored.projection
        self.reader = reader
        self.slots = slots
        self.activity = activity
        compare = CompareModel(root: URL(fileURLWithPath: restored.registration.path, isDirectory: true),
                               reader: reader as? any ContentReading, activity: activity)
    }

    var savedOptions: ChangesOptions {
        var options = options
        options.selection = selection
        options.scrollAnchor = savedAnchor
        return options
    }

    @discardableResult
    public func refresh() -> Task<Void, Never> {
        phase = .refreshing
        return refreshTask.start { [weak self, slots] in
            await slots.run { [weak self] in await self?.refreshInSlot() }
        }
    }

    public func waitForRefresh() async { await refreshTask.wait() }

    public func setFilter(_ filter: String) {
        guard filter != options.filter else { return }
        options.filter = filter
        filterTask.start { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            onStateChanged?()
            applyFilter(Self.trimmed(filter))
        }
    }

    @discardableResult
    public func setStyle(_ style: ChangeViewStyle) -> Task<Void, Never>? {
        guard style != options.style else { return nil }
        options.style = style
        onStateChanged?()
        return rebuildProjection()
    }

    @discardableResult
    public func setSort(_ sort: ChangeSortOrder) -> Task<Void, Never>? {
        guard sort != options.sort else { return nil }
        options.sort = sort
        onStateChanged?()
        return rebuildProjection()
    }

    public func setShowIgnored(_ shows: Bool) {
        guard shows != options.showIgnored else { return }
        options.showIgnored = shows
        onStateChanged?()
        if shows, cached?.scan.includesIgnored != true {
            refresh()
        } else {
            rebuildProjection()
        }
    }

    public func setSelection(_ paths: Set<ChangePath>) {
        let selection = paths.intersection(data?.paths ?? [])
        guard selection != self.selection else { return }
        self.selection = selection
        updateComparison()
        onStateChanged?()
    }

    func setComparisonActive(_ active: Bool) {
        comparisonActive = active
        if active {
            updateComparison(rescan: comparisonNeedsRescan)
            comparisonNeedsRescan = false
        }
    }

    private func updateComparison(rescan: Bool = false) {
        guard comparisonActive else { return }
        let target = selection.count == 1 ? selection.first.flatMap { data?.comparisonTargets[$0] } : nil
        compare.show(target, paths: data?.changedPaths ?? [], rescan: rescan)
    }

    public func setExpanded(_ node: ChangeNodeID, to expanded: Bool) {
        if outline.filter.isEmpty {
            guard options.expansion[node] != expanded else { return }
            options.expansion[node] = expanded
            onStateChanged?()
        } else {
            filteredExpansion[node] = expanded
        }
    }

    public func revealSection(_ section: ChangeSectionKind) {
        guard data?.sections.contains(where: { $0.kind == section }) == true else { return }
        filterTask.cancel()
        options.filter = ""
        applyFilter("")
        options.expansion[.section(section)] = true
        sectionReveal = .init(section: section)
        onStateChanged?()
    }

    public func didRevealSection(_ request: ChangeSectionReveal) {
        if sectionReveal?.id == request.id { revealedSectionID = request.id }
    }

    public func rememberScroll(_ anchor: ChangeScrollAnchor?, persist: Bool = false) {
        if !outline.filter.isEmpty {
            filteredAnchor = anchor
        } else {
            savedAnchor = anchor
            if persist { onStateChanged?() }
        }
    }

    private func refreshInSlot() async {
        let stop = refreshTask.stopper { [weak self] in self?.phase = .idle }
        do {
            try await activity.perform(.refresh, stage: .readingStatus, stop: stop) {
                try await readChanges()
            }
            if !Task.isCancelled { onRefreshFinished?(.success(())) }
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
            onRefreshFinished?(.failure(error))
        }
    }

    private func readChanges() async throws {
        let scan = try await reader.readStatus(includeIgnored: showIgnored)
        try Task.checkCancellation()
        if info != scan.info { info = scan.info }
        phase = .classifying
        activity.setStage(.classifying)
        if cached == nil {
            let provisional = await Self.makeData(scan: scan, classification: nil)
            try Task.checkCancellation()
            data = provisional
            await rebuildProjection().value
            try Task.checkCancellation()
        }
        let classification = try await reader.classify(scan)
        let settled = await Self.makeData(scan: scan, classification: classification)
        try Task.checkCancellation()
        cached = ClassifiedScan(scan: scan, classification: classification)
        data = settled
        let availableSelection = selection.intersection(settled.paths)
        if selection != availableSelection { selection = availableSelection }
        comparisonNeedsRescan = !comparisonActive
        updateComparison(rescan: true)
        lastRefreshed = scan.status.scannedAt
        await rebuildProjection().value
        await projectionTask.wait()
        try Task.checkCancellation()
        phase = .idle
        onStateChanged?()
    }

    private func applyFilter(_ filter: String) {
        guard filter != appliedFilter else { return }
        filteredExpansion.removeAll()
        filteredAnchor = nil
        appliedFilter = filter
        rebuildProjection()
    }

    @discardableResult
    private func rebuildProjection() -> Task<Void, Never> {
        projectionTask.start { [weak self, data, options, appliedFilter, outline] in
            let projection = await Self.project(data, options: options, filter: appliedFilter, previous: outline)
            guard let self, !Task.isCancelled, projection.id != self.outline.id else { return }
            self.outline = projection
        }
    }

    nonisolated static func trimmed(_ filter: String) -> String {
        filter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @concurrent
    private static func makeData(scan: CopyScan, classification: CopyClassification?) async -> ChangesData {
        ChangesData(scan, natures: classification?.natures ?? [:], provisional: classification == nil)
    }

    @concurrent
    private static func project(_ data: ChangesData?, options: ChangesOptions, filter: String,
                                previous: ChangesProjection) async -> ChangesProjection {
        let projection = data?.project(options: options, filter: filter) ?? .empty
        return projection.keepingIdentityIfEqual(to: previous)
    }
}
