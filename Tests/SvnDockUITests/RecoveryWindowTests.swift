import AppKit
@testable import SvnDockFeatures
@testable import SvnDockUI
@testable import SvnKit
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct RecoveryWindowTests {
    @Test func capturesLoginLight() async throws { try await captureLogin(.light) }
    @Test func capturesLoginDark() async throws { try await captureLogin(.dark) }
    @Test func capturesRecoveryBannersLight() async throws { try await captureBanners(.light) }
    @Test func capturesRecoveryBannersDark() async throws { try await captureBanners(.dark) }

    private func captureLogin(_ appearance: WindowSnapshot.Appearance) async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        try await fixture.withSvnserve { repository in
            let app = AppModel(paths: fixture.sandbox.paths, svnConfigDirectory: fixture.sandbox.configDirectory)
            await app.start()
            let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { window.close() }
            await window.layout()
            let request = try makeRequest(repository, fixture: fixture)
            await app.checkout(request)?.value
            let prompt = try #require(app.credentials.prompt)
            #expect(prompt.server.hasPrefix("127.0.0.1:"))
            #expect(app.workspaceIssues.first?.reason == .authentication)
            app.activity.setPanelPresented(false)
            try await window.save("login-sheet", milestone: "M2", includingSheet: true)
            #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
            let sheet = try #require(window.window.attachedSheet)
            #expect(sheet.frame.width >= DesignMetrics.contentIdeal)
            #expect(sheet.contentView?.descendants(of: NSSecureTextField.self).count == 1)
            #expect(SignInCopy.message(.credentialsRejected).contains("用户名或密码不正确"))
            app.credentials.dismiss()
            await window.layout()
        }
    }

    private func captureBanners(_ appearance: WindowSnapshot.Appearance) async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        try await fixture.withSvnserve { repository in
            let app = AppModel(paths: fixture.sandbox.paths, svnConfigDirectory: fixture.sandbox.configDirectory)
            await app.start()
            let request = try makeRequest(repository, fixture: fixture)
            await app.checkout(request)?.value
            await app.credentials.submit(username: "fixture", password: "fixture-password", remember: false)?.value
            let copy = try #require(app.selected)
            let path = ChangePath("docs/page0.md")
            let file = copy.localURL.appendingPathComponent(path.value)
            try Data("A fixture change for the banner capture.\n".utf8).write(to: file)
            await copy.refresh()
            copy.changes.setSelection([path])
            await copy.changes.compare.waitForContent()
            app.activity.setPanelPresented(false)
            let window = WindowSnapshot(MainWindow(model: app, openTerminal: { _ in
                Issue.record("The certificate snapshot must not open Terminal")
                return false
            }), appearance: appearance)
            defer { window.close() }

            for sample in Sample.cases {
                let issue = try #require(copy.operationFinished(sample.action, result: .failure(
                    SvnError(kind: sample.kind, detail: sample.detail))))
                app.credentials.dismiss()
                #expect(IssueCopy.message(issue).contains(sample.message))
                #expect(issue.recovery.map(IssueCopy.recovery) == sample.recoveryTitle)
                #expect(app.canRecover(issue, for: copy) == (sample.recoveryTitle != nil))
                let png = try await window.save("issue-" + sample.name, milestone: "M2")
                #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
                let content = try #require(window.window.contentView)
                let outline = try #require(content.descendants(of: ChangesOutlineTable.self).first)
                #expect(outline.numberOfRows == 2)
                let list = try #require(outline.enclosingScrollView)
                let defects = try window.bannerDefects(above: list, in: png)
                #expect(defects == [])
                #expect(content.descendants(of: NSSplitView.self).contains { $0.arrangedSubviews.count == 3 })
                #expect(FileManager.default.fileExists(atPath: png.path))
                if sample.kind == .certificateUntrusted {
                    app.recover(issue, for: copy)
                    _ = try await window.save("certificate-guide", milestone: "M6b", includingSheet: true)
                    let sheet = try #require(window.window.attachedSheet)
                    #expect(sheet.frame.width >= DesignMetrics.contentIdeal)
                    app.dismissRecoverySheet()
                    await window.layout()
                }
                copy.dismissIssue(issue)
            }
        }
    }

    private func makeRequest(_ url: URL, fixture: Fixture) throws -> CopyCheckoutRequest {
        try #require(CopyCheckoutRequest(repositoryAddress: url.absoluteString,
                                        destinationPath: fixture.sandbox.root.appendingPathComponent("fixture-checkout").path))
    }

    private struct Sample: Sendable {
        let name: String
        let kind: SvnError.Kind
        let action: ActivityAction
        let detail: String
        let message: String
        let recoveryTitle: String?

        init(_ name: String, _ kind: SvnError.Kind, _ message: String, _ recoveryTitle: String?,
             action: ActivityAction = .checkServer, detail: String = "") {
            self.name = name
            self.kind = kind
            self.action = action
            self.detail = detail
            self.message = message
            self.recoveryTitle = recoveryTitle
        }

        static let cases: [Self] = [
            .init("conflict", .conflicted, "有 1 个冲突需要先解决", "解决冲突"),
            .init("authentication", .authenticationRequired, "服务器需要用户名和密码", "登录…"),
            .init("forbidden", .forbidden, "当前账号没有权限", "换账号登录…"),
            .init("certificate", .certificateUntrusted, "服务器证书未被信任", "查看处理方法"),
            .init("network", .network, "无法连接服务器", "重试"),
            .init("timeout", .timeout, "连接服务器超时", "重试"),
            .init("working-copy-locked", .workingCopyLocked, "上一次操作被中断", "清理并重试"),
            .init("working-copy-unavailable", .notAWorkingCopy, "工作副本目录不可用", "重试"),
            .init("file-unavailable", .pathNotFound, "无法读取所选文件", "重试"),
            .init("changed-on-disk", .changedOnDisk, "已在磁盘上更改", "重试"),
            .init("hook-rejected", .hookRejected, "请填写变更单编号。", "修改后重试", action: .commit,
                  detail: "svn: E165001: Commit blocked by pre-commit hook\n请填写变更单编号。"),
            .init("locked-by-other", .lockedByOther, "fixture-owner", nil, detail: "The file was locked by user 'fixture-owner'."),
            .init("executable-missing", .executableMissing, "需要 1.10 或更高版本", "打开设置", action: .refresh),
            .init("unsupported-version", .unsupportedVersion, "检测到 1.9.0", "打开设置", action: .refresh, detail: "1.9.0"),
            .init("working-copy-format", .workingCopyFormatUnsupported, "无法读取此工作副本格式", "升级工作副本", action: .refresh),
            .init("other", .other, "Fixture SVN diagnostic", "复制详情", detail: "Fixture SVN diagnostic")
        ]
    }
}
