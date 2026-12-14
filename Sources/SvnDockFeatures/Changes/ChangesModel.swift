import Foundation
import Observation

@MainActor
@Observable
public final class ChangesModel {
    public enum Phase: Sendable { case idle, refreshing, classifying, failed }
    public enum RefreshReason: Sendable { case manual, fileEvents }

    public private(set) var phase: Phase = .idle
    public private(set) var lastRefreshReason: RefreshReason?
    public private(set) var info: CopyInfo?
    public private(set) var lastRefreshed: Date?
    public private(set) var outline: ChangesProjection
    public let compare: CompareModel
    public var sections: [ChangeSection] { outline.sections }
    public var counts: CopyCounts? { outline.counts }
    public var hasIncompleteUpdate: Bool { data?.hasIncompleteUpdate == true }
    public var filter: String { options.filter }
    public var style: ChangeViewStyle { options.style }
    public var sort: ChangeSortOrder { options.sort }
    public var showIgnored: Bool { options.showIgnored }
    public var groups: [ChangeGroup] { options.groups }
    public var commitMessage: String { draft.message }
    public var recentCommitMessages: [String] { draft.recentMessages }
    public var keepsRepositoryLineEndings: Bool { draft.keepRepositoryLineEndings ?? commitPreferences.preservesRepositoryLineEndings }
    public var acceptsDraftEdits: Bool { canEditDraft?() ?? true }
    public var checkedCount: Int { outline.commitScope.count }
    public var requiredParentCount: Int { outline.commitScope.requiredParents.count }
    public var composerEditorHeight: Double? { options.composerEditorHeight }
    public var commitBlock: CommitBlock? {
        if !acceptsDraftEdits { return .operationRunning }
        if isProjectingCommitScope { return .scopeUpdating }
        if checkedCount == 0 { return .nothingChecked }
        if let parent = outline.commitScope.missingParent { return .missingParent(parent) }
        if draft.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missingMessage }
        return nil
    }
    public private(set) var commitFocusRequest: UUID?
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
    @ObservationIgnored var onDraftChanged: (() -> Void)?
    @ObservationIgnored var onCommitScopeChanged: (() -> Void)?
    @ObservationIgnored var onSelectionChanged: (() -> Void)?
    @ObservationIgnored var showConflictSelection: ((ChangePath?) -> Void)?
    @ObservationIgnored var canEditDraft: (() -> Bool)?
    @ObservationIgnored var onRefreshFinished: ((Result<Void, any Error>) async -> Void)?
    @ObservationIgnored var onRefreshAvailable: (() -> Void)?
    @ObservationIgnored private(set) var cached: ClassifiedScan?
    @ObservationIgnored private var savedAnchor: ChangeScrollAnchor?
    @ObservationIgnored private var filteredAnchor: ChangeScrollAnchor?
    @ObservationIgnored private var revealedSectionID: UUID?
    private var options: ChangesOptions
    private(set) var draft: CommitDraft
    private var commitPreferences = CommitPreferences()
    private var isProjectingCommitScope = false
    private var filteredExpansion: [ChangeNodeID: Bool] = [:]
    private var appliedFilter: String
    private var sectionReveal: ChangeSectionReveal?
    private var data: ChangesData?
    private var comparisonActive = false
    private var comparisonNeedsRescan = false
    private let root: URL
    private let reader: any StatusReading & ChangeClassifying
    private let includesFinderStatus: Bool
    private let slots: RefreshSlots
    private let activity: CopyActivity
    private let refreshTask = LatestTask()
    private let projectionTask = LatestTask()
    private let filterTask = LatestTask()

    init(restored: RestoredCopy, reader: any StatusReading & ChangeClassifying, slots: RefreshSlots, activity: CopyActivity,
         includesFinderStatus: Bool = false) {
        let options = restored.state.changes ?? ChangesOptions()
        self.options = options
        draft = restored.state.draft ?? .init()
        selection = options.selection
        savedAnchor = options.scrollAnchor
        appliedFilter = Self.trimmed(options.filter)
        cached = restored.state.snapshot
        info = cached?.scan.info
        lastRefreshed = cached?.scan.status.scannedAt
        data = restored.changes
        outline = restored.projection
        self.root = URL(fileURLWithPath: restored.registration.path, isDirectory: true)
        self.reader = reader
        self.includesFinderStatus = includesFinderStatus
        self.slots = slots
        self.activity = activity
        compare = CompareModel(root: root, reader: reader as? any ContentReading, activity: activity)
    }

    var savedOptions: ChangesOptions {
        var options = options
        options.selection = selection
        options.scrollAnchor = savedAnchor
        return options
    }

    @discardableResult
    public func refresh(reason: RefreshReason = .manual) -> Task<Void, Never> {
        lastRefreshReason = reason
        phase = .refreshing
        return refreshTask.start { [weak self, slots] in
            await slots.run { [weak self] in await self?.refreshInSlot() }
        }
    }

    public func waitForRefresh() async { await refreshTask.wait() }

    func stopRefreshing() {
        refreshTask.cancel()
        projectionTask.cancel()
        filterTask.cancel()
    }

    func localTarget(at path: ChangePath) -> CompareTarget? { data?.comparisonTargets[path] }

    public func isConflicted(_ path: ChangePath) -> Bool { localTarget(at: path)?.row.status == .conflict }

    var conflictPaths: [ChangePath] {
        data?.sections.first { $0.kind == .conflicts }?.rows.map(\.path)
            .sorted { ChangesData.precedes($0, $1, order: options.sort) } ?? []
    }

    func affectedLocalCount(_ paths: Set<ChangePath>) -> Int {
        guard let data else { return paths.count }
        let recursive = Set(paths.filter { path in
            guard let target = localTarget(at: path) else { return false }
            return [.added, .deleted, .missing].contains(target.row.status)
        })
        guard !recursive.isEmpty else { return paths.count }
        return paths.count + data.changedPaths.count { path in
            guard !paths.contains(path) else { return false }
            var parent = path.parent
            while let current = parent {
                if recursive.contains(current) { return true }
                parent = current.parent
            }
            return false
        }
    }

    public func setCommitMessage(_ message: String) {
        guard acceptsDraftEdits, draft.message != message else { return }
        draft.message = message
        onDraftChanged?()
    }

    public func requestCommitFocus() {
        if acceptsDraftEdits { commitFocusRequest = UUID() }
    }

    public func didFocusCommitMessage(_ request: UUID) {
        if commitFocusRequest == request { commitFocusRequest = nil }
    }

    public func setKeepsRepositoryLineEndings(_ keeps: Bool) {
        guard acceptsDraftEdits, keeps != keepsRepositoryLineEndings else { return }
        draft.keepRepositoryLineEndings = keeps
        onDraftChanged?()
    }

    func recordSuccessfulCommit(_ message: String, submittedFrom original: String) {
        draft.recordSuccess(message, submittedFrom: original, limit: commitPreferences.recentMessageLimit)
        onDraftChanged?()
    }

    func applyCommitPreferences(_ preferences: CommitPreferences) {
        let previous = keepsRepositoryLineEndings
        commitPreferences = preferences
        if draft.recentMessages.count > preferences.recentMessageLimit {
            draft.trimRecentMessages(to: preferences.recentMessageLimit)
            onDraftChanged?()
        } else if previous != keepsRepositoryLineEndings {
            onDraftChanged?()
        }
    }

    func dropCachedSnapshot() async throws {
        refreshTask.cancel()
        await refreshTask.wait()
        try await (reader as? EngineReader)?.clearClassificationCache()
        cached = nil
        lastRefreshed = nil
        phase = .idle
    }

    var commitCandidates: CommitCandidates? { data?.commitCandidates }

    public func rememberComposerEditorHeight(_ height: Double) {
        guard height.isFinite, height > 0, height != options.composerEditorHeight else { return }
        options.composerEditorHeight = height
        onStateChanged?()
    }

    public var toggleIncludesSelected: Bool? { toggleIncludes(selection) }

    public func canSetIncluded(_ included: Bool, for paths: Set<ChangePath>) -> Bool {
        guard acceptsDraftEdits, let candidates = commitCandidates else { return false }
        let eligible = candidates.eligible(paths).subtracting(outline.commitScope.requiredParents)
        return eligible.contains { candidates.shouldInclude([$0], draft: draft) == included }
    }

    @discardableResult
    public func setIncluded(_ included: Bool, for paths: Set<ChangePath>) -> Task<Void, Never>? {
        guard canSetIncluded(included, for: paths), let candidates = commitCandidates else { return nil }
        let eligible = candidates.eligible(paths).subtracting(outline.commitScope.requiredParents)
        candidates.setIncluded(included, paths: eligible, draft: &draft)
        onDraftChanged?()
        isProjectingCommitScope = true
        return rebuildProjection()
    }

    public func toggleIncludes(_ paths: Set<ChangePath>) -> Bool? {
        guard acceptsDraftEdits, let candidates = data?.commitCandidates else { return nil }
        let eligible = candidates.eligible(paths)
        guard !eligible.isEmpty else { return nil }
        return candidates.shouldInclude(eligible, draft: draft)
    }

    @discardableResult
    public func toggleCommitPaths(_ paths: Set<ChangePath>) -> Task<Void, Never>? {
        guard acceptsDraftEdits, let candidates = data?.commitCandidates else { return nil }
        let eligible = candidates.eligible(paths)
        guard !eligible.isEmpty else { return nil }
        let included = candidates.shouldInclude(eligible, draft: draft)
        candidates.setIncluded(included, paths: eligible, draft: &draft)
        onDraftChanged?()
        isProjectingCommitScope = true
        return rebuildProjection()
    }

    @discardableResult
    public func onlyCommitPaths(_ paths: Set<ChangePath>) -> Task<Void, Never>? {
        guard acceptsDraftEdits, let candidates = data?.commitCandidates else { return nil }
        let eligible = candidates.eligible(paths)
        guard !eligible.isEmpty else { return nil }
        candidates.includeOnly(eligible, draft: &draft)
        onDraftChanged?()
        requestCommitFocus()
        isProjectingCommitScope = true
        return rebuildProjection()
    }

    public func canMoveToGroup(_ path: ChangePath) -> Bool {
        guard let candidates = data?.commitCandidates else { return false }
        return candidates.actual.contains(path) || candidates.noise.contains(path)
    }

    @discardableResult
    public func createGroup(named rawName: String, initialPaths: Set<ChangePath> = []) -> ChangeGroup? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let movable = initialPaths.filter(canMoveToGroup)
        for index in options.groups.indices {
            options.groups[index].paths.subtract(movable)
        }
        let group = ChangeGroup(name: name, paths: movable)
        options.groups.append(group)
        options.expansion[.group(group.id)] = true
        onStateChanged?()
        rebuildProjection()
        return group
    }

    @discardableResult
    public func renameGroup(_ id: UUID, to rawName: String) -> Task<Void, Never>? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = options.groups.firstIndex(where: { $0.id == id }),
              options.groups[index].name != name else { return nil }
        options.groups[index].name = name
        onStateChanged?()
        return rebuildProjection()
    }

    @discardableResult
    public func deleteGroup(_ id: UUID) -> Task<Void, Never>? {
        guard let index = options.groups.firstIndex(where: { $0.id == id }) else { return nil }
        options.groups.remove(at: index)
        options.expansion.removeValue(forKey: .group(id))
        onStateChanged?()
        return rebuildProjection()
    }

    @discardableResult
    public func movePaths(_ paths: Set<ChangePath>, toGroup targetID: UUID?) -> Task<Void, Never>? {
        let movable = paths.filter(canMoveToGroup)
        guard !movable.isEmpty else { return nil }
        if let targetID, !options.groups.contains(where: { $0.id == targetID }) { return nil }
        var changed = false
        for index in options.groups.indices {
            if options.groups[index].id == targetID {
                let before = options.groups[index].paths.count
                options.groups[index].paths.formUnion(movable)
                if options.groups[index].paths.count != before { changed = true }
            } else {
                let before = options.groups[index].paths.count
                options.groups[index].paths.subtract(movable)
                if options.groups[index].paths.count != before { changed = true }
            }
        }
        guard changed else { return nil }
        if let targetID {
            options.expansion[.group(targetID)] = true
        } else {
            options.expansion[.section(.changes)] = true
        }
        onStateChanged?()
        return rebuildProjection()
    }

    public func committablePaths(inGroup id: UUID) -> Set<ChangePath> {
        guard let group = options.groups.first(where: { $0.id == id }),
              let candidates = data?.commitCandidates else { return [] }
        return candidates.eligible(group.paths)
    }

    @discardableResult
    public func toggleGroup(_ id: UUID) -> Task<Void, Never>? {
        let paths = committablePaths(inGroup: id)
        guard !paths.isEmpty else { return nil }
        return toggleCommitPaths(paths)
    }

    @discardableResult
    public func commitOnlyGroup(_ id: UUID) -> Task<Void, Never>? {
        let paths = committablePaths(inGroup: id)
        guard !paths.isEmpty else { return nil }
        return onlyCommitPaths(paths)
    }

    public func committableDefaultPaths() -> Set<ChangePath> {
        guard let data else { return [] }
        let grouped = options.groups.reduce(into: Set<ChangePath>()) { $0.formUnion($1.paths) }
        let defaultPaths = data.sections
            .filter { $0.kind == .changes }
            .flatMap(\.rows)
            .map(\.path)
            .filter { !grouped.contains($0) }
        return data.commitCandidates.eligible(Set(defaultPaths))
    }

    @discardableResult
    public func commitOnlyDefaultChanges() -> Task<Void, Never>? {
        let paths = committableDefaultPaths()
        guard !paths.isEmpty else { return nil }
        return onlyCommitPaths(paths)
    }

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

    func waitForFilter() async {
        await filterTask.wait()
        await projectionTask.wait()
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

    public func historyRow(for path: ChangePath) -> ChangeRow? {
        guard let target = data?.comparisonTargets[path], target.hasBase else { return nil }
        return target.row
    }

    public func setSelection(_ paths: Set<ChangePath>) {
        let selection = paths.intersection(data?.paths ?? [])
        onSelectionChanged?()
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

    public func makeStandaloneCompare(for path: ChangePath) -> CompareModel? {
        guard let target = data?.comparisonTargets[path], target.row.status != .conflict else { return nil }
        let standalone = CompareModel(root: root, reader: reader as? any ContentReading, activity: activity)
        standalone.apply(compare.options)
        standalone.show(target, paths: data?.changedPaths ?? [])
        return standalone
    }

    public func refreshStandaloneCompare(_ standalone: CompareModel, for path: ChangePath) {
        let target = data?.comparisonTargets[path]
        let conflict = target?.row.status == .conflict
        standalone.show(conflict ? nil : target, paths: data?.changedPaths ?? [], rescan: true)
    }

    private func updateComparison(rescan: Bool = false) {
        guard comparisonActive else { return }
        let target = selection.count == 1 ? selection.first.flatMap { data?.comparisonTargets[$0] } : nil
        let conflict = target?.row.status == .conflict
        showConflictSelection?(conflict ? target?.row.path : nil)
        compare.show(conflict ? nil : target, paths: data?.changedPaths ?? [], rescan: rescan)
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
        guard let sectionData = data?.sections.first(where: { $0.kind == section }) else { return }
        let targetNode: ChangeNodeID
        if section.allowsCommit {
            let groupedPaths = options.groups.reduce(into: Set<ChangePath>()) { $0.formUnion($1.paths) }
            let hasUngrouped = sectionData.rows.contains { !groupedPaths.contains($0.path) }
            if !hasUngrouped,
               let group = options.groups.first(where: { group in sectionData.rows.contains { group.paths.contains($0.path) } }) {
                targetNode = .group(group.id)
            } else {
                targetNode = .section(section)
            }
        } else {
            targetNode = .section(section)
        }
        revealNode(targetNode, section: section)
    }

    func revealFinderSelection() {
        guard let sections = data?.sections else { return }
        if let conflicts = sections.first(where: { $0.kind == .conflicts && $0.rows.contains { selection.contains($0.path) } }) {
            revealSection(conflicts.kind)
            return
        }
        if let group = options.groups.first(where: { group in
            selection.contains { canMoveToGroup($0) && group.paths.contains($0) }
        }) {
            revealNode(.group(group.id), section: .changes)
            return
        }
        if let section = sections.first(where: { section in section.rows.contains { selection.contains($0.path) } }) {
            revealSection(section.kind)
        }
    }

    private func revealNode(_ node: ChangeNodeID, section: ChangeSectionKind) {
        filterTask.cancel()
        options.filter = ""
        applyFilter("")
        options.expansion[node] = true
        sectionReveal = .init(section: section, node: node)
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
        let stop = refreshTask.stopper { [weak self] in
            self?.phase = .idle
            self?.onRefreshAvailable?()
        }
        defer { if !Task.isCancelled { onRefreshAvailable?() } }
        do {
            try await activity.perform(.refresh, stage: .readingStatus, stop: stop) {
                try await readChanges()
            }
            if !Task.isCancelled { await onRefreshFinished?(.success(())) }
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
            await onRefreshFinished?(.failure(error))
        }
    }

    private func readChanges() async throws {
        let scan = try await reader.readStatus(includeIgnored: showIgnored || includesFinderStatus)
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
        var pruned = draft
        settled.commitCandidates.prune(&pruned)
        if pruned != draft {
            draft = pruned
            onDraftChanged?()
        }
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
        projectionTask.start { [weak self, data, options, draft, appliedFilter, outline] in
            let projection = await Self.project(data, options: options, draft: draft, filter: appliedFilter, previous: outline)
            guard let self, !Task.isCancelled else { return }
            isProjectingCommitScope = false
            if projection.id != self.outline.id {
                let changed = projection.commitScope.lineEndingCandidates != self.outline.commitScope.lineEndingCandidates
                self.outline = projection
                if changed { onCommitScopeChanged?() }
            }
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
    private static func project(_ data: ChangesData?, options: ChangesOptions, draft: CommitDraft, filter: String,
                                previous: ChangesProjection) async -> ChangesProjection {
        let projection = data?.project(options: options, filter: filter, draft: draft) ?? .empty
        return projection.keepingIdentityIfEqual(to: previous)
    }
}
