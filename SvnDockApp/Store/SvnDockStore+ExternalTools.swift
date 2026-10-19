import Foundation
import SvnDockCore

extension SvnDockStore {
    func prepareExternalMerge(for entry: SvnDockStatusEntry, in copy: SvnDockWorkingCopy) async throws -> SVNExternalMergeSession {
        guard entry.workingCopyID == copy.id else { throw SvnDockServiceError.noConflictedFiles }
        return try await service.prepareExternalMerge(relativePath: entry.relativePath, in: copy)
    }

    func previewExternalMerge(id: UUID) async throws -> SVNExternalMergePreview {
        try await service.previewExternalMerge(id: id)
    }

    func applyExternalMerge(_ session: SVNExternalMergeSession, in copy: SvnDockWorkingCopy) async throws {
        guard session.workingCopyID == copy.id else { throw SvnDockServiceError.noConflictedFiles }
        try await service.applyExternalMerge(id: session.id)
        await refreshAfterExternalMutation(in: copy)
    }

    func cancelExternalMerge(id: UUID) async throws {
        try await service.cancelExternalMerge(id: id)
    }
}

enum BeyondCompareTool {
    static let defaultPath = "/Applications/Beyond Compare.app/Contents/MacOS/bcomp"

    static func executable(configuredPath: String) throws -> URL {
        let path = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = path.isEmpty ? defaultPath : path
        guard selected.hasPrefix("/"), !selected.contains("\0"),
              URL(fileURLWithPath: selected).lastPathComponent == "bcomp",
              FileManager.default.isExecutableFile(atPath: selected) else {
            throw SvnDockServiceError.unavailable("请在设置中指定 Beyond Compare 命令行程序 bcomp 的绝对路径。默认位置为 /Applications/Beyond Compare.app/Contents/MacOS/bcomp。")
        }
        return URL(fileURLWithPath: selected)
    }

    static func invocation(for session: SVNExternalMergeSession, executable: URL) -> ProcessInvocation {
        // BC's documented four-file order is left, right, center, output.
        // All four are private copies; the working-copy target is never passed.
        ProcessInvocation(executableURL: executable, arguments: [
            "-solo", "-fv=Text Merge", "-nobackups", "-ro1", "-ro2",
            "-title1=本地版本", "-title2=仓库传入版本", "-title3=共同基线", "-title4=合并结果（尚未写入工作副本）",
            session.mineURL.path, session.theirsURL.path, session.baseURL.path, session.resultURL.path
        ], currentDirectoryURL: session.resultURL.deletingLastPathComponent(), environment: [
            "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": session.resultURL.deletingLastPathComponent().path, "LANG": "en_US.UTF-8"
        ], outputByteLimit: 256 * 1_024, outputRetention: .standardError, inheritsEnvironment: false)
    }

    static func launch(_ session: SVNExternalMergeSession, configuredPath: String,
                       runner: any ProcessRunning = ProcessRunner()) async throws {
        let result = try await runner.run(invocation(for: session, executable: executable(configuredPath: configuredPath)))
        guard result.terminationReason == .exit, [0, 1, 2, 11, 12, 13, 14].contains(result.terminationStatus) else {
            let message = result.terminationStatus == 104 ? "请先在 Beyond Compare 中处理许可或激活提示。"
                : "Beyond Compare 未成功保存合并输出，请完成或关闭其窗口后重试（退出码 \(result.terminationStatus)）。"
            throw SvnDockServiceError.unavailable(message)
        }
    }
}
