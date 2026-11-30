import Darwin
import Foundation
import SwiftUI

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
        print("SvnDock \(version) (\(build))")
        let env = ProcessInfo.processInfo.environment
        let paths = [env["SVNDOCK_SVN_PATH"]].compactMap { $0 } + [
            "/opt/homebrew/bin/svn", "/usr/local/bin/svn", "/opt/local/bin/svn", "/usr/bin/svn"
        ] + (env["PATH"] ?? "").split(separator: ":").map { String($0) + "/svn" }
        guard let candidate = paths.first(where: isSvnExecutable) else {
            print("svn unavailable")
            return 1
        }
        print("svn \(candidate)")
        return 0
    }

    private static func isSvnExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let files = FileManager.default
        return path.hasPrefix("/") && files.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && files.isExecutableFile(atPath: path)
    }
}

private struct SvnDockShell: App {
    var body: some Scene {
        WindowGroup("SvnDock") {
            Color.clear.frame(minWidth: 480, minHeight: 320)
        }
    }
}
