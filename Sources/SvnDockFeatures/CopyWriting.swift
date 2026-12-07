import Foundation
import Observation
import SvnKit

protocol Committing: Sendable {
    func previewLineEndings(_ paths: Set<ChangePath>) async throws -> CommitLineEndingPreview
    func commit(_ request: CommitRequest, events: @escaping @Sendable (TransferEvent) -> Void) async -> CommitAttempt
    func verify(_ request: CommitRequest, since base: Int) async -> CommitVerification
    func recoverLineEndings() async throws -> [LineEndingRecovery]
}

enum CommitAttempt: Sendable {
    case committed(revision: Int)
    case failed(any Error)
    case uncertain(SvnError)
}

enum CommitMilestone: String {
    case svnFinished, restorationFinished, refreshFinished, draftSaved
}

protocol Updating: Sendable {
    func planUpdate(to revision: Int?) async throws -> UpdatePlan
    func update(to revision: Int?, following plan: UpdatePlan?, comparisonDirectory: URL,
                events: @escaping @Sendable (TransferEvent) -> Void) async throws -> UpdateResult
}

protocol SparseManaging: Sendable {
    func listRemoteChildren(at subpath: String?) async throws
        -> (entries: [SVNListEntry], checkedOut: Set<String>, partial: Set<String>)
    func updateSparseChildren(include: [String], exclude: [String],
                              events: @escaping @Sendable (TransferEvent) -> Void) async throws -> UpdateResult
}

public struct CommitLineEndingPreview: Sendable {
    let eligible: Set<ChangePath>
    let skipped: Set<ChangePath>

    static let empty = Self(eligible: [], skipped: [])
    public var eligibleCount: Int { eligible.count }
    public var skippedCount: Int { skipped.count }

    func restricted(to paths: Set<ChangePath>) -> Self {
        .init(eligible: eligible.intersection(paths), skipped: skipped.intersection(paths))
    }
}

public struct CommitSummary: Codable, Equatable, Sendable {
    public let revision: Int
    public let count: Int
    public let verified: Bool
}

public enum CommitResult: Equatable, Sendable {
    case committed(CommitSummary)
    case notCommitted(verified: Bool)
    case uncertain
}

public struct CopyWriteProgress: Equatable, Sendable {
    public let action: ActivityAction
    public let stage: ActivityStage
    public let processed: Int
    public let total: Int?
    public let path: String?
    public var canStop: Bool { ![.editingWorkingCopy, .stopping, .verifyingCommit, .refreshingAfterWrite, .savingSnapshot].contains(stage) }
}

@MainActor
@Observable
final class CopyWriteOperation {
    private(set) var progress: CopyWriteProgress?
    @ObservationIgnored private var stopTransfer: (() -> Void)?
    @ObservationIgnored private var reportTransfer: ((CopyWriteProgress) -> Void)?
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    func start(_ action: ActivityAction, total: Int? = nil,
               run: @escaping @MainActor () async -> Void,
               didFinish: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard progress == nil else { return nil }
        prepare(action, total: total)
        let task = Task {
            await run()
            progress = nil
            self.task = nil
            didFinish()
        }
        self.task = task
        return task
    }

    func prepare(_ action: ActivityAction, total: Int? = nil) {
        let stage: ActivityStage = switch action {
        case .commit: .preparingCommit
        case .update: .preparingUpdate
        case .checkout: .preparingCheckout
        default: .editingWorkingCopy
        }
        progress = .init(action: action, stage: stage,
                         processed: 0, total: total, path: nil)
    }

    func setStage(_ stage: ActivityStage, activity: CopyActivity? = nil) {
        guard let previous = progress else { return }
        let next = CopyWriteProgress(action: previous.action, stage: stage, processed: previous.processed,
                                     total: previous.total, path: previous.path)
        progress = next
        if let activity { activity.setProgress(next) }
        else { reportTransfer?(next) }
    }

    func stop() {
        guard progress?.canStop == true else { return }
        setStage(.stopping)
        stopTransfer?()
    }

    func transfer<Value: Sendable>(activity: CopyActivity,
                                   onLineEndings: (LineEndingRecovery) -> Void = { _ in },
                                   onCommitMilestone: ((CommitMilestone, ContinuousClock.Instant) -> Void)? = nil,
                                   perform: @escaping @Sendable (@escaping @Sendable (TransferEvent) -> Void) async -> Value)
        async -> Value {
        let (events, continuation) = AsyncStream<TransferEvent>.makeStream()
        if let id = SvnActivityScope.id {
            reportTransfer = { activity.advance(id, $0.stage, $0) }
        }
        let worker = Task {
            defer { continuation.finish() }
            return await perform { _ = continuation.yield($0) }
        }
        stopTransfer = { worker.cancel() }
        if progress?.stage == .stopping { worker.cancel() }
        for await event in events {
            switch event {
            case .progress(let svn): publish(svn, activity: activity)
            case .lineEndings(let recovery): onLineEndings(recovery)
            case .commitCommandFinished(let time): onCommitMilestone?(.svnFinished, time)
            case .lineEndingsRestored(let time): onCommitMilestone?(.restorationFinished, time)
            }
        }
        stopTransfer = nil
        reportTransfer = nil
        return await worker.value
    }

    private func publish(_ svn: SVNProgressSnapshot, activity: CopyActivity) {
        guard let previous = progress, previous.canStop else { return }
        let stage: ActivityStage = switch svn.phase {
        case .preparing: previous.stage
        case .processing:
            switch previous.action {
            case .commit: .sendingFiles
            case .checkout: .checkingOutFiles
            default: .updatingFiles
            }
        case .transferring: .transferring
        case .awaitingServer: .awaitingServer
        }
        let next = CopyWriteProgress(action: previous.action, stage: stage, processed: svn.processedItemCount,
                                     total: previous.total, path: svn.currentPath ?? previous.path)
        if next != previous {
            progress = next
            activity.setProgress(next)
        }
    }
}
