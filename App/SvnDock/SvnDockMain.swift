import Darwin
import Foundation
import SwiftUI
import SvnDockUI

@main
struct SvnDockMain {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--self-check") {
            exit(selfCheck())
        }
        SvnDockShell.main()
    }

    private static func selfCheck() -> Int32 {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            print("SvnDock bundle version is missing")
            return 1
        }
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "SvnDock"
        print("\(name) \(version) (\(build))")
        let hasFinder = FinderExtensionInstallation.isEmbedded
        print(hasFinder ? "Finder extension embedded" : "Finder extension missing")
        let env = ProcessInfo.processInfo.environment
        let paths = [env["SVNDOCK_SVN_PATH"]].compactMap { $0 } + [
            "/opt/homebrew/bin/svn", "/usr/local/bin/svn", "/opt/local/bin/svn", "/usr/bin/svn"
        ] + (env["PATH"] ?? "").split(separator: ":").map { String($0) + "/svn" }
        guard let candidate = paths.first(where: isSvnExecutable) else {
            print("svn unavailable")
            return 1
        }
        print("svn \(candidate)")
        return hasFinder ? 0 : 1
    }

    private static func isSvnExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let files = FileManager.default
        return path.hasPrefix("/") && files.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && files.isExecutableFile(atPath: path)
    }
}

private struct SvnDockShell: App {
    @NSApplicationDelegateAdaptor(SvnDockLifecycle.self) private var lifecycle

    var body: some Scene { SvnDockScene(lifecycle: lifecycle) }
}
