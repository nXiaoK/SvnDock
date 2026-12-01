import Foundation

public enum FinderExtensionInstallation {
    public static var isEmbedded: Bool {
        guard let directory = Bundle.main.builtInPlugInsURL,
              let extensionBundle = Bundle(url: directory.appendingPathComponent("SvnDockFinder.appex")),
              let extensionInfo = extensionBundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any] else { return false }
        return extensionInfo["NSExtensionPointIdentifier"] as? String == "com.apple.FinderSync"
    }
}
