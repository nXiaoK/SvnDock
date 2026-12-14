import Foundation
import SvnKit

public struct CopyIssue: Identifiable, Sendable {
    public enum Reason: Sendable, Equatable {
        case outOfDate, conflicted(Int), authentication, forbidden, untrustedCertificate, network, timeout
        case workingCopyLocked, hookRejected, lockedByOther, workingCopyUnavailable, fileUnavailable
        case changedOnDisk, cannotEncodeHunk, lineEndingRecovery, executableMissing, unsupportedVersion, workingCopyFormat, other
        case registrationNotWorkingCopy, checkoutLocation(CheckoutLocation)
        case relocationRepositoryMismatch, relocationPathMismatch
    }

    public enum CheckoutLocation: Sendable, Equatable { case invalid, parentMissing, notEmpty, changed, cannotPublish }

    public enum Recovery: Sendable, Equatable {
        case updateAndRetry, resolveConflicts, signIn, switchAccount, certificateHelp, retry
        case cleanupAndRetry, editAndRetry, settings, upgradeWorkingCopy, copyDetails
    }

    public let id = UUID()
    public let action: ActivityAction
    public let path: ChangePath?
    public let reason: Reason
    public let detail: String
    public let codes: [Int]
    public let authenticationRealm: String?
    public let hookOutput: String?
    public let lockOwner: String?
    let recoveryRepository: URL?

    public var recovery: Recovery? {
        switch reason {
        case .outOfDate: .updateAndRetry
        case .conflicted: .resolveConflicts
        case .authentication: .signIn
        case .forbidden: .switchAccount
        case .untrustedCertificate: .certificateHelp
        case .changedOnDisk where action == .commit: .editAndRetry
        case .network, .timeout, .workingCopyUnavailable, .fileUnavailable, .changedOnDisk: .retry
        case .lineEndingRecovery, .cannotEncodeHunk, .registrationNotWorkingCopy, .checkoutLocation,
             .relocationRepositoryMismatch, .relocationPathMismatch: nil
        case .workingCopyLocked: .cleanupAndRetry
        case .hookRejected: .editAndRetry
        case .lockedByOther: nil
        case .executableMissing, .unsupportedVersion: .settings
        case .workingCopyFormat: .upgradeWorkingCopy
        case .other: .copyDetails
        }
    }

    init(recovery: LineEndingRecovery) {
        self.init(action: .commit, reason: .lineEndingRecovery, path: ChangePath(recovery.path.value), detail: recovery.backup?.path ?? "")
    }

    init(action: ActivityAction, reason: Reason, path: ChangePath? = nil, detail: String = "") {
        self.action = action
        self.reason = reason
        self.path = path
        self.detail = detail
        codes = []
        authenticationRealm = nil
        hookOutput = nil
        lockOwner = nil
        recoveryRepository = nil
    }

    init?(error: any Error, action: ActivityAction, path: ChangePath? = nil, conflictCount: Int = 0,
          recoveryRepository: URL? = nil) {
        guard !Task.isCancelled, !(error is CancellationError) else { return nil }
        self.action = action
        self.recoveryRepository = recoveryRepository
        let svnError = error as? SvnError
        self.path = path ?? (svnError?.kind == .conflicted ? svnError?.paths.first.map { ChangePath($0.value) } : nil)
        authenticationRealm = svnError?.authenticationRealm
        hookOutput = svnError?.hookOutput
        lockOwner = svnError?.lockOwner
        if let error = svnError {
            detail = error.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            codes = error.codes
            switch error.kind {
            case .outOfDate: reason = .outOfDate
            case .conflicted: reason = .conflicted(max(1, conflictCount, error.paths.count))
            case .authenticationRequired, .authenticationFailed: reason = .authentication
            case .forbidden: reason = .forbidden
            case .certificateUntrusted: reason = .untrustedCertificate
            case .network: reason = .network
            case .timeout: reason = .timeout
            case .workingCopyLocked: reason = .workingCopyLocked
            case .hookRejected: reason = .hookRejected
            case .lockedByOther: reason = .lockedByOther
            case .notAWorkingCopy: reason = .workingCopyUnavailable
            case .pathNotFound: reason = .fileUnavailable
            case .changedOnDisk: reason = .changedOnDisk
            case .relocationRepositoryMismatch: reason = .relocationRepositoryMismatch
            case .relocationPathMismatch: reason = .relocationPathMismatch
            case .executableMissing: reason = .executableMissing
            case .unsupportedVersion: reason = .unsupportedVersion
            case .workingCopyFormatUnsupported: reason = .workingCopyFormat
            case .cancelled: return nil
            case .other: reason = .other
            }
        } else if let error = error as? SVNCheckoutError {
            reason = switch error {
            case .invalidDestination: .checkoutLocation(.invalid)
            case .parentDirectoryMissing: .checkoutLocation(.parentMissing)
            case .destinationNotEmpty: .checkoutLocation(.notEmpty)
            case .destinationChanged: .checkoutLocation(.changed)
            case .publishFailed: .checkoutLocation(.cannotPublish)
            case .invalidRepositoryURL, .commandFailed, .invalidWorkingCopy: .other
            }
            detail = error.localizedDescription
            codes = []
        } else if let error = error as? CompareReadError {
            reason = switch error {
            case .changedOnDisk: .changedOnDisk
            case .fileUnavailable: .fileUnavailable
            case .cannotEncodeHunk: .cannotEncodeHunk
            }
            detail = ""
            codes = []
        } else if let error = error as? HistoryWriteFailure {
            reason = switch error {
            case .conflicts(let count): .conflicted(max(count, conflictCount))
            case .obstructed: .changedOnDisk
            }
            detail = ""
            codes = []
        } else {
            reason = .other
            detail = error.localizedDescription
            codes = []
        }
    }
}
