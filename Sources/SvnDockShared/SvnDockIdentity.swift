import Foundation

public struct SvnDockIdentity: Sendable {
    public enum Phase: String, Sendable { case preview, production }

    public let appIdentifier: String
    public let urlScheme: String
    public let phase: Phase

    public init(appIdentifier: String, urlScheme: String, phase: Phase) {
        self.appIdentifier = appIdentifier
        self.urlScheme = urlScheme
        self.phase = phase
    }

    public init?(bundle: Bundle) {
        guard let appIdentifier = bundle.object(forInfoDictionaryKey: "SvnDockAppIdentifier") as? String,
              let urlScheme = bundle.object(forInfoDictionaryKey: "SvnDockURLScheme") as? String,
              let phaseName = bundle.object(forInfoDictionaryKey: "SvnDockIdentityPhase") as? String,
              let phase = Phase(rawValue: phaseName) else { return nil }
        self.init(appIdentifier: appIdentifier, urlScheme: urlScheme, phase: phase)
    }

    public var finderIdentifier: String { appIdentifier + ".finder" }
    public var sharedChangeNotification: String { appIdentifier + ".shared.changed" }
}
