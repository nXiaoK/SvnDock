import AppKit
import Foundation
import Observation
import SvnDockCore

/// Own Finder routing and durable command-queue state independently of workspace presentation.
@MainActor
@Observable
final class FinderCommandRouter {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) { self.workspace = workspace }

    var finderIntegrationError: String?

    var finderQueueCoordinator: FinderCommandQueueCoordinator?

    var finderBadgeRequestStore: FinderBadgeRefreshRequestStore?

    var finderConsumerLease: FinderCommandConsumerLease?

    var didRecoverFinderClaims = false

    var isPreparingFinderQueue = false { didSet { workspace.interactionGate.signal() } }

    var processingFinderCommandIDs: Set<UUID> = []

    var finalizingFinderCommandIDs: Set<UUID> = [] {
        didSet {
            workspace.interactionGate.signal()
            if finalizingFinderCommandIDs.isEmpty { workspace.startDifferenceClassificationIfNeeded() }
        }
    }

    var rejectedFinderCommandIDs: Set<UUID> = []

    var isFinderQueueRecoveryPaused = false

    var finderQueueRecoveryErrorID: UUID?

    var isDrainingFinderQueue = false

    var activeFinderCommandID: UUID? {
        didSet {
            workspace.interactionGate.signal()
            if activeFinderCommandID == nil { workspace.startDifferenceClassificationIfNeeded() }
        }
    }

    var finderQueueRecoveryNeedsRetry: Bool {
        isFinderQueueRecoveryPaused
            && workspace.presentedError?.id == finderQueueRecoveryErrorID
    }

    func finderCommandDiagnostics() async throws -> [FinderCommandDiagnostic] {
        try await workspace.service.finderCommandDiagnostics()
    }

    func dismissFinderCommandDiagnostic(id: String) async throws {
        try await workspace.service.dismissFinderCommandDiagnostic(id: id)
    }

    func pruneFinderCommandReceipts(olderThan cutoff: Date) async throws -> Int {
        try await workspace.service.pruneFinderCommandReceipts(olderThan: cutoff)
    }

    func retryFinderQueueRecovery() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        isFinderQueueRecoveryPaused = false
        if let id = finderQueueRecoveryErrorID { workspace.dismissError(id: id) }
        finderQueueRecoveryErrorID = nil
        await processPendingFinderCommands()
    }

    func retryFinderIntegration() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let directoryURL = workspace.finderSharedDirectoryURL else { return }
        do {
            if finderQueueCoordinator == nil {
                finderQueueCoordinator = try FinderCommandQueueCoordinator(directoryURL: directoryURL)
            }
            if finderBadgeRequestStore == nil {
                finderBadgeRequestStore = try FinderBadgeRefreshRequestStore(baseDirectoryURL: directoryURL)
            }
            await retryFinderQueueRecovery()
            if finderConsumerLease != nil, didRecoverFinderClaims {
                finderIntegrationError = nil
                workspace.startFinderBadgeRefreshIfNeeded()
            }
        } catch {
            finderIntegrationError = error.localizedDescription
        }
    }

    func prepareFinderQueueIfNeeded() async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let coordinator = finderQueueCoordinator else { return false }
        if finderConsumerLease != nil, didRecoverFinderClaims {
            return true
        }
        if isPreparingFinderQueue {
            do {
                try await workspace.interactionGate.wait { [self] in !isPreparingFinderQueue }
            } catch { return false }
            return finderConsumerLease != nil && didRecoverFinderClaims
        }

        isPreparingFinderQueue = true
        defer { isPreparingFinderQueue = false }

        do {
            if finderConsumerLease == nil {
                finderConsumerLease = try await coordinator.acquireConsumerLease(
                    for: .application
                )
            }
            guard let lease = finderConsumerLease else {
                // Another live App owns this consumer role. Launch Services
                // normally routes the URL to that process, so this instance
                // must not recover or claim its files.
                finderIntegrationError = "另一个 SvnDock 实例正在处理 Finder 操作，请使用该实例。"
                return false
            }
            if !didRecoverFinderClaims {
                _ = try await coordinator.recoverOrphanedClaims(
                    for: .application,
                    lease: lease
                )
                didRecoverFinderClaims = true
            }
            finderIntegrationError = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            pauseFinderQueueRecovery(
                for: error,
                title: "无法恢复 Finder 操作"
            )
            return false
        }
    }

    func handleFinderURL(_ url: URL) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard url.scheme?.lowercased() == "svndock",
              url.host == "finder-command" else { return }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if components?.queryItems?.first(where: { $0.name == "reason" })?.value == "selection-too-large" {
            workspace.presentedError = SvnDockUserFacingError(title: "Finder 选择范围过大",
                message: "所选路径的传输数据超过 Finder 命令的 256 KiB 上限，本次操作未入队、未执行。请在 SvnDock 中打开对应工作副本，重新选择操作范围。")
            return
        }
        guard finderQueueCoordinator != nil else { return }
        guard let idText = components?.queryItems?.first(where: { $0.name == "request" })?.value,
              let requestID = UUID(uuidString: idText) else {
            return
        }

        // A fresh Finder action is an explicit retry signal after a prior
        // shared-directory enumeration failure in this app session.
        isFinderQueueRecoveryPaused = false
        guard await prepareFinderQueueIfNeeded() else { return }
        await processFinderCommand(id: requestID, waitForAgentHandoff: true)
        await processPendingFinderCommands()
    }

    func processPendingFinderCommands() async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let coordinator = finderQueueCoordinator,
              !isFinderQueueRecoveryPaused,
              !isDrainingFinderQueue else { return }
        guard await prepareFinderQueueIfNeeded() else { return }

        isDrainingFinderQueue = true
        defer { isDrainingFinderQueue = false }

        do {
            let commandIDs = try await coordinator.availableCommandIDs(for: .application)
            for commandID in commandIDs {
                await processFinderCommand(id: commandID)
                if workspace.hasBlockingPresentation {
                    break
                }
            }
        } catch is CancellationError {
            return
        } catch {
            pauseFinderQueueRecovery(
                for: error,
                title: "无法恢复 Finder 操作"
            )
        }
    }

    func processFinderCommand(
        id requestID: UUID,
        waitForAgentHandoff: Bool = false
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let coordinator = finderQueueCoordinator else { return }
        guard !rejectedFinderCommandIDs.contains(requestID) else { return }
        guard processingFinderCommandIDs.insert(requestID).inserted else { return }
        defer { processingFinderCommandIDs.remove(requestID) }

        // Finder routes mutate the app's shared selection state. MainActor
        // prevents simultaneous instructions, but it is re-entrant across
        // `await`, so a separate gate is required to keep different requests
        // from switching roots underneath one another.
        do {
            try await workspace.interactionGate.wait { [self] in
                activeFinderCommandID == nil && !workspace.operations.hasAnyMutation
                    && finalizingFinderCommandIDs.isEmpty && !workspace.hasBlockingPresentation
            }
        } catch { return }
        activeFinderCommandID = requestID
        defer {
            if activeFinderCommandID == requestID {
                activeFinderCommandID = nil
            }
        }

        let claimed: FinderCommandClaim
        do {
            guard let result = try await claimFinderCommand(
                id: requestID,
                waitForAgentHandoff: waitForAgentHandoff
            ) else { return }
            claimed = result
        } catch is CancellationError {
            return
        } catch {
            rejectedFinderCommandIDs.insert(requestID)
            workspace.present(error, title: "无法读取 Finder 操作")
            return
        }

        let command = claimed.command
        do {
            try Task.checkCancellation()
            try validateFinderCommand(command)
        } catch is CancellationError {
            _ = await acknowledgeFinderClaim(claimed, outcome: .cancelled)
            return
        } catch {
            rejectedFinderCommandIDs.insert(requestID)
            if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                workspace.present(error, title: "无法处理 Finder 操作")
            }
            return
        }

        let commandAge = Date().timeIntervalSince(command.createdAt)
        guard commandAge <= 5 * 60, commandAge >= -60 else {
            rejectedFinderCommandIDs.insert(requestID)
            if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                workspace.present(
                    SvnDockServiceError.unavailable(
                        commandAge > 5 * 60
                            ? "这个 Finder 操作已经过期，请重新执行。"
                            : "这个 Finder 操作的创建时间无效，请重新执行。"
                    ),
                    title: commandAge > 5 * 60 ? "操作已过期" : "操作时间无效"
                )
            }
            return
        }

        if Self.finderCommandRequiresUserInteraction(command.kind) {
            let awaitingClaim: FinderCommandClaim
            do {
                awaitingClaim = try await coordinator.markAwaitingUser(claimed)
            } catch {
                rejectedFinderCommandIDs.insert(requestID)
                if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                    workspace.present(error, title: "无法准备 Finder 操作")
                }
                return
            }

            do {
                try await routeFinderCommand(command, interactiveClaim: awaitingClaim)
            } catch is CancellationError {
                _ = await acknowledgeFinderClaim(awaitingClaim, outcome: .cancelled)
            } catch {
                rejectedFinderCommandIDs.insert(requestID)
                if await acknowledgeFinderClaim(awaitingClaim, outcome: .rejected) {
                    presentFinderRoutingError(error)
                }
            }
            return
        }

        let executingClaim: FinderCommandClaim
        do {
            executingClaim = try await coordinator.markExecuting(claimed)
        } catch {
            rejectedFinderCommandIDs.insert(requestID)
            if await acknowledgeFinderClaim(claimed, outcome: .rejected) {
                workspace.present(error, title: "无法开始 Finder 操作")
            }
            return
        }

        do {
            try await routeFinderCommand(command)
            try Task.checkCancellation()
        } catch is CancellationError {
            await quarantineExecutedFinderClaim(executingClaim)
            return
        } catch {
            await quarantineExecutedFinderClaim(executingClaim)
            presentFinderRoutingError(error)
            return
        }

        _ = await acknowledgeFinderClaim(executingClaim, outcome: .completed)
    }

    func claimFinderCommand(
        id: UUID,
        waitForAgentHandoff: Bool
    ) async throws -> FinderCommandClaim? {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let coordinator = finderQueueCoordinator else { return nil }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))

        while true {
            try Task.checkCancellation()
            if let claim = try await coordinator.claimCommand(id: id, as: .application) {
                return claim
            }

            let location = try await coordinator.location(of: id)
            switch location {
            case .processing(owner: .agent, phase: let phase):
                guard waitForAgentHandoff,
                      phase != .executing,
                      clock.now < deadline else { return nil }
                // The Agent first owns the file, then publishes an interactive
                // request to command-app-inbox. Observe durable state rather
                // than assuming the handoff completes within a fixed attempt.
                try await Task.sleep(for: .milliseconds(80))
            case .pending, .applicationInbox:
                guard clock.now < deadline else { return nil }
                // A rename may have raced the failed claim. Re-read the state
                // on the next turn; another App claimant will become visible
                // as application processing.
                await Task.yield()
            case .processing, .completed, .uncertain, .absent:
                return nil
            }
        }
    }

    func markFinderClaimExecuting(
        _ claim: FinderCommandClaim?
    ) async throws -> FinderCommandClaim? {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let claim else { return nil }
        guard let coordinator = finderQueueCoordinator else {
            throw SvnDockServiceError.unavailable("Finder 队列协调器不可用。")
        }
        return try await coordinator.markExecuting(claim)
    }

    func acknowledgeFinderClaim(
        _ claim: FinderCommandClaim,
        outcome: FinderCommandReceiptOutcome
    ) async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let coordinator = finderQueueCoordinator else { return false }
        do {
            try await coordinator.acknowledge(claim, outcome: outcome)
            return true
        } catch {
            if (try? await coordinator.hasMatchingReceipt(
                for: claim,
                outcome: outcome
            )) == true {
                return true
            }

            // Never release a command after an ambiguous terminal write. A
            // non-executing claim is also quarantined here so a cancellation
            // cannot unexpectedly reappear after the next launch.
            try? await coordinator.quarantine(claim)
            pauseFinderQueueRecovery(
                for: error,
                title: "无法保存 Finder 操作结果"
            )
            return false
        }
    }

    func quarantineExecutedFinderClaim(_ claim: FinderCommandClaim) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let coordinator = finderQueueCoordinator else { return }
        do {
            try await coordinator.quarantine(claim)
        } catch {
            if let location = try? await coordinator.location(of: claim.command.id) {
                switch location {
                case .uncertain, .completed:
                    return
                default:
                    break
                }
            }
            pauseFinderQueueRecovery(
                for: error,
                title: "无法隔离未确认的 Finder 操作"
            )
        }
    }

    func finalizeAwaitingFinderClaim(
        _ claim: FinderCommandClaim?,
        outcome: FinderCommandReceiptOutcome
    ) {
        guard let claim,
              finalizingFinderCommandIDs.insert(claim.command.id).inserted else { return }
        Task { @MainActor [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            guard let self else { return }
            let retainedWorkspace = workspace
            defer { withExtendedLifetime(retainedWorkspace) {} }
            _ = await self.acknowledgeFinderClaim(claim, outcome: outcome)
            self.finalizingFinderCommandIDs.remove(claim.command.id)
            await self.processPendingFinderCommands()
        }
    }

    func pauseFinderQueueRecovery(for error: Error, title: String) {
        isFinderQueueRecoveryPaused = true
        finderIntegrationError = error.localizedDescription
        let recoveryError = SvnDockUserFacingError(
            title: title,
            message: error.localizedDescription
        )
        finderQueueRecoveryErrorID = recoveryError.id
        workspace.presentedError = recoveryError
    }

    func presentFinderRoutingError(_ error: Error) {
        if error is FinderCommandRouteError { return }
        workspace.present(error, title: "无法处理 Finder 操作")
    }

    static func finderCommandRequiresUserInteraction(
        _ kind: FinderCommandKind
    ) -> Bool {
        switch kind {
        case .commit, .revert, .restoreBeforeRevision, .resolve, .ignoreName, .ignoreExtension:
            true
        case .openApp, .refresh, .update, .diff, .add, .cleanup, .log,
             .copyRepositoryURL:
            false
        }
    }

    func waitForFinderRoutingToFinish() async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        do {
            try await workspace.interactionGate.wait { [self] in
                activeFinderCommandID == nil && finalizingFinderCommandIDs.isEmpty && !workspace.hasBlockingPresentation
            }
            return true
        } catch { return false }
    }

    func routeFinderCommand(
        _ command: FinderCommand,
        interactiveClaim: FinderCommandClaim? = nil
    ) async throws {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let workingCopy = try await selectWorkingCopy(forRootPath: command.workingCopyRoot)
        if [.openApp, .commit, .diff, .log, .restoreBeforeRevision].contains(command.kind) {
            workspace.searchQuery = ""
            workspace.statusFilter = .all
        }
        selectEntries(forAbsolutePaths: command.paths, in: workingCopy)

        switch command.kind {
        case .openApp:
            if command.paths.count == 1, let path = command.paths.first,
               let relative = Self.relativePath(for: URL(fileURLWithPath: path), under: workingCopy.rootURL),
               relative != "." {
                if let entry = exactEntry(for: URL(fileURLWithPath: path), in: workingCopy) {
                    // A directory selection expands to descendants for commit
                    // and revert, but opening an item should locate that item.
                    // Known unversioned rows remain valid navigation targets.
                    workspace.selectedEntryIDs = [entry.id]
                } else {
                    let target = try await workspace.service.finderTarget(relativePath: relative, in: workingCopy)
                    workspace.finderSelectedTarget = target
                    workspace.selectedEntryIDs = [target.entry.id]
                }
                workspace.inspectorTab = .information
            }
        case .refresh:
            // `selectWorkingCopy` has already reloaded authoritative status
            // and rewritten the Finder badge snapshot.
            break
        case .update:
            let succeeded = await workspace.update(
                workingCopyIDs: [workingCopy.id],
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .commit:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 提交缺少交互式队列声明。")
            }
            let selectedRoot = command.paths.count == 1
                && URL(fileURLWithPath: command.paths[0]).standardizedFileURL
                    == workingCopy.rootURL.standardizedFileURL
            let selectedCommittable = workspace.entries.contains {
                workspace.selectedEntryIDs.contains($0.id) && $0.status.canCommit
            }
            guard !workspace.committableEntries.isEmpty,
                  selectedRoot || selectedCommittable else {
                throw SvnDockServiceError.unavailable(
                    "所选文件已经没有可提交的本地更改，请刷新后重试。"
                )
            }
            workspace.requestCommit(
                allowDuringFinderRouting: true,
                finderClaim: interactiveClaim
            )
            guard workspace.isPresentingCommit else {
                throw FinderCommandRouteError.alreadyReported
            }
        case .diff:
            guard command.paths.count == 1,
                  let path = command.paths.first,
                  let relative = Self.relativePath(for: URL(fileURLWithPath: path), under: workingCopy.rootURL) else {
                throw SvnDockServiceError.unavailable("一次只能查看一个项目的本地差异。")
            }
            let target = try await workspace.service.finderTarget(relativePath: relative, in: workingCopy)
            guard target.entry.status != .missing else {
                throw SvnDockServiceError.unavailable("文件在本地缺失。可从 Finder 的历史入口查看已提交版本。")
            }
            workspace.finderSelectedTarget = target
            workspace.selectedEntryIDs = [target.entry.id]
            workspace.inspectorTab = .diff
            let succeeded = await workspace.loadDiffForSelection(allowDuringFinderRouting: true)
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .add:
            guard workspace.entries.contains(where: {
                workspace.selectedEntryIDs.contains($0.id) && $0.status == .unversioned
            }) else {
                throw SvnDockServiceError.unavailable("所选文件已经不再是未纳管状态。")
            }
            let succeeded = await workspace.addSelectedEntries(
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .restoreBeforeRevision:
            guard let interactiveClaim, command.paths.count == 1,
                  let path = command.paths.first,
                  let relative = Self.relativePath(for: URL(fileURLWithPath: path), under: workingCopy.rootURL),
                  relative != "." else {
                throw SvnDockServiceError.unavailable("一次只能还原一个文件的历史版本。")
            }
            let target = try await workspace.service.finderTarget(relativePath: relative, in: workingCopy)
            workspace.finderSelectedTarget = target
            workspace.selectedEntryIDs = [target.entry.id]
            workspace.requestFileRestore(for: target.entry, allowDuringFinderRouting: true, finderClaim: interactiveClaim)
            guard workspace.isPresentingFileRestore else { throw FinderCommandRouteError.alreadyReported }
        case .revert:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 还原缺少交互式队列声明。")
            }
            let selectedChanges = workspace.entries.filter {
                workspace.selectedEntryIDs.contains($0.id) && $0.status.isChange
            }
            guard !selectedChanges.isEmpty else {
                throw SvnDockServiceError.unavailable("所选文件已经没有可还原的本地更改。")
            }
            if selectedChanges.allSatisfy({ $0.status == .added }) {
                workspace.requestUnscheduleAddConfirmation(
                    allowDuringFinderRouting: true,
                    finderClaim: interactiveClaim
                )
                guard workspace.isPresentingUnscheduleAddConfirmation else {
                    throw FinderCommandRouteError.alreadyReported
                }
            } else if selectedChanges.contains(where: { $0.status == .added }) {
                throw SvnDockServiceError.unavailable(
                    "请将待添加项目与其他本地更改分开还原，以免误操作文件内容。"
                )
            } else {
                workspace.requestRevertConfirmation(
                    allowDuringFinderRouting: true,
                    finderClaim: interactiveClaim
                )
                guard workspace.isPresentingRevertConfirmation else {
                    throw FinderCommandRouteError.alreadyReported
                }
            }
        case .cleanup:
            let succeeded = await workspace.cleanupSelectedWorkingCopy(
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard succeeded else { throw FinderCommandRouteError.alreadyReported }
        case .copyRepositoryURL:
            guard let repositoryURL = workingCopy.repositoryURL?.absoluteString else {
                throw SvnDockServiceError.unavailable("无法读取这个工作副本的仓库地址。")
            }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(repositoryURL, forType: .string) else {
                throw SvnDockServiceError.unavailable("无法将仓库地址写入剪贴板。")
            }
        case .log:
            guard command.paths.count == 1,
                  let selectedURL = command.paths.first.map({
                      URL(fileURLWithPath: $0).standardizedFileURL
                  }),
                  let relativePath = Self.relativePath(
                      for: selectedURL,
                      under: workingCopy.rootURL
                  ) else {
                throw SvnDockServiceError.unavailable("一次只能查看一个项目的提交历史。")
            }
            let target = try await workspace.service.finderTarget(relativePath: relativePath, in: workingCopy)
            workspace.finderSelectedTarget = target
            // Finder supplied an explicit history target. A directory may
            // contain many changed status rows, but those rows must not cause
            // InspectorView's selection task to replace the requested target.
            workspace.selectedEntryIDs = []
            let isRoot = relativePath == "."
            await workspace.showHistory(
                for: workingCopy,
                relativePaths: isRoot ? [] : [relativePath],
                title: isRoot ? workingCopy.name : selectedURL.lastPathComponent,
                source: .finderExplicit,
                preferredRepositoryPath: isRoot ? nil : target.repositoryRelativePath,
                allowDuringFinderRouting: true
            )
            try Task.checkCancellation()
            guard workspace.historyErrorMessage == nil, !workspace.inspector.needsReload else {
                throw FinderCommandRouteError.alreadyReported
            }
        case .resolve:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 冲突处理缺少交互式队列声明。")
            }
            guard command.paths.count == 1,
                  let selectedURL = command.paths.first.map({
                      URL(fileURLWithPath: $0).standardizedFileURL
                  }),
                  let entry = exactEntry(for: selectedURL, in: workingCopy),
                  entry.status == .conflicted else {
                throw SvnDockServiceError.noConflictedFiles
            }
            workspace.selectedEntryIDs = [entry.id]
            workspace.requestResolveConfirmation(
                for: entry,
                allowDuringFinderRouting: true,
                finderClaim: interactiveClaim
            )
            guard workspace.isPresentingResolveConfirmation else {
                throw FinderCommandRouteError.alreadyReported
            }
        case .ignoreName, .ignoreExtension:
            guard let interactiveClaim else {
                throw SvnDockServiceError.unavailable("Finder 忽略操作缺少交互式队列声明。")
            }
            guard command.paths.count == 1,
                  let selectedURL = command.paths.first.map({
                      URL(fileURLWithPath: $0).standardizedFileURL
                  }),
                  let entry = exactEntry(for: selectedURL, in: workingCopy),
                  entry.status == .unversioned else {
                throw SvnDockServiceError.invalidIgnoreTarget(
                    "所选项目已经不再是未纳管状态。"
                )
            }
            workspace.selectedEntryIDs = [entry.id]
            workspace.requestIgnoreConfirmation(
                for: entry,
                mode: command.kind == .ignoreName ? .name : .fileExtension,
                allowDuringFinderRouting: true,
                finderClaim: interactiveClaim
            )
            guard workspace.isPresentingIgnoreConfirmation else {
                throw FinderCommandRouteError.alreadyReported
            }
        }
    }

    func validateFinderCommand(_ command: FinderCommand) throws {
        guard command.source == "finder-extension" else {
            throw SvnDockServiceError.unavailable("Finder 请求来源无效。")
        }
        guard !command.paths.isEmpty, command.paths.count <= 4_096 else {
            throw SvnDockServiceError.unavailable("Finder 选择项目的数量无效。")
        }
        guard command.workingCopyRoot.hasPrefix("/"),
              !command.workingCopyRoot.contains("\0") else {
            throw SvnDockServiceError.unavailable("Finder 请求中的工作副本路径无效。")
        }

        let root = URL(
            fileURLWithPath: command.workingCopyRoot,
            isDirectory: true
        ).standardizedFileURL
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        var seenPaths = Set<String>()

        for path in command.paths {
            guard path.hasPrefix("/"), !path.contains("\0") else {
                throw SvnDockServiceError.unavailable("Finder 请求包含无效路径。")
            }
            let selectedURL = URL(fileURLWithPath: path).standardizedFileURL
            guard Self.path(selectedURL.path, isInside: root.path) else {
                throw SvnDockServiceError.unavailable("Finder 所选项目不属于该工作副本。")
            }
            let resolvedURL = selectedURL.resolvingSymlinksInPath().standardizedFileURL
            guard Self.path(resolvedURL.path, isInside: resolvedRoot.path) else {
                throw SvnDockServiceError.unavailable("Finder 所选项目通过符号链接越出了工作副本。")
            }
            guard seenPaths.insert(selectedURL.path).inserted else {
                throw SvnDockServiceError.unavailable("Finder 请求包含重复路径。")
            }
        }
    }

    static func path(_ candidate: String, isInside root: String) -> Bool {
        candidate == root || candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func relativePath(for url: URL, under root: URL) -> String? {
        let rootComponents = root.standardizedFileURL.pathComponents
        let urlComponents = url.standardizedFileURL.pathComponents
        guard urlComponents.starts(with: rootComponents) else { return nil }
        let relative = urlComponents.dropFirst(rootComponents.count).joined(separator: "/")
        return relative.isEmpty ? "." : relative
    }

    func exactEntry(
        for url: URL,
        in workingCopy: SvnDockWorkingCopy
    ) -> SvnDockStatusEntry? {
        guard let relative = Self.relativePath(for: url, under: workingCopy.rootURL),
              let id = workspace.statusSnapshot.pathIndex.exactID(for: relative) else { return nil }
        return workspace.statusSnapshot.entry(withID: id)
    }

    func selectWorkingCopy(forRootPath rootPath: String) async throws -> SvnDockWorkingCopy {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let normalizedRoot = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
        if !workspace.workingCopies.contains(where: { $0.rootURL.standardizedFileURL == normalizedRoot }) {
            workspace.workingCopies = try await workspace.service.loadRegisteredWorkingCopies().sorted(by: SvnDockStore.copySort)
        }

        guard let workingCopy = workspace.workingCopies.first(where: {
            $0.rootURL.standardizedFileURL == normalizedRoot
        }) else {
            throw SvnDockServiceError.unavailable("这个工作副本已经不在 SvnDock 的登记列表中。")
        }

        if workspace.selectedWorkingCopyID != workingCopy.id {
            workspace.clearHistory()
            workspace.suppressedSelectionReloadID = workingCopy.id
            workspace.selectedWorkingCopyID = workingCopy.id
        }
        workspace.clearStatusEntries()
        workspace.selectedEntryIDs = []
        workspace.diffText = ""
        let loadedEntries = try await workspace.loadStatusSnapshot(for: workingCopy)
        guard workspace.selectedWorkingCopyID == workingCopy.id else {
            throw SvnDockServiceError.unavailable(
                "工作副本选择在 Finder 操作期间发生了变化，请重试。"
            )
        }
        workspace.apply(loadedEntries, to: workingCopy.id)
        return workingCopy
    }

    func selectEntries(
        forAbsolutePaths paths: [String],
        in workingCopy: SvnDockWorkingCopy
    ) {
        let relativePaths = paths.compactMap {
            Self.relativePath(for: URL(fileURLWithPath: $0), under: workingCopy.rootURL)
        }
        workspace.selectedEntryIDs = workspace.statusSnapshot.pathIndex.entryIDs(under: relativePaths)
    }
}
