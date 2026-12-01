import AppKit
import SwiftUI
import SvnDockFeatures

struct SignInSheet: View {
    let prompt: SignInPrompt
    let credentials: CredentialsCoordinator
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    @FocusState private var usernameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Text(prompt.isSwitchingAccount ? "换账号登录" : "登录服务器")
                .font(DesignType.windowTitle)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: DesignMetrics.normal, verticalSpacing: DesignMetrics.small) {
                field("服务器", value: prompt.server)
                field("认证域", value: prompt.realm ?? "服务器未提供")
                GridRow {
                    Text("用户名")
                    TextField("用户名", text: $username)
                        .labelsHidden().focused($usernameFocused)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("svn-username")
                }
                GridRow {
                    Text("密码")
                    SecureField("密码", text: $password)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("svn-password")
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]).accessibilityHidden(true)
                    Toggle("在钥匙串中记住", isOn: $remember)
                        .accessibilityIdentifier("svn-remember")
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(credentials.isSigningIn)
            if let failure = credentials.failure {
                Banner(.error, SignInCopy.message(failure))
                if case .unavailable(let detail) = failure, !detail.isEmpty {
                    Text(detail).font(DesignType.secondary).foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(3)
                }
            }
            HStack(spacing: DesignMetrics.small) {
                if credentials.isSigningIn {
                    ProgressView().controlSize(.small).accessibilityLabel("正在登录")
                }
                Spacer()
                Button("取消") {
                    password = ""
                    credentials.dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("登录") {
                    if credentials.submit(username: username, password: password, remember: remember) != nil { password = "" }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(credentials.isSigningIn || !CredentialsCoordinator.admits(username: username, password: password))
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum)
        .accessibilityIdentifier("svn-login-sheet")
        .onAppear { usernameFocused = true }
    }

    private func field(_ name: String, value: String) -> some View {
        GridRow {
            Text(name)
            Text(value).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum SignInCopy {
    static func message(_ failure: SignInFailure) -> String {
        switch failure {
        case .credentialsRejected: "用户名或密码不正确，请重新输入。"
        case .forbidden: "当前账号无权访问此仓库，请换账号登录。"
        case .unavailable: "无法完成登录，请检查连接后重试。"
        }
    }
}

struct CertificateHelpSheet: View {
    let model: AppModel
    let help: CertificateHelp
    let openTerminal: @MainActor (String) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Text("服务器证书未被信任").font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            Text(help.server).font(DesignType.paneTitle)
            if !help.detail.isEmpty {
                Text(help.detail).font(DesignType.secondary).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(6)
            }
            Text("先向仓库管理员核对证书指纹。打开终端后粘贴运行已复制的命令，再按提示处理证书。SvnDock 与终端共用 SVN 的证书信任设置。")
                .fixedSize(horizontal: false, vertical: true)
            if model.certificateLaunchFailed {
                Text("无法打开终端").font(DesignType.secondary).foregroundStyle(.secondary)
            }
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("关闭", action: model.dismissRecoverySheet).keyboardShortcut(.cancelAction)
                Button("在终端中信任此证书") { model.launchCertificateGuide(help, openTerminal: openTerminal) }
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum)
    }
}

struct SvnSettingsSheet: View {
    let model: AppModel
    let issue: CopyIssue

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Text("SVN 设置").font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            Text(IssueCopy.message(issue)).fixedSize(horizontal: false, vertical: true)
            switch model.svnToolStatus {
            case .checking:
                ProgressView().controlSize(.small).accessibilityLabel("正在检测 SVN")
            case .available(let path, let version):
                LabeledContent("可执行文件", value: path).textSelection(.enabled)
                LabeledContent("检测到的版本", value: version)
            case .unavailable(let detail):
                Text("请安装 SVN 1.10 或更高版本，然后重新检测。").foregroundStyle(.secondary)
                if !detail.isEmpty { Text(detail).font(DesignType.secondary).textSelection(.enabled).lineLimit(5) }
            }
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("关闭", action: model.dismissRecoverySheet).keyboardShortcut(.cancelAction)
                Button("重新检测") { model.detectSvn() }.disabled(model.svnToolStatus == .checking)
                if case .available = model.svnToolStatus {
                    Button("重试原操作") { model.retryFromSvnSettings() }
                }
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum)
    }
}

enum TerminalCertificateGuide {
    @MainActor static func open(_ command: String) -> Bool {
        let workspace = NSWorkspace.shared
        guard let location = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return false }
        WorkspaceCopy.copyToPasteboard(command)
        workspace.openApplication(at: location, configuration: .init(), completionHandler: nil)
        return true
    }
}
