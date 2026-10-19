import Foundation

public struct FinderCommandDiagnostic: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case uncertain
        case deadLetter

        public var displayName: String {
            self == .uncertain ? "结果待确认" : "已隔离请求"
        }
    }

    public let id: String
    public let kind: Kind
    public let requestID: UUID?
    public let modifiedAt: Date?

    public var explanation: String {
        kind == .uncertain
            ? "此请求可能已修改工作副本，请先检查本地状态。清除记录后，原请求仍保持停止状态。"
            : "此请求无法安全读取或执行。清除后可从 Finder 重新发起操作。"
    }
}
